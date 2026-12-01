import AppKit
import QuartzCore
import ObjectiveC

/// Typcho semantic colors: quiet content surfaces with violet / blue accents.
/// Glass is reserved for navigation; reading and editing surfaces stay opaque.
/// Author: Zeno Ren. MainWindowAppearance preserves the user's appearance choice.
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
    let onAccent: NSColor       // 强调色实心底上的文字色（深底→白、浅底→深），与 accent 解耦
    let segSelBg: NSColor       // 分段控件选中药丸底色（系统风：浅灰轨道上浮起的白药丸）
    let danger: NSColor
    let ok: NSColor
    let sidebarBg: NSColor
    let sidebarSel: NSColor
    let sidebarHover: NSColor   // 侧栏悬停：原来就是白色 25% 透明
    let link: NSColor

    /// 与原来 SettingsWindowController 里的 NSColor(hex:) 完全同一种写法，颜色值一模一样
    private static func hex(_ v: UInt32) -> NSColor {
        NSColor(red: CGFloat((v >> 16) & 0xFF) / 255,
                green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255,
                alpha: 1)
    }

    static let light = VPTheme(
        bg: hex(0xF5F6FA),
        card: hex(0xFFFFFF),
        cardAlt: hex(0xEEF0F6),
        answerBackground: hex(0xFFFFFF),
        text: hex(0x202137),
        text2: hex(0x4D5268),
        text3: hex(0x686E83),
        sep: NSColor(red: 0, green: 0, blue: 0, alpha: 0.08),
        accent: hex(0x6552BB),
        accentSoft: hex(0xEDE8F8),
        onAccent: hex(0xFFFFFF),
        segSelBg: hex(0xFFFFFF),
        danger: hex(0xC24545),
        ok: hex(0x2E8762),
        sidebarBg: hex(0xF2F2F8),
        sidebarSel: hex(0xE5DFF5),
        sidebarHover: hex(0x6552BB).withAlphaComponent(0.06),
        link: hex(0x0969AD)
    )

    /// Night surfaces retain contrast without making every card a glass layer.
    static let dark = VPTheme(
        bg: hex(0x181A23),
        card: hex(0x232632),
        cardAlt: hex(0x2D3140),
        answerBackground: hex(0x232632),
        text: hex(0xF5F5F7),
        text2: hex(0xCDD1E0),
        text3: hex(0xA2ABC0),
        sep: NSColor(red: 1, green: 1, blue: 1, alpha: 0.10),
        accent: hex(0xC6B5F4),
        accentSoft: hex(0x39314E),
        onAccent: hex(0x241A3C),
        segSelBg: hex(0x454459),
        danger: hex(0xF07575),
        ok: hex(0x4CC38A),
        sidebarBg: hex(0x20222D),
        sidebarSel: hex(0x403653),
        sidebarHover: NSColor.white.withAlphaComponent(0.05),
        link: hex(0x91CCF1)
    )

    /// AppKit 控件持有动态 NSColor，不因系统切换而重建页面、丢失输入或焦点。
    static let automatic = VPTheme(
        bg: adaptive(\.bg), card: adaptive(\.card), cardAlt: adaptive(\.cardAlt),
        answerBackground: adaptive(\.answerBackground),
        text: adaptive(\.text), text2: adaptive(\.text2), text3: adaptive(\.text3),
        sep: adaptive(\.sep), accent: adaptive(\.accent), accentSoft: adaptive(\.accentSoft),
        onAccent: adaptive(\.onAccent), segSelBg: adaptive(\.segSelBg),
        danger: adaptive(\.danger), ok: adaptive(\.ok), sidebarBg: adaptive(\.sidebarBg),
        sidebarSel: adaptive(\.sidebarSel), sidebarHover: adaptive(\.sidebarHover), link: adaptive(\.link)
    )

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { isDark($0) ? dark : light }
    }

    private static func adaptive(_ keyPath: KeyPath<VPTheme, NSColor>) -> NSColor {
        adaptive(light: light[keyPath: keyPath], dark: dark[keyPath: keyPath])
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

    /// 主窗口此刻实际用的外观（SettingsWindowController 设置窗口外观时同步）。
    /// CALayer 颜色第一次上色时视图多半还没进窗口，只能按它解析：App 锁了浅色，
    /// NSApp.effectiveAppearance 在主窗口深色时是错的。
    static var applied = NSAppearance(named: .aqua)!

    /// 系统当前是否深色。App 锁了浅色，读不到系统外观，改读全局设置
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

extension NSColor {
    /// NSColor.blended 会提前解析动态颜色；让悬停色也随外观重新计算。
    func appearanceBlended(withFraction fraction: CGFloat, of other: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            var result = self
            appearance.performAsCurrentDrawingAppearance {
                result = self.blended(withFraction: fraction, of: other) ?? self
            }
            return result
        }
    }
}

private final class AppearanceLayerColors: NSObject {
    var colors: [String: NSColor] = [:]
    var gradient: [NSColor]?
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
        if let gradient = colors.gradient, let layer = self as? CAGradientLayer {
            layer.colors = gradient.map(\.cgColor)
        }
    }

    func setAppearanceGradient(_ colors: [NSColor]) {
        appearanceColors.gradient = colors
        (appearanceColors.appearance ?? MainWindowAppearance.applied).performAsCurrentDrawingAppearance {
            (self as? CAGradientLayer)?.colors = colors.map(\.cgColor)
        }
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

/// Native navigation material on current macOS, with a macOS 14 fallback.
/// The same content view survives accessibility changes, preserving focus/state.
final class TypchoNavigationSurface: AppearanceObservingView {
    private let body: NSView
    private var material: NSView?
    private var displayObserver: NSObjectProtocol?

    init(content: NSView) {
        body = content
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 24
        layer?.cornerCurve = .continuous
        rebuildMaterial()
        displayObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.rebuildMaterial() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let displayObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayObserver) }
    }

    private func rebuildMaterial() {
        body.removeFromSuperview()
        material?.removeFromSuperview()
        let surface: NSView
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            surface = NSView()
            surface.wantsLayer = true
            surface.layer?.setAppearanceBackground(VPTheme.automatic.sidebarBg)
            surface.layer?.cornerRadius = 24
            surface.addSubview(body)
        } else if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 24
            glass.contentView = body
            surface = glass
        } else {
            let vibrancy = NSVisualEffectView()
            vibrancy.material = .sidebar
            vibrancy.blendingMode = .withinWindow
            vibrancy.state = .active
            vibrancy.wantsLayer = true
            vibrancy.layer?.cornerRadius = 24
            vibrancy.layer?.masksToBounds = true
            vibrancy.addSubview(body)
            surface = vibrancy
        }
        surface.translatesAutoresizingMaskIntoConstraints = false
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            body.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            body.topAnchor.constraint(equalTo: surface.topAnchor),
            body.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
        ])
        material = surface
        refreshAppearance()
    }
}

/// A restrained tint on the primary voice action, separate from glass navigation.
final class TypchoVoiceSurface: AppearanceObservingView {
    private let tint = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        tint.startPoint = CGPoint(x: 0, y: 1)
        tint.endPoint = CGPoint(x: 1, y: 0)
        tint.cornerRadius = 20
        tint.cornerCurve = .continuous
        tint.setAppearanceGradient([
            VPTheme.automatic.accentSoft,
            VPTheme.adaptive(light: NSColor(srgbRed: 0.90, green: 0.95, blue: 0.99, alpha: 1),
                             dark: NSColor(srgbRed: 0.10, green: 0.18, blue: 0.25, alpha: 1)),
        ])
        layer?.addSublayer(tint)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = bounds
        CATransaction.commit()
    }
}
