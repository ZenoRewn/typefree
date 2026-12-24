import Cocoa
#if canImport(VoicePolishCore)
import VoicePolishCore
#endif

/// 把 StatusMenuModel 画成系统菜单。图标是否显示交给系统决定（macOS 27 起菜单默认不显示图标），
/// 只有需要处理的提醒始终带图标。
enum StatusMenuRenderer {
    static func fill(_ menu: NSMenu, with sections: [StatusMenuModel.Section], target: AnyObject, action: Selector) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        for section in sections where !section.items.isEmpty {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            if let title = section.title { menu.addItem(.sectionHeader(title: title)) }
            for item in section.items {
                menu.addItem(makeItem(item, target: target, action: action))
                if let alternate = item.alternate {
                    let entry = NSMenuItem(title: alternate.title, action: action, keyEquivalent: "")
                    entry.target = target
                    entry.representedObject = alternate.command
                    entry.isAlternate = true
                    entry.keyEquivalentModifierMask = .option
                    menu.addItem(entry)
                }
            }
        }
    }

    private static func makeItem(_ item: StatusMenuModel.Item, target: AnyObject, action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: item.title, action: item.command == nil ? nil : action, keyEquivalent: item.key)
        entry.target = target
        entry.representedObject = item.command
        entry.state = item.isOn ? .on : .off
        entry.isEnabled = item.isEnabled
        if let subtitle = item.subtitle {
            if #available(macOS 14.4, *) { entry.subtitle = subtitle } else { entry.toolTip = subtitle }
        }
        if let symbol = item.symbol { entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        if #available(macOS 27.0, *), item.command == .grantAccessibility { entry.preferredImageVisibility = .visible }
        if !item.children.isEmpty {
            let submenu = NSMenu()
            fill(submenu, with: item.children, target: target, action: action)
            entry.submenu = submenu
        }
        return entry
    }
}

@MainActor
class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let appearanceObserver = AppearanceObservingView(frame: .zero)
    private weak var delegate: AppDelegate?

    private let historyQueue = DispatchQueue(label: "ink.zeno.typefree.recent-history", qos: .utility)
    private var recentResults: [RecentTranscriptionResults.Item] = []
    private var recentRetention = AIPolisher.HistoryRetention.forever
    private var recentRevision = 0
    private var recentLoading = true
    private var isMenuOpen = false
    private let previewPreference = "recent_transcriptions_show_preview"

    init(delegate: AppDelegate) {
        self.delegate = delegate
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = statusItem.button {
            button.setAccessibilityLabel("Typcho")
            button.toolTip = "Typcho"
            button.addSubview(appearanceObserver)
            appearanceObserver.onAppearanceChange = { [weak self] in self?.refreshStatusBarIcon() }
        }
        refreshStatusBarIcon()
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenu()
        refreshRecentResults()

        for (name, action) in [
            (AIPolisher.historyDidChangeNotification, #selector(refreshRecentResults)),
            (.voicePolishMicrophoneListDidChange, #selector(microphoneChanged)),
            (.voicePolishMicrophoneSelectionDidChange, #selector(microphoneChanged)),
        ] {
            NotificationCenter.default.addObserver(self, selector: action, name: name, object: nil)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - 菜单内容

    func menuNeedsUpdate(_ menu: NSMenu) { rebuildMenu() }
    func menuWillOpen(_ menu: NSMenu) { isMenuOpen = true }
    func menuDidClose(_ menu: NSMenu) { isMenuOpen = false }

    /// 平时在打开前现做；菜单开着时数据变了才就地更新。
    private func rebuildMenu() {
        StatusMenuRenderer.fill(menu, with: StatusMenuModel.sections(menuInput()), target: self, action: #selector(menuItemChosen(_:)))
    }

    private func menuInput() -> StatusMenuModel.Input {
        let microphones = MicrophoneManager.shared
        var input = StatusMenuModel.Input(
            shortcut: RecordingHotkeyShortcut.current.displayName,
            microphones: microphones.devices.map { .init(id: $0.uid, name: $0.name) },
            systemMicrophone: microphones.systemDefaultDeviceName,
            languages: OutputLanguage.configured().filter(\.enabled).map { .init(id: $0.id, name: $0.name) })
        input.tapToggle = RecordingHotkeyBehavior.isTapToggleEnabled
        input.activity = delegate?.recordingActivity ?? .idle
        input.accessibilityGranted = delegate?.onboardingHasAccessibility() ?? true
        input.recents = recentResults.filter { RecentTranscriptionResults.isCurrent($0, retention: recentRetention) }
        input.recentsLoading = recentLoading
        input.showsPreview = UserDefaults.standard.bool(forKey: previewPreference)
        input.selectedMicrophone = microphones.preferredUID == MicrophoneManager.systemDefaultUID ? "" : microphones.preferredUID
        input.outputLanguage = OutputLanguage.defaultLanguage()?.id ?? ""
        input.canCorrectLastResult = delegate?.canCorrectLastResult ?? false
        input.updatesAvailable = AppLinks.upstreamUpdatesEnabled
        return input
    }

    @objc private func menuItemChosen(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? StatusMenuModel.Command else { return }
        // 等菜单完全收起再执行，窗口和提示才不会被挡住
        DispatchQueue.main.async { [weak self] in self?.perform(command) }
    }

    private func perform(_ command: StatusMenuModel.Command) {
        guard let delegate else { return }
        switch command {
        case .toggleRecording: delegate.toggleRecording()
        case .grantAccessibility: delegate.openAccessibilitySettings()
        case .copyResult(let id): copy(recentResult(id)?.text)
        case .copyOriginal(let id): copy(recentResult(id)?.original)
        case .togglePreview:
            UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: previewPreference), forKey: previewPreference)
        case .openHistory: SettingsWindowController.show(delegate: delegate, initialPage: .history)
        case .selectMicrophone(let id): MicrophoneManager.shared.select(uid: id.isEmpty ? MicrophoneManager.systemDefaultUID : id)
        case .selectOutputLanguage(let id):
            VoicePolishConfig.shared.save(value: id, forKey: OutputLanguage.defaultConfigKey)
            SettingsWindowController.shared?.outputLanguageDidChange()
        case .correctLastResult: delegate.showManualCorrection()
        case .openWindow: delegate.showSettingsCenter()
        case .openSettings: SettingsWindowController.show(delegate: delegate, initialPage: .settings)
        case .checkForUpdates: delegate.checkForUpdates(nil)
        case .quit: NSApp.terminate(nil)
        }
    }

    // MARK: - 最近转写

    @objc private func refreshRecentResults() {
        recentRevision += 1
        let revision = recentRevision
        recentResults = [] // Deleted/edited results must not remain selectable during refresh.
        recentLoading = true
        historyQueue.async { [weak self] in
            let retention = AIPolisher.currentHistoryRetention()
            let entries = AIPolisher.historyLogFileURL().map { RecentTranscriptionResults.load(from: $0, retention: retention) } ?? []
            DispatchQueue.main.async {
                guard let self, self.recentRevision == revision else { return }
                self.recentResults = entries
                self.recentRetention = retention
                self.recentLoading = false
                if self.isMenuOpen { self.rebuildMenu() }
            }
        }
    }

    /// 菜单打开期间记录可能被删除或过期，复制前再核对一次。
    private func recentResult(_ id: String) -> RecentTranscriptionResults.Item? {
        recentResults.first { $0.id == id && RecentTranscriptionResults.isCurrent($0, retention: recentRetention) }
    }

    private func copy(_ text: String?) {
        guard let text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - 图标

    @objc private func microphoneChanged() {
        refreshStatusBarIcon()
        if isMenuOpen { rebuildMenu() }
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
                tintedIcon = baseIcon.withAccentDotOverlay()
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
}

private extension NSImage {
    /// 在图标右下角合成一个强调色小圆点，用于状态栏角标
    func withAccentDotOverlay() -> NSImage? {
        let result = NSImage(size: size)
        result.lockFocus()
        defer { result.unlockFocus() }

        // 先把基础图标按模板着色为深色画上去
        let rect = NSRect(origin: .zero, size: size)
        NSColor.labelColor.set()
        rect.fill()
        draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1.0)

        // 角标：右下角强调色小圆点
        let dotDiameter = max(size.width * 0.32, 5)
        let dot = NSRect(
            x: size.width - dotDiameter,
            y: 0,
            width: dotDiameter,
            height: dotDiameter
        )
        NSColor.controlAccentColor.set()
        NSBezierPath(ovalIn: dot).fill()
        return result
    }
}
