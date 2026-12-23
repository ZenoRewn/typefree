import Foundation

/// 边录边发：录音进行中就把「已说完、后面接着停顿」的段落提交识别，松手时只剩最后一小段要识别，
/// 从而让长录音「松手→出字」的等待基本恒定，不再随录音时长增长。
///
/// 设计（串行提交，简单可靠）：
/// - 录音中定期 ingest(整段快照)。在 [已提交位置, 活边缘-安全边距] 内找停顿，凑够 ~9s 就提交一段；
///   同一时刻只允许一段在途（识别 ~2s 足以跟上语速），避免复杂的乱序与并发。
/// - 某段识别为空/无语音 → 不推进已提交位置，这段音频自然并入下一段（前向合并），绝不丢内容。
/// - finish(最终整段) 时：剩余尾巴立刻走 tailTranscriber（末尾分段+无语音恢复），不等在途段回来；
///   两边都到齐后按顺序拼接。在途段若为空/失败，则把它和尾巴合在一起重新识别，绝不丢内容。
/// - 全程无停顿（连续说话）→ 录音中不提交，退化为「松手后整段识别」，与原行为一致。
public final class StreamingTranscriptionSession {

    /// 识别一段音频（录音中提交用；单段、已是合理大小）
    public typealias ChunkTranscriber = (_ samples: [Float], _ completion: @escaping (Result<String, Error>) -> Void) -> Void
    /// 识别尾巴（松手时用；可能较长，走末尾自动分段+恢复）
    public typealias TailTranscriber = (_ samples: [Float], _ completion: @escaping (Result<String, Error>) -> Void) -> Void

    public static let sampleRate = 16000
    static let liveMarginSeconds = 1.5    // 不在活边缘 1.5s 内下刀（那里可能正在说）
    static let targetCommitSeconds = 6.0  // 每段目标时长（越小→松手时尾巴越小；2.0 按时长计费，切多不多花钱）
    static let minCommitSeconds = 3.5     // 小于此不单独提交
    static let searchRadiusSeconds = 4.5  // 在 目标点 ± 此范围 内找停顿

    private let queue = DispatchQueue(label: "com.voicepolish.streaming-asr")
    private let chunkTranscriber: ChunkTranscriber
    private let tailTranscriber: TailTranscriber
    public var debugLog: ((String) -> Void)?

    /// 测试观测钩子：每段录音中提交处理完后触发，参数为当前已提交样本位置。生产环境不设置。
    var onCommitProcessed: ((Int) -> Void)?
    /// 已提交样本位置（测试断言用）
    var committedIndexForTest: Int { queue.sync { committedIndex } }

    private var committedIndex = 0        // 此前的音频都已识别、文字已入 texts
    private var lastCommitStart = 0
    private var committedTexts: [String] = []
    private var inFlightCut: Int?         // 在途段的结束位置；nil = 没有在途段
    private var lastEmptyCut = -1         // 上次提交返回空的切点（下次要越过它）
    private var finished = false
    private var cancelled = false
    private var parallelFinish: ParallelFinish?

    /// 松手时仍有一段在途：尾巴已先行提交，等两边都有结果。
    private struct ParallelFinish {
        let finalSamples: [Float]
        let completion: (Result<String, Error>) -> Void
        var commitSucceeded = false
        var tail: Result<String, Error>?
    }

    public init(chunkTranscriber: @escaping ChunkTranscriber, tailTranscriber: @escaping TailTranscriber) {
        self.chunkTranscriber = chunkTranscriber
        self.tailTranscriber = tailTranscriber
    }

    /// 录音中定期调用，传入「从开始到现在」的完整样本快照。
    public func ingest(snapshot: [Float]) {
        queue.async { self.tryCommit(snapshot: snapshot) }
    }

    /// 松手时调用，传入最终完整样本；识别尾巴并拼接，通过 completion 返回全文原始识别结果。
    public func finish(finalSamples: [Float], completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            guard !self.cancelled else { completion(.failure(URLError(.cancelled))); return }
            self.finished = true
            guard let cut = self.inFlightCut, cut < finalSamples.count else {
                if self.inFlightCut != nil {
                    // 在途段已覆盖到末尾，没有单独的尾巴可先发
                    self.parallelFinish = ParallelFinish(finalSamples: finalSamples, completion: completion, tail: .success(""))
                } else {
                    self.runFinish(finalSamples: finalSamples, completion: completion)
                }
                return
            }
            let tail = Array(finalSamples[cut...])
            self.log("stream finish: 已提交\(self.committedTexts.count)段+1段在途, 尾巴\(Self.seconds(tail.count))s")
            self.parallelFinish = ParallelFinish(finalSamples: finalSamples, completion: completion)
            self.tailTranscriber(tail) { result in
                self.queue.async {
                    self.parallelFinish?.tail = result
                    self.resolveParallelFinish()
                }
            }
        }
    }

    public func cancel() {
        queue.async {
            self.cancelled = true
            self.finished = true
            self.parallelFinish?.completion(.failure(URLError(.cancelled)))
            self.parallelFinish = nil
        }
    }

    // MARK: - 提交（录音中）

    private func tryCommit(snapshot: [Float]) {
        guard !finished, inFlightCut == nil else { return }
        let sr = Double(Self.sampleRate)
        let liveEnd = snapshot.count - Int(Self.liveMarginSeconds * sr)
        let minChunk = Int(Self.minCommitSeconds * sr)
        guard liveEnd - committedIndex >= minChunk else { return }

        // 用整段快照算停顿（floor/speech 更稳），再筛到可提交窗口
        let candidates = AudioChunker.pauseCandidates(samples: snapshot)
        guard !candidates.isEmpty else { return }

        let target = committedIndex + Int(Self.targetCommitSeconds * sr)
        let cut = candidates
            .map { $0.centerSample }
            .filter { $0 > lastEmptyCut && $0 - committedIndex >= minChunk && $0 <= liveEnd }
            .min { abs($0 - target) < abs($1 - target) }
        guard let cut = cut else { return }

        inFlightCut = cut
        let chunk = Array(snapshot[committedIndex..<cut])
        let from = committedIndex
        log("stream commit [\(String(format: "%.1f", Double(from)/sr))-\(String(format: "%.1f", Double(cut)/sr))s]")
        chunkTranscriber(chunk) { result in
            self.queue.async { self.handleCommitResult(cut: cut, result: result) }
        }
    }

    private func handleCommitResult(cut: Int, result: Result<String, Error>) {
        guard !cancelled else { return }
        inFlightCut = nil
        switch result {
        case .success(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            committedTexts.append(text)
            lastCommitStart = committedIndex
            committedIndex = cut
            lastEmptyCut = -1
            parallelFinish?.commitSucceeded = true
        default:
            // 空/无语音/失败：不推进，这段音频并入后续（前向合并）；越过此切点避免反复选它
            lastEmptyCut = cut
            log("stream commit empty/failed, will merge forward")
        }
        onCommitProcessed?(committedIndex)
        guard let pending = parallelFinish else { return }
        if pending.commitSucceeded {
            resolveParallelFinish()
        } else {
            // 在途段没识别出来：放弃先行的尾巴结果，从该段起点整体重新识别
            parallelFinish = nil
            runFinish(finalSamples: pending.finalSamples, completion: pending.completion)
        }
    }

    // MARK: - 收尾（松手）

    /// 在途段与先行尾巴都到齐后拼接输出。
    private func resolveParallelFinish() {
        guard !cancelled, let pending = parallelFinish, pending.commitSucceeded, let tail = pending.tail else { return }
        parallelFinish = nil
        completeFinish(finalSamples: pending.finalSamples, committed: committedTexts, tail: tail, completion: pending.completion)
    }

    private func runFinish(finalSamples: [Float], completion: @escaping (Result<String, Error>) -> Void) {
        let start = min(committedIndex, finalSamples.count)
        let tail = Array(finalSamples[start..<finalSamples.count])
        let committed = committedTexts
        log("stream finish: 已提交\(committed.count)段, 尾巴\(Self.seconds(tail.count))s")

        // 尾巴为空（极少见：全部已提交且刚好切到末尾）→ 直接返回已提交文字
        guard !tail.isEmpty else {
            completion(.success(Self.join(committed)))
            return
        }

        tailTranscriber(tail) { result in
            self.queue.async {
                guard !self.cancelled else { completion(.failure(URLError(.cancelled))); return }
                self.completeFinish(finalSamples: finalSamples, committed: committed, tail: result, completion: completion)
            }
        }
    }

    private func completeFinish(finalSamples: [Float], committed: [String], tail: Result<String, Error>,
                                completion: @escaping (Result<String, Error>) -> Void) {
        switch tail {
        case .success(let tailText):
            completion(.success(Self.join(committed + [tailText])))
        case .failure(let error):
            // A quiet tail can be reported as noSpeech. Include the last
            // known spoken segment and replace that segment's text once,
            // rather than guessing the tail was silent or duplicating it.
            if case CloudASRTranscriber.TranscriptionError.noSpeech = error, !committed.isEmpty {
                recoverNoSpeechTail(finalSamples: finalSamples, committed: committed, completion: completion)
            } else if committed.isEmpty {
                completion(.failure(error))
            } else {
                completion(.failure(IncompleteTranscriptionError(
                    partialResult: TranscriptionResult(text: Self.join(committed), completeness: .incomplete),
                    underlying: error)))
            }
        }
    }

    private func recoverNoSpeechTail(finalSamples: [Float], committed: [String], completion: @escaping (Result<String, Error>) -> Void) {
        let merged = Array(finalSamples[min(lastCommitStart, finalSamples.count)...])
        tailTranscriber(merged) { result in
            self.queue.async {
                guard !self.cancelled else { completion(.failure(URLError(.cancelled))); return }
                if case .success(let text) = result, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    completion(.success(Self.join(Array(committed.dropLast()) + [text])))
                } else {
                    let error: Error
                    if case .failure(let failure) = result { error = failure } else { error = CloudASRTranscriber.TranscriptionError.noSpeech }
                    completion(.failure(IncompleteTranscriptionError(partialResult: TranscriptionResult(text: Self.join(committed), completeness: .incomplete), underlying: error)))
                }
            }
        }
    }

    static func join(_ parts: [String]) -> String {
        TranscriptJoiner.join(parts)
    }

    private static func seconds(_ samples: Int) -> String {
        String(format: "%.1f", Double(samples) / Double(sampleRate))
    }

    private func log(_ msg: String) { debugLog?(msg) }
}
