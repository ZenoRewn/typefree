import AppKit
import QuartzCore
import ObjectiveC

/// 界面颜色只用系统语义色：深浅色、增强对比度和用户选的强调色都由系统处理。
/// 品牌色放在 Assets.xcassets 的 AccentColor 里，用户没有另选强调色时就是它。
/// Author: Zeno Ren.
struct VPTheme {
    let bg: NSColor
    let card: NSColor
    let cardAlt: NSColor
    let answerBackground: NSColor
    let text: NSColor
    let text2: NSColor
    let text3: NSColor
    let sep: NSColor
    let accent: NSColor
    let accentSoft: NSColor
    let onAccent: NSColor       // 强调色实心底上的文字
    let danger: NSColor
    let ok: NSColor

    static let automatic = VPTheme(
        bg: .windowBackgroundColor,
        card: .quaternarySystemFill,
        cardAlt: .tertiarySystemFill,
        answerBackground: .textBackgroundColor,
        text: .labelColor,
        text2: .secondaryLabelColor,
        text3: .secondaryLabelColor,   // 说明文字也要读得清，不用更浅的三级色
        sep: .separatorColor,
        accent: .controlAccentColor,
        accentSoft: tint(.controlAccentColor, 0.14),
        onAccent: .alternateSelectedControlTextColor,
        danger: .systemRed,
        ok: .systemGreen
    )

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { isDark($0) ? dark : light }
    }

    /// 系统色加透明度后仍随外观和强调色变化。
    static func tint(_ color: NSColor, _ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var result = color
            appearance.performAsCurrentDrawingAppearance {
                result = (color.usingColorSpace(.sRGB) ?? color).withAlphaComponent(alpha)
            }
            return result
        }
    }
}

/// 主窗口（设置窗）和问 AI 面板的外观：跟随系统 / 浅色 / 深色，存在 UserDefaults.standard。
/// 主窗口弹出的子窗口、菜单会自动跟随主窗口；录音胶囊、状态栏菜单、引导窗、更新弹窗不受影响，
/// 仍随 App 锁浅色（Ray 2026-09-11：只做主窗口，别的别动；随后点名问 AI 面板也要跟）。
enum MainWindowAppearance: String {
    case system
    case light
    case dark

    static let userDefaultsKey = "MainWindowAppearance"

    static var current: MainWindowAppearance {
        MainWindowAppearance(rawValue: UserDefaults.standard.string(forKey: userDefaultsKey) ?? "") ?? .system
    }

    /// 外观可能变了（「设置 → 外观」切换，或系统深浅切换）：主窗口、问 AI 面板收到后各自重新套用 resolve()
    static let didChangeNotification = Notification.Name("TypefreeWindowAppearanceDidChange")

    /// 把系统深浅切换转成 didChangeNotification，全 App 只登记一次。
    /// 通知到达时全局设置偶尔还没写完，0.5s 后再发一次（外观没变的窗口什么也不做）。
    private static let systemObserver: NSObjectProtocol = DistributedNotificationCenter.default().addObserver(
        forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
    ) { _ in
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    static func observeSystemChanges() { _ = systemObserver }

    /// 对话框和菜单跟着 App 的外观；跟随系统时不指定，交给系统切换。
    static func applyToApp() {
        NSApp.appearance = current == .system ? nil : resolve()
    }

    /// 主窗口此刻实际用的外观（SettingsWindowController 设置窗口外观时同步）。
    /// CALayer 颜色第一次上色时视图多半还没进窗口，只能按它解析。
    static var applied = NSAppearance(named: .aqua)!

    /// 系统当前是否深色。App 可能指定了自己的外观，所以读全局设置
    /// （系统设为「自动」时它也随天黑天亮改写，2026-09-11 晚上实测读到 Dark）；
    /// 切换时系统发 AppleInterfaceThemeChangedNotification；主窗口变成前台、问 AI 面板弹出时也会再核对一次。
    static var systemIsDark: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    /// 按当前选项算出主窗口该用的外观
    static func resolve() -> NSAppearance {
        let dark: Bool
        switch current {
        case .system: dark = systemIsDark
        case .light: dark = false
        case .dark: dark = true
        }
        return NSAppearance(named: dark ? .darkAqua : .aqua)!
    }
}

private final class AppearanceLayerColors: NSObject {
    var colors: [String: NSColor] = [:]
    var appearance: NSAppearance?
}

private var appearanceLayerColorsKey: UInt8 = 0

extension CALayer {
    private var appearanceColors: AppearanceLayerColors {
        if let colors = objc_getAssociatedObject(self, &appearanceLayerColorsKey) as? AppearanceLayerColors {
            return colors
        }
        let colors = AppearanceLayerColors()
        objc_setAssociatedObject(self, &appearanceLayerColorsKey, colors, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return colors
    }

    func setAppearanceBackground(_ color: NSColor) { setAppearanceColor(color, key: "backgroundColor") }
    func setAppearanceBorder(_ color: NSColor) { setAppearanceColor(color, key: "borderColor") }
    func setAppearanceShadow(_ color: NSColor) { setAppearanceColor(color, key: "shadowColor") }

    private func setAppearanceColor(_ color: NSColor, key: String) {
        let colors = appearanceColors
        colors.colors[key] = color
        (colors.appearance ?? MainWindowAppearance.applied).performAsCurrentDrawingAppearance {
            setValue(color.cgColor, forKey: key)
        }
    }

    fileprivate func refreshAppearance(_ appearance: NSAppearance) {
        guard let colors = objc_getAssociatedObject(self, &appearanceLayerColorsKey) as? AppearanceLayerColors else { return }
        colors.appearance = appearance
        for (key, color) in colors.colors { setValue(color.cgColor, forKey: key) }
    }
}

/// CGColor 是快照，必须在外观变化时重新解析。只刷新颜色，不重建控件和编辑器。
class AppearanceObservingView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
        onAppearanceChange?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshAppearance()
    }

    func refreshAppearance() {
        let appearance = effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            var visited = Set<ObjectIdentifier>()
            func refreshLayer(_ layer: CALayer) {
                guard visited.insert(ObjectIdentifier(layer)).inserted else { return }
                layer.refreshAppearance(appearance)
                layer.sublayers?.forEach(refreshLayer)
            }
            func refreshView(_ view: NSView) {
                if let layer = view.layer { refreshLayer(layer) }
                view.needsDisplay = true
                view.subviews.forEach(refreshView)
            }
            refreshView(self)
            CATransaction.commit()
        }
    }
}
