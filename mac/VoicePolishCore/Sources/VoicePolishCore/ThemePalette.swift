// Author: Zeno Ren
import Foundation

/// 界面主题：一个强调色加一层很淡的窗口底色，各有浅色和深色两版。
/// 文字、分隔线和分组底仍用系统语义色，叠在窗口底色上自然带一点主题的味道。
public struct ThemePalette: Equatable {
    public struct Shade: Equatable {
        /// 开关、按钮、选中行的底色，上面放白字
        public let fill: UInt32
        /// 图标、线条和强调文字，直接画在窗口底色上
        public let tint: UInt32
        public let window: UInt32
    }

    public let id: String
    public let title: String
    /// nil = 全部交给系统：强调色跟随「系统设置 → 外观」，窗口用系统底色
    public let light: Shade?
    public let dark: Shade?

    public func shade(dark isDark: Bool) -> Shade? { isDark ? dark : light }

    public static let standard = ThemePalette(id: "standard", title: "默认", light: nil, dark: nil)

    public static let all: [ThemePalette] = [
        standard,
        // 近黑白的中性灰，让内容自己说话（Linear、Things 一路）
        ThemePalette(id: "graphite", title: "石墨",
                     light: Shade(fill: 0x3F444D, tint: 0x3F444D, window: 0xF6F6F8),
                     dark: Shade(fill: 0x666C78, tint: 0xB0B4BA, window: 0x1B1C1F)),
        // 偏冷的雾蓝，深色版取自 Nord 的 Frost
        ThemePalette(id: "mist", title: "海雾",
                     light: Shade(fill: 0x3A6EA5, tint: 0x34648F, window: 0xF2F6FA),
                     dark: Shade(fill: 0x4A78AB, tint: 0x88C0D0, window: 0x20262F)),
        // 沉一点的松绿，取自 Radix 的 Jade / Sage
        ThemePalette(id: "pine", title: "松林",
                     light: Shade(fill: 0x208368, tint: 0x1B7259, window: 0xF3F8F5),
                     dark: Shade(fill: 0x26795F, tint: 0x7CCBAB, window: 0x161C19)),
        // 纸张底色配陶土橙，长时间看文字更柔和
        ThemePalette(id: "clay", title: "陶土",
                     light: Shade(fill: 0xB0502F, tint: 0xA34726, window: 0xFAF6F0),
                     dark: Shade(fill: 0xAE5433, tint: 0xF0A78A, window: 0x201B18)),
    ]

    public static func named(_ id: String?) -> ThemePalette { all.first { $0.id == id } ?? standard }

    /// WCAG 对比度，1…21
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ hex: UInt32) -> Double {
            let channel = { (shift: UInt32) -> Double in
                let value = Double((hex >> shift) & 0xFF) / 255
                return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
