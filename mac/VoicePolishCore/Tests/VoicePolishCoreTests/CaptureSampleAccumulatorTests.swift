// Author: Zeno Ren
import AVFoundation
import XCTest
@testable import VoicePolishCore

final class CaptureSampleAccumulatorTests: XCTestCase {
    private func format(_ rate: Double, channels: AVAudioChannelCount = 1) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)!
    }
    /// Consecutive capture callbacks of one continuous 440 Hz tone; `amplitude` may vary over time.
    private func buffers(rate: Double, seconds: Double, size: Int = 4800, channels: AVAudioChannelCount = 1,
                         amplitude: (Double) -> Float = { _ in 0.5 }) -> [AVAudioPCMBuffer] {
        let format = format(rate, channels: channels), total = Int(rate * seconds)
        return stride(from: 0, to: total, by: size).map { start in
            let count = min(size, total - start)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
            buffer.frameLength = AVAudioFrameCount(count)
            for channel in 0..<Int(channels) {
                for i in 0..<count {
                    let t = Double(start + i) / rate
                    buffer.floatChannelData![channel][i] = amplitude(t) * Float(sin(2 * .pi * 440 * t))
                }
            }
            return buffer
        }
    }
    private func rms(_ samples: ArraySlice<Float>) -> Float {
        sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count)))
    }

    func testIncrementalResamplingKeepsDurationAndLevel() {
        for rate in [44_100.0, 48_000, 24_000] {
            let accumulator = CaptureSampleAccumulator()
            buffers(rate: rate, seconds: 3).forEach(accumulator.append)
            let samples = accumulator.finish()
            XCTAssertEqual(Double(samples.count), 48_000, accuracy: 32, "\(rate) Hz")
            XCTAssertEqual(rms(samples[8000..<40_000]), 0.3535, accuracy: 0.01, "\(rate) Hz")
        }
    }

    func testCallbackBoundariesDoNotCreateClicks() {
        let accumulator = CaptureSampleAccumulator()
        buffers(rate: 48_000, seconds: 2, size: 1000).forEach(accumulator.append)
        let samples = accumulator.finish()
        // A 440 Hz tone at amplitude 0.5 moves at most ~0.087 between 16 kHz samples.
        let jump = zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 1
        XCTAssertLessThan(jump, 0.1)
    }

    func testSilentEndingNeverContainsAudioFromTheBeginning() {
        let accumulator = CaptureSampleAccumulator()
        buffers(rate: 44_100, seconds: 2, amplitude: { $0 < 1 ? 0.5 : 0 }).forEach(accumulator.append)
        let samples = accumulator.finish()
        XCTAssertLessThan(rms(samples.suffix(1600)), 0.0001)
    }

    func testSnapshotsAreStablePrefixesOfTheFinalRecording() {
        let accumulator = CaptureSampleAccumulator()
        let all = buffers(rate: 48_000, seconds: 4)
        all.prefix(20).forEach(accumulator.append)
        let snapshot = accumulator.snapshot()
        // The resampler holds back under 0.1 s until more input arrives; finish() returns it.
        XCTAssertEqual(Double(snapshot.count), 32_000, accuracy: 1600)
        all.dropFirst(20).forEach(accumulator.append)
        let final = accumulator.finish()
        XCTAssertEqual(Array(final.prefix(snapshot.count)), snapshot, "已提交识别的位置在最终录音里必须指向同一段声音")
    }

    func testDeviceSwitchMidRecordingKeepsBothParts() {
        let accumulator = CaptureSampleAccumulator()
        buffers(rate: 48_000, seconds: 1).forEach(accumulator.append)
        buffers(rate: 24_000, seconds: 1, channels: 2).forEach(accumulator.append)
        buffers(rate: 16_000, seconds: 1).forEach(accumulator.append)
        XCTAssertEqual(Double(accumulator.finish().count), 48_000, accuracy: 96)
    }

    func testFinishResetsForTheNextRecording() {
        let accumulator = CaptureSampleAccumulator()
        buffers(rate: 48_000, seconds: 1).forEach(accumulator.append)
        _ = accumulator.finish()
        XCTAssertTrue(accumulator.finish().isEmpty)
        buffers(rate: 48_000, seconds: 1).forEach(accumulator.append)
        accumulator.reset()
        XCTAssertTrue(accumulator.snapshot().isEmpty)
    }
}

final class RecordingGateTests: XCTestCase {
    private func tone(_ seconds: Double, amplitude: Float) -> [Float] {
        (0..<Int(seconds * 16_000)).map { amplitude * sin(2 * .pi * 300 * Float($0) / 16_000) }
    }

    func testAccidentalTapIsTooShort() {
        XCTAssertEqual(RecordingGate.evaluate(tone(0.2, amplitude: 0.3)), .tooShort)
        XCTAssertEqual(RecordingGate.evaluate([]), .tooShort)
        XCTAssertEqual(RecordingGate.evaluate(tone(0.6, amplitude: 0.3)), .usable)
    }

    func testMutedMicrophoneIsSilent() {
        XCTAssertEqual(RecordingGate.evaluate([Float](repeating: 0, count: 32_000)), .silent)
        XCTAssertEqual(RecordingGate.evaluate(tone(2, amplitude: 0.00005)), .silent)
    }

    func testWhisperAndOneShortWordAreNeverDropped() {
        XCTAssertEqual(RecordingGate.evaluate(tone(2, amplitude: 0.002)), .usable)
        XCTAssertEqual(RecordingGate.evaluate([Float](repeating: 0, count: 160_000) + tone(0.15, amplitude: 0.02)), .usable)
    }
}

final class PipelineCancellationTests: XCTestCase {
    func testCancelledPipelineNeverDeliversLatePolishResult() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(values: ["polish_provider": "azure_openai"])
        final class Slow: TextGenerating {
            var finish: ((Result<TextGenerationResult, Error>) -> Void)?
            func generate(task: TextGenerationTask, messages: [[String: String]], onPartial: ((String) -> Void)?,
                          completion: @escaping (Result<TextGenerationResult, Error>) -> Void) -> AIRequestCancelling? {
                finish = completion; return nil
            }
        }
        let slow = Slow()
        let pipeline = VoicePolishPipeline(aiPolisher: AIPolisher(config: config, azureGenerator: slow),
                                           cloudTranscriber: CloudASRTranscriber(config: config), historyEnabled: false)
        var states = 0
        pipeline.onStateChange = { _ in states += 1 }
        pipeline.processTranscribedText("这是一段需要润色的比较长的口述内容", samples: [0.1], mode: .cloudOnly)
        XCTAssertEqual(states, 1, "只应进入润色状态")
        pipeline.cancel()
        slow.finish?(.success(TextGenerationResult(text: "迟到的结果")))
        XCTAssertEqual(states, 1)
    }
}
