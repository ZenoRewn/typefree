// Author: Zeno Ren
// 把主窗口各页和菜单栏菜单渲染成 PNG，用来检查界面。由 render_ui_previews.sh 编译和运行：
// 数据全部是编造的；钥匙串换成内存实现，主目录指向临时目录，读不到真实配置和历史。
import AppKit
import ObjectiveC

private let arguments = CommandLine.arguments
private let previewHome = ProcessInfo.processInfo.environment["TYPCHO_PREVIEW_HOME"] ?? ""

@MainActor
private final class PreviewDelegate: NSObject, SettingsWindowDelegate {
    func currentProcessingMode() -> ProcessingMode { .cloudOnly }
    func previewRecordingStyle() {}
    func setProcessingMode(_ mode: ProcessingMode) {}
    func openAccessibilitySettings() {}
    func openMicrophoneSettings() {}
    func checkForUpdates(_ sender: Any?) {}
    func pendingUpdateInfo() -> TypefreeUpdateInfo? { nil }
    func showUpdateDetails(_ sender: Any?) {}
    func recentTargetAppName() -> String? { "备忘录" }
    func debugLogTail() -> String { "" }
    func debugLog(_ message: String) {}
}

/// 预览窗口不抢前台，但控件要按“当前窗口”的样子画。
private extension NSWindow {
    @objc func preview_true() -> Bool { true }
    @objc func preview_noOrderFront(_ sender: Any?) {}
}

private func forceActiveAppearance() {
    guard let yes = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.preview_true)) else { return }
    for name in ["isKeyWindow", "isMainWindow", "_hasActiveAppearance", "_hasKeyAppearance", "hasKeyAppearance", "hasMainAppearance"] {
        if let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) {
            method_setImplementation(method, method_getImplementation(yes))
        }
    }
    if let front = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:))),
       let none = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.preview_noOrderFront(_:))) {
        method_setImplementation(front, method_getImplementation(none))
    }
}

/// 锁屏或显示器休眠时系统不绘制窗口，改由窗口自己画；半透明材质会缺失，布局、文字和颜色仍然准确。
private let drawsInProcess: Bool = {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["CGSSessionScreenIsLocked"] as? Bool == true || CGDisplayIsAsleep(CGMainDisplayID()) != 0
}()

private func disclosures(in view: NSView) -> [NSButton] {
    let own = (view as? NSButton).flatMap { [.disclosure, .pushDisclosure].contains($0.bezelStyle) && !$0.isHiddenOrHasHiddenAncestor ? $0 : nil }
    return (own.map { [$0] } ?? []) + view.subviews.flatMap(disclosures)
}

private func tables(in view: NSView) -> [NSTableView] {
    ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables)
}

private func capture(_ window: NSWindow, to path: String) {
    if drawsInProcess, let frame = window.contentView?.superview {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(frame.bounds.width * 2), pixelsHigh: Int(frame.bounds.height * 2),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        bitmap.size = frame.bounds.size
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSColor.windowBackgroundColor.setFill()
            frame.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            // 侧栏在系统的玻璃底里，整窗绘制时画不出来，单独补上
            for table in tables(in: frame) where table.style == .sourceList {
                guard let layer = table.bitmapImageRepForCachingDisplay(in: table.bounds) else { continue }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: layer)
                NSColor.windowBackgroundColor.setFill()
                NSRect(origin: .zero, size: layer.size).fill()
                NSGraphicsContext.restoreGraphicsState()
                table.cacheDisplay(in: table.bounds, to: layer)
                let rect = table.convert(table.bounds, to: frame)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                NSColor.windowBackgroundColor.setFill()
                NSRect(x: 0, y: 0, width: rect.maxX, height: frame.bounds.height).fill()
                layer.draw(in: rect)
                for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                    guard let button = window.standardWindowButton(kind), let image = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { continue }
                    button.cacheDisplay(in: button.bounds, to: image)
                    NSGraphicsContext.saveGraphicsState()
                    NSBezierPath(ovalIn: button.convert(button.bounds, to: frame).insetBy(dx: 0.5, dy: 0.5)).addClip()
                    image.draw(in: button.convert(button.bounds, to: frame))
                    NSGraphicsContext.restoreGraphicsState()
                }
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("\(path) \(bitmap.pixelsWide)x\(bitmap.pixelsHigh) in-process")
        return
    }
    typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { fatalError("no capture symbol") }
    let create = unsafeBitCast(symbol, to: Create.self)
    // optionIncludingWindow = 8；boundsIgnoreFraming = 1，bestResolution = 8
    guard let image = create(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue(),
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        print("capture failed: \(path)"); return
    }
    try? data.write(to: URL(fileURLWithPath: path))
    print("\(path) \(image.width)x\(image.height)")
}

private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

private final class MenuTarget: NSObject {
    @objc func choose(_ sender: Any?) {}
}

@MainActor
private func captureMenu(to path: String) {
    let now = Date()
    func result(_ id: String, _ ago: TimeInterval, _ app: String, _ text: String, _ original: String?) -> RecentTranscriptionResults.Item {
        let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"; stamp.locale = Locale(identifier: "en_US_POSIX")
        return .init(id: id, time: stamp.string(from: now.addingTimeInterval(-ago)), text: text, original: original, app: app)
    }
    var input = StatusMenuModel.Input(shortcut: "⇧⌥", microphones: [.init(id: "a", name: "MacBook Pro麦克风"), .init(id: "b", name: "外接麦克风")],
                                      systemMicrophone: "MacBook Pro麦克风", languages: [.init(id: "en", name: "英文")])
    input.recents = [result("1", 180, "邮件", "下周三的评审会改到周四下午三点，地点不变，麻烦帮我通知大家。", "嗯那个下周三的评审会"),
                     result("2", 2400, "备忘录", "1. 降低首页加载时间", "第一是把首页的加载时间降下来"), result("3", 90000, "日历", "好的，收到。", nil)]
    input.showsPreview = true
    input.canCorrectLastResult = true
    let menu = NSMenu()
    let target = MenuTarget()
    StatusMenuRenderer.fill(menu, with: StatusMenuModel.sections(input), target: target, action: #selector(MenuTarget.choose(_:)))
    let known = Set(NSApp.windows.map(\.windowNumber))
    let timer = Timer(timeInterval: 0.5, repeats: false) { _ in
        if let window = NSApp.windows.first(where: { $0.isVisible && !known.contains($0.windowNumber) }) { capture(window, to: path) } else { print("no menu window") }
        menu.cancelTracking()
    }
    RunLoop.current.add(timer, forMode: .eventTracking)
    menu.popUp(positioning: nil, at: NSPoint(x: 200, y: 700), in: nil)
}

private func seed(home: URL) {
    let config = home.appendingPathComponent(".config/voicepolish")
    try? FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    let settings: [String: Any] = [
        "bigasr_version": "azure_mai", "polish_provider": "azure_openai", "azure_auth_mode": "api_key",
        "azure_openai_endpoint": "https://example.openai.azure.com", "azure_openai_deployment": "my-polisher",
        "azure_speech_endpoint": "https://example.cognitiveservices.azure.com",
        "azure_openai_api_key": "preview", "azure_speech_api_key": "preview",
        "term_corrections": [
            ["target": "Typcho", "variants": ["太破", "提普秋"], "category": "其他", "source": "manual"],
            ["target": "Kubernetes", "variants": ["库伯内特斯"], "category": "其他", "source": "auto"],
            ["target": "Figma", "variants": [], "category": "其他", "source": "auto"],
            ["target": "周会纪要", "variants": ["周会记要"], "category": "其他", "source": "manual"],
            ["target": "灰度发布", "variants": ["恢度发布", "灰度发部"], "category": "其他", "source": "auto"],
        ],
    ]
    try? JSONSerialization.data(withJSONObject: settings).write(to: config.appendingPathComponent("config.json"))

    let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd"; day.locale = Locale(identifier: "en_US_POSIX")
    var records: [[String: Any]] = []
    for back in 0..<60 where back % 6 != 5 {
        let chars = 220 + (back * 7919) % 2600
        records.append(["date": day.string(from: Date().addingTimeInterval(-86400 * Double(back))),
                        "charCount": chars, "sessionCount": chars / 90 + 1, "quotaCharCount": 0])
    }
    try? JSONSerialization.data(withJSONObject: Array(records.reversed())).write(to: config.appendingPathComponent("input_stats.json"))

    let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"; stamp.locale = Locale(identifier: "en_US_POSIX")
    let samples: [(Double, String, String, String, String?)] = [
        (180, "邮件", "嗯那个下周三的评审会我们改到周四下午三点吧然后地点不变麻烦帮我跟大家说一下", "下周三的评审会改到周四下午三点，地点不变，麻烦帮我通知大家。", nil),
        (2400, "备忘录", "第一是把首页的加载时间降下来第二是补齐埋点第三是下周五之前给出灰度方案", "1. 降低首页加载时间\n2. 补齐埋点\n3. 下周五之前给出灰度方案", nil),
        (5200, "浏览器", "灰度发布和蓝绿部署有什么区别", "灰度发布是把新版本先开放给一小部分用户，观察稳定后逐步扩大；蓝绿部署是准备两套完整环境，一次性切换流量，回退更快但资源占用更高。", "ask"),
        (90000, "日历", "好的收到", "好的，收到。", nil),
        (93000, "代码编辑器", "这里加一个注释说明为什么要先停掉旧的输入流", "// 先停掉旧的输入流，避免切换设备时两路声音混在一起", nil),
        (180000, "邮件", "谢谢你的反馈我们会在下个版本里修复这个问题", "谢谢你的反馈，我们会在下个版本修复这个问题。", nil),
    ]
    if let enc = HistoryCrypto.defaultEncryptor() {
        let lines = samples.reversed().compactMap { s -> String? in
            HistoryCrypto.encodeLine(AIPolisher.PolishLog(
                time: stamp.string(from: Date().addingTimeInterval(-s.0)), app: s.1, asr: s.2, output: s.3,
                duration_ms: 1200, input_tokens: 100, output_tokens: 40, id: "p\(Int(s.0))", kind: s.4,
                thread: s.4 == nil ? nil : "t1"), enc: enc)
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: config.appendingPathComponent("polish_log.jsonl"), atomically: true, encoding: .utf8)
    }
}

@main
struct UIPreview {
    @MainActor
    static func main() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // 历史会按保留期清理，绝不能指向真实主目录
        guard !previewHome.isEmpty, home.resolvingSymlinksInPath().path == URL(fileURLWithPath: previewHome).resolvingSymlinksInPath().path else {
            fatalError("预览必须在临时主目录里运行，当前是 \(home.path)")
        }
        let output = arguments.count > 1 ? arguments[1] : previewHome
        let wanted = arguments.count > 2 ? Set(arguments[2].split(separator: ",").map(String.init)) : []
        let modes = arguments.count > 3 ? [arguments[3]] : ["light", "dark"]
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        // empty：没有任何配置和记录；narrow：窗口缩到最窄；expanded：展开所有折叠内容
        let variant = ProcessInfo.processInfo.environment["TYPCHO_PREVIEW_VARIANT"] ?? ""
        let width: CGFloat = variant == "narrow" ? 820 : 940
        let switchTo = variant == "switch" ? ThemePalette.named(ProcessInfo.processInfo.environment["TYPCHO_PREVIEW_THEME"]) : nil
        if switchTo != nil { AppTheme.select(.standard) }
        if variant != "empty" { seed(home: home) }
        let seededConfig = (try? JSONSerialization.jsonObject(with: Data(contentsOf: home.appendingPathComponent(".config/voicepolish/config.json")))) as? [String: Any]
        WhatsNewGuide.markSeen()
        forceActiveAppearance()

        let delegate = PreviewDelegate()
        let pages: [(String, SettingsWindowController.Page, CGFloat)] = [
            ("home", .home, 680), ("explore", .explore, 1000), ("history", .history, 900), ("vocabulary", .vocabulary, 860),
            ("model", .model, 1200), ("settings", .settings, 1100), ("about", .about, 680), ("support", .support, 680),
        ]
        MainWindowAppearance.applyToApp()
        for mode in ["light", "dark"] where modes.contains(mode) {
            UserDefaults.standard.set(mode, forKey: MainWindowAppearance.userDefaultsKey)
            NotificationCenter.default.post(name: MainWindowAppearance.didChangeNotification, object: nil)
            for (name, page, height) in pages where wanted.isEmpty || wanted.contains(name) || wanted.contains("\(name)-\(mode)") {
                SettingsWindowController.show(delegate: delegate, initialPage: page)
                guard let window = SettingsWindowController.shared?.window else { continue }
                window.setFrame(NSRect(x: -4000, y: -200, width: width, height: height), display: true)
                window.orderFrontRegardless()
                window.contentView?.layoutSubtreeIfNeeded()
                spin(0.7)
                if variant == "expanded", let content = window.contentView {
                    for button in disclosures(in: content) where button.state == .off { button.performClick(nil) }
                    spin(0.5)
                }
                if let switchTo { AppTheme.select(switchTo); spin(0.5) }
                if abs(window.frame.height - height) > 1 || abs(window.frame.width - width) > 1 {
                    fputs("窗口尺寸被布局锁住：\(name) 要 \(width)x\(height)，实际 \(window.frame.size)\n", stderr)
                    exit(1)
                }
                capture(window, to: "\(output)/\(name)-\(mode).png")
                if switchTo != nil { AppTheme.select(.standard) }
            }
            if wanted.contains("menu") || wanted.contains("menu-\(mode)") { captureMenu(to: "\(output)/menu-\(mode).png") }
        }
        // 只是看一遍各页再关窗，不该改动任何配置
        let config = home.appendingPathComponent(".config/voicepolish/config.json")
        SettingsWindowController.shared?.window?.close()
        spin(0.3)
        if let before = seededConfig, variant != "expanded" {
            let after = (try? JSONSerialization.jsonObject(with: Data(contentsOf: config))) as? [String: Any] ?? [:]
            let changed = Set(before.keys).union(after.keys).filter { !((before[$0] as? NSObject)?.isEqual(after[$0]) ?? (after[$0] == nil)) }
            print("配置变化：\(changed.sorted())")
        }
        exit(0)
    }
}
