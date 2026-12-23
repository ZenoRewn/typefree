// Author: Zeno Ren
import AVFoundation

/// Turns capture callbacks into one continuous 16 kHz mono recording while the user speaks.
///
/// Each buffer is resampled once, with converter state carried across callbacks, so a snapshot
/// costs the same after ten minutes as after ten seconds and is always an exact prefix of the
/// final recording. Not thread-safe: the owner serializes access.
public final class CaptureSampleAccumulator {
    public static let sampleRate = 16_000.0
    private static let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                              channels: 1, interleaved: false)!
    private var samples: [Float] = []
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?

    public init() {}

    public func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        if inputFormat != buffer.format {
            // The device changed mid-recording: finish the old stream before starting the new one.
            drain()
            inputFormat = buffer.format
            converter = buffer.format.sampleRate == Self.sampleRate && buffer.format.channelCount == 1
                ? nil : AVAudioConverter(from: buffer.format, to: Self.output)
        }
        guard let converter else {
            // Same rate and layout, or a format AVFoundation cannot convert (nothing usable then).
            if buffer.format.sampleRate == Self.sampleRate, buffer.format.channelCount == 1, let data = buffer.floatChannelData {
                samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
            }
            return
        }
        convert(converter, input: buffer)
    }

    /// Everything captured so far, without disturbing the recording.
    public func snapshot() -> [Float] { samples }

    /// Ends the recording, including the last samples still held by the resampler, and resets.
    public func finish() -> [Float] {
        drain()
        let result = samples
        reset()
        return result
    }

    public func reset() {
        samples = []
        converter = nil
        inputFormat = nil
    }

    private func drain() {
        if let converter { convert(converter, input: nil) }
        converter = nil
    }

    /// `input` nil flushes the converter. Each buffer is offered exactly once.
    private func convert(_ converter: AVAudioConverter, input: AVAudioPCMBuffer?) {
        let frames = Double(input?.frameLength ?? 0) * Self.sampleRate / converter.inputFormat.sampleRate
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.output, frameCapacity: AVAudioFrameCount(frames) + 1024) else { return }
        var pending = input
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if let buffer = pending {
                    pending = nil
                    inputStatus.pointee = .haveData
                    return buffer
                }
                inputStatus.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let error { NSLog("[CaptureSampleAccumulator] conversion error: %@", error.localizedDescription) }
            if output.frameLength > 0, let data = output.floatChannelData {
                samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
            }
            // `.haveData` means the output buffer filled up and more may be waiting.
            guard status == .haveData, output.frameLength > 0 else { return }
        }
    }
}

/// Decides locally whether a recording is worth sending. Deliberately conservative: only an
/// accidental tap or a microphone that delivers no signal at all is rejected; anything a person
/// could have whispered goes to the recognizer.
public enum RecordingGate: Equatable {
    case usable, tooShort, silent

    static let minimumSeconds = 0.3
    /// About -80 dBFS over 50 ms. Real microphones in a quiet room sit well above this.
    static let silenceRMS: Float = 0.0001

    public static func evaluate(_ samples: [Float], sampleRate: Double = 16_000) -> RecordingGate {
        guard Double(samples.count) >= minimumSeconds * sampleRate else { return .tooShort }
        let window = max(1, Int(sampleRate * 0.05))
        var start = 0
        while start < samples.count {
            let end = min(samples.count, start + window)
            var energy: Float = 0
            for i in start..<end { energy += samples[i] * samples[i] }
            if (energy / Float(end - start)).squareRoot() >= silenceRMS { return .usable }
            start = end
        }
        return .silent
    }
}
