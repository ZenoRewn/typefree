// Author: Zeno Ren
#if os(macOS)
import CoreAudio
import XCTest
@testable import VoicePolishCore

final class MicrophoneSelectionTests: XCTestCase {
    private let system = MicrophoneSelection.systemDefaultUID

    func testUnpluggedMicrophoneFallsBackAndReturnsWhenPluggedIn() {
        let selection = MicrophoneSelection(savedUID: "usb")
        XCTAssertEqual(selection.effectiveUID(available: ["built-in", "usb"]), "usb")
        XCTAssertEqual(selection.effectiveUID(available: ["built-in"]), system)
        XCTAssertEqual(selection.preferredUID, "usb", "拔掉设备不能改掉用户的选择")
        XCTAssertEqual(selection.effectiveUID(available: ["built-in", "usb"]), "usb")
    }

    func testMissingSavedChoiceFollowsSystem() {
        for saved in [nil, ""] {
            XCTAssertEqual(MicrophoneSelection(savedUID: saved).preferredUID, system)
        }
        XCTAssertEqual(MicrophoneSelection(savedUID: nil).effectiveUID(available: ["built-in"]), system)
    }

    func testChoosingReportsOnlyRealChanges() {
        var selection = MicrophoneSelection(savedUID: "usb")
        XCTAssertFalse(selection.choose("usb"))
        // 设备拔掉时实际用的就是系统默认，但用户主动选「系统默认」仍要记下来。
        XCTAssertTrue(selection.choose(system))
        XCTAssertEqual(selection.effectiveUID(available: ["usb"]), system)
    }

    /// 两路输入的设备要写 40 字节；旧代码只分配了一个结构体（24 字节），每次枚举都会越界。
    func testDeviceWithSeveralInputStreamsGetsEnoughMemory() {
        for (streams, channels, expected) in [(1, 1, true), (2, 1, true), (8, 2, true), (2, 0, false), (0, 0, false)] {
            let needed = UInt32(MemoryLayout<UInt32>.size * 2 + streams * MemoryLayout<AudioBuffer>.stride)
            let result = AudioStreamConfiguration.hasInputChannels(byteCount: needed) { list, size in
                XCTAssertEqual(size, needed)
                XCTAssertGreaterThanOrEqual(malloc_size(list), Int(needed), "\(streams) 路输入")
                guard malloc_size(list) >= Int(needed) else { return -1 }
                list.pointee.mNumberBuffers = UInt32(streams)
                let buffers = UnsafeMutableAudioBufferListPointer(list)
                for index in 0..<streams { buffers[index].mNumberChannels = UInt32(channels) }
                return noErr
            }
            XCTAssertEqual(result, expected, "\(streams) 路、每路 \(channels) 声道")
        }
    }

    func testUnreadableStreamConfigurationIsNotAMicrophone() {
        XCTAssertFalse(AudioStreamConfiguration.hasInputChannels(byteCount: 24) { _, _ in -1 })
        XCTAssertFalse(AudioStreamConfiguration.hasInputChannels(byteCount: 0) { _, _ in
            XCTFail("没有数据时不该读取")
            return noErr
        })
    }
}
#endif
