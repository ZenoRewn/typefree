// Author: Zeno Ren
import Foundation

public enum MouseHoldPreferences {
    public static let delayKey = "mouse_hold_delay_seconds"
    public static let translationEnabledKey = "mouse_hold_translation_enabled"
    public static let translationLanguageKey = "mouse_hold_translation_language"
    public static let askTriggerKey = "mouse_hold_ask_trigger"
    public static let delayOptions: [TimeInterval] = [0.5, 0.8, 1, 1.5, 2]
    public static let defaultDelay: TimeInterval = 1

    public static func delay(from raw: String?) -> TimeInterval {
        guard let raw, let value = Double(raw), value.isFinite, delayOptions.contains(value) else { return defaultDelay }
        return value
    }

    public static func holdDelay(config: VoicePolishConfig = .shared) -> TimeInterval {
        delay(from: config.string(forKey: delayKey))
    }

    public static func askTrigger(from raw: String?) -> MouseHoldAskTrigger {
        raw.flatMap(MouseHoldAskTrigger.init(rawValue:)) ?? .modifier
    }

    public static func askTrigger(config: VoicePolishConfig = .shared) -> MouseHoldAskTrigger {
        askTrigger(from: config.string(forKey: askTriggerKey))
    }

    public static func translationLanguage(config: VoicePolishConfig = .shared) -> OutputLanguage {
        let id = config.string(forKey: translationLanguageKey) ?? "en"
        // `enabled` controls voice commands, not language availability for gestures.
        let languages = OutputLanguage.configured(config: config)
        return languages.first { $0.id == id } ?? languages.first { $0.id == "en" } ?? OutputLanguage.builtin[0]
    }
}

/// 怎样的长按算「问 AI」。
public enum MouseHoldAskTrigger: String {
    /// 先按住修饰键（⌘）再按住鼠标：由用户说了算，不靠位置猜
    case modifier
    /// 直接按住空白处：输入框没被认出来时，要输入的话会被当成提问
    case blank
}

/// 口述和问 AI 共用鼠标左键长按，这里决定一次长按归谁。
public enum MouseHoldIntent {
    case dictate, ask

    public enum Place {
        case input
        /// 不是输入框，也不能点
        case blank
        /// 按钮、链接、视频，或者看不出是什么：松手会触发点击，一律不接管
        case other
    }

    public static func resolve(place: Place, modifierHeld: Bool, dictateEnabled: Bool, askEnabled: Bool,
                               trigger: MouseHoldAskTrigger) -> MouseHoldIntent? {
        guard place != .other else { return nil }
        switch trigger {
        case .modifier:
            if modifierHeld { return askEnabled ? .ask : nil }
            return place == .input && dictateEnabled ? .dictate : nil
        case .blank:
            guard !modifierHeld else { return nil }
            if place == .blank { return askEnabled ? .ask : nil }
            return dictateEnabled ? .dictate : nil
        }
    }
}

/// Snapshot at mouse-down; recheck after asynchronous hit testing as well as at
/// the deadline. Releasing or selecting text must never start a delayed recording.
public struct MouseHoldActivation {
    public let delay: TimeInterval
    public static let movementTolerance: Double = 6
    public init(delay: TimeInterval) { self.delay = delay }

    public func canBegin(elapsed: TimeInterval, buttonDown: Bool, distance: Double) -> Bool {
        buttonDown && elapsed >= delay && distance.isFinite && distance <= Self.movementTolerance
    }
}

/// AppKit coordinates: positive Y is up. The right-up corridor wins over the
/// generic distance-to-cancel gesture. Returning near the anchor resets selection;
/// a smaller movement after activation cannot make the language flicker.
public struct MouseTranslationGesture {
    public private(set) var isSelected = false
    public static let armDistance: Double = 48
    public static let resetDistance: Double = 18

    public init() {}

    /// Returns whether this movement is reserved for translation instead of cancel.
    @discardableResult
    public mutating func update(dx: Double, dy: Double, eligible: Bool) -> Bool {
        guard eligible, dx.isFinite, dy.isFinite else { return false }
        let distance = hypot(dx, dy)
        if distance <= Self.resetDistance { isSelected = false; return false }
        let angle = atan2(dy, dx) * 180 / .pi
        let inCorridor = dx > 0 && dy > 0 && (20...70).contains(angle)
        if inCorridor && distance >= Self.armDistance { isSelected = true }
        return inCorridor && isSelected
    }
}
