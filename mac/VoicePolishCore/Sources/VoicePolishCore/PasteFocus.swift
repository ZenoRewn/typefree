// Author: Zeno Ren

/// 粘贴那一刻，焦点能不能接住文字。
///
/// 只有证据确凿才判「不能」。微信这类 App 不向系统暴露界面结构，读不到不等于不能粘，一律算 `unknown`，照常粘贴。
/// 判定规则参考上游 Typefree 3.0.7–3.0.8 的真机结论。
public enum PasteFocus: Equatable {
    /// `webNotEditable`：焦点在网页正文或按钮上。网页可能自己把 ⌘V 接进输入框，所以粘完要再看一次。
    case editable, notEditable, webNotEditable, unknown

    public struct Element: Equatable {
        public let role: String
        public let subrole: String
        public let acceptsText: Bool

        public init(role: String, subrole: String = "", acceptsText: Bool = false) {
            self.role = role
            self.subrole = subrole
            self.acceptsText = acceptsText
        }

        var isWeb: Bool {
            role == "AXWebArea" || subrole.hasPrefix("AXLandmark") || subrole.hasPrefix("AXDocument")
        }
    }

    /// 只给出窗口壳，说明 App 没暴露内容，而不是不能输入
    private static let shellRoles: Set<String> = ["AXWindow", "AXApplication", "?"]
    private static let nonEditableRoles: Set<String> = [
        "AXButton", "AXStaticText", "AXImage", "AXMenuBar", "AXMenuBarItem",
        "AXList", "AXTable", "AXOutline", "AXScrollArea", "AXToolbar", "AXTabGroup",
        "AXRadioButton", "AXCheckBox", "AXSlider", "AXProgressIndicator", "AXGroup", "AXSplitGroup",
    ]
    /// 原生 App 从焦点到最外层通常只有几层，更深的多半是没认出来的网页
    private static let maxNativeDepth = 12
    private static let maxSearchDepth = 40

    /// `nextAncestor` 逐层给出上级元素；读不到或超时就返回 nil。
    public static func classify(_ focused: Element, nextAncestor: () -> Element?) -> PasteFocus {
        if focused.acceptsText { return .editable }
        if shellRoles.contains(focused.role) { return .unknown }
        if focused.isWeb { return .webNotEditable }
        for depth in 1...maxSearchDepth {
            guard let ancestor = nextAncestor() else { return .unknown }
            if ancestor.isWeb { return .webNotEditable }
            if ancestor.role == "AXApplication" {
                return depth <= maxNativeDepth && nonEditableRoles.contains(focused.role) ? .notEditable : .unknown
            }
        }
        return .unknown
    }
}
