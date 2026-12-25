import Cocoa
import AudioToolbox
import AVFoundation
import ApplicationServices
#if canImport(VoicePolishCore)
import VoicePolishCore
#endif

protocol SettingsWindowDelegate: AnyObject {
    func currentProcessingMode() -> ProcessingMode
    func previewRecordingStyle()
    func setProcessingMode(_ mode: ProcessingMode)
    func openAccessibilitySettings()
    func openMicrophoneSettings()
    func checkForUpdates(_ sender: Any?)
    func pendingUpdateInfo() -> TypefreeUpdateInfo?
    func showUpdateDetails(_ sender: Any?)
    /// 反馈页：最近一次录音时在用的软件名（定位「某个软件里不好用」）
    func recentTargetAppName() -> String?
    /// 反馈页：最近的调试日志片段（纯文本，随消息一起发给开发者）
    func debugLogTail() -> String
    /// 复用 App 的调试日志（同一个文件、同一套轮转），设置页的耗时诊断也写进去。
    func debugLog(_ message: String)
}

// MARK: - Color helpers

private extension NSColor {
    /// 供 HTML/CSS 使用的 #RRGGBB（先转 sRGB，避免色彩空间不同取不到分量）。
    var cssHex: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X",
                      Int(round(c.redComponent * 255)),
                      Int(round(c.greenComponent * 255)),
                      Int(round(c.blueComponent * 255)))
    }

    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

// MARK: - 更新说明渲染

/// 更新说明（appcast 里的 HTML：h3 小标题 / p 段落 / ul-li 要点 / strong）→ 富文本。
/// 「发现新版本」弹窗（AppDelegate）与设置里的「更新历史」共用，保证两处排版一致。
/// 排版按中文阅读调：行距 1.9（中文比英文更需要行距）、小标题与正文明确拉开层次、
/// 段落与列表项之间留白，避免整段糊成一片。
enum ReleaseNotesRenderer {
    static func attributed(fromHTML html: String,
                           bodyColor: NSColor,
                           headingColor: NSColor,
                           fontSize: CGFloat = 13) -> NSAttributedString? {
        // 颜色写进 CSS 而不是事后整段染色——否则小标题和正文只能是同一个颜色，层次就没了。
        let styled = """
        <style>
        body{font-family:-apple-system;font-size:\(fontSize)px;line-height:1.9;margin:0;color:\(bodyColor.cssHex)}
        h3{font-size:\(fontSize + 1)px;font-weight:600;color:\(headingColor.cssHex);margin:26px 0 10px;line-height:1.5}
        h3:first-child{margin-top:2px}
        p{margin:0 0 14px}
        ul{margin:0 0 14px 0;padding-left:18px}
        li{margin:0 0 8px;padding-left:2px}
        li:last-child{margin-bottom:0}
        strong{font-weight:600;color:\(headingColor.cssHex)}
        </style>
        \(html)
        """
        guard let data = styled.data(using: .utf8) else { return nil }
        return NSMutableAttributedString(
            html: data,
            options: [.documentType: NSAttributedString.DocumentType.html,
                      .characterEncoding: String.Encoding.utf8.rawValue],
            documentAttributes: nil)
    }
}

private final class HotkeyRecorderView: AppearanceObservingView {
    private let displayLabel = NSTextField(labelWithString: "点击这里，然后按下新的快捷键")
    private let hintLabel = NSTextField(labelWithString: "建议使用 Option / Command / Control / Shift 搭配一个按键")
    private(set) var shortcut: RecordingHotkeyCustomShortcut?

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func flagsChanged(with event: NSEvent) {
        let modifiers = RecordingHotkeyCustomShortcut.normalized(event.modifierFlags)
        guard !modifiers.isEmpty else {
            hintLabel.stringValue = "先按住一个修饰键，再按一个普通键"
            return
        }
        displayLabel.stringValue = "\(RecordingHotkeyCustomShortcut.symbols(for: modifiers)) ..."
        hintLabel.stringValue = "继续按一个按键完成录入"
    }

    override func keyDown(with event: NSEvent) {
        guard !event.isARepeat else { return }
        let modifiers = RecordingHotkeyCustomShortcut.normalized(event.modifierFlags)
        guard !modifiers.isEmpty else {
            shortcut = nil
            displayLabel.stringValue = "需要搭配修饰键"
            hintLabel.stringValue = "请至少按住 Option / Command / Control / Shift 中的一个"
            return
        }
        let keyDisplay = RecordingHotkeyCustomShortcut.keyDisplayName(for: event)
        let next = RecordingHotkeyCustomShortcut(
            keyCode: event.keyCode,
            modifiers: modifiers,
            keyDisplay: keyDisplay
        )
        shortcut = next
        displayLabel.stringValue = next.displayName
        hintLabel.stringValue = next.conflictWarning ?? "可以保存这个快捷键"
    }

    func setShortcut(_ shortcut: RecordingHotkeyCustomShortcut?) {
        self.shortcut = shortcut
        displayLabel.stringValue = shortcut?.displayName ?? "点击这里，然后按下新的快捷键"
        hintLabel.stringValue = "建议使用 Option / Command / Control / Shift 搭配一个按键"
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.setAppearanceBorder(NSColor.separatorColor)
        layer?.setAppearanceBackground(NSColor.controlBackgroundColor)

        displayLabel.font = .monospacedSystemFont(ofSize: 24, weight: .semibold)
        displayLabel.textColor = .labelColor
        displayLabel.alignment = .center
        displayLabel.lineBreakMode = .byTruncatingMiddle

        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.alignment = .center
        hintLabel.maximumNumberOfLines = 2

        let stack = NSStackView(views: [displayLabel, hintLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 360),
            heightAnchor.constraint(equalToConstant: 118),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}

// MARK: - Polish history store

final class PolishHistoryStore {
    private let logFileURL: URL

    init(logFileURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/voicepolish/polish_log.jsonl")) {
        self.logFileURL = logFileURL
    }

    var fileURL: URL { logFileURL }

    // 所有读-改-写都走 HistoryFileLock：pipeline 后台追加与这里的整文件重写此前互不相知，会丢条。

    func load(limit: Int = 100) -> [AIPolisher.PolishLog] {
        HistoryFileLock.withLock {
            pruneExpiredEntries()
            guard let content = try? String(contentsOf: logFileURL, encoding: .utf8) else {
                return []
            }
            let lines = content
                .split(separator: "\n")
                .suffix(limit)
                .reversed()
            let enc = HistoryCrypto.defaultEncryptor()
            return lines.compactMap { line in
                HistoryCrypto.decodeLine(String(line), enc: enc)
            }
        }
    }

    /// 导出历史为 Markdown（从新到旧，每条 `## 时间` + 整理后的文字）。
    /// 不受界面 500 条显示上限影响，读全部后按 `retention` 过滤时间范围
    /// （`.oneWeek` 近 7 天 / `.oneMonth` 近一个月 / `.forever` 全部，复用保留策略同一套判断）。
    /// 该范围内无记录返回 nil。
    func exportAllAsMarkdown(retention: AIPolisher.HistoryRetention = .forever) -> String? {
        guard let content = try? String(contentsOf: logFileURL, encoding: .utf8) else { return nil }
        let enc = HistoryCrypto.defaultEncryptor()
        let logs = content
            .split(separator: "\n")
            .reversed()
            .compactMap { HistoryCrypto.decodeLine(String($0), enc: enc) }
            .filter { AIPolisher.shouldKeepPolishLog($0, retention: retention) }
        guard !logs.isEmpty else { return nil }
        var out = "# Typcho 转写记录\n\n"
        for log in logs {
            if log.isAsk {
                out += "## \(log.time) · 问 AI\n**问：** \(log.asr)\n\n\(log.output.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
                continue
            }
            let polished = log.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = polished.isEmpty ? log.asr.trimmingCharacters(in: .whitespacesAndNewlines) : polished
            out += "## \(log.time)\n\(body)\n\n"
        }
        return out
    }

    func clear() {
        defer { AIPolisher.notifyHistoryChanged() }
        HistoryFileLock.withLock {
            try? FileManager.default.createDirectory(
                at: logFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? "".write(to: logFileURL, atomically: true, encoding: .utf8)
            AudioClipStore.defaultStore().deleteAll()  // 清空历史时一并删掉所有音频
        }
    }

    @discardableResult
    func pruneExpiredEntries() -> Int {
        let audioStore = AudioClipStore.defaultStore()
        let removed = AIPolisher.pruneLogFile(
            at: logFileURL,
            retention: AIPolisher.currentHistoryRetention()
        ) { removed in
            audioStore.delete(fileName: removed.audioFile)
        }
        if removed > 0 { AIPolisher.notifyHistoryChanged() }
        return removed
    }

    /// 是否为同一条记录：有 id 用 id 比，否则比关键字段（旧数据兜底）。
    private func sameEntry(_ a: AIPolisher.PolishLog, _ b: AIPolisher.PolishLog) -> Bool {
        if let ia = a.id, let ib = b.id, !ia.isEmpty, !ib.isEmpty { return ia == ib }
        return a.time == b.time && a.app == b.app && a.asr == b.asr && a.output == b.output
    }

    /// 重写匹配到的那一行（用于重新润色/重新转写后更新 asr/output，其余字段保留）。
    @discardableResult
    func updateEntry(matching target: AIPolisher.PolishLog, newASR: String?, newOutput: String?, asrRouting: ASRRoutingReport? = nil) -> Bool {
        defer { AIPolisher.notifyHistoryChanged() }
        return HistoryFileLock.withLock {
            guard let content = try? String(contentsOf: logFileURL, encoding: .utf8) else { return false }
            var lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let enc = HistoryCrypto.defaultEncryptor() else { return false }
            var changed = false
            for (idx, line) in lines.enumerated() where !line.isEmpty {
                guard let log = HistoryCrypto.decodeLine(line, enc: enc),
                      sameEntry(log, target) else { continue }
                let updated = AIPolisher.PolishLog(
                    time: log.time, app: log.app,
                    asr: newASR ?? log.asr,
                    output: newOutput ?? log.output,
                    duration_ms: log.duration_ms,
                    input_tokens: log.input_tokens,
                    output_tokens: log.output_tokens,
                    id: log.id, audioFile: log.audioFile, kind: log.kind, thread: log.thread,
                    asrRouting: newASR == nil ? log.asrRouting : asrRouting
                )
                if let s = HistoryCrypto.encodeLine(updated, enc: enc) {
                    lines[idx] = s
                    changed = true
                }
                break
            }
            guard changed else { return false }
            try? lines.joined(separator: "\n").write(to: logFileURL, atomically: true, encoding: .utf8)
            return true
        }
    }

    /// 删除匹配到的那一行，并删掉其音频。
    @discardableResult
    func deleteEntry(matching target: AIPolisher.PolishLog) -> Bool {
        defer { AIPolisher.notifyHistoryChanged() }
        return HistoryFileLock.withLock {
            guard let content = try? String(contentsOf: logFileURL, encoding: .utf8) else { return false }
            let lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let enc = HistoryCrypto.defaultEncryptor()
            var kept: [String] = []
            var removed = false
            for line in lines where !line.isEmpty {
                if !removed,
                   let log = HistoryCrypto.decodeLine(line, enc: enc),
                   sameEntry(log, target) {
                    removed = true
                    AudioClipStore.defaultStore().delete(fileName: log.audioFile)
                    continue
                }
                kept.append(line)
            }
            guard removed else { return false }
            let next = kept.joined(separator: "\n") + (kept.isEmpty ? "" : "\n")
            try? next.write(to: logFileURL, atomically: true, encoding: .utf8)
            return true
        }
    }
}

// MARK: - Internal views

/// 自适应多行标签：布局时把 preferredMaxLayoutWidth 同步成实际宽度，
/// 避免写死固定值估错高度导致长文本被截断。
private final class WrappingLabel: NSTextField {
    override func layout() {
        super.layout()
        if abs(preferredMaxLayoutWidth - bounds.width) > 0.5 {
            preferredMaxLayoutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }
}

/// 右键时现做菜单的容器。
private final class ContextMenuView: NSView {
    var makeMenu: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - 词库词卡（悬停浮现操作按钮）

// MARK: - 录音浮窗样式预览

/// 录音浮窗样式的「静态缩略图」：按 OverlayWindow 里 SiriCapsuleView 的真实配色，
/// 画一颗定格的小胶囊（不动画、不耗 CPU），让用户在设置里比较各样式的差别。
private final class OverlayStylePreview: NSView {
    private let style: OverlayStyle
    private var mono: Bool { style == .mono }
    init(style: OverlayStyle) { self.style = style; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 124, height: 44) }

    override func draw(_ dirtyRect: NSRect) {
        let pillW = min(116, bounds.width), pillH: CGFloat = 30
        let rect = NSRect(x: (bounds.width - pillW) / 2, y: (bounds.height - pillH) / 2,
                          width: pillW, height: pillH)
        let radius = pillH / 2
        let capsule = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

        // 1. 胶囊填充：缩略图里两种都画成深色实心（墨黑更黑一点），方便在浅色卡片上辨识。
        (mono ? NSColor(white: 0.03, alpha: 1) : NSColor(white: 0.07, alpha: 1)).setFill()
        capsule.fill()

        // 2. 声波条：定格的钟形波形，裁剪在胶囊内（条数/间距/内缩与真实浮窗一致）。
        NSGraphicsContext.saveGraphicsState()
        capsule.addClip()
        let barCount = 24
        let barSpacing: CGFloat = 1.5
        let barW = (pillW - 12) / CGFloat(barCount) - barSpacing
        let totalW = CGFloat(barCount) * (barW + barSpacing) - barSpacing
        let startX = rect.minX + (pillW - totalW) / 2
        let minH: CGFloat = 2.5
        let maxH = pillH - 9
        for i in 0..<barCount {
            let t = CGFloat(i) / CGFloat(barCount - 1)
            let bell = sin(CGFloat.pi * t)                          // 中间高、两边低
            let wobble = 0.55 + 0.45 * abs(sin(CGFloat(i) * 1.7))   // 固定起伏，制造波形感
            let h = max(minH, minH + (maxH - minH) * bell * wobble)
            let x = startX + CGFloat(i) * (barW + barSpacing)
            let barRect = NSRect(x: x, y: rect.midY - h / 2, width: barW, height: h)
            barColor(t).setFill()
            NSBezierPath(roundedRect: barRect, xRadius: barW / 2, yRadius: barW / 2).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // 3. 边框：彩色＝多色渐变环（近似浮窗的旋转 conic，静态）；墨黑＝淡白细边。
        if mono {
            NSColor(white: 1, alpha: 0.16).setStroke()
            capsule.lineWidth = 1
            capsule.stroke()
        } else {
            drawColorfulRing(rect: rect, radius: radius)
        }
    }

    private func barColor(_ t: CGFloat) -> NSColor { style.waveColor(at: t) }

    /// 用一条 2px 环形路径填多色横向渐变，近似浮窗的彩色旋转边框（静态，是与 Mac 实时效果的已知偏差）。
    private func drawColorfulRing(rect: NSRect, radius: CGFloat) {
        let lw: CGFloat = 2
        let ring = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let hole = NSBezierPath(roundedRect: rect.insetBy(dx: lw, dy: lw),
                                xRadius: max(0, radius - lw), yRadius: max(0, radius - lw))
        ring.append(hole.reversed)
        ring.windingRule = .evenOdd
        NSGraphicsContext.saveGraphicsState()
        ring.addClip()
        let gradient = NSGradient(colors: style.ringColors)
        gradient?.draw(in: bounds, angle: 0)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// 小窗口缩略图：侧栏、文字、开关和按钮，用主题自己的颜色画，跟着当前深浅色走。
private final class ThemePreview: NSView {
    private let background, accent, fill: NSColor

    init(_ palette: ThemePalette) {
        background = AppTheme.color(\.window, system: .windowBackgroundColor, of: palette)
        accent = AppTheme.color(\.tint, system: .controlAccentColor, of: palette)
        fill = AppTheme.color(\.fill, system: .controlAccentColor, of: palette)
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 96, height: 60) }

    override func draw(_ dirtyRect: NSRect) {
        let frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        let outline = NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        background.setFill()
        frame.fill()
        let side = (frame.width * 0.32).rounded()
        NSColor.quaternarySystemFill.setFill()
        NSRect(x: frame.minX, y: frame.minY, width: side, height: frame.height).fill()
        func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: NSColor, radius: CGFloat? = nil) {
            color.setFill()
            let radius = radius ?? height / 2
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: radius, yRadius: radius).fill()
        }
        bar(5, 9, side - 9, 9, fill, radius: 3)
        for y in [25, 35] as [CGFloat] { bar(8, y, 4, 4, accent); bar(15, y, side - 21, 4, .tertiaryLabelColor) }
        let x = side + 8, width = frame.width - side - 16
        bar(x, 11, width * 0.7, 5, .secondaryLabelColor)
        bar(x, 22, width * 0.45, 4, .tertiaryLabelColor)
        bar(frame.maxX - 8 - 15, 20, 15, 8, fill)
        bar(frame.maxX - 8 - 7, 21, 6, 6, .white)
        bar(frame.maxX - 8 - 24, 42, 24, 9, fill, radius: 3)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        outline.stroke()
    }
}

/// 可点选的磁贴：上方预览 + 下方标题；选中时描强调色粗边。
private final class ChoiceTile: NSView, ThemeRefreshable {
    private let theme = VPTheme.automatic
    var onSelect: (() -> Void)?

    init(title: String, preview: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.setAppearanceBackground(theme.cardAlt)
        layer?.borderWidth = 1
        layer?.setAppearanceBorder(theme.sep)

        preview.translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .preferredFont(forTextStyle: .callout)
        titleLabel.textColor = theme.text
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(preview)
        addSubview(titleLabel)
        let size = preview.intrinsicContentSize
        let natural = preview.widthAnchor.constraint(equalToConstant: size.width)
        natural.priority = .defaultLow   // 窗口窄时预览跟着变窄
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            preview.centerXAnchor.constraint(equalTo: centerXAnchor),
            preview.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            natural,
            preview.heightAnchor.constraint(equalToConstant: size.height),
            titleLabel.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 8),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityPerformPress() -> Bool { onSelect?(); return true }

    func refreshTheme() { subviews.forEach { $0.needsDisplay = true } }

    func setSelected(_ selected: Bool) {
        setAccessibilityValue(selected ? 1 : 0)
        layer?.setAppearanceBorder((selected ? theme.accent : theme.sep))
        layer?.borderWidth = selected ? 2 : 1
    }

    override func mouseDown(with event: NSEvent) { onSelect?() }

    // 打开「键盘导航」后可以用 Tab 移到磁贴上，按空格选中
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill() }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { onSelect?() } else { super.keyDown(with: event) }
    }
}

// MARK: - Window controller

final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    enum Page: CaseIterable {
        case home
        case history
        case support
        case vocabulary
        case model
        case explore
        case settings
        case about

        var title: String {
            switch self {
            case .home: return "首页"
            case .history: return "历史记录"
            case .support: return "反馈"
            case .vocabulary: return "个人词库"
            case .model: return "模型"
            case .explore: return "探索"
            case .settings: return "设置"
            case .about: return "关于"
            }
        }

        var symbolName: String {
            switch self {
            case .home: return "house"
            case .history: return "clock.arrow.circlepath"
            case .support: return "bubble.left.and.bubble.right"
            case .vocabulary: return "book.closed"
            case .model: return "cpu"
            case .explore: return "sparkles"
            case .settings: return "gearshape"
            case .about: return "info.circle"
            }
        }
    }

    struct VocabularyEntry {
        var target: String
        var variants: [String]
        var category: String
        var source: String   // "auto" = 自动学习学到；其余视为手动添加

        var isAutoLearned: Bool { source == "auto" }
    }


    static var shared: SettingsWindowController?

    private weak var settingsDelegate: SettingsWindowDelegate?
    private let config = VoicePolishConfig.shared
    private let historyStore = PolishHistoryStore()
    private static let sharedConnectionChecks = ConnectionCheckStore()
    private let connectionChecks = SettingsWindowController.sharedConnectionChecks
    private let audioStore = AudioClipStore.defaultStore()
    private var historyAudioPlayer: AVAudioPlayer?
    private var processingIndex: Int?               // 正在重新润色/转写的那条（行内转圈）
    private var historyUpdateSheet: NSWindow?       // 「更新历史」面板
    private weak var updateHistoryStack: NSStackView?
    private var historyProcessingLabel: String = ""
    private var cardActionContainers: [Int: NSStackView] = [:]  // 每条卡片右侧操作区，便于就地替换
    private var cardOutputLabels: [Int: NSTextField] = [:]      // 每条卡片正文 label，便于就地刷新
    private var cardViews: [Int: NSView] = [:]                  // 每条卡片整体视图，便于就地换整张卡（重转后不整页重建）
    private var selectedPage: Page = .home
    private let sidebar = SidebarViewController()
    private let contentHost = AppearanceObservingView()
    private var historyEntries: [AIPolisher.PolishLog] = []
    private var vocabularyEntries: [VocabularyEntry] = []
    private weak var vocabQuickAddField: NSTextField?
    private var variantPopover: NSPopover?
    private weak var variantPopoverField: NSTextField?
    private var variantPopoverEntryIndex: Int = -1
    private var vocabFilter = 0   // 0=全部 1=自动学习 2=手动添加
    private var vocabShowsAll = false
    private weak var vocabMenuAnchor: NSView?   // 「编辑常见错法」气泡钉在哪个按钮上

    private var azureFields: [String: NSTextField] = [:]
    private var azureAskTestResult: NSTextField?
    private weak var azureEntraStatus: NSTextField?
    /// 部署列表要读十来秒，按“资源 + 登录”缓存；list 为 nil 表示没读到。
    private var azureDeployments: (key: String, list: [AzureTextDeployment]?)?
    private var azureDeploymentsLoading: String?
    private weak var azureDeploymentControl: VPDropdown?
    private var azureCLIAccounts: [AzureCLIAccount]?   // nil = 还没读取过本机 az 登录
    private var bigASRAPIKeyField: NSSecureTextField?
    private var dashscopeAPIKeyField: NSSecureTextField?
    private var arkAPIKeyField: NSSecureTextField?
    private var geminiAPIKeyField: NSSecureTextField?
    private var asrTestResultLabel: NSTextField?
    private var polishTestResultLabel: NSTextField?
    private var licenseKeyField: NSTextField?       // 激活码输入框
    private var licenseStatusLabel: NSTextField?    // 激活操作结果提示
    private var asrTestButton: VPButton?
    private var polishTestButton: VPButton?
    private var outputLanguagePhraseFields: [String: NSTextField] = [:]
    private weak var defaultLanguagePopup: VPDropdown?
    private weak var mouseTranslationLanguagePopup: VPDropdown?
    private var outputLanguageAddNameField: NSTextField?
    private var outputLanguageAddPhrasesField: NSTextField?
    /// 「自定义触发词」是否展开（默认收起：普通用户只需要看到语言开关）
    private var outputLanguageAdvancedExpanded = false
    private var azureAdvancedExpanded = false

    // History progressive loading
    private var allHistoryEntries: [AIPolisher.PolishLog] = []
    private var historyVisibleCount: Int = 0
    private let historyBatchSize: Int = 8
    private weak var historyContentStack: NSStackView?
    private weak var historyFooter: NSView?
    private var historyDay: (title: String, rows: NSStackView)?   // 最后一个日期分组，加载下一批时接着往里放
    private var historyFileMtime: Date?

    // Page cache (lazy build, isHidden swap)
    private var cachedPages: [Page: NSView] = [:]
    private var activeMicrophonePicker: MicrophonePickerSheet?

    private let theme = VPTheme.automatic
    // 这几处原是写死的浅灰：浅色值保持原样，只给深色配对应颜色
    private static let softFill = VPTheme.adaptive(light: NSColor(white: 0.94, alpha: 1), dark: NSColor(white: 1, alpha: 0.08))

    static func show(delegate: SettingsWindowDelegate, initialPage: Page? = nil) {
        let controller: SettingsWindowController
        if let existing = shared {
            existing.settingsDelegate = delegate
            existing.reload()
            controller = existing
        } else {
            controller = SettingsWindowController(delegate: delegate)
            shared = controller
        }
        if let page = initialPage { controller.selectPage(page) }
        controller.clampWindowToMinSize()
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // 3.0 新手势演示没看完，就一直盖在正式页面上（关窗再开还在；看完才记为已看）
        if !WhatsNewGuide.hasSeen { controller.presentGuide(feature: .mouseHold, finishTitle: "开始使用") }
    }

    // MARK: - 新功能引导（盖在内容上）

    private var guideView: WhatsNewGuideView?

    /// 引导正盖在窗口上时返回窗口编号：鼠标长按说话的监听器平时忽略自家窗口，只对它放行（「试一试」输入框）
    var guideWindowNumber: Int? { guideView != nil ? window?.windowNumber : nil }

    func presentGuide(feature: WhatsNewGuide.Feature, finishTitle: String, onlyThisFeature: Bool = false) {
        guard let cv = window?.contentView else { return }
        if guideView == nil {
            let view = WhatsNewGuideView(frame: cv.bounds)
            view.translatesAutoresizingMaskIntoConstraints = false
            cv.addSubview(view, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                view.topAnchor.constraint(equalTo: cv.topAnchor),
                view.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
            ])
            view.onFinish = { [weak self] in self?.dismissGuide() }
            guideView = view
            window?.toolbar?.isVisible = false   // 引导盖满窗口，标题和工具栏先让开
            window?.titleVisibility = .hidden
        }
        guideView?.present(feature: feature, finishTitle: finishTitle, onlyThisFeature: onlyThisFeature)
    }

    private func dismissGuide() {
        WhatsNewGuide.markSeen()
        guideView?.tearDown()
        guideView?.removeFromSuperview()
        guideView = nil
        window?.toolbar?.isVisible = true
        window?.titleVisibility = .visible
    }

    init(delegate: SettingsWindowDelegate) {
        self.settingsDelegate = delegate
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = Page.home.title
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.backgroundColor = theme.bg
        applyMainWindowAppearance()   // 先定外观再建页面，颜色第一次就按对的深浅上
        setupShell()
        loadVocabularyEntries()
        rebuildSidebar()
        selectPage(.home)
        refreshTrialStatusIfNeeded()
        // 用户在系统设置里换强调色时，图层里的颜色快照要重算
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(systemColorsDidChange),
            name: NSColor.systemColorsDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(termCorrectionsDidChangeExternally),
            name: .voicePolishTermCorrectionsDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(microphoneSelectionDidChange),
            name: .voicePolishMicrophoneSelectionDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(microphoneSelectionDidChange),
            name: .voicePolishMicrophoneListDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hotkeyDidChange),
            name: .voicePolishHotkeyDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateStateDidChange),
            name: .typefreeUpdateStateDidChange,
            object: nil
        )
        // 用户去系统设置开权限再切回来时，健康卡/权限行的状态要跟着变
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(permissionsMayHaveChanged),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(permissionsMayHaveChanged),
            name: .voicePolishAccessibilityGranted,
            object: nil
        )
        // 试用状态：每次切回 App 向服务器刷新一次（原先放在侧栏渲染里，会被反复触发）
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        // 会员状态（开通 / 续费 / 到期 / 创世标识）变化：刷新侧栏与关于页
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(membershipDidChange),
            name: LicenseManager.membershipDidChangeNotification,
            object: nil
        )
        // 「设置 → 外观」切换，或系统深浅切换（含「自动」模式天黑天亮）：重新套外观
        MainWindowAppearance.observeSystemChanges()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appearanceSettingDidChange),
            name: MainWindowAppearance.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(themeDidChange),
            name: AppTheme.didChangeNotification,
            object: nil
        )
    }

    // MARK: - 外观（只管主窗口）

    /// 按「设置 → 外观」给主窗口设外观。只设这一个窗口（它弹出的子窗口、菜单会自动跟随），
    /// 外观变化会触发 AppearanceObservingView 刷新全部颜色。
    private func applyMainWindowAppearance() {
        guard let window else { return }
        let appearance = MainWindowAppearance.resolve()
        MainWindowAppearance.applied = appearance
        guard window.appearance?.name != appearance.name else { return }
        window.appearance = appearance
    }

    /// 只重新取色，不重建页面：滚动位置和没写完的内容都留着。
    @objc private func themeDidChange() {
        window?.backgroundColor = VPTheme.automatic.bg
        sidebar.refreshTheme()
        systemColorsDidChange()
    }

    @objc private func systemColorsDidChange() {
        contentHost.refreshAppearance()
        (sidebar.view as? AppearanceObservingView)?.refreshAppearance()
    }

    @objc private func appearanceSettingDidChange() {
        applyMainWindowAppearance()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        applyMainWindowAppearance()   // 兜底：万一漏了切换通知，用户回到窗口时补上
    }

    @objc private func appDidBecomeActive() {
        refreshTrialStatusIfNeeded()
    }

    @objc private func membershipDidChange() {
        DispatchQueue.main.async { [weak self] in
            self?.rebuildSidebar()
            self?.invalidate(.about)
        }
    }

    /// 试用中且未激活时向服务器刷新一次；成功后重绘侧栏让「今日用量 / 剩余天数」趋新。
    private func refreshTrialStatusIfNeeded() {
        guard TrialManager.shared.isInTrial, !LicenseManager.shared.isActivated else { return }
        TrialManager.shared.refreshFromServer { [weak self] ok in
            guard ok else { return }
            self?.rebuildSidebar()   // completion 已在主线程回调
        }
    }

    @objc private func updateStateDidChange() {
        DispatchQueue.main.async { [weak self] in
            self?.rebuildSidebar()
            self?.invalidate(.about)
        }
    }

    @objc private func permissionsMayHaveChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.invalidate(.home, .settings)
        }
    }

    @objc private func microphoneSelectionDidChange() {
        DispatchQueue.main.async { [weak self] in
            self?.invalidate(.settings, .home)
        }
    }

    @objc private func hotkeyDidChange() {
        DispatchQueue.main.async { [weak self] in
            self?.invalidate(.home, .settings)
        }
    }

    @objc private func termCorrectionsDidChangeExternally() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.loadVocabularyEntries()
            self.rebuildSidebar()
            self.invalidate(.vocabulary)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        Self.shared = nil
    }

    /// 窗口可能被首次布局、尺寸恢复等程序化路径压到下限以下（下限只挡手动拖拽），统一补回来
    func clampWindowToMinSize() {
        guard let window, let size = window.contentView?.frame.size,
              size.width < Self.minimumSize.width || size.height < Self.minimumSize.height else { return }
        window.setContentSize(NSSize(width: max(size.width, Self.minimumSize.width),
                                     height: max(size.height, Self.minimumSize.height)))
    }


    // MARK: - Shell

    private static let defaultSize = NSSize(width: 940, height: 680)
    private static let minimumSize = NSSize(width: 820, height: 520)

    private func setupShell() {
        guard let window else { return }
        let content = NSViewController()
        content.view = contentHost
        let split = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.canCollapse = false   // 只有一层导航，收起后就没有别的入口了
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 240
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 560
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        window.contentViewController = split
        sidebar.onSelect = { [weak self] in self?.selectPage($0) }

        let toolbar = NSToolbar(identifier: "TypchoMain")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        window.contentMinSize = Self.minimumSize
        window.setContentSize(Self.defaultSize)
        if !window.setFrameUsingName(Self.frameName) { window.center() }
        window.setFrameAutosaveName(Self.frameName)
        clampWindowToMinSize()
    }

    /// 旧版窗口更大更宽，用新名字保存，避免沿用旧尺寸。
    private static let frameName = "TypchoMainWindow"

    // MARK: - Sidebar

    /// 侧栏的角标和底部卡片。顺带清理过期历史。
    private func rebuildSidebar() {
        historyStore.pruneExpiredEntries()
        var badges: [Page: Int] = [:]
        badges[.support] = SupportChatService.shared.unreadCount
        if let info = settingsDelegate?.pendingUpdateInfo(), info.errorMessage == nil { badges[.about] = 1 }
        // 未激活 → 试用 / 试用到期 / 自带 Key；会员 → 只在快到期或已到期时提醒续费
        sidebar.update(badges: badges.filter { $0.value > 0 },
                       footer: LicenseManager.shared.isActivated ? makeSidebarMemberRenewalCard() : makeSidebarUpgradeButton())
        updateWindowTitle()
    }

    /// 标题就是当前页名；历史和词库在副标题里写数量。
    private func updateWindowTitle() {
        window?.title = selectedPage.title
        switch selectedPage {
        case .history:
            let count = quickHistoryLineCount()
            window?.subtitle = [count > 0 ? "\(count) 条" : nil, AIPolisher.currentHistoryRetention().title].compactMap { $0 }.joined(separator: " · ")
        case .vocabulary:
            window?.subtitle = vocabularyEntries.isEmpty ? "" : "\(vocabularyEntries.count) 个词"
        default:
            window?.subtitle = ""
        }
    }

    @objc private func showUpdateHistory() {
        guard let window = window else { return }
        let panel = makeUpdateHistoryPanel()
        historyUpdateSheet = panel
        window.beginSheet(panel) { [weak self] _ in self?.historyUpdateSheet = nil }
        loadUpdateHistory()
    }

    private func makeUpdateHistoryPanel() -> NSWindow {
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 460),
                             styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.title = "更新历史"

        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        let header = Form.vstack([Form.text("更新历史", style: .title2, weight: .semibold),
                                  Form.note("当前版本 \(Bundle.main.appVersionString)（\(build)）")], spacing: 4)
        let stack = Form.vstack([], spacing: 22)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        updateHistoryStack = stack

        let close = VPButton(title: "关闭", target: self, action: #selector(closeUpdateHistory))
        close.keyEquivalent = "\u{1b}"

        let root = NSView()
        for view in [header, scroll, close] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            // 宽度钉在滚动区上（而不是 contentView 上）：给 window.contentView 加尺寸约束
            // 会和系统的 autoresizing 冲突而被丢弃，面板就会被长段落文字的固有宽度撑爆。
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 18),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            scroll.widthAnchor.constraint(equalToConstant: updateHistoryScrollWidth),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            scroll.bottomAnchor.constraint(equalTo: close.topAnchor, constant: -18),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            close.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            close.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
        ])
        panel.contentView = root
        panel.setContentSize(NSSize(width: updateHistoryScrollWidth + 48, height: 560))
        return panel
    }

    /// 更新历史面板的滚动区宽度；面板总宽 = 它 + 左右各 24 边距。
    private var updateHistoryScrollWidth: CGFloat { 540 }

    @objc private func closeUpdateHistory() {
        guard let sheet = historyUpdateSheet else { return }
        window?.endSheet(sheet)
    }

    private func loadUpdateHistory() {
        setUpdateHistoryMessage("正在获取…")
        guard let url = URL(string: AppLinks.appcastURL) else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData   // 刚发的版本要能立刻看到
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            let xml = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let entries = AppcastParser.parse(xml)
            DispatchQueue.main.async {
                guard let self = self else { return }
                if entries.isEmpty {
                    self.setUpdateHistoryMessage("暂时获取不到更新历史，请检查网络后重试。")
                } else {
                    self.renderUpdateHistory(entries)
                }
            }
        }.resume()
    }

    private func setUpdateHistoryMessage(_ text: String) {
        guard let stack = updateHistoryStack else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.addArrangedSubview(Form.note(text))
    }

    /// 正文折行宽度：滚动区宽度再留出竖向滚动条的位置。
    private var updateHistoryContentWidth: CGFloat { updateHistoryScrollWidth - 16 }

    private func renderUpdateHistory(_ entries: [AppcastEntry]) {
        guard let stack = updateHistoryStack else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let df = DateFormatter()
        df.dateFormat = "yyyy年M月d日"
        df.locale = Locale(identifier: "zh_CN")
        let current = Bundle.main.appVersionString
        func add(_ view: NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        for (index, entry) in entries.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                add(line)
            }
            let detail = [entry.pubDate.map(df.string(from:)), entry.version == current ? "当前版本" : nil].compactMap { $0 }
            let head = Form.hstack([Form.text(entry.version, style: .title3, weight: .semibold),
                                    Form.note(detail.joined(separator: " · "))], spacing: 10, alignment: .firstBaseline)
            let body = Form.text("", color: theme.text2, selectable: true)
            body.preferredMaxLayoutWidth = updateHistoryContentWidth   // 有它才知道在哪儿折行
            if entry.notesHTML.isEmpty {
                body.stringValue = "这一版没有留下更新说明。"
            } else if let notes = Self.attributedNotes(fromHTML: entry.notesHTML, bodyColor: theme.text2, headingColor: theme.text) {
                body.attributedStringValue = notes
            } else {
                body.stringValue = entry.notesHTML
            }
            let row = Form.vstack([head, body], spacing: 10)
            add(row)
            body.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        }
    }

    /// 更新说明是 HTML（appcast 的 CDATA），交给 ReleaseNotesRenderer 渲染成富文本（与「发现新版本」弹窗共用同一套排版）；
    /// 失败则由调用方回落纯文本。
    private static func attributedNotes(fromHTML html: String,
                                        bodyColor: NSColor, headingColor: NSColor) -> NSAttributedString? {
        // CSS 只认固定颜色，先用黑、红两个记号区分正文和标题，再换成跟随外观的系统色
        guard let rendered = ReleaseNotesRenderer.attributed(fromHTML: html, bodyColor: .black,
                                                             headingColor: .red) else { return nil }
        let notes = NSMutableAttributedString(attributedString: rendered)
        notes.enumerateAttributes(in: NSRange(location: 0, length: notes.length)) { attributes, range, _ in
            guard attributes[.link] == nil, let mark = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB) else { return }
            notes.addAttribute(.foregroundColor, value: mark.redComponent > 0.5 ? headingColor : bodyColor, range: range)
        }
        return notes
    }

    // MARK: - Page switching

    func selectPage(_ page: Page) {
        // Auto-invalidate history if log file changed since last build
        if page == .history,
           let attrs = try? FileManager.default.attributesOfItem(atPath: historyStore.fileURL.path),
           let mtime = attrs[.modificationDate] as? Date,
           mtime != historyFileMtime {
            historyFileMtime = mtime
            invalidate(.history)
        }

        selectedPage = page
        sidebar.select(page)

        // Lazy build on first entry
        if cachedPages[page] == nil {
            let view = page == .support ? buildSupportPage() : buildScroll(for: page)
            cachedPages[page] = view
            Form.pin(view, to: contentHost)
        }

        // Toggle visibility instead of destroy/rebuild
        for (k, view) in cachedPages { view.isHidden = (k != page) }

        updateWindowTitle()
        refreshToolbar()
        if page == .support { supportChatView?.pageDidAppear() }
    }

    // MARK: - Page: Support（反馈工单）

    private weak var supportChatView: SupportChatView?
    private var supportObserver: NSObjectProtocol?

    /// 反馈页不走通用的「内容多长页面多长」滚动：列表/对话区自己滚、输入区钉在底部，整页正好填满窗口。
    private func buildSupportPage() -> NSView {
        let chat = SupportChatView(context: SupportChatView.Context(
            latestTranscript: { [weak self] in
                guard let self, let e = self.historyStore.load(limit: 1).first else { return nil }
                let audio = e.audioFile.flatMap { self.audioStore.loadData(fileName: $0) }
                return (asr: e.asr, output: e.output, audio: audio)
            },
            recentApp: { [weak self] in self?.settingsDelegate?.recentTargetAppName() },
            logTail: { [weak self] in self?.settingsDelegate?.debugLogTail() ?? "" }
        ))
        supportChatView = chat
        SupportChatView.log = { [weak self] in self?.settingsDelegate?.debugLog($0) }
        let page = NSView()
        chat.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(chat)
        // 滚动条的位置留在内容列右侧，内容和其他页面对齐
        let gutter = SupportChatView.scrollerGutter
        let fill = chat.widthAnchor.constraint(equalTo: page.widthAnchor, constant: gutter - 48)
        fill.priority = .init(NSLayoutConstraint.Priority.windowSizeStayPut.rawValue - 10)
        NSLayoutConstraint.activate([
            fill,
            chat.centerXAnchor.constraint(equalTo: page.centerXAnchor, constant: gutter / 2),
            chat.widthAnchor.constraint(lessThanOrEqualToConstant: Form.columnWidth + gutter),
            chat.topAnchor.constraint(equalTo: page.safeAreaLayoutGuide.topAnchor, constant: 12),
            chat.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -20),
        ])
        if supportObserver == nil {
            supportObserver = NotificationCenter.default.addObserver(forName: SupportChatService.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.rebuildSidebar()   // 角标跟着未读数变
            }
        }
        return page
    }

    private func buildScroll(for page: Page) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        let stack = Form.vstack([], spacing: Form.sectionSpacing)
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)

        switch page {
        case .home: buildHome(into: stack)
        case .history: buildHistory(into: stack)
        case .vocabulary: buildVocab(into: stack)
        case .model: buildModel(into: stack)
        case .explore: buildExplore(into: stack)
        case .settings: buildSettings(into: stack)
        case .about: buildAbout(into: stack)
        case .support: break   // 见 buildSupportPage
        }

        for v in stack.arrangedSubviews {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        scroll.documentView = doc

        // 内容列居中、不超过 660：再宽一行字太长，行尾的开关也离标题太远
        let fill = stack.widthAnchor.constraint(equalTo: doc.widthAnchor, constant: -48)
        fill.priority = .init(NSLayoutConstraint.Priority.windowSizeStayPut.rawValue - 10)   // 不能反过来拽窗口
        NSLayoutConstraint.activate([
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            fill,
            stack.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: Form.columnWidth),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -32),
        ])

        // Only history page needs lazy-load scroll listener
        if page == .history {
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrollDidScroll(_:)),
                name: NSView.boundsDidChangeNotification,
                object: scroll.contentView
            )
        }

        return scroll
    }

    /// Drop the cached view for the given pages so they rebuild on next entry.
    /// If the currently-visible page is invalidated, rebuild it immediately.
    private func invalidate(_ pages: Page...) {
        let rebuildsVisiblePage = pages.contains(selectedPage)
        // 正在编辑的输入框先收尾，改到一半的内容才不会跟着旧页面一起丢掉
        if rebuildsVisiblePage, let editor = window?.firstResponder as? NSTextView, editor.isDescendant(of: contentHost) {
            window?.makeFirstResponder(nil)
        }
        let offset = (cachedPages[selectedPage] as? NSScrollView)?.contentView.bounds.origin
        let loaded = historyVisibleCount
        for p in pages {
            guard let page = cachedPages.removeValue(forKey: p) else { continue }
            if p == .history, let scroll = page as? NSScrollView { detachHistory(scroll) }
            page.removeFromSuperview()
        }
        guard rebuildsVisiblePage else { return }
        selectPage(selectedPage)
        guard let offset, let scroll = cachedPages[selectedPage] as? NSScrollView else { return }
        if selectedPage == .history {
            while historyVisibleCount < min(loaded, allHistoryEntries.count) { appendNextHistoryBatch() }
        }
        scroll.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(
            NSRect(origin: offset, size: scroll.contentView.bounds.size)).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func detachHistory(_ scroll: NSScrollView) {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        historyContentStack = nil
        historyFooter = nil
        historyDay = nil
    }

    /// Wipe all caches and rebuild the visible page.
    private func reload() {
        for (page, view) in cachedPages {
            if page == .history, let scroll = view as? NSScrollView { detachHistory(scroll) }
            view.removeFromSuperview()
        }
        cachedPages.removeAll()
        selectPage(selectedPage)
    }

    @objc private func scrollDidScroll(_ note: Notification) {
        guard selectedPage == .history else { return }
        guard historyVisibleCount < allHistoryEntries.count else { return }
        guard let clip = note.object as? NSClipView else { return }
        let docHeight = clip.documentRect.height
        let viewportBottom = clip.bounds.origin.y + clip.bounds.height
        let distanceToBottom = docHeight - viewportBottom
        if distanceToBottom < 240 {
            appendNextHistoryBatch()
        }
    }

    // MARK: - Page: Home

    private func buildHome(into stack: NSStackView) {
        let items = healthItems()
        let problems = items.filter { $0.state == .problem }
        if !problems.isEmpty {
            stack.addArrangedSubview(Form.section("需要处理", rows: problems.map(makeHealthRow)))
        }
        stack.addArrangedSubview(makeStartSection())
        stack.addArrangedSubview(makeUsageSection(InputStats.shared))
        let fine = items.filter { $0.state != .problem }
        if !fine.isEmpty { stack.addArrangedSubview(Form.section("状态", rows: fine.map(makeHealthRow))) }
    }

    /// 首页第一件事：告诉用户按哪个键开始说话，键位就地可改。
    private func makeStartSection() -> NSView {
        let tapToggle = RecordingHotkeyBehavior.isTapToggleEnabled
        func title(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .semibold)
            return field
        }
        let picker = makeHotkeyPicker()
        picker.controlSize = .large
        picker.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large), weight: .medium)
        let line = Form.hstack([title(tapToggle ? "长按或单击" : "长按"), picker, title("开始说话")], spacing: 10)
        let detail = Form.note(tapToggle ? "长按时松开就结束；单击时再单击一次结束。文字会自动输入到光标处。"
                                         : "松开就结束，文字会自动输入到光标处。")
        let more = VPButton(title: "探索用法", target: self, action: #selector(openExplore))
        return Form.section(rows: [
            Form.wide(Form.vstack([line, detail], spacing: 10), vertical: 18),
            Form.row(symbol: Form.symbol("cursorarrow.click"), "也可以用鼠标和语音口令",
                     detail: "按住输入框说话，\(Self.askGesture)问 AI；说完停一下，再说「用英文」就翻译。", control: more),
        ])
    }

    @objc private func openExplore() { selectPage(.explore) }

    /// 四个总数和近 6 周的柱状图放在一起；标题行平时写连续天数，指针停在某天时写那天的用量。
    private func makeUsageSection(_ stats: InputStats) -> NSView {
        let today = stats.today()
        let week = stats.currentWeekTotal()
        let month = stats.currentMonthTotal()
        let total = stats.allTimeTotal()
        let columns = Form.hstack([
            makeStat("今天", today.charCount, today.sessionCount), makeStat("本周", week.chars, week.sessions),
            makeStat("本月", month.chars, month.sessions), makeStat("累计", total.chars, total.sessions),
        ], spacing: 12, alignment: .top)
        columns.distribution = .fillEqually

        let rhythm = ActivityRhythm.compute(records: stats.allDailyRecords())
        let resting = rhythm.currentStreak > 1 ? "已连续使用 \(rhythm.currentStreak) 天" : ""
        let caption = Form.value(resting)
        caption.font = .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        let chart = DailyActivityChart(days: rhythm.days)
        chart.onHover = { [weak caption] day in
            caption?.stringValue = day.map(DailyActivityChart.summary) ?? resting
        }
        return Form.section("用量", accessory: caption, rows: [Form.wide(columns, vertical: 14), Form.wide(chart, vertical: 14)])
    }

    private func makeStat(_ title: String, _ chars: Int, _ sessions: Int) -> NSView {
        let number = NSTextField(labelWithString: formatNumber(chars))
        number.font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        let unit = Form.value("字")
        unit.font = .preferredFont(forTextStyle: .callout)
        let column = Form.vstack([Form.note(title), Form.hstack([number, unit], spacing: 3, alignment: .lastBaseline),
                                  Form.note("\(sessions.formatted()) 次")], spacing: 3)
        column.setAccessibilityElement(true)
        column.setAccessibilityRole(.staticText)
        column.setAccessibilityLabel("\(title) \(chars.formatted()) 字，\(sessions) 次")
        return column
    }

    private func makeHotkeyPicker() -> NSPopUpButton {
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        let menu = makeHotkeyMenu()
        let selected = menu.items.first { $0.state == .on }
        picker.menu = menu
        picker.select(selected)
        picker.toolTip = "选择录音快捷键，立即生效"
        picker.setAccessibilityLabel("录音快捷键")
        return picker
    }

    private func makeHotkeyMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let currentShortcut = RecordingHotkeyShortcut.current
        if case .custom(let custom) = currentShortcut {
            addHotkeyMenuItem(to: menu,
                              title: custom.displayName,
                              representedObject: "custom-current",
                              symbolName: "keyboard",
                              isSelected: true)
            menu.addItem(.separator())
        }

        let otherModifiers: [RecordingHotkeyModifier] = [
            .command,
            .control,
            .shift,
            .fn,
            .rightOption,
            .rightCommand,
        ]
        for modifier in RecordingHotkeyModifier.recommended + otherModifiers {
            if modifier == otherModifiers.first { menu.addItem(.separator()) }
            let isSelected: Bool
            if case .modifier(let selectedModifier) = currentShortcut {
                isSelected = selectedModifier == modifier
            } else {
                isSelected = false
            }
            addHotkeyMenuItem(to: menu,
                              title: modifier.menuTitle,
                              representedObject: modifier.rawValue,
                              symbolName: modifier.symbolName,
                              isSelected: isSelected)
        }

        menu.addItem(.separator())
        addHotkeyMenuItem(to: menu,
                          title: "自定义快捷键…",
                          representedObject: "custom",
                          symbolName: "keyboard.badge.ellipsis",
                          isSelected: false)

        return menu
    }

    @discardableResult
    private func addHotkeyMenuItem(to menu: NSMenu,
                                   title: String,
                                   representedObject: String,
                                   symbolName: String,
                                   isSelected: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(hotkeyMenuItemSelected(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = representedObject
        item.image = hotkeyMenuImage(symbolName: symbolName)
        item.state = isSelected ? .on : .off
        menu.addItem(item)
        return item
    }

    private func hotkeyMenuImage(symbolName: String) -> NSImage? {
        guard let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) else {
            return nil
        }
        let image = base.withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) ?? base
        image.isTemplate = true
        return image
    }

    @objc private func hotkeyMenuItemSelected(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        DispatchQueue.main.async { [self] in   // 等菜单收起再弹窗或重建页面
            if raw == "custom" {
                presentCustomHotkeyPanel()
                invalidate(.home, .settings)   // 取消时弹出按钮要显示回原来的快捷键
            } else if let modifier = RecordingHotkeyModifier(rawValue: raw) {
                RecordingHotkeyShortcut.useModifier(modifier)
                NotificationCenter.default.post(name: .voicePolishHotkeyDidChange, object: nil)
            }
        }
    }

    private func presentCustomHotkeyPanel() {
        let recorder = HotkeyRecorderView(frame: NSRect(x: 0, y: 0, width: 360, height: 118))
        if case .custom(let custom) = RecordingHotkeyShortcut.current {
            recorder.setShortcut(custom)
        }

        let alert = NSAlert()
        alert.messageText = "自定义快捷键"
        alert.informativeText = "点击输入框，然后按下你想用于开始说话的快捷键。"
        alert.accessoryView = recorder
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "恢复默认")
        alert.addButton(withTitle: "取消")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            guard let shortcut = recorder.shortcut else {
                showHotkeyAlert("还没有录入快捷键", detail: "请点击输入框，然后按下一个组合键。")
                return
            }
            if let warning = shortcut.conflictWarning, !confirmRiskyHotkey(warning) {
                return
            }
            RecordingHotkeyShortcut.useCustom(shortcut)
            NotificationCenter.default.post(name: .voicePolishHotkeyDidChange, object: nil)
            invalidate(.home)
        case .alertSecondButtonReturn:
            RecordingHotkeyShortcut.useModifier(.option)
            NotificationCenter.default.post(name: .voicePolishHotkeyDidChange, object: nil)
            invalidate(.home)
        default:
            break
        }
    }

    private func confirmRiskyHotkey(_ warning: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "这个快捷键可能会冲突"
        alert.informativeText = warning
        alert.addButton(withTitle: "仍然保存")
        alert.addButton(withTitle: "重新设置")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showHotkeyAlert(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: - 激活 / 升级卡片

    private var upgradeSheet: NSWindow?

    /// 侧栏底部的试用提示。填了自己 Key 的人已经能用，不推会员。
    private func makeSidebarUpgradeButton() -> NSView? {
        let trial = TrialManager.shared
        guard !CloudASRTranscriber().isConfigured() || !trial.isTrialAvailable else { return nil }
        if trial.isInTrial && !trial.isTotalExhausted { return makeSidebarUpgradeButtonTrial() }
        if trial.trialExpired || trial.isTotalExhausted { return makeSidebarUpgradeButtonExpired() }
        return nil
    }

    /// 侧栏底部的续费提醒：一次性年卡/赠送的会员 14 天内到期时出现；自动续费的到期前不打扰，
    /// 真到期（续费失败）才出现。
    private func makeSidebarMemberRenewalCard() -> NSView? {
        let license = LicenseManager.shared
        guard license.isMember, TrialManager.shared.isTrialAvailable else { return nil }
        // 填了自己的 Key 且没选「优先走会员」的人（创世用户默认如此），会员到不到期都不影响使用，不催
        if CloudASRTranscriber().isConfigured() && !HostedRoute.memberFirst { return nil }
        let expired = license.isMemberExpired()
        let daysLeft = license.memberDaysLeft() ?? 0
        guard expired || (!license.memberAutoRenew && daysLeft <= 14) else { return nil }
        return makeSidebarNote(expired ? "会员已到期" : "会员还剩 \(daysLeft) 天",
                               detail: expired ? "也可以在「模型」页填自己的 Key，免费使用。" : "有效期至 \(license.memberExpiresDay ?? "—")",
                               button: "续费…")
    }

    /// 试用中：只讲一个数，7 天总额。用服务器记的 totalUsed，
    /// 而非 InputStats 的本地输入统计——后者含非试用使用，会显示超额。
    /// 这里不向服务器刷新试用状态——rebuildSidebar 会被多种通知触发；刷新统一放在 App 激活时做一次。
    private func makeSidebarUpgradeButtonTrial() -> NSView {
        let used = TrialManager.shared.totalUsed
        let limit = TrialManager.shared.displayTotalLimit
        let meter = NSProgressIndicator()
        meter.isIndeterminate = false
        meter.controlSize = .small
        meter.maxValue = Double(max(limit, 1))
        meter.doubleValue = Double(used)
        meter.setAccessibilityLabel("试用额度")
        return makeSidebarNote("免费试用还剩 \(TrialManager.shared.daysLeft) 天",
                               detail: "已用 \(TrialManager.formatChars(used)) / \(TrialManager.formatChars(limit)) 字", meter: meter, button: "查看方案…")
    }

    private func makeSidebarNote(_ title: String, detail: String, meter: NSView? = nil, button: String) -> NSView {
        let views = [Form.text(title, weight: .medium), meter, Form.note(detail),
                     VPButton(title: button, size: .small, target: self, action: #selector(upgradeSidebarTapped))].compactMap { $0 }
        let column = Form.vstack(views, spacing: 6)
        for view in views where !(view is NSButton) { view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        return column
    }

    private func makeSidebarUpgradeButtonExpired() -> NSView {
        // 额度先用完（还没满 7 天）和到期是两回事，分开说，免得用户以为「怎么没到 7 天就结束了」
        let quotaUsedUp = TrialManager.shared.isTotalExhausted && !TrialManager.shared.trialExpired
        return makeSidebarNote(quotaUsedUp ? "免费试用额度已用完" : "免费试用已结束",
                               detail: "可以在「模型」页填自己的 Key 免费使用，或开通会员。", button: "查看方案…")
    }

    // MARK: Upgrade card helpers

    @objc private func upgradeSidebarTapped() {
        showUpgradeSheet()
    }

    /// 弹出完整定价页（三种用法卡片 + FAQ + 保留授权码激活）。激活成功后窗口关闭、侧边栏按钮消失。
    private func showUpgradeSheet() {
        guard let host = window, upgradeSheet == nil else { return }

        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        sheet.title = "Typcho"
        sheet.titlebarAppearsTransparent = true
        sheet.isReleasedWhenClosed = false
        upgradeSheet = sheet

        let cv = AppearanceObservingView()
        cv.wantsLayer = true
        cv.layer?.setAppearanceBackground(theme.bg)
        sheet.contentView = cv

        // 内容较高，整页放进可滚动容器，窗口再矮也能看全 FAQ。
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.backgroundColor = .clear
        cv.addSubview(scroll)

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)

        // Header（居中标题 + 副标题）
        let headerStack = NSStackView()
        headerStack.orientation = .vertical
        headerStack.alignment = .centerX
        headerStack.spacing = 8
        let title = label("Typcho · 自然说话，清楚输入", size: 21, weight: .bold, color: theme.text)
        title.alignment = .center
        // 开源（Ray 2026-09-14：付费页要凸显开源）：软件本身开源免费，会员买的是免配置的服务
        let ossRow = NSStackView()
        ossRow.orientation = .horizontal
        ossRow.alignment = .centerY
        ossRow.spacing = 8
        ossRow.addArrangedSubview(makeDarkTag("开源"))
        ossRow.addArrangedSubview(label("软件开源、永久免费；会员买的是免配置的识别和整理服务", size: 13, weight: .regular, color: theme.text2))
        ossRow.addArrangedSubview(makeLinkButton(title: "查看源码", urlString: AppLinks.sourceCodeURL))
        headerStack.addArrangedSubview(title)
        headerStack.addArrangedSubview(ossRow)
        stack.addArrangedSubview(headerStack)
        stack.setCustomSpacing(28, after: headerStack)

        // 三张等高卡片
        let cards = NSStackView()
        cards.orientation = .horizontal
        cards.alignment = .top
        cards.distribution = .fillEqually
        cards.spacing = 18
        cards.addArrangedSubview(makeTrialPricingCard())
        cards.addArrangedSubview(makeBuyPricingCard())
        cards.addArrangedSubview(makeBYOKPricingCard())
        stack.addArrangedSubview(cards)
        stack.setCustomSpacing(26, after: cards)

        // 激活行（次要：已经购买过 → 粘贴授权码激活）
        let activateBlock = makeActivateBlock()
        stack.addArrangedSubview(activateBlock)
        stack.setCustomSpacing(34, after: activateBlock)

        // FAQ
        let faq = makeFAQBlock()
        stack.addArrangedSubview(faq)

        scroll.documentView = doc

        // 右上角关闭按钮（Esc 同样可关）——sheet 没有系统红绿灯，必须自己给出口
        let closeBtn = NSButton()
        closeBtn.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "关闭")
        closeBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        closeBtn.isBordered = false
        closeBtn.contentTintColor = theme.text3
        closeBtn.target = self
        closeBtn.action = #selector(upgradeSheetCloseTapped)
        closeBtn.keyEquivalent = "\u{1b}"
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        cv.addSubview(closeBtn)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: cv.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            // 内容整体居中，最宽 1000，左右各留 30 边距
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 44),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -44),
            stack.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: doc.leadingAnchor, constant: 30),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: doc.trailingAnchor, constant: -30),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 1000),
            headerStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            cards.widthAnchor.constraint(equalTo: stack.widthAnchor),
            activateBlock.widthAnchor.constraint(equalTo: stack.widthAnchor),
            faq.widthAnchor.constraint(equalTo: stack.widthAnchor),   // FAQ 用满三卡总宽，两列铺开
            closeBtn.topAnchor.constraint(equalTo: cv.topAnchor, constant: 14),
            closeBtn.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -16),
        ])

        host.beginSheet(sheet, completionHandler: nil)
    }

    // MARK: Pricing page pieces

    /// 软标签（浅灰底 + text2 文字），如「新用户」「自带 Key」「永久免费」。
    private func makeSoftTag(_ text: String) -> NSView { makeTag(text, bg: Self.softFill, fg: theme.text3) }

    /// 深标签（强调色底 + onAccent 文字），如「推荐」。
    private func makeDarkTag(_ text: String) -> NSView { makeTag(text, bg: theme.accentFill, fg: theme.onAccent) }

    private func makeTag(_ text: String, bg: NSColor, fg: NSColor, size: CGFloat = 11) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.wantsLayer = true
        v.layer?.cornerRadius = 6
        v.layer?.setAppearanceBackground(bg)
        let l = label(text, size: size, weight: .semibold, color: fg)
        l.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(l)
        let hPad: CGFloat = size < 11 ? 7 : 8
        let vPad: CGFloat = size < 11 ? 2.5 : 2
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: hPad),
            l.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -hPad),
            l.topAnchor.constraint(equalTo: v.topAnchor, constant: vPad),
            l.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -vPad),
        ])
        return v
    }

    /// 卡片里的一条 ✓ 功能行；strongPrefix 加粗、muted 用浅色。
    private func makeFeatureRow(_ text: String, strongPrefix: String? = nil, muted: String? = nil) -> NSView {
        let check = label("✓", size: 13, weight: .semibold, color: theme.text)
        check.setContentHuggingPriority(.required, for: .horizontal)

        let body = NSTextField(labelWithString: "")
        body.translatesAutoresizingMaskIntoConstraints = false
        body.isSelectable = false
        body.lineBreakMode = .byWordWrapping
        body.maximumNumberOfLines = 0
        let attr = NSMutableAttributedString()
        if let sp = strongPrefix {
            attr.append(NSAttributedString(string: sp, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: theme.text]))
        }
        attr.append(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .regular), .foregroundColor: theme.text]))
        if let m = muted {
            attr.append(NSAttributedString(string: m, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .regular), .foregroundColor: theme.text2]))
        }
        body.attributedStringValue = attr

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 9
        row.addArrangedSubview(check)
        row.addArrangedSubview(body)
        return row
    }

    /// 不可点的按钮，写明当前状态。
    private func makeCurrentButton(title: String) -> NSView {
        let button = VPButton(title: title, target: nil, action: nil)
        button.controlSize = .large
        button.isEnabled = false
        return button
    }

    /// 卡片外壳：圆角白卡，highlighted 时描 2px 近黑边。内部把传入的子视图竖排。
    private func makePricingCard(highlighted: Bool, content: (NSStackView) -> Void) -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.setAppearanceBackground(theme.card)
        card.layer?.cornerRadius = 12
        card.layer?.borderWidth = highlighted ? 2 : 1
        card.layer?.setAppearanceBorder((highlighted ? theme.accent : theme.sep))

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 22, bottom: 24, right: 22)
        content(stack)
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        for v in stack.arrangedSubviews {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44).isActive = true
        }
        return card
    }

    /// 卡片名称行：名字 + 若干标签。
    private func makeCardNameRow(_ name: String, tags: [NSView]) -> NSView {
        let nameLbl = label(name, size: 17, weight: .semibold, color: theme.text)
        nameLbl.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.addArrangedSubview(nameLbl)
        tags.forEach { row.addArrangedSubview($0) }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)
        return row
    }

    /// 卡①：免费试用（状态自适应按钮）。
    private func makeTrialPricingCard() -> NSView {
        makePricingCard(highlighted: false) { stack in
            let nameRow = makeCardNameRow("免费试用", tags: [makeSoftTag("新用户")])
            let price = makePriceRow(main: "免费", per: "· 7 天")
            let desc = label("下载即用，零配置", size: 13, weight: .regular, color: theme.text2)

            let btn: NSView
            if LicenseManager.shared.isActivated {
                btn = makeCurrentButton(title: "已激活 · 无需试用")
            } else if CloudASRTranscriber().isConfigured() && TrialManager.shared.isTrialAvailable {
                btn = makeCurrentButton(title: "已填自己的 Key · 无需试用")
            } else if TrialManager.shared.isTotalExhausted {
                btn = makeCurrentButton(title: "试用额度已用完")
            } else if TrialManager.shared.isInTrial {
                btn = makeCurrentButton(title: "试用中 · 剩 \(TrialManager.shared.daysLeft) 天")
            } else if TrialManager.shared.trialExpired {
                btn = makeCurrentButton(title: "试用已结束")
            } else if !TrialManager.shared.isTrialAvailable {
                btn = makeCurrentButton(title: "此版本不含试用")
            } else {
                btn = makeCurrentButton(title: "未开始")
            }

            stack.addArrangedSubview(nameRow)
            stack.setCustomSpacing(14, after: nameRow)
            stack.addArrangedSubview(price)
            stack.setCustomSpacing(6, after: price)
            stack.addArrangedSubview(desc)
            stack.setCustomSpacing(18, after: desc)
            stack.addArrangedSubview(btn)
            stack.setCustomSpacing(20, after: btn)
            for f in [
                makeFeatureRow("7 天共 \(TrialManager.formatChars(TrialManager.shared.displayTotalLimit)) 字"),
                makeFeatureRow("识别和文字整理，", muted: "费用我们承担"),
                makeFeatureRow("不用填 Key，按一下就出字"),
                makeFeatureRow("到期后可转下面两种"),
            ] {
                stack.addArrangedSubview(f)
                stack.setCustomSpacing(11, after: f)
            }
        }
    }

    /// 卡②：年付会员（高亮，墨黑实心按钮 → 官网付款页）。免配置：识别 / 润色 / 问 AI 走我们的托管服务。
    /// （2026-09-14 去掉赞助版：Paddle 禁止销售捐款/赞助类商品）
    private func makeBuyPricingCard() -> NSView {
        makePricingCard(highlighted: true) { stack in
            let nameRow = makeCardNameRow("会员", tags: [makeDarkTag("推荐"), makeSoftTag("免配置")])
            let price = makePriceRow(main: "¥188", per: "· 一年")
            let desc = label("不用申请任何 Key，装好就能用", size: 13, weight: .regular, color: theme.text2)
            desc.maximumNumberOfLines = 0

            let license = LicenseManager.shared
            let btn: NSView
            if !TrialManager.shared.isTrialAvailable {
                // 自己编译的开源版没有托管服务器地址，会员通道用不了（试用同理）
                btn = makeCurrentButton(title: "此版本不含会员服务")
            } else if license.isMember && !license.isMemberExpired() {
                btn = makeCurrentButton(title: "会员有效 · 至 \(license.memberExpiresDay ?? "—")")
            } else {
                let buy = VPButton(title: license.isMember ? "续费…" : "开通会员…", style: .primary, target: self, action: #selector(pricingBuyTapped))
                buy.controlSize = .large
                btn = buy
            }

            stack.addArrangedSubview(nameRow)
            stack.setCustomSpacing(14, after: nameRow)
            stack.addArrangedSubview(price)
            stack.setCustomSpacing(6, after: price)
            stack.addArrangedSubview(desc)
            stack.setCustomSpacing(18, after: desc)
            stack.addArrangedSubview(btn)
            stack.setCustomSpacing(20, after: btn)
            for f in [
                makeFeatureRow("识别、整理、问 AI 都包含"),   // 文字过长会把对勾挤没；「免配置」已在卡片标签里
                makeFeatureRow("银行卡自动续费，", muted: "或微信买一年"),
                makeFeatureRow("随时可取消自动续费"),
                makeFeatureRow("到期后仍可填自己的 Key 免费用"),
            ] {
                stack.addArrangedSubview(f)
                stack.setCustomSpacing(11, after: f)
            }
        }
    }

    /// 卡③：自带 Key·免费（ghost 按钮 → 模型页并关闭本页）。
    private func makeBYOKPricingCard() -> NSView {
        makePricingCard(highlighted: false) { stack in
            let nameRow = makeCardNameRow("自带 Key", tags: [makeSoftTag("永久免费")])
            let price = makePriceRow(main: "免费", per: "· 不限时间")
            let desc = label("填入你自己的 API Key", size: 13, weight: .regular, color: theme.text2)

            let ghost = VPButton(title: "去配置", target: self, action: #selector(pricingConfigureTapped))
            ghost.controlSize = .large

            stack.addArrangedSubview(nameRow)
            stack.setCustomSpacing(14, after: nameRow)
            stack.addArrangedSubview(price)
            stack.setCustomSpacing(6, after: price)
            stack.addArrangedSubview(desc)
            stack.setCustomSpacing(18, after: desc)
            stack.addArrangedSubview(ghost)
            stack.setCustomSpacing(20, after: ghost)
            for f in [
                makeFeatureRow("不限字数"),
                makeFeatureRow("永久免费，不限时间"),
                makeFeatureRow("费用走你自己的 Key"),
                makeFeatureRow("火山 / 千问 等主流厂商适配"),
            ] {
                stack.addArrangedSubview(f)
                stack.setCustomSpacing(11, after: f)
            }
        }
    }

    /// 价格行：大号主价 + 可选「· 7 天」后缀 + 可选划线原价。
    private func makePriceRow(main: String, per: String?, old: String? = nil) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .lastBaseline
        row.spacing = 8
        let mainLbl = label(main, size: 30, weight: .bold, color: theme.text)
        row.addArrangedSubview(mainLbl)
        if let per = per {
            row.addArrangedSubview(label(per, size: 14, weight: .regular, color: theme.text3))
        }
        if let old = old {
            let oldLbl = NSTextField(labelWithAttributedString: NSAttributedString(string: old, attributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .regular),
                .foregroundColor: theme.text3,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            ]))
            oldLbl.isSelectable = false
            row.addArrangedSubview(oldLbl)
        }
        return row
    }

    @objc private func pricingBuyTapped() {
        if let url = URL(string: AppLinks.purchaseURL) { NSWorkspace.shared.open(url) }
    }

    @objc private func pricingConfigureTapped() {
        closeUpgradeSheet()
        selectPage(.model)
    }

    /// 激活行：「已经购买过了？」+ 授权码输入框 + 激活按钮 + 错误提示（沿用既有激活逻辑）。
    private func makeActivateBlock() -> NSView {
        let prompt = label("已经购买过了？粘贴授权码激活", size: 13, weight: .regular, color: theme.text2)
        prompt.alignment = .center

        let field = makeTextField("")
        field.placeholderString = "粘贴授权码（购买后邮件里的 TF-XXXX-…）"
        field.controlSize = .large
        field.setAccessibilityLabel("授权码")
        licenseKeyField = field

        let activateBtn = VPButton(title: "激活", style: .primary, target: self, action: #selector(activateLicenseTapped(_:)))
        activateBtn.controlSize = .large
        activateBtn.keyEquivalent = "\r"

        let status = label("", size: 12, weight: .regular, color: theme.danger)
        status.alignment = .center
        status.isHidden = true
        licenseStatusLabel = status

        let inputRow = Form.hstack([field, activateBtn], spacing: 10)

        let block = NSStackView()
        block.orientation = .vertical
        block.alignment = .centerX
        block.spacing = 12
        block.translatesAutoresizingMaskIntoConstraints = false
        block.addArrangedSubview(prompt)
        block.addArrangedSubview(inputRow)
        block.addArrangedSubview(status)

        NSLayoutConstraint.activate([
            inputRow.widthAnchor.constraint(equalToConstant: 500),
            status.widthAnchor.constraint(equalToConstant: 500),
        ])
        return block
    }

    /// FAQ 区块：标题 + 4 条问答，排成 2 行 × 2 列，整块用满上方三张卡的总宽。
    private func makeFAQBlock() -> NSView {
        let items: [(String, String)] = [
            ("可以一直免费用吗？",
             "可以。前 7 天我们请你免费体验（零配置）；到期后填入你自己的 API Key，永久免费，不限字数。"),
            ("会员和免费有什么区别？",
             "功能一样。免费需要你自己去厂商申请 API Key，费用走你自己的账户；会员不用配置，识别和整理走我们的服务。"),
            ("会员会自动扣费吗？",
             "用银行卡开通的每年自动续费，想停直接回复购买邮件即可取消；用微信买的是一次性一年，不会自动扣费。"),
            ("我的 API Key 安全吗？",
             "你的 Key 只保存在本机，绝不上传我们的服务器。"),
        ]

        // 单条问答：顶边分隔线 + 问题 + 自动换行的答案。
        func makeQA(_ q: String, _ a: String) -> NSView {
            let cell = NSStackView()
            cell.orientation = .vertical
            cell.alignment = .leading
            cell.spacing = 0
            let line = NSView()
            line.wantsLayer = true
            line.layer?.setAppearanceBackground(theme.sep)
            line.translatesAutoresizingMaskIntoConstraints = false
            line.heightAnchor.constraint(equalToConstant: 1).isActive = true
            let qLbl = label(q, size: 14, weight: .semibold, color: theme.text)
            qLbl.maximumNumberOfLines = 0
            let aLbl = label(a, size: 13, weight: .regular, color: theme.text2)
            aLbl.maximumNumberOfLines = 0
            cell.addArrangedSubview(line)
            cell.setCustomSpacing(14, after: line)
            cell.addArrangedSubview(qLbl)
            cell.setCustomSpacing(8, after: qLbl)
            cell.addArrangedSubview(aLbl)
            line.widthAnchor.constraint(equalTo: cell.widthAnchor).isActive = true
            qLbl.widthAnchor.constraint(equalTo: cell.widthAnchor).isActive = true
            aLbl.widthAnchor.constraint(equalTo: cell.widthAnchor).isActive = true
            return cell
        }

        // 两两一行；列间 36 间距，列等宽（fillEqually）。
        func makeFAQRow(_ left: NSView, _ right: NSView) -> NSStackView {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .top
            row.distribution = .fillEqually
            row.spacing = 36
            row.addArrangedSubview(left)
            row.addArrangedSubview(right)
            return row
        }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        let heading = label("常见问题", size: 16, weight: .semibold, color: theme.text)
        stack.addArrangedSubview(heading)
        stack.setCustomSpacing(10, after: heading)

        let row1 = makeFAQRow(makeQA(items[0].0, items[0].1), makeQA(items[1].0, items[1].1))
        let row2 = makeFAQRow(makeQA(items[2].0, items[2].1), makeQA(items[3].0, items[3].1))
        stack.addArrangedSubview(row1)
        stack.setCustomSpacing(4, after: row1)
        stack.addArrangedSubview(row2)
        row1.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        row2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    @objc private func upgradeSheetCloseTapped() {
        closeUpgradeSheet()
    }

    private func closeUpgradeSheet() {
        if let sheet = upgradeSheet {
            window?.endSheet(sheet)
            upgradeSheet = nil
        }
    }

    @objc private func activateLicenseTapped(_ sender: NSButton) {
        let key = licenseKeyField?.stringValue ?? ""
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showLicenseStatus("请先粘贴授权码", isError: true)
            return
        }
        sender.isEnabled = false
        sender.title = "激活中…"
        showLicenseStatus("正在激活…", isError: false)

        let deviceName = Host.current().localizedName ?? "Mac"
        LicenseManager.shared.activate(key: key, instanceName: deviceName) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                self.closeUpgradeSheet()
                self.rebuildSidebar()                // 升级按钮消失
                self.invalidate(self.selectedPage)   // 刷新当前页（关于页会显示「已激活」小字）
            case .failure(let err):
                sender.isEnabled = true
                sender.title = "激活"
                self.showLicenseStatus(Self.licenseErrorText(err), isError: true)
            }
        }
    }

    private func showLicenseStatus(_ text: String, isError: Bool) {
        guard let label = licenseStatusLabel else { return }
        label.stringValue = text
        label.textColor = isError ? theme.danger : theme.text3
        label.isHidden = false
    }

    private static func licenseErrorText(_ err: LicenseManager.ActivationError) -> String {
        switch err {
        case .emptyKey:      return "请先粘贴授权码"
        case .invalidKey:    return "授权码无效，请检查是否复制完整"
        case .limitReached:  return "这个授权码已在另一台 Mac 上激活。换新机请到 typefree.app/recover 重置后再试。"
        case .network(let m): return "激活失败：\(m)"
        }
    }

    /// These fingerprints only live in memory. Credentials are hashed together
    /// with the effective connection configuration and never shown or persisted.
    private func connectionFingerprint(_ scope: String) -> String {
        let data = (try? Data(contentsOf: config.configFileURL)) ?? Data()
        let metadata = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let prefixes = scope.hasPrefix("asr") ? ["azure_", "bigasr_", "bailian_"]
            : ["azure_openai_", "azure_auth_", "azure_tenant_", "azure_client_", "polish_", "qwen_", "doubao_", "gemini_"]
        // The remembered login is written by a successful probe; it must not void that probe's result.
        // The rewriting style changes the prompt, not the connection.
        var values = metadata.filter { key, _ in !["azure_cli_subscription", PolishStyle.configKey].contains(key) && prefixes.contains(where: key.hasPrefix) }
            .mapValues { String(describing: $0) }
        let secrets = scope.hasPrefix("asr")
            ? ["azure_openai_api_key", "azure_speech_api_key", "bigasr_api_key", "bigasr_access_token", "dashscope_api_key"]
            : ["azure_openai_api_key", "ark_api_key", "dashscope_api_key", "gemini_api_key"]
        for key in secrets { values[key] = config.string(forKey: key, envKey: key.uppercased()) ?? "" }
        values["scope"] = scope
        if scope.hasPrefix("asr") { values["effective_asr"] = CloudASRTranscriber().currentVersion().rawValue }
        return ConnectionCheckStore.fingerprint(values)
    }

    private func connectionStatus(_ scope: String) -> (ok: Bool, description: String, title: String) {
        guard let record = connectionChecks.record(for: scope, fingerprint: connectionFingerprint(scope)) else {
            return (true, "已配置；本次尚未验证连接", "未测试")
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: record.checkedAt)
        return record.succeeded ? (true, "\(time) 连接测试通过", "测试通过")
            : (false, "\(time) 连接测试失败，请到模型页检查", "测试失败")
    }

    @discardableResult
    private func completeConnectionCheck(_ token: ConnectionCheckStore.Token, scope: String,
                                         succeeded: Bool, label: NSTextField?) -> Bool {
        let accepted = connectionChecks.complete(token, currentFingerprint: connectionFingerprint(scope), succeeded: succeeded)
        if !accepted { setTestResult(label, ok: false, text: "配置或测试已变更，请重新测试") }
        invalidate(.home)
        return accepted
    }

    private struct HealthItem {
        enum State { case ready, neutral, problem }
        let title: String
        let detail: String
        let state: State
        let tail: String
        var fix: (title: String, action: Selector)?
    }

    private func healthItems() -> [HealthItem] {
        let polisher = AIPolisher(config: config)
        let asr = CloudASRTranscriber()
        // 按真实走的通道显示：会员优先时填了 Key 也显示「会员」；没填 Key 时会员 / 试用都算「可用」
        func hosted(_ title: String, ownKey: Bool) -> HealthItem? {
            switch HostedRoute.current(ownKeyConfigured: ownKey) {
            case .member: return HealthItem(title: title, detail: "使用会员服务，不用配置", state: .ready, tail: "会员")
            case .trial: return HealthItem(title: title, detail: "使用试用额度，不用配置", state: .ready, tail: "试用中")
            case .none: return nil
            }
        }
        func connection(_ title: String, _ scope: String, configured: Bool, name: String? = nil) -> HealthItem {
            guard configured else {
                return HealthItem(title: title, detail: "还缺连接信息，现在用不了", state: .problem, tail: "未配置",
                                  fix: ("去设置", #selector(openModelPage)))
            }
            let status = connectionStatus(scope)
            let detail = [name, status.description].compactMap { $0 }.joined(separator: " · ")
            guard status.ok else {
                return HealthItem(title: title, detail: detail, state: .problem, tail: status.title, fix: ("去检查", #selector(openModelPage)))
            }
            return HealthItem(title: title, detail: detail, state: status.title == "未测试" ? .neutral : .ready, tail: status.title)
        }

        let asrOK = asr.isConfigured()
        let polishOK = isPolishConfigured()
        var items = [microphoneHealth()]
        items.append(AXIsProcessTrusted()
            ? HealthItem(title: "辅助功能", detail: "可以把文字直接输入到光标处", state: .ready, tail: "已允许")
            : HealthItem(title: "辅助功能", detail: "没有这个权限，文字只能复制到剪贴板", state: .problem, tail: "未允许",
                         fix: ("打开系统设置…", #selector(healthAccessibilityRowTapped))))
        items.append((asr.currentVersion().provider == .azure ? nil : hosted("语音识别", ownKey: asrOK))
            ?? connection("语音识别", "asr", configured: asrOK, name: asr.currentVersion().displayName))
        if (config.string(forKey: "polish_provider") ?? "qwen") == "none" {
            items.append(HealthItem(title: "文字整理", detail: "直接输出识别原文", state: .neutral, tail: "已关闭"))
        } else {
            items.append((polisher.usesDirectService ? nil : hosted("文字整理", ownKey: polishOK))
                ?? connection("文字整理", "polish", configured: polishOK))
        }
        if polisher.usesAzure && polishOK { items.append(connection("Azure 问答", "ask", configured: true)) }
        return items
    }

    private func microphoneHealth() -> HealthItem {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        let action = #selector(healthMicRowTapped)
        switch status {
        case .authorized:
            return HealthItem(title: "麦克风", detail: MicrophoneManager.shared.displayName(), state: .ready, tail: "已允许")
        case .notDetermined:
            return HealthItem(title: "麦克风", detail: "需要允许后才能录音", state: .problem, tail: "待授权", fix: ("允许…", action))
        case .restricted:
            return HealthItem(title: "麦克风", detail: "这台 Mac 限制了麦克风", state: .problem, tail: "受限", fix: ("打开系统设置…", action))
        default:
            return HealthItem(title: "麦克风", detail: "之前拒绝过，需要在系统设置里打开", state: .problem, tail: "未允许", fix: ("打开系统设置…", action))
        }
    }

    /// 状态同时用形状、文字和颜色表达，不只靠颜色。
    private func makeHealthRow(_ item: HealthItem) -> NSView {
        let icon: NSView
        switch item.state {
        case .ready: icon = Form.symbol("checkmark.circle.fill", color: theme.ok, label: "正常")
        case .neutral: icon = Form.symbol("circle.dashed", label: "未验证或已关闭")
        case .problem: icon = Form.symbol("exclamationmark.triangle.fill", color: .systemOrange, label: "需要处理")
        }
        let control: NSView = item.fix.map { VPButton(title: $0.title, target: self, action: $0.action) } ?? Form.value(item.tail)
        return Form.row(symbol: icon, item.title, detail: item.detail, control: control)
    }

    @objc private func openModelPage() { selectPage(.model) }

    /// 麦克风：没问过 → 直接唤起系统授权弹窗；被拒过 → 系统不允许再弹，只能带用户去系统设置开。
    @objc private func healthMicRowTapped() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async { self?.invalidate(.home, .settings) }
            }
        case .denied, .restricted:
            settingsDelegate?.openMicrophoneSettings()
        default:
            break
        }
    }

    @objc private func healthAccessibilityRowTapped() {
        guard !AXIsProcessTrusted() else { return }
        settingsDelegate?.openAccessibilitySettings()
    }

    // MARK: - Page: Explore

    private func buildExplore(into stack: NSStackView) {
        stack.addArrangedSubview(makeExploreSection(
            .mouseHold, .dictate, title: "鼠标长按说话", summary: "在输入框里按住鼠标说话，松开后自动输入。",
            control: VPToggle(label: "鼠标长按说话", isOn: MouseHoldToTalkSettings.isEnabled,
                              target: self, action: #selector(mouseHoldToTalkChanged(_:))),
            rows: makeMouseHoldRows()))
        stack.addArrangedSubview(makeExploreSection(
            .ask, .ask, title: "随时问 AI", summary: "\(Self.askGesture)提问，答案显示在旁边。",
            control: VPToggle(label: "随时问 AI", isOn: MouseHoldToTalkSettings.isAskEnabled,
                              target: self, action: #selector(mouseHoldAskChanged(_:))),
            rows: [makeAskTriggerRow()]))
        stack.addArrangedSubview(makeExploreSection(
            .translation, .translate, title: "语音翻译", summary: "说中文，直接输入英文、日文等其他语言。",
            rows: makeTranslationRows()))
    }

    /// 一个用法一节：示意图 + 一句话 + 开关，下面是它的选项，最后是演示和分步说明。
    private func makeExploreSection(_ feature: WhatsNewGuide.Feature, _ art: GestureIllustration.Kind,
                                    title: String, summary: String, control: NSView? = nil, rows: [NSView] = []) -> NSView {
        let heading = Form.text(title, style: .title3, weight: .semibold)
        let intro = Form.row(symbol: GestureIllustration(art), content: Form.vstack([heading, Form.note(summary)], spacing: 4), control: control)
        let demo = VPButton(title: "看演示", target: self, action: #selector(exploreDemoTapped(_:)))
        let steps = VPButton(title: "使用方法", target: self, action: #selector(exploreStepsTapped(_:)))
        for button in [demo, steps] {
            button.tag = feature.rawValue
            button.setAccessibilityLabel("\(title)：\(button.title)")
        }
        let actions = Form.wide(Form.hstack([demo, steps, Form.spacer()]), vertical: 10)
        return Form.section(rows: [intro] + rows + [actions])
    }

    @objc private func exploreStepsTapped(_ sender: NSButton) {
        guard let feature = WhatsNewGuide.Feature(rawValue: sender.tag) else { return }
        Form.stepsPopover(Self.exploreSteps(feature)).show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    private static func exploreSteps(_ feature: WhatsNewGuide.Feature) -> [FormStep] {
        switch feature {
        case .mouseHold: return [
            FormStep(symbol: "cursorarrow.click", title: "按住输入框，开始说话", detail: "按到所设时长，看到录音浮窗后再说，松开就结束。"),
            FormStep(symbol: "lock", title: "向下拖，锁定录音", detail: "移到浮窗上也可以。绿光亮起后松手，可以继续说；点对勾完成，点叉取消。"),
            FormStep(symbol: "arrow.up.right", title: "向右上滑，翻译这一句", detail: "移回起点附近就恢复原来的输出。"),
            FormStep(symbol: "xmark.circle", title: "往其他方向拖远，取消", detail: "红光亮起后松手取消。锁定后，按住浮窗向外拖也能取消。"),
            FormStep(symbol: "info.circle", title: "微信和触控板", detail: "微信里只在聊天窗口底部输入区的左半边生效，会代替微信自带的按住说话。不建议在触控板上使用。"),
        ]
        case .ask: return [
            MouseHoldToTalkSettings.askKeySymbol.map {
                FormStep(symbol: "cursorarrow.click", title: "先按住 \($0)，再按住鼠标提问", detail: "松开鼠标后显示回答。在输入框里也能用；按钮、链接和视频上不会触发。")
            } ?? FormStep(symbol: "cursorarrow.click", title: "按住空白处提问", detail: "松开后显示回答。输入框、按钮和链接不会触发。"),
            FormStep(symbol: "bubble.left.and.bubble.right", title: "按住回答，继续追问", detail: "AI 会结合前面的对话回答。"),
            FormStep(symbol: "pin", title: "点图钉，固定回答", detail: "没有固定时，点别处会收起，指针移回来再展开。"),
            FormStep(symbol: "clock.arrow.circlepath", title: "在历史记录里回看", detail: "同一话题的多轮问答会合并显示。"),
            FormStep(symbol: "cpu", title: "用哪个模型回答", detail: "和「模型」页的文字整理用同一个；千问支持联网搜索。"),
        ]
        case .translation: return [
            FormStep(symbol: "globe", title: "固定输出一种语言", detail: "在「默认输出语言」里选好，录音浮窗上会显示这个语言。"),
            FormStep(symbol: "quote.opening", title: "用口令临时切换", detail: "在句首或句尾说「用英文」「翻译成日文」，只管这一句。口令和正文之间要停一下；「把文件翻译成日文」这类要求会照原话输入。"),
            FormStep(symbol: "arrow.up.right", title: "用鼠标手势", detail: "按住鼠标说话时向右上滑，只翻译这一句。"),
            FormStep(symbol: "sparkles", title: "需要开启文字整理", detail: "翻译由「模型」页的文字整理完成；失败时会提示，并保留原文。"),
        ]
        }
    }

    @objc private func exploreDemoTapped(_ sender: NSButton) {
        guard let feature = WhatsNewGuide.Feature(rawValue: sender.tag) else { return }
        presentGuide(feature: feature, finishTitle: "完成", onlyThisFeature: true)
    }

    // MARK: - Page: Settings

    private func buildSettings(into stack: NSStackView) {
        let appearance = VPSegmentedControl(labels: ["跟随系统", "浅色", "深色"], trackingMode: .selectOne,
                                            target: self, action: #selector(mainWindowAppearanceChanged(_:)))
        appearance.selectedSegment = Self.appearanceOptions.firstIndex(of: MainWindowAppearance.current) ?? 0
        appearance.setAccessibilityLabel("深浅色")
        stack.addArrangedSubview(Form.section("通用", rows: [
            Form.row("登录时启动", detail: "登录这台 Mac 后在后台打开 Typcho。", control:
                VPToggle(label: "登录时启动", isOn: LaunchAtLogin.isEnabled, target: self, action: #selector(launchAtLoginChanged(_:)))),
            Form.row("在程序坞中显示", detail: "关闭后仍可从菜单栏图标打开。", control:
                VPToggle(label: "在程序坞中显示", isOn: DockIcon.isShown, target: self, action: #selector(dockIconChanged(_:)))),
        ]))

        stack.addArrangedSubview(Form.section("外观", rows: [
            Form.row("深浅色", control: appearance),
            makeThemeRow(),
        ]))

        stack.addArrangedSubview(Form.section("快捷键", rows: [
            Form.row("录音快捷键", detail: "长按开始说话，松开结束。", control: makeHotkeyPicker()),
            Form.row("单击也能录音", detail: "短按一次开始，再短按一次结束；长按照常可用。", control:
                VPToggle(label: "单击也能录音", isOn: RecordingHotkeyBehavior.isTapToggleEnabled, target: self, action: #selector(tapToggleChanged(_:)))),
        ]))

        let microphone = Form.hstack([Form.value(MicrophoneManager.shared.displayName()),
                                      VPButton(title: "更改…", target: self, action: #selector(openMicrophonePicker))], spacing: 10)
        stack.addArrangedSubview(Form.section("录音", rows: [
            Form.row("麦克风", control: microphone),
            makeOverlayStyleRow(),
            Form.row("在浮窗上显示取消和完成按钮", detail: "下次录音时生效。", control:
                VPToggle(label: "在浮窗上显示取消和完成按钮", isOn: OverlayControlsMode.current == .buttons,
                         target: self, action: #selector(overlayControlsChanged(_:)))),
        ]))

        stack.addArrangedSubview(Form.section("鼠标", rows: [
            Form.row("长按说话、问 AI 和手势翻译", detail: "按住时长、目标语言等选项都在「探索」里。", control:
                VPButton(title: "打开探索", target: self, action: #selector(openExplore))),
        ]))

        stack.addArrangedSubview(Form.section("权限", rows: [
            makePermissionRow("麦克风", granted: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                              detail: "用来录音", action: #selector(openMicrophoneSettings)),
            makePermissionRow("辅助功能", granted: AXIsProcessTrusted(),
                              detail: "用来监听快捷键、把文字输入到光标处", action: #selector(openAccessibilitySettings)),
        ]))
    }

    /// 录音浮窗的配色
    private func makeOverlayStyleRow() -> NSView {
        makeTileRow("浮窗配色", accessory: VPButton(title: "预览", target: self, action: #selector(previewOverlayStyle)),
                    options: OverlayStyle.allCases, selected: .current,
                    tile: { ChoiceTile(title: $0.title, preview: OverlayStylePreview(style: $0)) }) {
            UserDefaults.standard.set($0.rawValue, forKey: OverlayStyle.userDefaultsKey)
        }
    }

    private func makeThemeRow() -> NSView {
        makeTileRow("主题", detail: "「默认」的强调色跟随系统设置。", options: ThemePalette.all, selected: AppTheme.current,
                    tile: { ChoiceTile(title: $0.title, preview: ThemePreview($0)) }, onSelect: AppTheme.select)
    }

    /// 直接画出样子，点哪张选哪张。
    private func makeTileRow<Option: Equatable>(_ title: String, detail: String? = nil, accessory: NSView? = nil,
                                                options: [Option], selected: Option,
                                                tile makeTile: (Option) -> ChoiceTile, onSelect: @escaping (Option) -> Void) -> NSView {
        let tiles = options.map(makeTile)
        let row = Form.hstack(tiles, spacing: 12)
        row.distribution = .fillEqually
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.radioGroup)
        row.setAccessibilityLabel(title)
        for (option, tile) in zip(options, tiles) {
            tile.setSelected(option == selected)
            tile.onSelect = { [weak tile, weak row] in
                onSelect(option)
                for case let other as ChoiceTile in row?.arrangedSubviews ?? [] { other.setSelected(other === tile) }
            }
        }
        let heading = Form.vstack([Form.text(title), detail.map { Form.note($0) }].compactMap { $0 }, spacing: 2)
        let header = Form.hstack([heading, Form.spacer(), accessory].compactMap { $0 })
        let column = Form.vstack([header, row], spacing: 10)
        for view in [header, row] { view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        return Form.wide(column, vertical: 10)
    }

    @objc private func previewOverlayStyle() { settingsDelegate?.previewRecordingStyle() }

    private static let appearanceOptions: [MainWindowAppearance] = [.system, .light, .dark]

    @objc private func dockIconChanged(_ sender: VPToggle) {
        DockIcon.setShown(sender.isOn)
        // 切激活策略时系统会把本 App 挪到后台，把设置窗拉回前台，别让用户以为窗口没了
        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.window?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func mainWindowAppearanceChanged(_ sender: NSSegmentedControl) {
        let option = Self.appearanceOptions[sender.selectedSegment]
        UserDefaults.standard.set(option.rawValue, forKey: MainWindowAppearance.userDefaultsKey)
        NotificationCenter.default.post(name: MainWindowAppearance.didChangeNotification, object: nil)   // 主窗口、问 AI 面板一起换
    }

    @objc private func overlayControlsChanged(_ sender: VPToggle) {
        let mode: OverlayControlsMode = sender.isOn ? .buttons : .classic
        UserDefaults.standard.set(mode.rawValue, forKey: OverlayControlsMode.userDefaultsKey)
    }

    private func asrProviderSelected(_ value: String) {
        let current = CloudASRTranscriber().currentVersion()
        switch value {
        case "bailian": config.save(values: ["bigasr_version": "bailian"])
        // 切回来时保留之前在这家选过的版本
        case "azure": config.save(value: current.provider == .azure ? current.rawValue : "azure_openai", forKey: "bigasr_version")
        default: config.save(values: ["bigasr_version": (current.provider == .volcano ? current : .turbo).rawValue])
        }
        invalidate(.model, .home)
    }

    private func asrProviderValue(_ provider: CloudASRTranscriber.ASRProvider) -> String {
        switch provider {
        case .volcano: return "volcano"
        case .bailian: return "bailian"
        case .azure: return "azure"
        }
    }

    private func makeRecognitionSection() -> NSView {
        let asr = CloudASRTranscriber()
        let provider = asr.currentVersion().provider
        let picker = VPDropdown(label: "语音识别服务商", items: [
            .init(value: "volcano", title: "火山引擎（豆包）"), .init(value: "bailian", title: "阿里云百炼"), .init(value: "azure", title: "Azure"),
        ], selectedValue: asrProviderValue(provider))
        picker.onSelect = { [weak self] in self?.asrProviderSelected($0) }

        var rows = [Form.field("服务商", control: picker)]
        let footer: String
        let link: (String, String)
        switch provider {
        case .volcano:
            let field = makeKeyField("bigasr_api_key", label: "豆包语音识别 API Key")
            bigASRAPIKeyField = field
            rows.append(Form.field("API Key", control: field))
            rows.append(makeChoiceRow("识别版本", key: "bigasr_version",
                                      choices: [("极速版（推荐）", "turbo"), ("标准版", "standard"), ("2.0", "v2")],
                                      current: asr.currentVersion().rawValue))
            footer = "三个版本速度接近，各送 20 小时免费额度（半年有效），用完可以换下一个。"
            link = ("获取 API Key", AppLinks.apiKeyGuideURL)
        case .bailian:
            let field = makeKeyField("dashscope_api_key", label: "DashScope API Key")
            dashscopeAPIKeyField = field
            rows.append(Form.field("DashScope API Key", control: field))
            footer = "只支持 5 分钟以内的录音，更长的内容请用火山引擎 2.0。送 10 小时免费额度（90 天有效），用完会自动扣费，建议在控制台开启「用完即停」。"
            link = ("获取 API Key", "https://bailian.console.aliyun.com/")
        case .azure:
            rows.append(makeChoiceRow("识别方式", key: "bigasr_version", choices: [
                ("GPT 文件转写", "azure_openai"), ("Speech Fast", "azure_speech"), ("MAI-Transcribe-2（预览）", "azure_mai"),
            ], current: asr.currentVersion().rawValue))
            footer = "录音直接发到你的 Azure 资源；缺少配置或调用失败时，不会改用其他服务商。"
            link = ("打开 Azure AI Foundry", "https://ai.azure.com/")
        }
        let test = makeTestRow("asr", configured: asr.isConfigured(), link: link, action: #selector(testRecognitionConnection))
        asrTestButton = test.button
        asrTestResultLabel = test.result
        return Form.section("语音识别", rows: rows + [test.row], footer: footer)
    }

    /// 左边写测试结果，右边是「获取密钥」和「测试连接」。
    private func makeTestRow(_ scope: String, configured: Bool, link: (title: String, url: String)?,
                             action: Selector) -> (row: NSView, button: VPButton, result: NSTextField) {
        let button = VPButton(title: "测试连接", target: self, action: action)
        let result = Form.note("")
        if configured, let record = connectionChecks.record(for: scope, fingerprint: connectionFingerprint(scope)) {
            setTestResult(result, ok: record.succeeded, text: connectionStatus(scope).description, announces: false)
        } else {
            result.stringValue = configured ? "还没有测试过连接" : "填好上面的信息后，测试一下连接"
        }
        let controls = [link.map { makeLinkButton(title: $0.title, urlString: $0.url) }, button].compactMap { $0 }
        return (Form.row(content: result, control: Form.hstack(controls, spacing: 14)), button, result)
    }

    private func makeKeyField(_ key: String, label: String) -> NSSecureTextField {
        let field = makeSecureField(config.string(forKey: key))
        field.placeholderString = "粘贴 API Key"
        field.delegate = self
        field.setAccessibilityLabel(label)
        return field
    }

    // MARK: - Page: Model

    private func buildModel(into stack: NSStackView) {
        // 输入框随页面重建；先清掉旧引用，保存时才不会把上一版页面里的旧内容写回去
        azureFields.removeAll()
        (bigASRAPIKeyField, dashscopeAPIKeyField, arkAPIKeyField, geminiAPIKeyField) = (nil, nil, nil, nil)
        (asrTestButton, polishTestButton, asrTestResultLabel, polishTestResultLabel) = (nil, nil, nil, nil)

        // 会员、试用中都不用填 Key，不催
        if !CloudASRTranscriber().isConfigured() && !LicenseManager.shared.hasActiveMembership() && !TrialManager.shared.isInTrial {
            stack.addArrangedSubview(Form.section(rows: [
                Form.row(symbol: Form.symbol("key", color: theme.accent), "填好 API Key 就能开始用",
                         detail: "不知道怎么选时，识别用火山引擎，整理用阿里云百炼。",
                         control: makeLinkButton(title: "查看图文教程", urlString: AppLinks.apiKeyGuideURL)),
            ]))
        }
        // 会员期间走哪条通道：选择权交给用户（有人为了隐私就是要用自己的 Key）
        if LicenseManager.shared.isMember, !LicenseManager.shared.isMemberExpired(), TrialManager.shared.isTrialAvailable {
            let on = HostedRoute.memberFirst
            stack.addArrangedSubview(Form.section(rows: [
                Form.row("优先使用会员服务",
                         detail: on ? "识别、整理和问 AI 都用会员服务，下面填的 Key 先留着不用。"
                                    : "优先用你自己的 Key，内容直接发给服务商；没填 Key 的项目才用会员服务。",
                         control: VPToggle(label: "优先使用会员服务", isOn: on, target: self, action: #selector(memberRouteChanged(_:)))),
            ]))
        }
        stack.addArrangedSubview(makeRecognitionSection())
        stack.addArrangedSubview(makePolishSection())
        makeAzureSections().forEach(stack.addArrangedSubview)
    }

    /// Azure 的连接信息由识别和整理共用，所以每个密钥只有一处可填；没有用到 Azure 时整块不显示。
    private func makeAzureSections() -> [NSView] {
        let version = CloudASRTranscriber().currentVersion()
        let polishes = polishProvider == "azure_openai"
        let transcribes = version == .azureOpenAI
        let speech = version == .azureSpeech || version == .azureMAI
        guard polishes || transcribes || speech else { return [] }
        let authMode = config.string(forKey: "azure_auth_mode") ?? "api_key"
        let usesKey = authMode == "api_key"
        var sections = [makeAzureLoginSection(authMode)]

        if polishes || transcribes {
            var rows = [makeAzureField("资源地址", key: "azure_openai_endpoint", placeholder: "https://资源名.openai.azure.com")]
            if usesKey { rows.append(makeAzureField("API Key", key: "azure_openai_api_key", placeholder: "粘贴 API Key", secret: true)) }
            if transcribes { rows.append(makeAzureField("转写部署", key: "azure_openai_transcription_deployment", placeholder: "gpt-transcribe 等转写模型的部署名称")) }
            sections.append(Form.section("Azure OpenAI", rows: rows))
        }
        if speech {
            var rows = [makeAzureField("资源地址", key: "azure_speech_endpoint", placeholder: "https://资源名.cognitiveservices.azure.com")]
            if usesKey { rows.append(makeAzureField("API Key", key: "azure_speech_api_key", placeholder: "粘贴 API Key", secret: true)) }
            sections.append(Form.section("Azure Speech", rows: rows))
        }

        var advanced: [NSView] = []
        if polishes {
            if listsAzureDeployments {
                advanced.append(makeAzureField("手动填写整理部署", key: "azure_openai_deployment", placeholder: "上面的列表里没有时填写"))
                advanced.append(makeAzureFamilyRow())
            }
            advanced.append(makeAzureField("问答部署", key: "azure_openai_ask_deployment", placeholder: "留空时和文字整理相同"))
            advanced.append(makeChoiceRow("问答模型类型", key: "azure_openai_ask_model_family",
                                          choices: [("和文字整理相同", ""), ("普通模型", "standard"), ("推理模型", "reasoning")]))
            let result = Form.note("问答不会联网搜索")
            azureAskTestResult = result
            advanced.append(Form.row(content: result, control: VPButton(title: "测试问答部署", target: self, action: #selector(testAzureAskConnection(_:)))))
        }
        if speech {
            advanced.append(makeAzureField("语言提示", key: "azure_speech_locale", placeholder: version == .azureMAI ? "中英混说留空，或填 zh" : "中英混说留空，或填 zh-CN"))
            if version == .azureMAI {
                advanced.append(makeChoiceRow("MAI 转写风格", key: "azure_speech_style",
                                              choices: [("逐字保留（推荐）", "verbatim"), ("清理口头语（预览）", "clean")],
                                              detail: "口头语由文字整理清理。"))
            }
        }
        if version.azureKind?.backup != nil {
            let failover = VPToggle(label: "识别失败时自动换备用", isOn: config.bool(forKey: "azure_asr_failover_enabled", defaultValue: true),
                                    target: self, action: #selector(azureFailoverChanged(_:)))
            advanced.append(Form.row("识别失败时自动换备用", detail: "MAI 和 Speech Fast 互为备用。可能多等一会儿、多用一些额度，历史记录会写明实际用的模型。", control: failover))
            advanced.append(Form.row("备用识别", control: VPButton(title: "测试备用识别", target: self, action: #selector(testAzureBackupConnection(_:)))))
        }
        if !advanced.isEmpty {
            let row = DisclosureRow("高级选项", expanded: azureAdvancedExpanded, content: Form.rows(advanced, leadingSeparator: true)) { [weak self] in
                self?.azureAdvancedExpanded = $0
            }
            sections.append(Form.section(rows: [row], footer: "测试连接会发送一小段测试文字或静音，产生少量用量。"))
        }
        return sections
    }

    private func makeAzureLoginSection(_ authMode: String) -> NSView {
        var rows = [makeChoiceRow("登录方式", key: "azure_auth_mode", choices: [
            ("API Key", "api_key"), ("本机 az 登录", "azure_cli"), ("App Registration", "entra_device"),
        ], defaultValue: "api_key")]
        var footer = "密钥只存在这台 Mac 的钥匙串里，修改后自动保存。"
        if authMode == "azure_cli" {
            rows.append(makeAzureLoginRow())
            // A typed tenant still wins over the login above, so keep it visible while it is set.
            if config.string(forKey: "azure_tenant_id") != nil {
                rows.append(makeAzureField("租户 ID", key: "azure_tenant_id", placeholder: "清空后使用上面选择的登录", detail: "手动指定，优先于上面的登录。"))
            }
            footer = "先在终端运行 az login。第一次成功后会记住这个登录，之后在终端切换租户或订阅都不影响听写。账号需要有 Cognitive Services OpenAI User 或 Speech User 角色，资源地址要用自定义子域名。"
        } else if authMode == "entra_device" {
            rows.append(makeAzureField("租户 ID", key: "azure_tenant_id", placeholder: "租户 ID 或域名"))
            rows.append(makeAzureField("客户端 ID", key: "azure_client_id", placeholder: "应用程序（客户端）ID"))
            let signedIn = EntraDeviceCodeTokenProvider.shared(config: config).isSignedIn
            let status = Form.note(signedIn ? "已登录" : "还没有登录")
            azureEntraStatus = status
            var buttons = [VPButton(title: signedIn ? "重新登录" : "登录 Microsoft", target: self, action: #selector(signInEntra(_:)))]
            if signedIn { buttons.insert(VPButton(title: "退出登录", target: self, action: #selector(signOutEntra(_:))), at: 0) }
            rows.append(Form.row(content: status, control: Form.hstack(buttons)))
            footer = "应用注册里要打开「允许公共客户端流」。账号需要有 Cognitive Services OpenAI User 或 Speech User 角色，资源地址要用自定义子域名。登录信息只存在这台 Mac 的钥匙串里。"
        }
        return Form.section("Azure 登录", rows: rows, footer: footer)
    }

    @objc private func azureFailoverChanged(_ sender: VPToggle) {
        config.save(value: sender.isOn ? "true" : "false", forKey: "azure_asr_failover_enabled")
    }

    private func makeAzureField(_ title: String, key: String, placeholder: String, secret: Bool = false, detail: String? = nil) -> NSView {
        let field: NSTextField = secret ? makeSecureField(config.string(forKey: key)) : makeTextField(config.string(forKey: key))
        field.identifier = NSUserInterfaceItemIdentifier("azure:" + key)
        field.placeholderString = placeholder
        field.delegate = self
        field.setAccessibilityLabel(title)
        azureFields[key] = field
        return Form.field(title, detail: detail, control: field)
    }

    private func makeAzureFamilyRow() -> NSView {
        makeChoiceRow("模型类型", key: "azure_openai_model_family",
                      choices: [("普通模型（如 GPT-4.1-mini）", "standard"), ("推理模型（如 GPT-5 系列）", "reasoning")], defaultValue: "standard")
    }

    /// 一行选择题：选中后写进配置。choices 是（显示文字，配置值）。
    private func makeChoiceRow(_ title: String, key: String, choices: [(String, String)], defaultValue: String = "",
                               current: String? = nil, detail: String? = nil) -> NSView {
        Form.field(title, detail: detail, control: makeChoice(title, key: key, choices: choices, current: current ?? config.string(forKey: key) ?? defaultValue))
    }

    private func makeChoice(_ title: String, key: String, choices: [(String, String)], current: String) -> VPDropdown {
        let popup = VPDropdown(label: title, items: choices.map { .init(value: $0.1, title: $0.0) }, selectedValue: current)
        popup.onSelect = { [weak self] in self?.modelChoiceChanged(key, $0) }
        return popup
    }

    /// The accounts and tenants already signed in to `az`; nothing is requested from Azure to list them.
    private func makeAzureLoginRow() -> NSView {
        let key = "azure_cli_subscription"
        func choices(_ accounts: [AzureCLIAccount]?) -> [(String, String)] {
            var items = [("自动（成功后记住）", "")]
            items += (accounts ?? []).map { ($0.title + ($0.isCurrent ? "（az 当前登录）" : ""), $0.subscription) }
            if let saved = config.string(forKey: key), !items.contains(where: { $0.1 == saved }) {
                items.append((accounts == nil ? "已记住的登录（正在读取名称…）" : "已记住的登录（本机 az 中未找到）", saved))
            }
            return items
        }
        let selected = config.string(forKey: key)
        let popup = makeChoice("使用的登录", key: key, choices: choices(azureCLIAccounts), current: selected ?? "")
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak popup] in
            let accounts = AzureCLIAccount.list(selected: selected)
            DispatchQueue.main.async {
                guard let self, let popup else { return }
                self.azureCLIAccounts = accounts
                popup.setItems(choices(accounts).map { .init(value: $0.1, title: $0.0) }, selectedValue: self.config.string(forKey: key) ?? "")
            }
        }
        return Form.field("使用的登录", control: popup)
    }

    /// 列出部署要用 az 登录；其他登录方式只能手动填写部署名。
    private var listsAzureDeployments: Bool {
        config.string(forKey: "azure_auth_mode") == "azure_cli" && config.string(forKey: "azure_openai_endpoint") != nil
    }

    /// 直接从当前 Azure 资源里选部署。只读列表，不发送文字，也不产生用量。
    private func makeAzureDeploymentRow() -> NSView {
        let popup = makeChoice("模型部署", key: "azure_openai_deployment", choices: azureDeploymentChoices(),
                               current: config.string(forKey: "azure_openai_deployment") ?? "")
        azureDeploymentControl = popup
        loadAzureDeployments()
        return Form.field("模型部署", control: popup)
    }

    private var azureDeploymentsKey: String {
        [config.string(forKey: "azure_openai_endpoint") ?? "", config.string(forKey: "azure_cli_subscription") ?? ""].joined(separator: "|")
    }

    private func azureDeploymentChoices() -> [(String, String)] {
        let current = config.string(forKey: "azure_openai_deployment") ?? ""
        let shown = current.isEmpty ? "尚未选择" : current
        guard let loaded = azureDeployments, loaded.key == azureDeploymentsKey else { return [(shown + "（正在读取其他部署…）", current)] }
        guard let list = loaded.list else { return [(shown + "（没读到列表，可在「高级选项」里填写）", current)] }
        let choices = list.map { ($0.title, $0.name) }
        return choices.contains { $0.1 == current } ? choices : [(shown + (current.isEmpty ? "" : "（不在列表中）"), current)] + choices
    }

    private func loadAzureDeployments() {
        let key = azureDeploymentsKey
        guard azureDeployments?.key != key || azureDeployments?.list == nil, azureDeploymentsLoading != key else { return }
        azureDeploymentsLoading = key
        let config = self.config
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let list = AzureTextDeployment.list(config: config)
            DispatchQueue.main.async {
                guard let self, self.azureDeploymentsLoading == key else { return }
                self.azureDeploymentsLoading = nil
                self.azureDeployments = (key, list)
                guard let control = self.azureDeploymentControl, self.azureDeploymentsKey == key else { return }
                control.setItems(self.azureDeploymentChoices().map { .init(value: $0.1, title: $0.0) },
                                 selectedValue: self.config.string(forKey: "azure_openai_deployment") ?? "")
            }
        }
    }

    private func modelChoiceChanged(_ key: String, _ value: String) {
        config.save(value: value, forKey: key)
        if key == "azure_cli_subscription" {
            // Choosing a login replaces a typed tenant, and earlier probes used another identity.
            if config.string(forKey: "azure_tenant_id") != nil {
                azureFields["azure_tenant_id"]?.stringValue = ""
                config.save(value: "", forKey: "azure_tenant_id")
            }
            connectionChecks.reset()
        }
        if key == "azure_openai_deployment" {
            // 「高级选项」里的文本框会在失焦时写回配置，先同步；模型类型决定请求参数，跟着部署走。
            azureFields[key]?.stringValue = value
            if let picked = azureDeployments?.list?.first(where: { $0.name == value }) {
                config.save(value: picked.family, forKey: "azure_openai_model_family")
            }
        }
        invalidate(.home)
        // 其余选项不影响页面上有哪些行，也不影响已测试的连接，页面保持原样
        if key != PolishStyle.configKey && key != "azure_openai_ask_model_family" { invalidate(.model) }
    }

    @objc private func signInEntra(_ sender: NSButton) {
        _ = persistAzureFields()
        let provider = EntraDeviceCodeTokenProvider.shared(config: config)
        sender.isEnabled = false
        azureEntraStatus?.stringValue = "正在获取登录码…"
        provider.signIn(onCode: { [weak self] code in
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code.userCode, forType: .string)
                self?.azureEntraStatus?.stringValue = "登录码 \(code.userCode) 已复制，请在打开的网页中粘贴并完成登录"
                NSWorkspace.shared.open(code.verificationURL)
            }
        }) { [weak self, weak sender] result in
            DispatchQueue.main.async {
                guard let self else { return }
                sender?.isEnabled = true
                switch result {
                case .success: self.invalidate(.model)
                case .failure(let error): self.setTestResult(self.azureEntraStatus, ok: false, text: error.localizedDescription)
                }
            }
        }
    }

    @objc private func signOutEntra(_ sender: NSButton) {
        EntraDeviceCodeTokenProvider.shared(config: config).signOut()
        invalidate(.model)
    }

    @objc private func testAzureBackupConnection(_ sender: NSButton) {
        guard persistAzureFields(), let kind = CloudASRTranscriber().currentVersion().azureKind?.backup else { return }
        let token = connectionChecks.begin(scope: "asrBackup", fingerprint: connectionFingerprint("asrBackup"))
        sender.isEnabled = false
        sender.title = "正在测试 \(kind.displayName)…"
        AzureFileTranscriber(kind: kind, styleOverride: "verbatim").transcribe(samples: [Float](repeating: 0, count: 4800)) { [weak self, weak sender] result in
            DispatchQueue.main.async {
                guard let self, let sender else { return }
                sender.isEnabled = true
                let succeeded: Bool
                if case .success = result { succeeded = true } else { succeeded = false }
                guard self.connectionChecks.complete(token, currentFingerprint: self.connectionFingerprint("asrBackup"), succeeded: succeeded) else {
                    sender.title = "测试备用识别"; return
                }
                sender.title = succeeded ? "\(kind.displayName) 连接成功" : "重新测试"
                if case .failure(let error) = result { self.presentHistoryActionResult(success: false, message: error.localizedDescription) }
            }
        }
    }

    private func persistAzureFields() -> Bool {
        var success = true
        for (key, field) in azureFields {
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.hasSuffix("_api_key") { success = config.saveSecret(value, forKey: key) && success }
            else { config.save(value: value, forKey: key) }
        }
        return success
    }

    @objc private func testAzureAskConnection(_ sender: NSButton) {
        guard persistAzureFields() else {
            setTestResult(azureAskTestResult, ok: false, text: "API Key 没有保存成功，请重试")
            return
        }
        let check = connectionChecks.begin(scope: "ask", fingerprint: connectionFingerprint("ask"))
        sender.isEnabled = false
        azureAskTestResult?.stringValue = "测试中…"
        AzureTextGenerator(config: config).generate(task: .answer, messages: [["role": "user", "content": "请仅回答 OK"]], onPartial: nil) { [weak self, weak sender] result in
            DispatchQueue.main.async {
                guard let self else { return }
                sender?.isEnabled = true
                let succeeded: Bool
                if case .success = result { succeeded = true } else { succeeded = false }
                guard self.completeConnectionCheck(check, scope: "ask", succeeded: succeeded, label: self.azureAskTestResult) else { return }
                switch result {
                case .success: self.setTestResult(self.azureAskTestResult, ok: true, text: "问答部署连接成功")
                case .failure(let error): self.setTestResult(self.azureAskTestResult, ok: false, text: Self.shortError(error))
                }
            }
        }
    }

    @objc private func memberRouteChanged(_ sender: VPToggle) {
        config.save(bool: sender.isOn, forKey: HostedRoute.memberFirstConfigKey)
        invalidate(.model, .home)
    }

    private var polishProvider: String { config.string(forKey: "polish_provider") ?? "qwen" }

    private func makePolishSection() -> NSView {
        let provider = polishProvider
        // 豆包只给已经在用的人保留
        let picker = VPDropdown(label: "文字整理服务商", items: [.init(value: "qwen", title: "阿里云百炼（推荐）")]
            + (provider == "doubao" ? [.init(value: "doubao", title: "豆包")] : [])
            + [.init(value: "azure_openai", title: "Azure OpenAI"), .init(value: GeminiModel.provider, title: "Google Gemini"),
               .init(value: "none", title: "不整理")], selectedValue: provider)
        picker.onSelect = { [weak self] value in
            self?.config.save(value: value, forKey: "polish_provider")
            self?.invalidate(.model, .home)
        }

        var rows = [Form.field("服务商", control: picker)]
        var footer = "去掉口头语、改正口误、自动分段，保留你的说法。翻译和问 AI 也用这个模型。"
        var link: (title: String, url: String)?
        switch provider {
        case "none":
            return Form.section("文字整理", rows: rows, footer: "直接输出识别原文，不去口头语，也不能翻译。")
        case "azure_openai":
            if listsAzureDeployments {
                rows.append(makeAzureDeploymentRow())
            } else {
                rows.append(makeAzureField("部署名称", key: "azure_openai_deployment", placeholder: "Azure 里实际创建的名称"))
                rows.append(makeAzureFamilyRow())
            }
            if config.string(forKey: "azure_openai_model_family") == "reasoning" {
                rows.append(makeChoiceRow("思考强度", key: "azure_openai_polish_reasoning_effort",
                                          choices: [("不额外思考（推荐）", ""), ("低，稍慢", "low"), ("中，更慢", "medium")]))
            }
            link = ("打开 Azure AI Foundry", "https://ai.azure.com/")
        case GeminiModel.provider:
            let field = makeKeyField("gemini_api_key", label: "Gemini API Key")
            geminiAPIKeyField = field
            rows.append(Form.field("API Key", control: field))
            let current = GeminiModel.current(config)
            let models = GeminiModel.presets + (GeminiModel.presets.contains(current) ? [] : [current])
            rows.append(makeChoiceRow("模型", key: GeminiModel.configKey, choices: models.map { ($0.title, $0.id) }, defaultValue: current.id))
            footer += "识别出的文字会直接发给 Google；按它的说明，免费额度内的内容可能用于改进产品，付费额度不会。"
            link = ("获取 API Key", "https://aistudio.google.com/apikey")
        case "doubao":
            let field = makeKeyField("ark_api_key", label: "豆包大模型 API Key")
            arkAPIKeyField = field
            rows.append(Form.field("API Key", control: field))
            let saved = config.string(forKey: "doubao_polish_model") ?? ""
            let current = saved.isEmpty ? polishModelDefault(forKey: "doubao_polish_model") : saved
            var models = [("质量更好（doubao-seed-2-0-pro）", "doubao-seed-2-0-pro-260215"), ("速度更快（doubao-seed-1-6-flash）", "doubao-seed-1-6-flash-250828")]
            if !models.contains(where: { $0.1 == current }) { models.append(("自定义：\(current)", current)) }
            rows.append(makeChoiceRow("模型", key: "doubao_polish_model", choices: models, current: current))
            footer += "豆包的整理效果一般，建议换成阿里云百炼。"
            link = ("获取 API Key", "https://console.volcengine.com/ark")
        default:
            if CloudASRTranscriber().currentVersion().provider == .bailian {
                rows.append(Form.row("DashScope API Key", control: Form.value("和语音识别共用同一个")))
            } else {
                let field = makeKeyField("dashscope_api_key", label: "DashScope API Key")
                dashscopeAPIKeyField = field
                rows.append(Form.field("DashScope API Key", control: field))
            }
            rows.append(makeQwenModelRow())
            footer += "自动模式会在某个模型的免费额度用完后换下一个；每个模型送 100 万 Token，建议在控制台开启「用完即停」。"
            link = ("获取 API Key", "https://bailian.console.aliyun.com/")
        }
        rows.append(makeChoiceRow("整理力度", key: PolishStyle.configKey,
                                  choices: [("标准（推荐）", PolishStyle.standard.rawValue), ("精简，较少分段和编号", PolishStyle.concise.rawValue)],
                                  defaultValue: PolishStyle.standard.rawValue))
        let test = makeTestRow("polish", configured: isPolishConfigured(), link: link, action: #selector(testPolishConnection))
        polishTestButton = test.button
        polishTestResultLabel = test.result
        return Form.section("文字整理", rows: rows + [test.row], footer: footer)
    }

    /// Selected identity: 03 Flow Ribbon, generated on Azure OpenAI and chosen by the user.
    private func makeTypchoMark(box: CGFloat, corner: CGFloat, boxColor: NSColor, waveColor: NSColor) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = corner
        view.layer?.cornerCurve = .continuous
        view.layer?.setAppearanceBackground(boxColor)
        view.translatesAutoresizingMaskIntoConstraints = false
        let initial = NSImageView()
        initial.image = NSImage(named: "TypchoMark")
        initial.imageScaling = .scaleProportionallyUpOrDown
        initial.translatesAutoresizingMaskIntoConstraints = false
        initial.setAccessibilityLabel("Typcho")
        view.layer?.masksToBounds = true
        view.addSubview(initial)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: box),
            view.heightAnchor.constraint(equalToConstant: box),
            initial.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            initial.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            initial.topAnchor.constraint(equalTo: view.topAnchor),
            initial.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        return view
    }

    /// 打开网页的按钮：链接色文字加外链箭头。
    private func makeLinkButton(title: String, urlString: String) -> NSButton {
        let button = NSButton(title: title, target: self, action: #selector(openLink(_:)))
        button.isBordered = false
        button.contentTintColor = .linkColor
        button.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)
        button.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        button.imagePosition = .imageTrailing
        button.toolTip = "在浏览器中打开"
        button.identifier = NSUserInterfaceItemIdentifier(urlString)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    @objc private func openLink(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let url = URL(string: raw) else { return }
        NSWorkspace.shared.open(url)
    }

    /// 润色模型默认值（留空时回落）。
    private func polishModelDefault(forKey key: String) -> String {
        switch key {
        case "qwen_polish_model": return PolishModelRouter.autoValue
        case "doubao_polish_model": return "doubao-seed-2-0-pro-260215"
        default: return ""
        }
    }

    /// 千问润色模型下拉选项：value → 展示名。顺序即下拉框顺序。
    private var qwenPolishModelOptions: [(value: String, title: String)] {
        [(PolishModelRouter.autoValue, "自动 · 质量优先（推荐）"),
         (PolishModelRouter.autoSpeedValue, "自动 · 速度优先"),
         ("qwen3.8-max", "qwen3.8-max · 质量最好"),
         ("qwen3.7-max", "qwen3.7-max · 质量好"),
         ("qwen3.7-flash", "qwen3.7-flash · 快，付费最便宜"),
         ("qwen3.7-plus", "qwen3.7-plus · 均衡"),
         ("qwen3.6-flash", "qwen3.6-flash · 最快")]
    }

    /// 「模型」行（千问专用）：首项「自动选择」。
    /// 额度冷却中的模型加「当前不可用」标记（标记来自请求层捕捉到的 403）。
    private func makeQwenModelRow() -> NSView {
        let saved = config.string(forKey: "qwen_polish_model") ?? ""
        let current = saved.isEmpty ? polishModelDefault(forKey: "qwen_polish_model") : saved
        // 先别给用户太多选择，这三档隐藏；正选着的仍显示
        let hiddenModels: Set<String> = ["qwen3.8-max", "qwen3.7-max", "qwen3.6-flash"]
        var options = qwenPolishModelOptions.filter { !hiddenModels.contains($0.value) || $0.value == current }
        if !options.contains(where: { $0.value == current }) { options.append((current, "自定义：\(current)")) }
        let popup = VPDropdown(label: "整理模型", items: options.map { option in
            let exhausted = !PolishModelRouter.isAuto(option.value) && PolishModelRouter.isExhausted(option.value)
            return VPDropdown.Item(value: option.value, title: exhausted ? option.title + "（当前不可用）" : option.title, warn: exhausted)
        }, selectedValue: current)
        popup.onSelect = { [weak self] in self?.modelChoiceChanged("qwen_polish_model", $0) }
        return Form.field("模型", detail: qwenModelStatus(current), control: popup)
    }

    /// 自动模式写出现在用的是哪个；手动选的模型不可用时写怎么办。
    private func qwenModelStatus(_ current: String) -> String? {
        if PolishModelRouter.isAuto(current) {
            guard let inUse = PolishModelRouter.candidates(for: current).first else { return nil }
            let skipped = PolishModelRouter.qualityChain.filter { PolishModelRouter.isExhausted($0) }.count
            return "现在用 \(inUse)" + (skipped > 0 ? "，已跳过 \(skipped) 个不可用的模型" : "")
        }
        guard PolishModelRouter.isExhausted(current) else { return nil }
        // 403 既可能是免费额度用完，也可能是这把 Key 没开通该模型——两种都得换模型
        return "这个模型现在用不了：免费额度用完，或这个 Key 没有开通它。请改用「自动」。"
    }

    /// 学到了什么要看得见，否则无从判断自动学习有没有在工作。
    private func autoLearnSummary(habits: [String]) -> String {
        let json = config.loadConfig()
        let entries = (json["term_corrections"] as? [[String: Any]] ?? []).filter { $0["source"] as? String == "auto" }
        let rules = entries.filter { ($0["variants"] as? [String])?.isEmpty == false }.count
        let pending = (json["term_correction_learning_candidates"] as? [[String: Any]])?.count ?? 0
        var parts: [String] = []
        if entries.count > rules { parts.append("\(entries.count - rules) 个易错词") }
        if rules > 0 { parts.append("\(rules) 条改字规则") }
        if pending > 0 { parts.append("\(pending) 处修改出现过一次，再改一次就固定替换") }
        parts += habits
        return parts.isEmpty ? "还没有。在输入框或历史记录里改过结果后，会显示在这里。" : parts.joined(separator: "；")
    }

    @objc private func clearEditHabits(_ sender: NSButton) {
        EditHabits().save()
        invalidate(.vocabulary)
    }

    private func makeMouseHoldRows() -> [NSView] {
        let delay = VPDropdown(label: "按住多久开始录音", items: MouseHoldPreferences.delayOptions.map {
            VPDropdown.Item(value: String($0), title: $0 == 1 ? "1 秒（推荐）" : String(format: "%g 秒", $0))
        }, selectedValue: String(MouseHoldPreferences.holdDelay(config: config)))
        delay.onSelect = { [config] in config.save(value: $0, forKey: MouseHoldPreferences.delayKey) }

        let translates = config.bool(forKey: MouseHoldPreferences.translationEnabledKey, defaultValue: true)
        let language = VPDropdown(label: "右上滑翻译成", items: OutputLanguage.configured(config: config).map {
            VPDropdown.Item(value: $0.id, title: $0.name)
        }, selectedValue: MouseHoldPreferences.translationLanguage(config: config).id)
        language.isEnabled = translates
        language.onSelect = { [config] in config.save(value: $0, forKey: MouseHoldPreferences.translationLanguageKey) }
        mouseTranslationLanguagePopup = language
        let toggle = VPToggle(label: "向右上滑，翻译这一句", isOn: translates, target: self, action: #selector(mouseTranslationEnabledChanged(_:)))
        return [
            Form.row("按住多久开始录音", detail: "问 AI 也用这个时间。", control: delay),
            Form.row("向右上滑，翻译这一句", detail: "只管这一次，不改默认输出语言。", control: Form.hstack([language, toggle], spacing: 12)),
        ]
    }

    /// 句子里怎么称呼问 AI 的手势
    private static var askGesture: String {
        MouseHoldToTalkSettings.askKeySymbol.map { "按住 \($0) 再按住鼠标" } ?? "按住空白处"
    }

    private func makeAskTriggerRow() -> NSView {
        let trigger = MouseHoldPreferences.askTrigger(config: config)
        let popup = VPDropdown(label: "怎样触发问 AI", items: [
            VPDropdown.Item(value: MouseHoldAskTrigger.modifier.rawValue, title: "\(MouseHoldToTalkSettings.askModifier.symbol) + 按住鼠标（推荐）"),
            VPDropdown.Item(value: MouseHoldAskTrigger.blank.rawValue, title: "按住空白处"),
        ], selectedValue: trigger.rawValue)
        popup.onSelect = { [weak self] in
            self?.config.save(value: $0, forKey: MouseHoldPreferences.askTriggerKey)
            self?.invalidate(.explore, .home)
        }
        return Form.row("怎样触发", detail: trigger == .modifier
            ? "不会和「鼠标长按说话」混淆，在输入框里也能提问。"
            : "少数 App 的输入框认不出来，在那里说的话会被当成提问。", control: popup)
    }

    private func makeTranslationRows() -> [NSView] {
        let popup = VPDropdown(label: "默认输出语言", items: [], selectedValue: "")
        popup.onSelect = { [config] in config.save(value: $0, forKey: OutputLanguage.defaultConfigKey) }
        defaultLanguagePopup = popup
        refreshDefaultLanguagePopup()
        let command = VPToggle(label: "语音口令", isOn: config.bool(forKey: OutputLanguage.commandEnabledConfigKey, defaultValue: true),
                               target: self, action: #selector(outputLanguageCommandEnabledChanged(_:)))
        return [
            Form.row("默认输出语言", detail: "不管说什么语言，都按这个语言输入。", control: popup),
            Form.row("语音口令", detail: "说完停一下，再说「用英文」，只切换这一句。", control: command),
            DisclosureRow("可用的语言和口令", expanded: outputLanguageAdvancedExpanded, content: makeOutputLanguageEditor()) { [weak self] in
                self?.outputLanguageAdvancedExpanded = $0
            },
        ]
    }

    /// 在状态栏菜单里改了输出语言
    func outputLanguageDidChange() { refreshDefaultLanguagePopup() }

    private func refreshDefaultLanguagePopup() {
        let items = [VPDropdown.Item(value: "", title: "跟随说话语言")]
            + OutputLanguage.configured().filter(\.enabled).map { VPDropdown.Item(value: $0.id, title: $0.name) }
        defaultLanguagePopup?.setItems(items, selectedValue: config.string(forKey: OutputLanguage.defaultConfigKey) ?? "")
    }

    @objc private func mouseTranslationEnabledChanged(_ sender: VPToggle) {
        config.save(bool: sender.isOn, forKey: MouseHoldPreferences.translationEnabledKey)
        mouseTranslationLanguagePopup?.isEnabled = sender.isOn
    }

    // MARK: 输出语言

    /// 每种语言一行：名称、触发它的口令、开关；自己加的语言可以移除。
    private func makeOutputLanguageEditor() -> NSView {
        outputLanguagePhraseFields = [:]
        func line(_ name: NSView, _ rest: [NSView]) -> NSView {
            name.widthAnchor.constraint(equalToConstant: 88).isActive = true
            return Form.wide(Form.hstack([name] + rest, spacing: 10), vertical: 7)
        }
        var rows = OutputLanguage.configured().map { language -> NSView in
            let field = makeTextField(language.phrases.joined(separator: "，"))
            field.placeholderString = "口令，用逗号分隔"
            field.identifier = NSUserInterfaceItemIdentifier("olang:" + language.id)
            field.delegate = self
            field.setAccessibilityLabel("\(language.name)的口令")
            outputLanguagePhraseFields[language.id] = field
            let toggle = VPToggle(label: language.name, isOn: language.enabled, target: self, action: #selector(outputLanguageToggled(_:)))
            toggle.identifier = NSUserInterfaceItemIdentifier(language.id)
            var controls: [NSView] = [field]
            if !language.isBuiltin {
                let remove = SymbolButton("minus.circle", label: "移除\(language.name)", target: self, action: #selector(outputLanguageRemoveTapped(_:)))
                remove.identifier = NSUserInterfaceItemIdentifier(language.id)
                controls.append(remove)
            }
            return line(NSTextField(labelWithString: language.name), controls + [toggle])
        }
        let name = makeTextField("")
        name.placeholderString = "如 泰语"
        name.setAccessibilityLabel("要添加的语言")
        let phrases = makeTextField("")
        phrases.placeholderString = "口令，不填就用「用泰语」「翻译成泰语」"
        phrases.setAccessibilityLabel("要添加的语言的口令")
        outputLanguageAddNameField = name
        outputLanguageAddPhrasesField = phrases
        rows.append(line(name, [phrases, VPButton(title: "添加", target: self, action: #selector(outputLanguageAddTapped))]))
        return Form.rows(rows, leadingSeparator: true)
    }

    @objc private func outputLanguageCommandEnabledChanged(_ sender: VPToggle) {
        config.save(bool: sender.isOn, forKey: OutputLanguage.commandEnabledConfigKey)
    }

    @objc private func outputLanguageToggled(_ sender: VPToggle) {
        guard let id = sender.identifier?.rawValue else { return }
        var list = OutputLanguage.configured()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].enabled = sender.isOn
        OutputLanguage.save(list)
        // 默认语言被关掉了 → 回到跟随
        if !sender.isOn, config.string(forKey: OutputLanguage.defaultConfigKey) == id {
            config.save(value: "", forKey: OutputLanguage.defaultConfigKey)
        }
        refreshDefaultLanguagePopup()
    }

    private func saveOutputLanguagePhrases(id: String, text: String) {
        var list = OutputLanguage.configured()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        let phrases = OutputLanguage.parsePhrases(text)
        guard phrases != list[index].phrases else { return }
        list[index].phrases = phrases
        OutputLanguage.save(list)
    }

    @objc private func outputLanguageRemoveTapped(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        var list = OutputLanguage.configured()
        list.removeAll { $0.id == id }
        OutputLanguage.save(list)
        if config.string(forKey: OutputLanguage.defaultConfigKey) == id {
            config.save(value: "", forKey: OutputLanguage.defaultConfigKey)
        }
        invalidate(.explore)
    }

    @objc private func outputLanguageAddTapped() {
        let name = (outputLanguageAddNameField?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        var phrases = OutputLanguage.parsePhrases(outputLanguageAddPhrasesField?.stringValue ?? "")
        if phrases.isEmpty { phrases = ["用\(name)", "翻译成\(name)", "翻成\(name)", "\(name)输出"] }
        var list = OutputLanguage.configured()
        list.append(OutputLanguage.makeCustom(name: name, phrases: phrases))
        OutputLanguage.save(list)
        invalidate(.explore)
    }

    @objc private func openMicrophonePicker() {
        guard let host = window else { return }
        let picker = MicrophonePickerSheet()
        activeMicrophonePicker = picker
        picker.present(over: host) { [weak self] in
            self?.invalidate(.settings)
            self?.activeMicrophonePicker = nil
        }
    }

    private func makePermissionRow(_ title: String, granted: Bool, detail: String, action: Selector) -> NSView {
        let icon = granted ? Form.symbol("checkmark.circle.fill", color: theme.ok, label: "已允许")
            : Form.symbol("exclamationmark.triangle.fill", color: .systemOrange, label: "未允许")
        return Form.row(symbol: icon, title, detail: (granted ? "已允许 · " : "未允许 · ") + detail,
                        control: VPButton(title: "打开系统设置…", target: self, action: action))
    }

    /// Persist the model-tab field values to the local config file.
    /// Drops zhipu_api_key entirely; leaves any existing stored value for that key untouched.
    @discardableResult
    private func persistModelFields() -> Bool {
        // 各家 API Key 直接走 saveSecret（写钥匙串 + 校验）；field 为 nil 时不动，避免清空已存的 key。
        // 空字符串 = 删除该 key；saveSecret 失败（钥匙串写不进）则提示重试，不静默成功。
        var secretOK = true
        if let f = bigASRAPIKeyField {
            secretOK = config.saveSecret(f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "bigasr_api_key") && secretOK
        }
        if let f = arkAPIKeyField {
            secretOK = config.saveSecret(f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "ark_api_key") && secretOK
        }
        if let f = geminiAPIKeyField {
            secretOK = config.saveSecret(f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "gemini_api_key") && secretOK
        }
        // 识别（百炼）和整理（千问）共用同一个 DashScope Key，页面上只会有一个输入框
        if let f = dashscopeAPIKeyField {
            secretOK = config.saveSecret(f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "dashscope_api_key") && secretOK
        }
        secretOK = persistAzureFields() && secretOK
        if !secretOK {
            presentHistoryActionResult(success: false, message: "API Key 保存到钥匙串失败，请重试")
        }
        // 首页的状态依赖这些配置
        invalidate(.home)
        return secretOK
    }

    @objc private func testRecognitionConnection() {
        guard persistModelFields() else { return }
        let check = connectionChecks.begin(scope: "asr", fingerprint: connectionFingerprint("asr"))
        asrTestButton?.isEnabled = false
        asrTestResultLabel?.textColor = theme.text3
        asrTestResultLabel?.stringValue = "测试中…"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let silence = [Float](repeating: 0, count: 4800) // ~0.3s @16k
            CloudASRTranscriber(automaticAzureRecovery: false).transcribe(samples: silence, sampleRate: 16000) { result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.asrTestButton?.isEnabled = true
                    let succeeded: Bool
                    switch result {
                    case .success: succeeded = true
                    case .failure(let error):
                        if case CloudASRTranscriber.TranscriptionError.noSpeech? = error as? CloudASRTranscriber.TranscriptionError {
                            succeeded = true
                        } else { succeeded = false }
                    }
                    guard self.completeConnectionCheck(check, scope: "asr", succeeded: succeeded, label: self.asrTestResultLabel) else { return }
                    switch result {
                    case .success:
                        self.setTestResult(self.asrTestResultLabel, ok: true, text: "连接成功")
                    case .failure(let error):
                        // 只有服务端明确判"静音/无语音"（火山 20000003 / 百炼空结果）才算通过——
                        // 说明鉴权、服务开通、网络全链路都通了，只是我们发的确实是静音。
                        // 其它一律如实报错。以前把"非鉴权错误"都当"凭证有效"，
                        // 结果账号没开通极速版（45000030 resource not granted）也显示成功，用户真录音才红框。
                        if case CloudASRTranscriber.TranscriptionError.noSpeech? = error as? CloudASRTranscriber.TranscriptionError {
                            self.setTestResult(self.asrTestResultLabel, ok: true, text: "连接成功")
                        } else {
                            self.setTestResult(self.asrTestResultLabel, ok: false,
                                               text: Self.shortError(error))
                        }
                    }
                }
            }
        }
    }

    @objc private func testPolishConnection() {
        guard polishProvider != "none" else { return }
        guard persistModelFields() else { return }
        let check = connectionChecks.begin(scope: "polish", fingerprint: connectionFingerprint("polish"))
        polishTestButton?.isEnabled = false
        polishTestResultLabel?.textColor = theme.text3
        polishTestResultLabel?.stringValue = "测试中…"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            AIPolisher().polishCloudASROutput(text: "测试") { result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.polishTestButton?.isEnabled = true
                    let succeeded: Bool
                    if case .success = result { succeeded = true } else { succeeded = false }
                    guard self.completeConnectionCheck(check, scope: "polish", succeeded: succeeded, label: self.polishTestResultLabel) else { return }
                    switch result {
                    case .success:
                        self.setTestResult(self.polishTestResultLabel, ok: true, text: "连接成功")
                    case .failure(let error):
                        self.setTestResult(self.polishTestResultLabel, ok: false,
                                           text: Self.shortError(error))
                    }
                }
            }
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if let id = field.identifier?.rawValue, id.hasPrefix("olang:") {
            saveOutputLanguagePhrases(id: String(id.dropFirst(6)), text: field.stringValue)
            return
        }
        if field.identifier?.rawValue.hasPrefix("azure:") == true {
            persistModelFields()
            return
        }
        let modelFields: [NSTextField?] = [bigASRAPIKeyField, dashscopeAPIKeyField, arkAPIKeyField, geminiAPIKeyField]
        guard modelFields.contains(where: { $0 === field }) else { return }
        persistModelFields()
    }

    /// 结果用图标加文字表示，并读给 VoiceOver。
    private func setTestResult(_ label: NSTextField?, ok: Bool, text: String, announces: Bool = true) {
        guard let label else { return }
        let icon = NSTextAttachment()
        icon.image = NSImage(systemSymbolName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill", accessibilityDescription: ok ? "成功" : "失败")?
            .withSymbolConfiguration(.init(paletteColors: [.white, ok ? theme.ok : theme.danger]))
        let line = NSMutableAttributedString(attachment: icon)
        line.append(NSAttributedString(string: "  " + text))
        line.addAttributes([.font: label.font as Any, .foregroundColor: NSColor.labelColor], range: NSRange(location: 0, length: line.length))
        label.attributedStringValue = line
        if announces {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    private static func errorMessage(_ error: Error) -> String {
        if let local = error as? LocalizedError, let desc = local.errorDescription {
            return desc
        }
        return error.localizedDescription
    }

    private static func shortError(_ error: Error) -> String {
        let msg = errorMessage(error)
        if msg.count > 60 { return String(msg.prefix(60)) + "…" }
        return msg
    }

    @objc private func autoLearnChanged(_ sender: VPToggle) {
        config.save(bool: sender.isOn, forKey: "term_corrections_auto_learn_enabled")
    }

    @objc private func mouseHoldToTalkChanged(_ sender: VPToggle) {
        config.save(bool: sender.isOn, forKey: MouseHoldToTalkSettings.enabledKey)
    }

    @objc private func mouseHoldAskChanged(_ sender: VPToggle) {
        config.save(bool: sender.isOn, forKey: MouseHoldToTalkSettings.askEnabledKey)
    }

    @objc private func tapToggleChanged(_ sender: VPToggle) {
        config.save(bool: sender.isOn, forKey: RecordingHotkeyBehavior.tapToggleConfigKey)
        NotificationCenter.default.post(name: .voicePolishHotkeyDidChange, object: nil)
        invalidate(.home)
    }

    @objc private func launchAtLoginChanged(_ sender: VPToggle) {
        let ok = LaunchAtLogin.setEnabled(sender.isOn)
        // 以系统真实状态回填开关：万一注册/注销失败，开关自动弹回真实状态，不给用户错觉。
        if !ok {
            sender.setOn(LaunchAtLogin.isEnabled, animated: true)
        }
    }

    @objc private func openAccessibilitySettings() {
        settingsDelegate?.openAccessibilitySettings()
    }

    @objc private func openMicrophoneSettings() {
        settingsDelegate?.openMicrophoneSettings()
    }

    // MARK: - Page: History

    private func buildHistory(into stack: NSStackView) {
        allHistoryEntries = historyStore.load(limit: 500)
        historyEntries = allHistoryEntries
        historyVisibleCount = 0
        historyFooter = nil
        historyDay = nil
        cardActionContainers.removeAll()
        cardOutputLabels.removeAll()
        cardViews.removeAll()
        processingIndex = nil

        guard !allHistoryEntries.isEmpty else {
            stack.addArrangedSubview(Form.emptyState(symbol: "waveform", title: "还没有历史记录",
                                                     detail: "完成一次语音输入后，文字和录音会出现在这里。"))
            return
        }

        historyContentStack = stack
        appendNextHistoryBatch()
    }

    private func appendNextHistoryBatch() {
        guard let stack = historyContentStack else { return }
        let start = historyVisibleCount
        let end = min(start + historyBatchSize, allHistoryEntries.count)
        guard start < end else { return }

        // remove old footer first
        historyFooter?.removeFromSuperview()
        historyFooter = nil

        var i = start
        var last = end
        while i < last {
            let entry = allHistoryEntries[i]
            if entry.isAsk {
                // 问 AI：同一话题的多轮（相邻、thread 相同）合并成一张卡，允许跨过本批边界
                var group = [i]
                var j = i + 1
                while j < allHistoryEntries.count, allHistoryEntries[j].isAsk, allHistoryEntries[j].thread == entry.thread, entry.thread != nil {
                    group.append(j); j += 1
                }
                let card = makeAskHistoryCard(indices: group)
                addHistoryRow(card, time: entry.time)
                for g in group { cardViews[g] = card }
                i = j
                last = max(last, j)
            } else {
                let card = makeHistoryCard(entry: entry, index: i)
                addHistoryRow(card, time: entry.time)
                cardViews[i] = card
                i += 1
            }
        }
        historyVisibleCount = last

        let footer = makeHistoryFooter()
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        historyFooter = footer
    }

    /// 同一天的记录放在一个分组里，用分隔线隔开；换了一天就新开一组。
    private func addHistoryRow(_ row: NSView, time: String) {
        guard let stack = historyContentStack else { return }
        let day = HistoryTimeLabel.day(time)
        if historyDay?.title != day {
            let rows = Form.vstack([], spacing: 0)
            let box = FormGroupBox()
            Form.pin(rows, to: box)
            let section = Form.section(day, body: box)
            stack.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            historyDay = (day, rows)
        } else if let rows = historyDay?.rows {
            let line = Form.separator()
            rows.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        guard let rows = historyDay?.rows else { return }
        rows.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
    }

    private func makeHistoryFooter() -> NSView {
        let isEnd = historyVisibleCount >= allHistoryEntries.count
        let text = Form.note(isEnd ? "文字和录音只存在这台 Mac。重试时会把录音重新发给识别服务商。"
                                   : "已显示 \(historyVisibleCount) / \(allHistoryEntries.count)")
        text.alignment = .center
        return text
    }

    /// 一条记录：时刻和 App、操作按钮、整理后的文字；原文默认收起，但随时能一键复制。
    private func makeHistoryCard(entry: AIPolisher.PolishLog, index: Int) -> NSView {
        let isProcessing = (index == processingIndex)
        // 右侧操作区：可就地在「按钮」与「转圈」之间切换，不重建整页
        let actions = Form.hstack([], spacing: 2)
        cardActionContainers[index] = actions
        fillHistoryActions(actions, index: index, processing: isProcessing)

        // 处理中时正文暗显，提示"正在基于这条重做"。空记录（没录到音频 / 识别为空）显示灰色占位。
        let isEmptyEntry = entry.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let output = makeWrappingLabel(historyOutputText(entry), color: (isProcessing || isEmptyEntry) ? theme.text2 : theme.text,
                                       selectable: !isEmptyEntry)
        cardOutputLabels[index] = output

        var parts = [makeHistoryMeta([HistoryTimeLabel.time(entry.time), entry.app], actions: actions), output]
        // 只在整理发生时（输出 != 原文）给出原文，避免重复
        let original = entry.asr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !original.isEmpty, original != entry.output.trimmingCharacters(in: .whitespacesAndNewlines) {
            parts.append(makeHistoryOriginal(entry.asr, index: index))
        }
        if let routing = entry.asrRouting { parts.append(makeWrappingLabel(routing.summary, style: .callout, color: theme.text2)) }
        return makeHistoryRow(parts) { [weak self] in self?.historyMenu(for: index) }
    }

    private func makeHistoryRow(_ parts: [NSView], menu: @escaping () -> NSMenu?) -> NSView {
        let column = Form.vstack(parts, spacing: 8)
        // 首行右端是图标按钮，自带 6pt 留白，往外放一点才和下面的文字右对齐
        for (i, view) in parts.enumerated() {
            view.widthAnchor.constraint(equalTo: column.widthAnchor, constant: i == 0 ? 0 : -6).isActive = true
        }
        let row = ContextMenuView()
        row.makeMenu = menu
        Form.pin(column, to: row, insets: NSEdgeInsets(top: 10, left: Form.inset, bottom: 14, right: Form.inset - 6))
        return row
    }

    private func makeHistoryMeta(_ words: [String], actions: NSView) -> NSView {
        let text = Form.value(words.filter { !$0.isEmpty }.joined(separator: " · "))
        text.font = .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        return Form.hstack([text, Form.spacer(), actions])
    }

    private func makeHistoryOriginal(_ text: String, index: Int) -> NSView {
        let body = makeWrappingLabel(text, color: theme.text2, selectable: true)
        body.isHidden = true
        let toggle = DisclosureButton("原文") { body.isHidden = !$0 }
        let copy = VPButton(title: "复制原文", size: .small, target: self, action: #selector(copyHistoryOriginal(_:)))
        copy.tag = index
        let header = Form.hstack([toggle, copy, Form.spacer()], spacing: 10)
        let column = Form.vstack([header, body], spacing: 6)
        column.detachesHiddenViews = true
        body.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return column
    }

    /// 问 AI 的一段对话（一到多轮）：正文按轮次排，问题加粗、回答用正文（纯文本）
    /// indices 为 allHistoryEntries 里从新到旧的下标，展示时按时间正序
    private func makeAskHistoryCard(indices: [Int]) -> NSView {
        let newest = allHistoryEntries[indices[0]]
        let turns = indices.reversed().map { allHistoryEntries[$0] }
        let copy = SymbolButton("doc.on.doc", label: "复制回答", target: self, action: #selector(copyAskAnswer(_:)))
        let more = SymbolButton("ellipsis.circle", label: "更多操作", target: self, action: #selector(showAskHistoryActions(_:)))
        for button in [copy, more] { button.tag = indices[0] }

        var parts = [makeHistoryMeta([HistoryTimeLabel.time(newest.time), turns.count > 1 ? "问 AI（\(turns.count) 轮）" : "问 AI", newest.app],
                                     actions: Form.hstack([copy, more], spacing: 2))]
        for turn in turns {
            let plain = AnswerPanel.plainText(fromMarkdown: turn.output)
            let answer = makeWrappingLabel(plain.isEmpty ? "没有回答" : plain, color: plain.isEmpty ? theme.text2 : theme.text, selectable: !plain.isEmpty)
            let question = makeWrappingLabel(turn.asr, weight: .semibold, color: theme.text, selectable: true)
            let pair = Form.vstack([question, answer], spacing: 4)
            for view in [question, answer] { view.widthAnchor.constraint(equalTo: pair.widthAnchor).isActive = true }
            parts.append(pair)
        }
        return makeHistoryRow(parts) { [weak self] in self?.askHistoryMenu(for: indices[0]) }
    }

    /// 同一话题（thread）的全部记录下标
    private func askThreadIndices(containing index: Int) -> [Int] {
        guard allHistoryEntries.indices.contains(index) else { return [] }
        let e = allHistoryEntries[index]
        guard e.isAsk, let t = e.thread else { return [index] }
        return allHistoryEntries.indices.filter { allHistoryEntries[$0].isAsk && allHistoryEntries[$0].thread == t }
    }

    @objc private func copyAskAnswer(_ sender: NSButton) {
        guard allHistoryEntries.indices.contains(sender.tag) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AnswerPanel.plainText(fromMarkdown: allHistoryEntries[sender.tag].output), forType: .string)
        confirmCopy(on: sender)
    }

    @objc private func showAskHistoryActions(_ sender: NSButton) {
        popUp(askHistoryMenu(for: sender.tag), below: sender)
    }

    private func askHistoryMenu(for index: Int) -> NSMenu? {
        guard allHistoryEntries.indices.contains(index) else { return nil }
        return makeMenu(tag: index, [
            ("复制问题", #selector(copyAskQuestion(_:)), true), ("复制整段对话", #selector(copyAskThread(_:)), true), nil,
            ("删除…", #selector(deleteAskThread(_:)), true),
        ])
    }

    /// nil 是分隔线
    private func makeMenu(tag: Int, _ items: [(title: String, action: Selector, enabled: Bool)?]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            guard let item else { menu.addItem(.separator()); continue }
            let entry = menu.addItem(withTitle: item.title, action: item.action, keyEquivalent: "")
            entry.target = self
            entry.tag = tag
            entry.isEnabled = item.enabled
        }
        return menu
    }

    private func popUp(_ menu: NSMenu?, below button: NSView) {
        menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.height + 4 : -4), in: button)
    }

    @objc private func copyAskQuestion(_ sender: NSMenuItem) {
        guard allHistoryEntries.indices.contains(sender.tag) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(allHistoryEntries[sender.tag].asr, forType: .string)
    }

    @objc private func copyAskThread(_ sender: NSMenuItem) {
        let turns = askThreadIndices(containing: sender.tag).reversed().map { allHistoryEntries[$0] }
        guard !turns.isEmpty else { return }
        let text = turns.map { "问：\($0.asr)\n\n\(AnswerPanel.plainText(fromMarkdown: $0.output))" }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func deleteAskThread(_ sender: NSMenuItem) {
        let indices = askThreadIndices(containing: sender.tag)
        guard !indices.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = indices.count > 1 ? "删除这段对话？" : "删除这条问答？"
        alert.informativeText = indices.count > 1 ? "这段对话共 \(indices.count) 轮，会一起删除，无法恢复。" : "无法恢复。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for i in indices { _ = historyStore.deleteEntry(matching: allHistoryEntries[i]) }
        rebuildSidebar()
        invalidate(.history)
    }

    // Render older failure placeholders with the current button location; keep stored history intact.
    private func historyOutputText(_ entry: AIPolisher.PolishLog) -> String {
        if entry.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "无内容" }
        if entry.asr.isEmpty && entry.output == "（这段录音识别失败，点右侧「···」→「重试」可重新识别）" {
            return "这段录音识别失败，点「重试」重新识别"
        }
        return entry.output
    }

    /// 处理中显示进度，否则直接显示「复制」「重试」「更多」。
    private func fillHistoryActions(_ actions: NSStackView, index: Int, processing: Bool) {
        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if processing {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.translatesAutoresizingMaskIntoConstraints = false
            spinner.widthAnchor.constraint(equalToConstant: 15).isActive = true
            spinner.heightAnchor.constraint(equalToConstant: 15).isActive = true
            spinner.startAnimation(nil)
            let working = Form.value(historyProcessingLabel)
            actions.addArrangedSubview(spinner)
            actions.addArrangedSubview(working)
        } else {
            let copy = SymbolButton("doc.on.doc", label: "复制", target: self, action: #selector(copyHistoryOutput(_:)))
            let retry = SymbolButton("arrow.clockwise", label: "重试", target: self, action: #selector(retryHistoryEntry(_:)))
            retry.isEnabled = false
            if allHistoryEntries.indices.contains(index) {
                let entry = allHistoryEntries[index]
                let hasAudio = audioStore.exists(entry.audioFile)
                let hasText = !entry.asr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                retry.isEnabled = hasAudio || hasText
                retry.toolTip = hasAudio ? "重试：用当前模型重新识别并整理这段录音" : (hasText ? "重试：用当前模型重新整理原文" : "没有可重试的录音或原文")
            }
            let more = SymbolButton("ellipsis.circle", label: "更多操作", target: self, action: #selector(showHistoryActions(_:)))
            for button in [copy, retry, more] {
                button.tag = index
                actions.addArrangedSubview(button)
            }
        }
    }

    /// 开始就地处理：只更新那条卡片（转圈 + 正文暗显），不重建整页、不跳动。
    private func beginInlineProcessing(index: Int, label labelText: String) {
        processingIndex = index
        historyProcessingLabel = labelText
        if let actions = cardActionContainers[index] {
            fillHistoryActions(actions, index: index, processing: true)
        }
        cardOutputLabels[index]?.textColor = theme.text3
    }

    /// 结束就地处理：恢复按钮 + 用最新文本刷新正文（重新润色用，结构不变）。
    private func endInlineProcessingRepolish(index: Int) {
        processingIndex = nil
        allHistoryEntries = historyStore.load(limit: 500)
        historyEntries = allHistoryEntries
        if allHistoryEntries.indices.contains(index) {
            cardOutputLabels[index]?.stringValue = historyOutputText(allHistoryEntries[index])
        }
        cardOutputLabels[index]?.textColor = theme.text
        if let actions = cardActionContainers[index] {
            fillHistoryActions(actions, index: index, processing: false)
        }
    }

    @objc private func copyHistoryOutput(_ sender: NSButton) {
        guard allHistoryEntries.indices.contains(sender.tag) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(allHistoryEntries[sender.tag].output, forType: .string)
        confirmCopy(on: sender)
    }

    @objc private func copyHistoryOriginal(_ sender: NSButton) {
        guard allHistoryEntries.indices.contains(sender.tag) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(allHistoryEntries[sender.tag].asr, forType: .string)
        confirmCopy(on: sender)
    }

    /// 按钮短暂变成对勾或「已复制」，让人知道点到了。
    private func confirmCopy(on button: NSButton) {
        guard button.isEnabled else { return }
        let (title, image) = (button.title, button.image)
        if button is SymbolButton {
            button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已复制")
        } else {
            button.title = "已复制"
        }
        button.isEnabled = false
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "已复制", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak button] in
            button?.title = title
            button?.image = image
            button?.isEnabled = true
        }
    }

    // MARK: - 历史条目操作（播放 / 导出 / 重润色 / 重转写 / 删除）

    @objc private func showHistoryActions(_ sender: NSButton) { popUp(historyMenu(for: sender.tag), below: sender) }

    private func historyMenu(for index: Int) -> NSMenu? {
        guard allHistoryEntries.indices.contains(index) else { return nil }
        let entry = allHistoryEntries[index]
        let hasText = !entry.asr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasOutput = !entry.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return makeMenu(tag: index, [
            ("编辑文字…", #selector(editHistoryEntry(_:)), hasOutput || hasText),
            ("导出录音…", #selector(exportHistoryAudio(_:)), audioStore.exists(entry.audioFile)), nil,
            ("删除…", #selector(deleteHistoryEntry(_:)), true),
        ])
    }

    @objc private func playHistoryAudio(_ sender: NSMenuItem) {
        guard allHistoryEntries.indices.contains(sender.tag),
              let audioFile = allHistoryEntries[sender.tag].audioFile else { return }
        let url = audioStore.url(forFileName: audioFile)
        guard FileManager.default.fileExists(atPath: url.path) else {
            presentHistoryActionResult(success: false, message: "音频已不存在。"); return
        }
        do {
            guard let data = audioStore.loadData(fileName: audioFile) else {
                presentHistoryActionResult(success: false, message: "无法读取音频。")
                return
            }
            let player = try AVAudioPlayer(data: data)
            historyAudioPlayer = player
            player.play()
        } catch {
            presentHistoryActionResult(success: false, message: "无法播放音频。")
        }
    }

    @objc private func exportHistoryAudio(_ sender: NSMenuItem) {
        guard allHistoryEntries.indices.contains(sender.tag),
              let audioFile = allHistoryEntries[sender.tag].audioFile else { return }
        let src = audioStore.url(forFileName: audioFile)
        guard FileManager.default.fileExists(atPath: src.path) else {
            presentHistoryActionResult(success: false, message: "音频已不存在。"); return
        }
        guard let data = audioStore.loadData(fileName: audioFile) else {
            presentHistoryActionResult(success: false, message: "无法读取音频。")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Typcho-\(allHistoryEntries[sender.tag].time.replacingOccurrences(of: ":", with: "-")).m4a"
        panel.begin { resp in
            guard resp == .OK, let dst = panel.url else { return }
            try? FileManager.default.removeItem(at: dst)
            try? data.write(to: dst, options: .atomic)
        }
    }

    /// 就地编辑整理稿：保存进历史，并把"用户改了什么"静默喂给纠错学习——
    /// 这是自动学习最可靠的信号源（发生在自己 App 里，百分之百观察得到）。
    @objc private func editHistoryEntry(_ sender: NSMenuItem) {
        guard processingIndex == nil else { return }
        let index = sender.tag
        guard allHistoryEntries.indices.contains(index) else { return }
        let entry = allHistoryEntries[index]
        let polished = entry.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let original = polished.isEmpty ? entry.asr.trimmingCharacters(in: .whitespacesAndNewlines) : entry.output
        guard !original.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = "编辑这条记录"
        alert.informativeText = "改动会保存进历史；改过的词会被自动学习，下次识别更准。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 180))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 416, height: 180))
        textView.string = original
        textView.isEditable = true
        textView.isSelectable = true
        textView.font = .systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 4, height: 4)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView
        alert.accessoryView = scrollView
        alert.window.initialFirstResponder = textView

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let edited = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.isEmpty, edited != original else { return }

        guard historyStore.updateEntry(matching: entry, newASR: nil, newOutput: edited) else {
            presentHistoryActionResult(success: false, message: "保存失败，这条记录可能已被删除。")
            return
        }
        allHistoryEntries[index] = AIPolisher.PolishLog(
            time: entry.time, app: entry.app, asr: entry.asr, output: edited,
            duration_ms: entry.duration_ms, input_tokens: entry.input_tokens,
            output_tokens: entry.output_tokens, id: entry.id, audioFile: entry.audioFile,
            kind: entry.kind, thread: entry.thread, asrRouting: entry.asrRouting)
        historyEntries = allHistoryEntries
        refreshHistoryCardInPlace(index: index)

        // 静默学习（受"自动学习"总开关控制），学到的词条出现在词库页"自动学习"分类里
        if config.bool(forKey: "term_corrections_auto_learn_enabled", defaultValue: true) {
            _ = HotWordsAutoLearner.shared.learnFromManualCorrection(original: original, corrected: edited)
        }
    }

    @objc private func retryHistoryEntry(_ sender: NSButton) {
        guard processingIndex == nil, allHistoryEntries.indices.contains(sender.tag) else { return }
        let entry = allHistoryEntries[sender.tag]
        if audioStore.exists(entry.audioFile) {
            retranscribeHistoryEntry(at: sender.tag)
        } else if !entry.asr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            repolishHistoryEntry(at: sender.tag)
        }
    }

    private func repolishHistoryEntry(at index: Int) {
        guard processingIndex == nil else { return }
        guard allHistoryEntries.indices.contains(index) else { return }
        let entry = allHistoryEntries[index]
        let polisher = AIPolisher()
        polisher.polishLogAppNameProvider = { entry.app }
        guard polisher.isPolishEnabled() else {
            presentHistoryActionResult(success: false, message: "「文字整理」现在是关闭的。先在「模型」页选一个服务商。")
            return
        }
        beginInlineProcessing(index: index, label: "正在整理…")
        polisher.polishCloudASROutput(text: entry.asr) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let polished):
                    let newOutput = polisher.finalizeOutput(polished.isEmpty ? entry.asr : polished)
                    _ = self.historyStore.updateEntry(matching: entry, newASR: nil, newOutput: newOutput)
                    self.endInlineProcessingRepolish(index: index)
                case .failure(let err):
                    self.endInlineProcessingRepolish(index: index)  // 恢复按钮（文本不变）
                    self.presentHistoryActionResult(success: false, message: "整理失败：\(err.localizedDescription)")
                }
            }
        }
    }

    /// 就地把某条历史卡换成按最新数据渲染的新卡——不整页重建，保住滚动位置与已加载批次。
    /// 用于重新转写完成后刷新那一条（会同时改原文+输出、结构可能变，故整张卡重建而非只改 label）。
    /// 找不到该卡（极少见）则兜底退回整页刷新。
    private func refreshHistoryCardInPlace(index: Int) {
        guard let old = cardViews[index], let stack = old.superview as? NSStackView,
              let pos = stack.arrangedSubviews.firstIndex(of: old),
              allHistoryEntries.indices.contains(index) else {
            invalidate(.history)
            return
        }
        let fresh = makeHistoryCard(entry: allHistoryEntries[index], index: index)
        stack.removeArrangedSubview(old)
        old.removeFromSuperview()
        stack.insertArrangedSubview(fresh, at: pos)
        fresh.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        cardViews[index] = fresh
    }

    private func retranscribeHistoryEntry(at index: Int) {
        guard processingIndex == nil else { return }
        guard allHistoryEntries.indices.contains(index) else { return }
        let entry = allHistoryEntries[index]
        guard let audioFile = entry.audioFile else {
            presentHistoryActionResult(success: false, message: "音频已不存在，无法重新转写。")
            return
        }
        // 先让转圈出现、再干重活：解密 + 解码 M4A 有明显耗时，放在主线程会把界面卡住，
        // 连转圈都出不来，用户以为"点了没反应"。
        beginInlineProcessing(index: index, label: "正在识别…")
        let log: (String) -> Void = { [weak self] m in
            self?.settingsDelegate?.debugLog(m)
        }
        let tStart = Date()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            guard let samples = self.audioStore.loadSamples(fileName: audioFile), !samples.isEmpty else {
                DispatchQueue.main.async {
                    self.endInlineProcessingRepolish(index: index)
                    self.presentHistoryActionResult(success: false, message: "音频已不存在，无法重新转写。")
                }
                return
            }
            let decodeMs = Int(Date().timeIntervalSince(tStart) * 1000)
            let audioSec = Double(samples.count) / 16000.0
            // 重试没有「边录边发」的抢跑，整段都要重识别，耗时随录音长度线性增长——
            // 这些数字就是用来判断慢在解码还是识别的。
            log(String(format: "History retry: 解码完成 %dms, 音频 %.1fs, 开始重新转写", decodeMs, audioSec))
            self.performRetranscribe(index: index, entry: entry, samples: samples, tStart: tStart, log: log)
        }
    }

    /// 重新转写的实际执行（已在后台线程；转圈此时已经在转）。
    /// 重新转写会改变原文+输出（结构可能变），完成后就地换卡；失败则恢复。
    /// 与主流水线一致走自动分段入口，长录音重试同样享受并行加速。
    private func performRetranscribe(index: Int, entry: AIPolisher.PolishLog, samples: [Float],
                                     tStart: Date, log: @escaping (String) -> Void) {
        let transcriber = CloudASRTranscriber()
        transcriber.debugLog = log        // 让分段/版本/预算等信息跟主流水线一样进日志
        transcriber.onASRRecovery = { [weak self] event in
            DispatchQueue.main.async {
                guard let self, self.processingIndex == index else { return }
                self.beginInlineProcessing(index: index, label: event.message)
            }
        }
        let tASR = Date()
        transcriber.transcribeAuto(samples: samples, sampleRate: 16000, version: transcriber.currentVersion()) { [weak self] result in
            guard let self = self else { return }
            log(String(format: "History retry: 识别耗时 %.1fs", Date().timeIntervalSince(tASR)))
            switch result {
            case .failure(let err):
                log("History retry: 识别失败 \(err.localizedDescription)")
                DispatchQueue.main.async {
                    _ = self.historyStore.updateEntry(matching: entry, newASR: entry.asr, newOutput: nil, asrRouting: transcriber.asrRoutingReport)
                    self.endInlineProcessingRepolish(index: index)
                    self.refreshHistoryCardInPlace(index: index)
                    self.presentHistoryActionResult(success: false, message: "重新转写失败：\(err.localizedDescription)")
                }
            case .success(let rawText):
                let polisher = AIPolisher()
                polisher.debugLog = log
                polisher.polishLogAppNameProvider = { entry.app }
                let shouldPolish = polisher.isPolishEnabled() && polisher.meaningfulCharacterCount(in: rawText) > 10
                let tPolish = Date()
                let finish: (String) -> Void = { output in
                    // 与主流水线一致：最后过一遍术语纠正和标点收尾
                    let corrected = polisher.finalizeOutput(output)
                    log(String(format: "History retry: 润色耗时 %.1fs, 全程 %.1fs, 输出 %d 字",
                               shouldPolish ? Date().timeIntervalSince(tPolish) : 0,
                               Date().timeIntervalSince(tStart), corrected.count))
                    DispatchQueue.main.async {
                        _ = self.historyStore.updateEntry(matching: entry, newASR: rawText, newOutput: corrected, asrRouting: transcriber.asrRoutingReport)
                        // 同步内存里这条，再就地换这张卡——不整页重建，保住用户的滚动位置与已加载批次。
                        if self.allHistoryEntries.indices.contains(index) {
                            let e = self.allHistoryEntries[index]
                            self.allHistoryEntries[index] = AIPolisher.PolishLog(
                                time: e.time, app: e.app, asr: rawText, output: corrected,
                                duration_ms: e.duration_ms, input_tokens: e.input_tokens,
                                output_tokens: e.output_tokens, id: e.id, audioFile: e.audioFile,
                                kind: e.kind, thread: e.thread, asrRouting: transcriber.asrRoutingReport)
                            self.historyEntries = self.allHistoryEntries
                        }
                        self.processingIndex = nil
                        self.refreshHistoryCardInPlace(index: index)
                    }
                }
                if shouldPolish {
                    polisher.polishCloudASROutput(text: rawText) { presult in
                        if case .success(let p) = presult, !p.isEmpty { finish(p) } else { finish(rawText) }
                    }
                } else {
                    finish(rawText)
                }
            }
        }
    }

    @objc private func deleteHistoryEntry(_ sender: NSMenuItem) {
        guard allHistoryEntries.indices.contains(sender.tag) else { return }
        let entry = allHistoryEntries[sender.tag]
        let alert = NSAlert()
        alert.messageText = "删除这条历史记录？"
        alert.informativeText = "会同时删除它的文字和音频，无法恢复。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        _ = historyStore.deleteEntry(matching: entry)
        rebuildSidebar()
        invalidate(.history)
    }

    private func presentHistoryActionResult(success: Bool, message: String) {
        let alert = NSAlert()
        alert.messageText = success ? "完成" : "未能完成"
        alert.informativeText = message
        alert.alertStyle = success ? .informational : .warning
        alert.addButton(withTitle: "好")
        if let window = window {
            alert.beginSheetModal(for: window) { _ in }
        } else {
            _ = alert.runModal()
        }
    }

    @objc func exportHistoryRange(_ sender: NSMenuItem) {
        let retention: AIPolisher.HistoryRetention
        let rangeTag: String
        switch sender.tag {
        case 7: retention = .oneWeek; rangeTag = "最近7天"
        case 30: retention = .oneMonth; rangeTag = "最近一个月"
        default: retention = .forever; rangeTag = "全部"
        }
        guard let markdown = historyStore.exportAllAsMarkdown(retention: retention) else {
            presentHistoryActionResult(success: false, message: "所选时间范围内没有记录可导出。")
            return
        }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Typcho 转写记录 \(rangeTag) \(df.string(from: Date())).md"
        panel.message = "导出的文件是明文（未加密），请妥善保管。"
        panel.begin { [weak self] resp in
            guard resp == .OK, let dst = panel.url else { return }
            do {
                try markdown.write(to: dst, atomically: true, encoding: .utf8)
            } catch {
                self?.presentHistoryActionResult(success: false, message: "写入文件失败：\(error.localizedDescription)")
            }
        }
    }

    @objc func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空历史记录？"
        alert.informativeText = "会删除这台 Mac 上的全部文字和录音，无法恢复。个人词库和 API 配置不受影响。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        historyStore.clear()
        rebuildSidebar()
        invalidate(.history)
    }

    /// 工具栏「更多」：导出、保存时长、清空。
    /// 保存时长一套逻辑同时管文字和录音——录音始终跟着文字存、按同一时长一起过期删除。
    private func makeHistoryPageMenu() -> NSMenu {
        let hasEntries = !allHistoryEntries.isEmpty
        let menu = NSMenu()
        menu.autoenablesItems = false
        let export = menu.addItem(withTitle: "导出文字", action: nil, keyEquivalent: "")
        export.isEnabled = hasEntries
        export.submenu = NSMenu()
        for (title, days) in [("最近 7 天…", 7), ("最近一个月…", 30), ("全部…", 0)] {
            let item = export.submenu?.addItem(withTitle: title, action: #selector(exportHistoryRange(_:)), keyEquivalent: "")
            item?.target = self
            item?.tag = days
        }
        let keep = menu.addItem(withTitle: "保存时长", action: nil, keyEquivalent: "")
        keep.submenu = NSMenu()
        let current = AIPolisher.currentHistoryRetention()
        for retention in AIPolisher.HistoryRetention.allCases {
            let item = keep.submenu?.addItem(withTitle: retention.title, action: #selector(retentionMenuPicked(_:)), keyEquivalent: "")
            item?.target = self
            item?.representedObject = retention.rawValue
            item?.state = retention == current ? .on : .off
        }
        menu.addItem(.separator())
        let clear = menu.addItem(withTitle: "清空历史记录…", action: #selector(clearHistory), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = hasEntries
        return menu
    }

    @objc private func retentionMenuPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let retention = AIPolisher.HistoryRetention(rawValue: raw) else { return }

        guard retention != AIPolisher.currentHistoryRetention(), confirmRetention(retention) else { return }
        config.save(value: retention.rawValue, forKey: AIPolisher.HistoryRetention.configKey)
        AIPolisher.notifyHistoryChanged()
        historyStore.pruneExpiredEntries()
        rebuildSidebar()
        invalidate(.history)   // 重建历史页 → 按钮按新 title 重新渲染
    }

    /// 改短保存时长会马上删掉过期的记录，先问一声。
    private func confirmRetention(_ retention: AIPolisher.HistoryRetention) -> Bool {
        guard retention != .forever, !allHistoryEntries.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "改为「\(retention.title)」？"
        alert.informativeText = "超出这个时长的文字和录音会立即删除，无法恢复。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "更改并删除过期记录").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Page: Vocabulary

    private func buildVocab(into stack: NSStackView) {
        loadVocabularyEntries()
        stack.addArrangedSubview(makeVocabAddSection())
        stack.addArrangedSubview(vocabularyEntries.isEmpty
            ? Form.emptyState(symbol: "text.book.closed", title: "还没有词", detail: "在上面输入一个常说的人名或产品名试试。")
            : makeVocabListSection())
        stack.addArrangedSubview(makeVocabLearningSection())
    }

    private func makeVocabListSection() -> NSView {
        let filter = VPSegmentedControl(labels: ["全部", "自动学习", "手动添加"], trackingMode: .selectOne,
                                        target: self, action: #selector(vocabFilterChanged(_:)))
        filter.selectedSegment = vocabFilter
        filter.setAccessibilityLabel("筛选词条")
        let visible = vocabularyEntries.enumerated().filter { item in
            vocabFilter == 0 || item.element.isAutoLearned == (vocabFilter == 1)
        }
        let limit = 40   // 词多时先列这些，免得一次建几百行
        var rows = visible.prefix(vocabShowsAll ? visible.count : limit).map { makeVocabRow($0.element, index: $0.offset) }
        if visible.isEmpty {
            rows = [Form.wide(Form.note(vocabFilter == 1 ? "还没有自动学到的词。" : "还没有手动添加的词。"))]
        } else if rows.count < visible.count {
            rows.append(Form.wide(Form.hstack([VPButton(title: "显示全部 \(visible.count) 个", target: self, action: #selector(showAllVocabulary)), Form.spacer()]), vertical: 8))
        }
        return Form.section("词条", accessory: filter, rows: rows)
    }

    private func makeVocabRow(_ entry: VocabularyEntry, index: Int) -> NSView {
        let more = SymbolButton("ellipsis.circle", label: "「\(entry.target)」的更多操作", target: self, action: #selector(showVocabActions(_:)))
        more.tag = index
        var trailing: [NSView] = [more]
        if entry.isAutoLearned {
            let source = Form.value("自动学习")
            source.font = .preferredFont(forTextStyle: .callout)
            trailing.insert(source, at: 0)
        }
        let row = Form.row(entry.target, detail: entry.variants.isEmpty ? nil : "常被听成：" + entry.variants.joined(separator: "、"),
                           control: Form.hstack(trailing, spacing: 6))
        let wrap = ContextMenuView()
        wrap.makeMenu = { [weak self, weak more] in
            self?.vocabMenuAnchor = more
            return self?.vocabMenu(for: index)
        }
        Form.pin(row, to: wrap)
        return wrap
    }

    @objc private func showVocabActions(_ sender: NSButton) {
        vocabMenuAnchor = sender
        popUp(vocabMenu(for: sender.tag), below: sender)
    }

    private func vocabMenu(for index: Int) -> NSMenu {
        makeMenu(tag: index, [("编辑常见错法…", #selector(manageVariantsTapped(_:)), true), nil,
                              ("删除…", #selector(deleteVocabularyEntry(_:)), true)])
    }

    @objc private func showAllVocabulary() {
        vocabShowsAll = true
        invalidate(.vocabulary)
    }

    @objc private func vocabFilterChanged(_ sender: NSSegmentedControl) {
        vocabFilter = sender.selectedSegment
        vocabShowsAll = false
        DispatchQueue.main.async { [weak self] in self?.invalidate(.vocabulary) }
    }

    // MARK: 快速添加

    private func makeVocabAddSection() -> NSView {
        let field = makeTextField("")
        field.placeholderString = "人名、产品名、专有名词"
        field.controlSize = .large
        field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large))
        field.target = self
        field.action = #selector(vocabQuickAddSubmitted)
        field.setAccessibilityLabel("要添加的词")
        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false   // 只在回车时触发，失焦不误加
        vocabQuickAddField = field
        let add = VPButton(title: "添加", style: .primary, target: self, action: #selector(vocabQuickAddSubmitted))
        add.controlSize = .large
        return Form.section(rows: [Form.wide(Form.hstack([field, add], spacing: 10))],
                            footer: "语音识别会优先认出这些词。")
    }

    @objc private func vocabQuickAddSubmitted() {
        guard let field = vocabQuickAddField else { return }
        let word = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        field.stringValue = ""
        // 已有同名词条就不重复加（输入框已清空，效果上等于"已收录"）
        if vocabularyEntries.contains(where: { $0.target.caseInsensitiveCompare(word) == .orderedSame }) {
            return
        }
        vocabularyEntries.insert(
            VocabularyEntry(target: word, variants: [], category: "其他", source: "manual"),
            at: 0
        )
        saveVocabularyEntries()
        rebuildSidebar()
        invalidate(.vocabulary)
        // 页面重建后把焦点放回输入框，方便连续添加
        DispatchQueue.main.async { [weak self] in
            guard let self, let newField = self.vocabQuickAddField else { return }
            self.window?.makeFirstResponder(newField)
        }
    }

    // MARK: 词条网格

    @objc private func deleteVariantTapped(_ sender: NSButton) {
        let entryIndex = sender.tag / 1000
        let variantIndex = sender.tag % 1000
        guard vocabularyEntries.indices.contains(entryIndex),
              vocabularyEntries[entryIndex].variants.indices.contains(variantIndex) else { return }
        vocabularyEntries[entryIndex].variants.remove(at: variantIndex)
        saveVocabularyEntries()
        variantPopover?.close()
        invalidate(.vocabulary)
    }

    @objc private func deleteVocabularyEntry(_ sender: NSMenuItem) {
        guard vocabularyEntries.indices.contains(sender.tag) else { return }
        let alert = NSAlert()
        alert.messageText = "删除「\(vocabularyEntries[sender.tag].target)」？"
        alert.informativeText = "它的常见错法也会一起删除。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        vocabularyEntries.remove(at: sender.tag)
        saveVocabularyEntries()
        rebuildSidebar()
        invalidate(.vocabulary)
    }

    // MARK: 错法管理（小气泡：看已有错法、删、加，不弹系统对话框）

    @objc private func manageVariantsTapped(_ sender: NSMenuItem) {
        let index = sender.tag
        guard vocabularyEntries.indices.contains(index), let anchor = vocabMenuAnchor else { return }
        variantPopover?.close()
        let entry = vocabularyEntries[index]

        let field = makeTextField("")
        field.placeholderString = "添加一个错法，按回车保存"
        field.target = self
        field.action = #selector(variantPopoverSubmitted)
        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        let known = entry.variants.enumerated().map { offset, text -> NSView in
            let remove = SymbolButton("minus.circle", label: "移除「\(text)」", target: self, action: #selector(deleteVariantTapped(_:)))
            remove.tag = index * 1000 + offset   // 错法数远小于 1000，安全
            return Form.hstack([Form.text(text), Form.spacer(), remove])
        }
        let views = [Form.text("「\(entry.target)」常被听成", weight: .semibold)] + known + [field]
        let content = Form.vstack(views, spacing: 8)
        for view in views { view.widthAnchor.constraint(equalToConstant: 240).isActive = true }
        let wrapper = NSView()
        Form.pin(content, to: wrapper, insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))

        let controller = NSViewController()
        controller.view = wrapper
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        variantPopover = popover
        variantPopoverField = field
        variantPopoverEntryIndex = index
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        field.window?.makeFirstResponder(field)
    }

    @objc private func variantPopoverSubmitted() {
        let index = variantPopoverEntryIndex
        guard let field = variantPopoverField,
              vocabularyEntries.indices.contains(index) else {
            variantPopover?.close()
            return
        }
        let variant = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        variantPopover?.close()
        guard !variant.isEmpty,
              variant.caseInsensitiveCompare(vocabularyEntries[index].target) != .orderedSame,
              !vocabularyEntries[index].variants.contains(where: { $0.caseInsensitiveCompare(variant) == .orderedSame }) else {
            return
        }
        vocabularyEntries[index].variants.append(variant)
        saveVocabularyEntries()
        invalidate(.vocabulary)
    }

    // MARK: 词库开关

    private func makeVocabLearningSection() -> NSView {
        let habits = EditHabits.load().summaries
        var rows = [
            Form.row("自动学习", detail: "从你改过的错字、识别时对时错的词和排版习惯里学。删掉的词不会再学。", control:
                VPToggle(label: "自动学习", isOn: config.bool(forKey: "term_corrections_auto_learn_enabled", defaultValue: true),
                         target: self, action: #selector(autoLearnChanged(_:)))),
            Form.row("学到的内容", detail: autoLearnSummary(habits: habits),
                     control: habits.isEmpty ? nil : VPButton(title: "清除排版习惯", target: self, action: #selector(clearEditHabits(_:)))),
        ]
        rows.append(Form.row("内置科技词", detail: "Claude、Xcode、GitHub 等常用词。不常聊技术可以关掉。", control:
            VPToggle(label: "内置科技词", isOn: config.bool(forKey: "bigasr_include_builtin_hot_words", defaultValue: true),
                     target: self, action: #selector(builtinHotWordsChanged(_:)))))
        return Form.section("识别与学习", rows: rows, footer: "学习只在这台 Mac 上进行，不会多发请求。")
    }

    @objc private func builtinHotWordsChanged(_ sender: VPToggle) {
        config.save(bool: sender.isOn, forKey: "bigasr_include_builtin_hot_words")
    }

    // MARK: 词库存取

    private func loadVocabularyEntries() {
        guard let items = config.loadConfig()["term_corrections"] as? [[String: Any]] else {
            vocabularyEntries = []
            return
        }
        vocabularyEntries = items.compactMap { item in
            guard let target = (item["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !target.isEmpty else { return nil }
            let variants = (item["variants"] as? [String] ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != target }
            return VocabularyEntry(
                target: target,
                variants: variants,
                category: item["category"] as? String ?? "其他",
                source: item["source"] as? String ?? ""
            )
        }
    }

    private func saveVocabularyEntries() {
        let items: [[String: Any]] = vocabularyEntries.map {
            ["target": $0.target, "variants": $0.variants, "category": $0.category, "source": $0.source]
        }
        config.save(values: ["term_corrections": items])
    }

    // MARK: - Page: About

    private func buildAbout(into stack: NSStackView) {
        let mark = makeTypchoMark(box: 88, corner: 20, boxColor: theme.accentFill, waveColor: theme.onAccent)
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        var views: [NSView] = [
            mark, Form.text("Typcho", style: .largeTitle, weight: .semibold),
            Form.note("版本 \(Bundle.main.appVersionString)（\(build)）"),
            Form.note("设计与 Azure 接入：Zeno Ren"),
        ]
        let license = LicenseManager.shared
        if license.isActivated {
            let status = !license.isMember ? "已激活" : license.isMemberExpired() ? "会员已到期" : "会员有效期至 \(license.memberExpiresDay ?? "—")"
            views.append(Form.note(license.isGenesis ? "\(status) · 创世用户" : status))
        }
        var buttons = [VPButton(title: "更新历史…", target: self, action: #selector(showUpdateHistory))]
        if AppLinks.upstreamUpdatesEnabled {
            let pending = settingsDelegate?.pendingUpdateInfo().map { $0.errorMessage == nil } ?? false
            buttons.append(VPButton(title: pending ? "查看新版本…" : "检查更新…", style: pending ? .primary : .secondary,
                                    target: self, action: #selector(checkForUpdatesTapped(_:))))
        } else {
            views.append(Form.note("这是自用版本，需要手动更新"))
        }
        let actions = Form.hstack(buttons)
        views.append(actions)
        for case let text as NSTextField in views { text.alignment = .center }

        let column = Form.vstack(views, spacing: 4)
        column.alignment = .centerX
        column.setCustomSpacing(16, after: mark)
        column.setCustomSpacing(20, after: views[views.count - 2])
        let page = NSView()
        column.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(column)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualTo: page.widthAnchor),
            column.topAnchor.constraint(equalTo: page.topAnchor, constant: 64),
            column.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -40),
        ])
        stack.addArrangedSubview(page)
    }

    @objc private func checkForUpdatesTapped(_ sender: NSButton) {
        if let updateInfo = settingsDelegate?.pendingUpdateInfo(), updateInfo.errorMessage == nil {
            settingsDelegate?.showUpdateDetails(sender)
        } else {
            settingsDelegate?.checkForUpdates(sender)
        }
    }

    // MARK: - Reusable helpers


    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.isSelectable = false
        l.alignment = .left
        l.lineBreakMode = .byWordWrapping
        return l
    }

    /// 多行自适应标签（用于历史正文/原文这类可能很长的文本，按真实宽度算高度，不会被截断）。
    private func makeWrappingLabel(_ text: String, style: NSFont.TextStyle = .body, weight: NSFont.Weight = .regular,
                                   color: NSColor, selectable: Bool = false) -> WrappingLabel {
        let l = WrappingLabel(frame: .zero)
        l.isEditable = false
        l.isSelectable = selectable
        l.isBordered = false
        l.drawsBackground = false
        l.stringValue = text
        l.font = .systemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byWordWrapping
        l.maximumNumberOfLines = 0
        l.cell?.wraps = true
        l.cell?.isScrollable = false
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)   // 窗口变窄时换行，不把页面撑住
        return l
    }

    private func makeTextField(_ value: String?) -> NSTextField {
        let f = NSTextField()
        f.stringValue = value ?? ""
        f.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.lineBreakMode = .byTruncatingTail
        return f
    }

    private func makeSecureField(_ value: String?) -> NSSecureTextField {
        let f = NSSecureTextField()
        f.stringValue = value ?? ""
        return f
    }

    private func isPolishConfigured() -> Bool {
        AIPolisher(config: config).isConfigured()
    }

    private func quickHistoryLineCount() -> Int {
        historyStore.pruneExpiredEntries()
        guard let data = try? Data(contentsOf: historyStore.fileURL) else { return 0 }
        var count = 0
        for byte in data where byte == 0x0A { count += 1 }
        return count
    }

    private func formatNumber(_ value: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func showAlert(title: String, message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: "好")
        a.runModal()
    }
}

// MARK: - Microphone picker sheet

private final class MicrophonePickerSheet: NSObject, NSWindowDelegate {
    private var sheet: NSWindow?
    private var listStack: NSStackView?
    private weak var levelMeter: NSLevelIndicator?
    private var smoothedLevel = 0.0
    private var meterEngine: AVAudioEngine?
    private var meterAudioUnit: AudioUnit?
    private var meterFormat: AVAudioFormat?
    private var meterDeviceID: AudioDeviceID?
    private var onClose: (() -> Void)?

    func present(over host: NSWindow, onClose: @escaping () -> Void) {
        self.onClose = onClose

        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheet.isReleasedWhenClosed = false
        sheet.delegate = self
        self.sheet = sheet

        let title = Form.text("选择麦克风", style: .title2, weight: .semibold)
        let hint = Form.note("对着麦克风说话，音量条会跟着动。如果没有动，换一个试试。")
        let list = Form.vstack([], spacing: 0)
        listStack = list
        let box = FormGroupBox()
        Form.pin(list, to: box)
        let done = VPButton(title: "完成", style: .primary, target: self, action: #selector(doneTapped))
        done.keyEquivalent = "\r"
        // Esc 也能关；不占位置
        let cancel = VPButton(title: "", target: self, action: #selector(doneTapped))
        cancel.keyEquivalent = "\u{1b}"
        cancel.isTransparent = true
        cancel.setAccessibilityElement(false)
        let views = [title, hint, box, Form.hstack([cancel, Form.spacer(), done])]
        let column = Form.vstack(views, spacing: 16)
        column.setCustomSpacing(6, after: title)
        let content = NSView()
        Form.pin(column, to: content, insets: NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20))
        for view in views { view.widthAnchor.constraint(equalToConstant: 420).isActive = true }
        sheet.contentView = content

        rebuildList()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onListOrSelChanged),
            name: .voicePolishMicrophoneListDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onListOrSelChanged),
            name: .voicePolishMicrophoneSelectionDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(recordingWillStart),
            name: .voicePolishRecordingWillStart,
            object: nil
        )

        host.beginSheet(sheet) { [weak self] _ in
            self?.teardown()
        }

        // Defer meter start so sheet animates in smoothly first
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.startMeterForCurrentSelection()
        }
    }

    @objc private func onListOrSelChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.rebuildList()
            self?.startMeterForCurrentSelection()
        }
    }

    @objc private func recordingWillStart() {
        stopMeter()
    }

    private func rebuildList() {
        guard let listStack else { return }
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let manager = MicrophoneManager.shared
        let choices = [(MicrophoneManager.systemDefaultUID, "跟随系统设置", "现在是\(manager.systemDefaultDeviceName ?? "未知设备")")]
            + manager.devices.map { ($0.uid, $0.name, $0.isBuiltIn ? "Mac 内置" : "外接") }
        for (index, choice) in choices.enumerated() {
            if index > 0 { listStack.addArrangedSubview(Form.separator()) }
            listStack.addArrangedSubview(makeRow(uid: choice.0, name: choice.1, detail: choice.2, isSelected: manager.selectedUID == choice.0))
        }
        for view in listStack.arrangedSubviews { view.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true }
    }

    private func makeRow(uid: String, name: String, detail: String, isSelected: Bool) -> NSView {
        let radio = NSButton(radioButtonWithTitle: "", target: self, action: #selector(rowPicked(_:)))
        radio.state = isSelected ? .on : .off
        radio.identifier = NSUserInterfaceItemIdentifier(uid)
        radio.setAccessibilityLabel("\(name)，\(detail)")
        let title = Form.text(name)
        title.lineBreakMode = .byTruncatingTail
        let words = Form.vstack([title, Form.note(detail)], spacing: 2)
        for case let text as NSTextField in words.arrangedSubviews {
            text.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(rowNameClicked(_:))))
            text.identifier = radio.identifier
        }
        var views: [NSView] = [radio, words, Form.spacer()]
        if isSelected {
            let meter = NSLevelIndicator()
            meter.levelIndicatorStyle = .discreteCapacity
            meter.controlSize = .small
            meter.maxValue = 8
            meter.isEditable = false
            meter.setAccessibilityLabel("音量")
            meter.widthAnchor.constraint(equalToConstant: 90).isActive = true
            levelMeter = meter
            views.append(meter)
        }
        return Form.wide(Form.hstack(views))
    }

    @objc private func rowPicked(_ sender: NSButton) { pick(sender.identifier?.rawValue) }
    @objc private func rowNameClicked(_ gesture: NSClickGestureRecognizer) { pick(gesture.view?.identifier?.rawValue) }

    /// 切换后麦克风管理器会发通知，由通知重建列表和音量条。
    private func pick(_ uid: String?) {
        guard let uid else { return }
        MicrophoneManager.shared.select(uid: uid)
    }

    /// 上升快、回落慢，读起来不闪。
    private func showLevel(_ peak: Float) {
        guard let levelMeter else { return }
        let target = Double(min(max(peak * 1.4, 0), 1)) * levelMeter.maxValue
        smoothedLevel = target > smoothedLevel ? smoothedLevel * 0.4 + target * 0.6 : smoothedLevel * 0.85 + target * 0.15
        levelMeter.doubleValue = smoothedLevel.rounded()
    }

    // MARK: VU meter

    private func startMeterForCurrentSelection() {
        stopMeter()
        let manager = MicrophoneManager.shared
        guard let deviceID = manager.resolvedDeviceID else { return }
        meterDeviceID = deviceID

        if manager.selectedUID != MicrophoneManager.systemDefaultUID {
            startAUHALMeter(deviceID: deviceID)
            return
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, let chan = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            var peak: Float = 0
            for i in 0..<count {
                let v = abs(chan[0][i])
                if v > peak { peak = v }
            }
            DispatchQueue.main.async { self.showLevel(peak) }
        }
        do {
            engine.prepare()
            try engine.start()
            meterEngine = engine
        } catch {
            NSLog("[MicrophonePicker] meter engine failed: %@", error.localizedDescription)
        }
    }

    private func startAUHALMeter(deviceID: AudioDeviceID) {
        var mutableDeviceID = deviceID
        var componentDescription = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &componentDescription) else {
            NSLog("[MicrophonePicker] HALOutput component not found")
            return
        }

        var unit: AudioUnit?
        var status = AudioComponentInstanceNew(component, &unit)
        guard status == noErr, let unit else {
            NSLog("[MicrophonePicker] AudioComponentInstanceNew failed: %d", Int(status))
            return
        }

        func fail(_ operation: String, _ status: OSStatus) {
            NSLog("[MicrophonePicker] %@ failed: %d", operation, Int(status))
            AudioComponentInstanceDispose(unit)
            meterFormat = nil
        }

        var enableInput: UInt32 = 1
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Input,
            1,
            &enableInput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard status == noErr else { fail("Enable AUHAL input", status); return }

        var disableOutput: UInt32 = 0
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Output,
            0,
            &disableOutput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard status == noErr else { fail("Disable AUHAL output", status); return }

        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else { fail("Set AUHAL input device", status); return }

        let sampleRate = nominalSampleRate(for: deviceID) ?? 48_000
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            fail("Create AUHAL meter format", -1)
            return
        }
        meterFormat = format
        var streamDescription = format.streamDescription.pointee
        status = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Output,
            1,
            &streamDescription,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        guard status == noErr else { fail("Set AUHAL stream format", status); return }

        var callback = AURenderCallbackStruct(
            inputProc: MicrophonePickerSheet.auhalMeterCallback,
            inputProcRefCon: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        )
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_SetInputCallback,
            kAudioUnitScope_Global,
            0,
            &callback,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard status == noErr else { fail("Set AUHAL meter callback", status); return }

        status = AudioUnitInitialize(unit)
        guard status == noErr else { fail("AudioUnitInitialize", status); return }

        meterAudioUnit = unit
        status = AudioOutputUnitStart(unit)
        guard status == noErr else {
            AudioUnitUninitialize(unit)
            fail("AudioOutputUnitStart", status)
            meterAudioUnit = nil
            return
        }
    }

    private static let auhalMeterCallback: AURenderCallback = { refCon, flags, timestamp, _, frameCount, _ in
        let picker = Unmanaged<MicrophonePickerSheet>.fromOpaque(refCon).takeUnretainedValue()
        return picker.renderAUHALMeter(flags: flags, timestamp: timestamp, frameCount: frameCount)
    }

    private func renderAUHALMeter(
        flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timestamp: UnsafePointer<AudioTimeStamp>,
        frameCount: UInt32
    ) -> OSStatus {
        guard let unit = meterAudioUnit else { return noErr }

        let byteCount = Int(frameCount) * MemoryLayout<Float>.size
        let data = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: MemoryLayout<Float>.alignment)
        defer { data.deallocate() }

        let audioBuffer = AudioBuffer(
            mNumberChannels: 1,
            mDataByteSize: UInt32(byteCount),
            mData: data
        )
        var bufferList = AudioBufferList(mNumberBuffers: 1, mBuffers: audioBuffer)
        let status = AudioUnitRender(unit, flags, timestamp, 1, frameCount, &bufferList)
        guard status == noErr else { return status }

        let samples = data.assumingMemoryBound(to: Float.self)
        let count = Int(frameCount)
        var rms: Float = 0
        var peak: Float = 0
        for i in 0..<count {
            let sample = samples[i]
            rms += sample * sample
            let v = Swift.abs(sample)
            if v > peak { peak = v }
        }
        rms = sqrt(rms / max(Float(count), 1))
        let level = min(max(peak * 3.0, rms * 12.0), 1.0)
        DispatchQueue.main.async { [weak self] in
            self?.showLevel(level)
        }
        return noErr
    }

    private func stopMeter() {
        if let e = meterEngine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        meterEngine = nil
        if let unit = meterAudioUnit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        meterAudioUnit = nil
        meterFormat = nil
        meterDeviceID = nil
    }

    private func nominalSampleRate(for deviceID: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var sampleRate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &sampleRate)
        guard status == noErr, sampleRate > 0 else { return nil }
        return sampleRate
    }

    @objc private func doneTapped() {
        dismiss()
    }

    private func dismiss() {
        guard let sheet, let parent = sheet.sheetParent else { return }
        parent.endSheet(sheet)
    }

    private func teardown() {
        stopMeter()
        NotificationCenter.default.removeObserver(self)
        onClose?()
        onClose = nil
        sheet?.delegate = nil
        sheet = nil
    }

    func windowWillClose(_ notification: Notification) {
        teardown()
    }
}

// MARK: - 工具栏

extension SettingsWindowController: NSToolbarDelegate {
    private static let historyMenuItem = NSToolbarItem.Identifier("history.more")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [Self.historyMenuItem]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.historyMenuItem else { return nil }
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        item.label = "历史记录选项"
        item.toolTip = "导出、保存时长和清空"
        item.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "历史记录选项")
        item.showsIndicator = false
        item.menu = makeHistoryPageMenu()
        return item
    }

    /// 工具栏只放当前页用得上的命令。
    fileprivate func refreshToolbar() {
        guard let toolbar = window?.toolbar else { return }
        let index = toolbar.items.firstIndex { $0.itemIdentifier == Self.historyMenuItem }
        switch (selectedPage == .history, index) {
        case (true, nil): toolbar.insertItem(withItemIdentifier: Self.historyMenuItem, at: toolbar.items.count)
        case (true, let index?): (toolbar.items[index] as? NSMenuToolbarItem)?.menu = makeHistoryPageMenu()
        case (false, let index?): toolbar.removeItem(at: index)
        case (false, nil): break
        }
    }
}
