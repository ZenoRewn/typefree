// Author: Zeno Ren
// 「系统设置」式的分组表单和原生控件。文字和分组底用系统语义色，强调色来自主题（AppTheme）。
import AppKit
import SwiftUI

// MARK: - 控件

/// 全 App 统一的按钮：系统按钮加上用途（主操作 / 次操作 / 破坏性）。
final class VPButton: NSButton, ThemeRefreshable {
    enum Style { case primary, secondary, danger }
    enum Size { case regular, small }
    private let style: Style

    init(title: String, style: Style = .secondary, size: Size = .regular, target: AnyObject?, action: Selector?) {
        self.style = style
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        bezelStyle = .push
        controlSize = size == .regular ? .regular : .small
        font = .systemFont(ofSize: NSFont.systemFontSize(for: controlSize))
        switch style {
        case .primary:
            refreshTheme()
            if #available(macOS 26.0, *) { tintProminence = .primary }
        case .danger: hasDestructiveAction = true
        case .secondary: break
        }
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refreshTheme() {
        if style == .primary { bezelColor = VPTheme.automatic.accentFill }
    }
}

/// 系统分段控件，选中段用主题色。
final class VPSegmentedControl: NSSegmentedControl, ThemeRefreshable {
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        refreshTheme()
    }

    func refreshTheme() { selectedSegmentBezelColor = VPTheme.automatic.accentFill }
}

/// 只有图标的按钮：平时不画边框，指针移上去才显示；必须给出文字说明。
final class SymbolButton: NSButton {
    init(_ symbol: String, label: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        imagePosition = .imageOnly
        bezelStyle = .accessoryBarAction
        showsBorderOnlyWhileMouseInside = true
        self.target = target
        self.action = action
        toolTip = label
        setAccessibilityLabel(label)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 系统开关。NSSwitch 不能换颜色，所以用 SwiftUI 的同一个系统开关，键盘和 VoiceOver 照常可用。
final class VPToggle: NSView, ThemeRefreshable {
    private final class Model: ObservableObject {
        @Published var isOn = false
        @Published var tint: Color?
        var onChange: (() -> Void)?
    }

    private struct Content: View {
        @ObservedObject var model: Model
        let label: String

        var body: some View {
            Toggle(label, isOn: Binding(get: { model.isOn }, set: { model.isOn = $0; model.onChange?() }))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .tint(model.tint)
        }
    }

    private let model = Model()

    init(label: String, isOn: Bool = false, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        model.isOn = isOn
        model.onChange = { [weak self, weak target] in
            guard let self, let action else { return }
            NSApp.sendAction(action, to: target, from: self)
        }
        refreshTheme()
        let content = NSHostingView(rootView: Content(model: model, label: label))
        content.setContentHuggingPriority(.required, for: .horizontal)
        content.setContentCompressionResistancePriority(.required, for: .horizontal)
        Form.pin(content, to: self)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var isOn: Bool {
        get { model.isOn }
        set { model.isOn = newValue }
    }

    /// 设定开关状态（不触发 action）。
    func setOn(_ on: Bool, animated: Bool) {
        if animated { withAnimation { model.isOn = on } } else { isOn = on }
    }

    func refreshTheme() {
        // 默认主题不指定颜色，由系统强调色决定
        model.tint = AppTheme.current == .standard ? nil : Color(nsColor: VPTheme.automatic.accentFill)
    }
}

/// 系统弹出按钮，选项带值；选中后回调新值。
final class VPDropdown: NSPopUpButton {
    /// `warn`：需要注意的选项（如额度已用完），前面加警告图标。
    struct Item { let value: String; let title: String; var warn = false }

    var onSelect: ((String) -> Void)?
    var selectedValue: String { selectedItem?.representedObject as? String ?? "" }

    init(label: String, items: [Item], selectedValue: String) {
        super.init(frame: .zero, pullsDown: false)
        setAccessibilityLabel(label)
        setItems(items, selectedValue: selectedValue)
        target = self
        action = #selector(picked)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)   // 长标题截断，不撑宽页面
        setContentHuggingPriority(.defaultHigh, for: .horizontal)                // 和开关并排时也不拉满整行
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setItems(_ items: [Item], selectedValue: String) {
        removeAllItems()
        for item in items {
            // addItem(withTitle:) 会去掉前面同名的项，这里直接加菜单项
            let entry = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            entry.representedObject = item.value
            if item.warn { entry.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "需要注意") }
            menu?.addItem(entry)
        }
        selectItem(at: max(0, items.firstIndex { $0.value == selectedValue } ?? 0))
    }

    @objc private func picked() {
        // 回调可能重建整页、连同这个控件一起换掉，等菜单收完再做
        let value = selectedValue
        DispatchQueue.main.async { [onSelect] in onSelect?(value) }
    }
}

// MARK: - 表单

/// 圆角分组底。用 updateLayer 取色，外观切换时系统会自动重画。
class FormGroupBox: NSView {
    static let cornerRadius: CGFloat = 12

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = Self.cornerRadius
        layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
        // 平时靠底色区分层次；用户打开「增强对比度」时再描边
        layer?.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

/// 表单页的排版零件：分组标题 + 分组框 + 行 + 脚注。
enum Form {
    static let columnWidth: CGFloat = 660
    static let inset: CGFloat = 14
    static let sectionSpacing: CGFloat = 26

    static func text(_ string: String, style: NSFont.TextStyle = .body, weight: NSFont.Weight? = nil,
                     color: NSColor = .labelColor, selectable: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: string)
        let base = NSFont.preferredFont(forTextStyle: style)
        label.font = weight.map { .systemFont(ofSize: base.pointSize, weight: $0) } ?? base
        label.textColor = color
        label.isSelectable = selectable
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    /// 次要说明文字：12pt，中文在 11pt 下偏小。
    static func note(_ string: String, color: NSColor = .secondaryLabelColor) -> NSTextField {
        text(string, style: .callout, color: color)
    }

    static func symbol(_ name: String, size: CGFloat = 15, weight: NSFont.Weight = .regular,
                       color: NSColor = .secondaryLabelColor, label: String? = nil) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: name, accessibilityDescription: label)
        view.symbolConfiguration = .init(pointSize: size, weight: weight)
        view.contentTintColor = color
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        if label == nil { view.setAccessibilityElement(false) }
        return view
    }

    static func hstack(_ views: [NSView], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = alignment
        stack.spacing = spacing
        return stack
    }

    static func vstack(_ views: [NSView], spacing: CGFloat = 4) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return view
    }

    /// 一节：标题在框外，脚注在框下。
    static func section(_ title: String? = nil, accessory: NSView? = nil, rows: [NSView], footer: String? = nil) -> NSView {
        section(title, accessory: accessory, body: group(rows), footer: footer)
    }

    static func section(_ title: String? = nil, accessory: NSView? = nil, body box: NSView, footer: String? = nil) -> NSView {
        let stack = vstack([], spacing: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        func add(_ view: NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        func padded(_ view: NSView) -> NSView {
            let wrap = NSView()
            pin(view, to: wrap, insets: NSEdgeInsets(top: 0, left: inset, bottom: 0, right: inset))
            return wrap
        }
        if title != nil || accessory != nil {
            let heading = text(title ?? "", style: .headline)
            heading.setAccessibilityRole(.staticText)
            add(padded(hstack([heading, spacer()] + (accessory.map { [$0] } ?? []))))
        }
        if let title { box.setAccessibilityLabel(title) }
        add(box)
        if let footer { add(padded(note(footer))) }
        return stack
    }

    /// 分组框：行与行之间是内缩的分隔线。
    static func group(_ rows: [NSView]) -> NSView {
        let box = FormGroupBox()
        box.setAccessibilityElement(true)
        box.setAccessibilityRole(.group)
        pin(self.rows(rows), to: box)
        return box
    }

    static func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        let wrap = NSView()
        pin(line, to: wrap, insets: NSEdgeInsets(top: 0, left: inset, bottom: 0, right: inset))
        wrap.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return wrap
    }

    /// 一行：左边标题和说明，右边一个控件。
    static func row(symbol: NSView? = nil, _ title: String, detail: String? = nil, control: NSView? = nil) -> NSView {
        let texts = vstack([text(title)], spacing: 2)
        if let detail, !detail.isEmpty { texts.addArrangedSubview(note(detail)) }
        for view in texts.arrangedSubviews { view.widthAnchor.constraint(equalTo: texts.widthAnchor).isActive = true }
        return row(symbol: symbol, content: texts, control: control)
    }

    static func row(symbol: NSView? = nil, content: NSView, control: NSView? = nil) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(content)
        var constraints = [
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            content.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            content.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 9),
        ]
        if let symbol {
            symbol.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(symbol)
            constraints += [
                symbol.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: inset),
                symbol.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                symbol.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 9),
                symbol.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
                content.leadingAnchor.constraint(equalTo: symbol.trailingAnchor, constant: 10),
            ]
        } else {
            constraints.append(content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: inset))
        }
        if let control {
            control.translatesAutoresizingMaskIntoConstraints = false
            // 控件靠右、按内容定宽，余下的宽度给文字
            (control as? NSStackView)?.setHuggingPriority(.defaultHigh, for: .horizontal)
            control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            row.addSubview(control)
            constraints += [
                content.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -16),
                control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -inset),
                control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                control.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 7),
            ]
        } else {
            constraints.append(content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -inset))
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    /// 输入框、弹出按钮这类要统一宽度的行：右侧控件占一半多。
    static func field(_ title: String, detail: String? = nil, control: NSView) -> NSView {
        let row = row(title, detail: detail, control: control)
        control.setContentHuggingPriority(.init(1), for: .horizontal)   // 宽度由下面的比例定，不能反过来收窄整列
        (control as? NSStackView)?.setHuggingPriority(.init(1), for: .horizontal)
        control.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: 0.54).isActive = true
        return row
    }

    /// 整行内容，四周留出和普通行一样的边距。
    static func wide(_ content: NSView, vertical: CGFloat = 12) -> NSView {
        let wrap = NSView()
        pin(content, to: wrap, insets: NSEdgeInsets(top: vertical, left: inset, bottom: vertical, right: inset))
        return wrap
    }

    /// 靠右的次要文字，用作行尾的当前值。
    static func value(_ string: String, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let label = NSTextField(labelWithString: string)
        label.textColor = color
        label.alignment = .right
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return label
    }

    static func pin(_ view: NSView, to container: NSView, insets: NSEdgeInsets = NSEdgeInsets()) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -insets.right),
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -insets.bottom),
        ])
    }

    /// 空状态：图标 + 一句现状 + 一句下一步。
    static func emptyState(symbol name: String, title: String, detail: String) -> NSView {
        let texts = [text(title, style: .title3, weight: .semibold), note(detail)]
        texts.forEach { $0.alignment = .center }
        let stack = vstack([symbol(name, size: 34, weight: .light, color: .tertiaryLabelColor)] + texts, spacing: 6)
        stack.alignment = .centerX
        stack.setCustomSpacing(14, after: stack.arrangedSubviews[0])
        let wrap = NSView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: wrap.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            stack.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 72),
            stack.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -72),
        ])
        return wrap
    }
}

/// 使用方法气泡里的一步。
struct FormStep {
    let symbol: String
    let title: String
    let detail: String
}

extension Form {
    /// 分步说明的气泡：不展开页面，看完点别处就收起。
    static func stepsPopover(_ steps: [FormStep]) -> NSPopover {
        let rows = steps.map { step -> NSView in
            let icon = symbol(step.symbol, size: 16, color: VPTheme.automatic.accent)
            let title = text(step.title, weight: .semibold)
            let detail = note(step.detail)
            let texts = vstack([title, detail], spacing: 2)
            detail.widthAnchor.constraint(equalToConstant: 290).isActive = true
            icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
            return hstack([icon, texts], spacing: 12, alignment: .top)
        }
        let stack = vstack(rows, spacing: 14)
        let view = NSView()
        pin(stack, to: view, insets: NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18))
        let controller = NSViewController()
        controller.view = view
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        return popover
    }
}

/// 可展开的一行：标题 + 展开箭头，展开后的内容紧跟在同一个分组里。
final class DisclosureRow: NSStackView {
    private let content: NSView
    private let button = NSButton()
    private let onToggle: ((Bool) -> Void)?

    init(_ title: String, detail: String? = nil, expanded: Bool, content: NSView, onToggle: ((Bool) -> Void)? = nil) {
        self.content = content
        self.onToggle = onToggle
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        button.bezelStyle = .pushDisclosure
        button.setButtonType(.pushOnPushOff)
        button.title = ""
        button.state = expanded ? .on : .off
        button.target = self
        button.action = #selector(toggle)
        button.setAccessibilityLabel(title)
        for view in [Form.row(title, detail: detail, control: button), content] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        content.isHidden = !expanded
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggle() {
        content.isHidden = button.state != .on
        onToggle?(button.state == .on)
    }
}

extension Form {
    /// 不带底色的一组行，用在折叠内容里。
    static func rows(_ views: [NSView], leadingSeparator: Bool = false) -> NSStackView {
        let stack = vstack([], spacing: 0)
        for (index, view) in views.enumerated() {
            if index > 0 || leadingSeparator { stack.addArrangedSubview(separator()) }
            stack.addArrangedSubview(view)
        }
        for view in stack.arrangedSubviews { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }
}

/// 系统的折叠三角加标题，点哪里都能展开。
final class DisclosureButton: NSStackView {
    private let triangle = NSButton()
    private let onToggle: (Bool) -> Void

    init(_ title: String, onToggle: @escaping (Bool) -> Void) {
        self.onToggle = onToggle
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 2
        triangle.bezelStyle = .disclosure
        triangle.setButtonType(.pushOnPushOff)
        triangle.title = ""
        triangle.target = self
        triangle.action = #selector(toggled)
        triangle.setAccessibilityLabel(title)
        let label = NSTextField(labelWithString: title)
        label.font = .preferredFont(forTextStyle: .callout)
        label.textColor = .secondaryLabelColor
        label.setAccessibilityElement(false)
        label.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(titleClicked)))
        addArrangedSubview(triangle)
        addArrangedSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggled() { onToggle(triangle.state == .on) }
    @objc private func titleClicked() { triangle.performClick(nil) }
}
