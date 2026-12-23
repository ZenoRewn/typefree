import Cocoa
#if canImport(VoicePolishCore)
import VoicePolishCore
#endif

@MainActor
class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let appearanceObserver = AppearanceObservingView(frame: .zero)
    private weak var delegate: AppDelegate?
    private let micItem = NSMenuItem(title: "麦克风", action: nil, keyEquivalent: "")
    private let hotkeyHintItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    private let recentItem = NSMenuItem(title: "最近转写", action: nil, keyEquivalent: "")
    private let historyQueue = DispatchQueue(label: "ink.zeno.typefree.recent-history", qos: .utility)
    private var recentResults: [RecentTranscriptionResults.Item] = []
    private var recentRetention = AIPolisher.HistoryRetention.forever
    private var recentRevision = 0
    private var recentLoading = true
    private let previewPreference = "recent_transcriptions_show_preview"

    init(delegate: AppDelegate) {
        self.delegate = delegate
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = statusItem.button {
            button.setAccessibilityLabel("Typcho 菜单")
            button.toolTip = "Typcho · 录音、最近结果与设置"
            button.addSubview(appearanceObserver)
            appearanceObserver.onAppearanceChange = { [weak self] in self?.refreshStatusBarIcon() }
        }
        refreshStatusBarIcon()

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "开始/停止录音", action: #selector(toggleRecording), keyEquivalent: "")
            .target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "打开 Typcho", action: #selector(openSettingsCenter), keyEquivalent: "")
            .target = self
        if AppLinks.upstreamUpdatesEnabled {
            menu.addItem(withTitle: "检查更新…", action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "")
                .target = delegate
        }
        menu.addItem(NSMenuItem.separator())
        menu.addItem(recentItem)
        rebuildRecentMenu()
        menu.addItem(NSMenuItem.separator())
        menu.addItem(micItem)
        rebuildMicSubmenu()
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "纠正上次结果", action: #selector(showManualCorrection), keyEquivalent: "")
            .target = self
        menu.addItem(NSMenuItem.separator())
        updateHotkeyHint()
        menu.addItem(hotkeyHintItem)
        menu.addItem(withTitle: "打开辅助功能设置", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            .target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "退出 Typcho", action: #selector(quitApp), keyEquivalent: "q")
            .target = self
        statusItem.menu = menu

        NotificationCenter.default.addObserver(self, selector: #selector(refreshRecentResults),
                                               name: AIPolisher.historyDidChangeNotification, object: nil)
        refreshRecentResults()

        setProcessingMode(delegate.currentProcessingMode())

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onMicListOrSelectionChanged),
            name: .voicePolishMicrophoneListDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onMicListOrSelectionChanged),
            name: .voicePolishMicrophoneSelectionDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onHotkeySettingsChanged),
            name: .voicePolishHotkeyDidChange,
            object: nil
        )
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func menuWillOpen(_ menu: NSMenu) { rebuildRecentMenu() }

    @objc private func refreshRecentResults() {
        recentRevision += 1
        let revision = recentRevision
        recentResults = [] // Deleted/edited results must not remain selectable during refresh.
        recentLoading = true
        rebuildRecentMenu()
        historyQueue.async { [weak self] in
            let retention = AIPolisher.currentHistoryRetention()
            let entries = AIPolisher.historyLogFileURL().map { RecentTranscriptionResults.load(from: $0, retention: retention) } ?? []
            DispatchQueue.main.async {
                guard let self, self.recentRevision == revision else { return }
                self.recentResults = entries
                self.recentRetention = retention
                self.recentLoading = false
                self.rebuildRecentMenu()
            }
        }
    }

    private func rebuildRecentMenu() {
        let menu = NSMenu()
        let visible = recentResults.filter { RecentTranscriptionResults.isCurrent($0, retention: recentRetention) }
        let showPreview = UserDefaults.standard.bool(forKey: previewPreference)
        if visible.isEmpty {
            let empty = menu.addItem(withTitle: recentLoading ? "正在读取历史…" : "暂无转写结果", action: nil, keyEquivalent: "")
            empty.isEnabled = false
        }
        for (index, entry) in visible.enumerated() {
            let title = showPreview ? entry.preview : "第 \(index + 1) 条 · \(entry.time)"
            let item = menu.addItem(withTitle: title, action: #selector(copyRecentResult(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry
            // 按住 ⌥ 时同一行换成「复制原文」，菜单不变长。
            if let original = entry.original {
                let raw = menu.addItem(withTitle: "复制原文 · " + title, action: #selector(copyRecentOriginal(_:)), keyEquivalent: "")
                raw.target = self
                raw.representedObject = entry
                raw.isAlternate = true
                raw.keyEquivalentModifierMask = .option
                raw.toolTip = String(original.prefix(200))
            }
        }
        if visible.contains(where: { $0.original != nil }) {
            menu.addItem(withTitle: "点按复制结果，按住 ⌥ 复制原文", action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        let preview = menu.addItem(withTitle: "显示文字预览", action: #selector(toggleRecentPreview), keyEquivalent: "")
        preview.target = self
        preview.state = showPreview ? .on : .off
        menu.addItem(withTitle: "打开完整历史…", action: #selector(openHistory), keyEquivalent: "").target = self
        recentItem.submenu = menu
    }

    @objc private func copyRecentResult(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? RecentTranscriptionResults.Item,
              recentResults.contains(entry), RecentTranscriptionResults.isCurrent(entry, retention: recentRetention) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
    }

    @objc private func copyRecentOriginal(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? RecentTranscriptionResults.Item, let original = entry.original,
              recentResults.contains(entry), RecentTranscriptionResults.isCurrent(entry, retention: recentRetention) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(original, forType: .string)
    }

    @objc private func toggleRecentPreview() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: previewPreference), forKey: previewPreference)
        rebuildRecentMenu()
    }

    @objc private func openHistory() {
        guard let delegate else { return }
        DispatchQueue.main.async { SettingsWindowController.show(delegate: delegate, initialPage: .history) }
    }

    @objc private func onMicListOrSelectionChanged() {
        rebuildMicSubmenu()
        refreshStatusBarIcon()
    }

    private func rebuildMicSubmenu() {
        let mgr = MicrophoneManager.shared
        let submenu = NSMenu()

        let defaultName = mgr.systemDefaultDeviceName ?? "未知"
        let defaultItem = NSMenuItem(
            title: "跟随系统默认（\(defaultName)）",
            action: #selector(selectMicrophone(_:)),
            keyEquivalent: ""
        )
        defaultItem.target = self
        defaultItem.representedObject = MicrophoneManager.systemDefaultUID
        defaultItem.state = mgr.selectedUID == MicrophoneManager.systemDefaultUID ? .on : .off
        submenu.addItem(defaultItem)
        submenu.addItem(NSMenuItem.separator())

        for device in mgr.devices {
            let title = device.isBuiltIn ? "\(device.name)（推荐）" : device.name
            let item = NSMenuItem(title: title, action: #selector(selectMicrophone(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.uid
            item.state = mgr.selectedUID == device.uid ? .on : .off
            submenu.addItem(item)
        }

        micItem.submenu = submenu
    }

    @objc private func onHotkeySettingsChanged() {
        updateHotkeyHint()
    }

    private func updateHotkeyHint() {
        let shortcut = RecordingHotkeyShortcut.current.displayName
        let action = RecordingHotkeyBehavior.isTapToggleEnabled ? "长按/单击" : "长按"
        hotkeyHintItem.title = "快捷键：\(action) \(shortcut) 录音"
        hotkeyHintItem.isEnabled = false
    }

    private func refreshStatusBarIcon() {
        guard let baseIcon = NSImage(named: "statusbar-icon") else {
            statusItem.button?.title = "VP"
            statusItem.button?.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
            return
        }

        let displayIcon: NSImage
        if MicrophoneManager.shared.isUsingNonDefault {
            var tintedIcon: NSImage?
            statusItem.button?.effectiveAppearance.performAsCurrentDrawingAppearance {
                tintedIcon = baseIcon.withBlueDotOverlay()
            }
            displayIcon = tintedIcon ?? baseIcon
            displayIcon.isTemplate = false
        } else {
            displayIcon = baseIcon
            displayIcon.isTemplate = true
        }
        displayIcon.size = NSSize(width: 18, height: 18)
        statusItem.button?.image = displayIcon
        statusItem.button?.title = ""
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        MicrophoneManager.shared.select(uid: uid)
    }

    func setTitle(_ title: String) {
        // Don't overwrite icon with text — icon is always shown
        // Title is only used as fallback when icon isn't available
        if statusItem.button?.image == nil {
            statusItem.button?.title = title
        }
    }

    func setProcessingMode(_ mode: ProcessingMode) {
        // 处理模式选择器已从 UI 移除（应用固定云端直出）。保留方法以兼容调用方。
    }

    @objc private func toggleRecording() {
        delegate?.toggleRecording()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    @objc private func showManualCorrection() {
        DispatchQueue.main.async {
            self.delegate?.showManualCorrection()
        }
    }

    @objc private func openSettingsCenter() {
        DispatchQueue.main.async {
            self.delegate?.showSettingsCenter()
        }
    }

    @objc private func openAccessibilitySettings() {
        delegate?.openAccessibilitySettings()
    }

}

private extension NSImage {
    /// 在图标右下角合成一个小蓝点，用于状态栏角标
    func withBlueDotOverlay() -> NSImage? {
        let result = NSImage(size: size)
        result.lockFocus()
        defer { result.unlockFocus() }

        // 先把基础图标按模板着色为深色画上去
        let rect = NSRect(origin: .zero, size: size)
        NSColor.labelColor.set()
        rect.fill()
        draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1.0)

        // 角标：右下角小蓝点
        let dotDiameter = max(size.width * 0.32, 5)
        let dot = NSRect(
            x: size.width - dotDiameter,
            y: 0,
            width: dotDiameter,
            height: dotDiameter
        )
        NSColor(calibratedRed: 0.10, green: 0.55, blue: 0.95, alpha: 1).set()
        NSBezierPath(ovalIn: dot).fill()
        return result
    }
}
