// Author: Zeno Ren
import AppKit

/// 主窗口侧栏：系统的 source list。选中样式、键盘上下键、VoiceOver 和半透明材质都由系统提供。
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

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let page = Self.rows[row] else { return nil }
        let cell = NSTableCellView()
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
