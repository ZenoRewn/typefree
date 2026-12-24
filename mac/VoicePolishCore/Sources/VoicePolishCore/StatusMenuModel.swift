// Author: Zeno Ren
import Foundation

/// 状态栏菜单的内容：只决定有哪些项、写什么字、能不能点；怎么画由 App 负责。
public enum StatusMenuModel {
    public enum Command: Equatable {
        case toggleRecording, grantAccessibility
        case copyResult(id: String), copyOriginal(id: String), togglePreview, openHistory
        case selectMicrophone(id: String), selectOutputLanguage(id: String), correctLastResult
        case openWindow, openSettings, checkForUpdates, quit
    }

    public enum Activity { case idle, recording, processing }

    public struct Choice: Equatable {
        public let id: String
        public let name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public struct Input {
        public var shortcut: String
        public var tapToggle = false
        public var activity = Activity.idle
        public var accessibilityGranted = true
        public var recents: [RecentTranscriptionResults.Item] = []
        public var recentsLoading = false
        public var showsPreview = false
        public var microphones: [Choice]
        /// 空字符串表示跟随系统默认。
        public var selectedMicrophone = ""
        public var systemMicrophone: String?
        public var languages: [Choice]
        /// 空字符串表示跟随说话语言。
        public var outputLanguage = ""
        public var canCorrectLastResult = false
        public var updatesAvailable = false

        public init(shortcut: String, microphones: [Choice], systemMicrophone: String?, languages: [Choice]) {
            self.shortcut = shortcut
            self.microphones = microphones
            self.systemMicrophone = systemMicrophone
            self.languages = languages
        }
    }

    /// 按住 ⌥ 时替换原来那一行的菜单项。
    public struct Alternate: Equatable {
        public let title: String
        public let command: Command
        public init(title: String, command: Command) { self.title = title; self.command = command }
    }

    public struct Item: Equatable {
        public let title: String
        public var subtitle: String?
        public var symbol: String?
        public var command: Command?
        public var isEnabled = true
        public var isOn = false
        /// ⌘ 加这个键。
        public var key = ""
        public var alternate: Alternate?
        public var children: [Section] = []
    }

    public struct Section: Equatable {
        public var title: String?
        public var items: [Item]
    }

    public static func sections(_ input: Input, now: Date = Date()) -> [Section] {
        var first = [recording(input)]
        if !input.accessibilityGranted {
            first.append(Item(title: "允许 Typcho 输入文字…", subtitle: "需要在系统设置里打开辅助功能权限",
                              symbol: "exclamationmark.triangle", command: .grantAccessibility))
        }
        var app = [Item(title: "打开 Typcho", symbol: "macwindow", command: .openWindow),
                   Item(title: "设置…", symbol: "gearshape", command: .openSettings, key: ",")]
        if input.updatesAvailable {
            app.append(Item(title: "检查更新…", symbol: "arrow.clockwise", command: .checkForUpdates))
        }
        return [
            Section(items: first),
            Section(title: "最近转写", items: recents(input, now: now)),
            Section(items: [
                microphones(input), languages(input),
                Item(title: "纠正上次结果…", symbol: "text.badge.checkmark", command: .correctLastResult,
                     isEnabled: input.canCorrectLastResult),
            ]),
            Section(items: app),
            Section(items: [Item(title: "退出 Typcho", symbol: "power", command: .quit, key: "q")]),
        ]
    }

    private static func recording(_ input: Input) -> Item {
        switch input.activity {
        case .idle:
            return Item(title: "开始录音", subtitle: "\(input.tapToggle ? "长按或单击" : "长按") \(input.shortcut)",
                        symbol: "mic", command: .toggleRecording)
        case .recording:
            return Item(title: "停止录音", symbol: "stop.fill", command: .toggleRecording)
        case .processing:
            return Item(title: "正在转写…", symbol: "waveform", isEnabled: false)
        }
    }

    private static func recents(_ input: Input, now: Date) -> [Item] {
        var items = input.recents.map { entry -> Item in
            let title = input.showsPreview ? entry.preview
                : [HistoryTimeLabel.short(entry.time, now: now), entry.app, "\(entry.text.count) 字"]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
            return Item(title: title, symbol: "doc.on.doc", command: .copyResult(id: entry.id),
                        alternate: entry.original == nil ? nil
                            : Alternate(title: "复制原文 · " + title, command: .copyOriginal(id: entry.id)))
        }
        if items.isEmpty {
            items.append(Item(title: input.recentsLoading ? "正在读取…" : "还没有转写结果", isEnabled: false))
        } else {
            items.append(Item(title: "显示文字预览", command: .togglePreview, isOn: input.showsPreview))
        }
        items.append(Item(title: "打开完整历史…", symbol: "clock.arrow.circlepath", command: .openHistory))
        return items
    }

    private static func microphones(_ input: Input) -> Item {
        let system = input.systemMicrophone ?? "未知设备"
        let current: String
        if input.selectedMicrophone.isEmpty {
            current = "系统默认（\(system)）"
        } else {
            current = input.microphones.first { $0.id == input.selectedMicrophone }?.name
                ?? "所选设备未连接，暂用\(system)"
        }
        let follow = Item(title: "跟随系统默认（\(system)）", command: .selectMicrophone(id: ""),
                          isOn: input.selectedMicrophone.isEmpty)
        return Item(title: "麦克风", subtitle: current, symbol: "mic", children: [
            Section(items: [follow]),
            Section(items: input.microphones.map {
                Item(title: $0.name, command: .selectMicrophone(id: $0.id), isOn: $0.id == input.selectedMicrophone)
            }),
        ])
    }

    private static func languages(_ input: Input) -> Item {
        let selected = input.languages.first { $0.id == input.outputLanguage }
        return Item(title: "输出语言", subtitle: selected?.name ?? "跟随说话语言", symbol: "globe", children: [
            Section(items: [Item(title: "跟随说话语言", command: .selectOutputLanguage(id: ""), isOn: selected == nil)]),
            Section(items: input.languages.map {
                Item(title: $0.name, command: .selectOutputLanguage(id: $0.id), isOn: $0.id == selected?.id)
            }),
        ])
    }
}
