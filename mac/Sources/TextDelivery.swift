import Cocoa
import ApplicationServices
import WebKit
import VoicePolishCore

@MainActor
class TextDelivery {
    typealias DeliveryResult = TextOutputCoordinator.Result

    struct Target {
        let pid: pid_t
        let appName: String
        let focusedElement: AXUIElement?
        let focusedWindow: AXUIElement?
    }

    private let output = TextOutputCoordinator()

    var debugLog: ((String) -> Void)?

    private static let chatAppNames: Set<String> = [
        "微信",
        "wechat",
        "企业微信",
        "wecom",
        "telegram",
        "telegram desktop",
        "qq",
        "messages",
        "信息",
        "whatsapp",
        "discord",
        "slack",
        "飞书",
        "lark",
        "钉钉",
        "dingtalk",
        "line",
        "signal",
        "messenger"
    ]

    private static let sentenceEndingPunctuation: Set<Character> = [
        "。", "！", "？", "…", ".", "!", "?", "\n",
        "，", ",", "；", ";", "：", ":", "》", "）", ")", "」", "】"
    ]

    static func adjustedTextForDelivery(_ text: String, frontmostAppName: String?) -> String {
        guard shouldRemoveTrailingFullStop(for: frontmostAppName),
              let fullStopRange = text.range(of: "。", options: .backwards) else {
            return text
        }

        let suffixAfterFullStop = text[fullStopRange.upperBound...]
        guard suffixAfterFullStop.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return text
        }

        var adjusted = text
        adjusted.removeSubrange(fullStopRange)
        return adjusted
    }

    private static func shouldRemoveTrailingFullStop(for appName: String?) -> Bool {
        guard let appName else { return false }
        let normalized = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return chatAppNames.contains(normalized)
    }

    nonisolated func hasAccessibilityPermission(promptIfNeeded: Bool = false) -> Bool {
        if promptIfNeeded {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }

        return AXIsProcessTrusted()
    }

    /// Capture identity only; no window text or selected text is read or uploaded.
    static func captureTarget() -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.2)
        return Target(pid: app.processIdentifier, appName: app.localizedName ?? "未知",
                      focusedElement: child(kAXFocusedUIElementAttribute, of: element),
                      focusedWindow: child(kAXFocusedWindowAttribute, of: element))
    }

    static func isCurrentTarget(_ target: Target?) -> Bool {
        guard let target, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else { return false }
        let element = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(element, 0.2)
        if let original = target.focusedWindow {
            guard let current = child(kAXFocusedWindowAttribute, of: element), CFEqual(original, current) else { return false }
        }
        if let original = target.focusedElement {
            guard let current = child(kAXFocusedUIElementAttribute, of: element), CFEqual(original, current) else { return false }
        }
        return true
    }

    private static func child(_ attribute: String, of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// 出字在主线程上：单次跨进程查询和整条祖先链都要限时，不能被卡住的 App 拖慢。
    private static let focusQueryTimeout: Float = 0.2
    private static let ancestryBudget: TimeInterval = 0.12

    /// 现在的焦点能不能接住文字。只读角色，不读文字内容。
    private static func pasteFocus() -> PasteFocus {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return .unknown }
        if pid == ProcessInfo.processInfo.processIdentifier { return ownWindowFocus() }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, focusQueryTimeout)
        guard var cursor = child(kAXFocusedUIElementAttribute, of: app) else { return .unknown }
        let focused = describe(cursor, checkingInput: true)
        let deadline = Date().addingTimeInterval(ancestryBudget)
        return PasteFocus.classify(focused) {
            guard Date() < deadline, let parent = child(kAXParentAttribute, of: cursor) else { return nil }
            cursor = parent
            return describe(parent, checkingInput: false)
        }
    }

    private static func describe(_ element: AXUIElement, checkingInput: Bool) -> PasteFocus.Element {
        // 超时只对设过的元素生效，不会传给它的上级，所以每个都要设
        AXUIElementSetMessagingTimeout(element, focusQueryTimeout)
        return PasteFocus.Element(role: TextInputLocator.role(of: element),
                                  subrole: TextInputLocator.attribute(element, kAXSubroleAttribute) as? String ?? "",
                                  acceptsText: checkingInput && acceptsText(element))
    }

    /// 输入框角色、内容可写，或网页里带可编辑标记，都算能输入
    private static func acceptsText(_ element: AXUIElement) -> Bool {
        if TextInputLocator.isTextInput(element) { return true }
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue { return true }
        return TextInputLocator.attribute(element, "AXEditableAncestor") != nil
    }

    /// Typcho 自己的窗口在最前：直接看 AppKit 的第一响应者。内嵌网页从外面看不出来，照常粘贴。
    private static func ownWindowFocus() -> PasteFocus {
        guard let responder = NSApp.keyWindow?.firstResponder else { return .notEditable }
        var view = responder as? NSView
        while let current = view {
            if current is WKWebView { return .unknown }
            view = current.superview
        }
        return (responder as? NSTextView)?.isEditable == true ? .editable : .notEditable
    }

    func deliver(text: String, target: Target?, isValid: @escaping () -> Bool,
                 beforePaste: @escaping () -> Void, completion: @escaping (DeliveryResult) -> Void) {
        output.deliver(text, isValid: isValid, readiness: { [weak self] in
            guard let self, self.hasAccessibilityPermission() else { return .needsAccessibility }
            guard Self.isCurrentTarget(target) else { return .targetChanged }
            beforePaste()
            return Self.isCurrentTarget(target) ? .ready : .targetChanged
        }, focus: { [weak self] in
            let focus = Self.pasteFocus()
            self?.debugLog?("TextDelivery: focus=\(focus)")
            return focus
        }, postPaste: { [weak self] in
            guard let self else { return false }
            return self.simulatePaste()
        }, completion: completion)
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func simulatePaste() -> Bool {
        // Create both events before posting either, so allocation failure cannot
        // leave an unmatched key-down. Success only means the events were posted.
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return false }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }
}
