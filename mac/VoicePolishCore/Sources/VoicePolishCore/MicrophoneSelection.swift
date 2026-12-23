// Author: Zeno Ren
#if os(macOS)
import CoreAudio

/// 用户选的麦克风。设备暂时不在时改用系统默认，但不改掉用户的选择，插回来自动接着用。
public struct MicrophoneSelection: Equatable {
    /// 哨兵：表示"跟随系统默认输入"
    public static let systemDefaultUID = "__system_default__"

    public private(set) var preferredUID: String

    public init(savedUID: String?) {
        preferredUID = savedUID.flatMap { $0.isEmpty ? nil : $0 } ?? Self.systemDefaultUID
    }

    /// 返回选择是否真的变了
    public mutating func choose(_ uid: String) -> Bool {
        guard uid != preferredUID else { return false }
        preferredUID = uid
        return true
    }

    public func effectiveUID(available: [String]) -> String {
        available.contains(preferredUID) ? preferredUID : Self.systemDefaultUID
    }
}

public enum AudioStreamConfiguration {
    /// 设备有没有可用的输入声道。`read` 负责把 kAudioDevicePropertyStreamConfiguration 写进缓冲区。
    ///
    /// AudioBufferList 是变长结构：每多一路输入就多 16 字节。必须按系统报的字节数分配，
    /// 只分配一个结构体的话，多路输入的设备会写坏堆内存，之后在任意位置随机闪退。
    public static func hasInputChannels(
        byteCount: UInt32,
        read: (UnsafeMutablePointer<AudioBufferList>, inout UInt32) -> OSStatus
    ) -> Bool {
        guard byteCount > 0 else { return false }
        let capacity = max(Int(byteCount), MemoryLayout<AudioBufferList>.size)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: capacity)
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        var size = byteCount
        guard read(list, &size) == noErr else { return false }
        return UnsafeMutableAudioBufferListPointer(list).contains { $0.mNumberChannels > 0 }
    }
}
#endif
