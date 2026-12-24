// Author: Zeno Ren
import AppKit

/// 主窗口侧栏：系统的 source list。键盘上下键、VoiceOver 和半透明材质都由系统提供；
/// 默认主题连选中样式也是系统的，其他主题只换图标和选中行的颜色。
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    typealias Page = SettingsWindowController.Page

    /// nil 是分组之间的空隙
    private static let rows: [Page?] = [.home, .history, .vocabulary, nil, .explore, .model, .settings, nil, .support, .about]

    /// 从上到下的页面顺序，也是 ⌘1…⌘8 的顺序
    static let pages = rows.compactMap { $0 }

    var onSelect: ((Page) -> Void)?
    private let table = NSTableView()
    private let footerHost = NSStackView()
    private var badges: [Page: Int] = [:]
    private var updating = false
    private var systemHighlight = NSTableView.SelectionHighlightStyle.regular

    /// 系统的选中底色不能指定颜色（新系统也不调用 drawSelection），主题有自己的颜色时在行底下垫一块
    private final class RowView: NSTableRowView, ThemeRefreshable {
        private let highlight = NSView()

        override init(frame: NSRect) {
            super.init(frame: frame)
            highlight.wantsLayer = true
            highlight.layer?.cornerCurve = .continuous
            if #available(macOS 26.0, *) { highlight.layer?.cornerRadius = 8 } else { highlight.layer?.cornerRadius = 5 }
            highlight.setAccessibilityElement(false)
            addSubview(highlight)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isSelected: Bool { didSet { refreshTheme() } }
        override var isEmphasized: Bool { didSet { refreshTheme() } }
        override var interiorBackgroundStyle: NSView.BackgroundStyle {
            AppTheme.current == .standard ? super.interiorBackgroundStyle : isSelected && isEmphasized ? .emphasized : .normal
        }

        override func layout() {
            super.layout()
            highlight.frame = bounds.insetBy(dx: 10, dy: 0)
        }

        func refreshTheme() {
            highlight.isHidden = AppTheme.current == .standard || !isSelected
            highlight.layer?.setAppearanceBackground(isEmphasized ? VPTheme.automatic.accentFill : .unemphasizedSelectedContentBackgroundColor)
            for column in 0..<numberOfColumns { (view(atColumn: column) as? NSTableCellView)?.backgroundStyle = interiorBackgroundStyle }
        }
    }

    /// nil 时图标用系统强调色，选中时由系统改成白色
    private final class Cell: NSTableCellView, ThemeRefreshable {
        override var backgroundStyle: NSView.BackgroundStyle { didSet { refreshTheme() } }

        func refreshTheme() {
            guard AppTheme.current != .standard else { imageView?.contentTintColor = nil; return }
            imageView?.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : VPTheme.automatic.accent
        }
    }

    override func loadView() {
        let column = NSTableColumn(identifier: .init("page"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .default
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("页面")
        systemHighlight = table.selectionHighlightStyle
        refreshTheme()

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        footerHost.orientation = .vertical
        footerHost.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 10, right: 10)

        let root = AppearanceObservingView()   // 底部卡片有图层颜色，切换外观时要重算
        for view in [scroll, footerHost] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: footerHost.topAnchor),
            footerHost.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerHost.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    /// 主题有自己的颜色时关掉系统的选中底，由 RowView 来画
    func refreshTheme() {
        table.selectionHighlightStyle = AppTheme.current == .standard ? systemHighlight : .none
    }

    func select(_ page: Page) {
        guard let row = Self.rows.firstIndex(of: page), row != table.selectedRow else { return }
        updating = true
        table.selectRowIndexes([row], byExtendingSelection: false)
        updating = false
    }

    /// 数字角标只留给需要处理的事（未读回复、可更新），不显示总数。
    func update(badges: [Page: Int], footer: NSView?) {
        if badges != self.badges {
            self.badges = badges
            table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<Self.rows.count), columnIndexes: [0])
        }
        footerHost.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let footer { footerHost.addArrangedSubview(footer) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { Self.rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { Self.rows[row] != nil }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { Self.rows[row] == nil ? 14 : 30 }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let page = Self.rows[row] else { return nil }
        let cell = Cell()
        let icon = NSImageView(image: NSImage(systemSymbolName: page.symbolName, accessibilityDescription: nil) ?? NSImage())
        let title = NSTextField(labelWithString: page.title)
        title.lineBreakMode = .byTruncatingTail
        let count = badges[page] ?? 0
        let badge = NSTextField(labelWithString: count > 0 ? "\(count)" : "")
        badge.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        badge.textColor = .secondaryLabelColor
        badge.setAccessibilityLabel(count > 0 ? "\(count) 项待查看" : nil)
        for view in [icon, title, badge] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        cell.imageView = icon
        cell.textField = title
        cell.refreshTheme()
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 22),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -6),
            badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating, Self.rows.indices.contains(table.selectedRow), let page = Self.rows[table.selectedRow] else { return }
        onSelect?(page)
    }
}
