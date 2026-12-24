// Author: Zeno Ren
import Cocoa
#if canImport(VoicePolishCore)
import VoicePolishCore
#endif

/// 首页的近 6 周用量：每天一根柱，高度按字数等比；没用的日子只留一小段底线。
/// 指针停在哪天，就通过 onHover 把那天交给外面显示。
final class DailyActivityChart: NSView {
    var onHover: ((ActivityRhythm.Day?) -> Void)?
    private let days: [ActivityRhythm.Day]
    private let plotHeight: CGFloat = 84
    private let labelHeight: CGFloat = 20
    private var hoverIndex: Int? {
        didSet {
            guard hoverIndex != oldValue else { return }
            needsDisplay = true
            onHover?(hoverIndex.map { days[$0] })
        }
    }

    init(days: [ActivityRhythm.Day]) {
        self.days = days
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("近 6 周每天说的字数")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: plotHeight + labelHeight) }

    /// 「12月3日 · 1,280 字 · 9 次」
    static func summary(_ day: ActivityRhythm.Day) -> String {
        guard day.chars > 0 else { return "\(shortDate(day.date, "月", "日")) · 没有使用" }
        return "\(shortDate(day.date, "月", "日")) · \(day.chars.formatted()) 字 · \(day.sessions) 次"
    }

    private static func shortDate(_ key: String, _ month: String = "/", _ day: String = "") -> String {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? "\(parts[1])\(month)\(parts[2])\(day)" : key
    }

    private func slot(_ index: Int) -> NSRect {
        let width = bounds.width / CGFloat(max(days.count, 1))
        return NSRect(x: width * CGFloat(index), y: 0, width: width, height: plotHeight)
    }

    // MARK: 指针

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoverIndex = days.indices.first { slot($0).contains(point) }
    }

    override func mouseExited(with event: NSEvent) { hoverIndex = nil }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard !days.isEmpty else { return }
        let peak = days.map(\.chars).max() ?? 0
        let top: CGFloat = 16   // 给最高值的文字留位置
        let caption: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor,
        ]
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: plotHeight - 1, width: bounds.width, height: 1).fill()
        if peak > 0 {
            NSRect(x: 0, y: top, width: bounds.width, height: 1).fill()
            let text = NSAttributedString(string: "\(peak.formatted()) 字", attributes: caption)
            text.draw(at: NSPoint(x: bounds.width - text.size().width, y: 0))
        } else {
            let text = NSAttributedString(string: "用语音输入后，这里会显示每天说了多少字", attributes: caption)
            text.draw(at: NSPoint(x: (bounds.width - text.size().width) / 2, y: (plotHeight - text.size().height) / 2))
        }

        for (index, day) in days.enumerated() where day.chars > 0 {
            let slot = slot(index)
            let height = max(3, (plotHeight - 1 - top) * CGFloat(day.chars) / CGFloat(peak))
            let width = min(10, max(3, slot.width - 3))
            let bar = NSRect(x: slot.midX - width / 2, y: plotHeight - 1 - height, width: width, height: height)
            let dimmed = hoverIndex != nil && hoverIndex != index
            NSColor.controlAccentColor.withAlphaComponent(dimmed ? 0.35 : 1).setFill()
            Self.bar(bar, radius: min(3, width / 2, height)).fill()
        }

        // 每周一标日期，最后一格标「今天」；离今天太近的那个周一不标，免得叠字
        for (index, day) in days.enumerated() {
            let isLast = index == days.count - 1
            guard isLast || (day.weekday == 2 && index < days.count - 4) else { continue }
            let text = NSAttributedString(string: isLast ? "今天" : Self.shortDate(day.date), attributes: caption)
            let x = min(max(0, slot(index).midX - text.size().width / 2), bounds.width - text.size().width)
            text.draw(at: NSPoint(x: x, y: plotHeight + 5))
        }
    }

    /// 只有顶端是圆角，底端贴着基线。
    private static func bar(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: rect.maxY))
        path.appendArc(from: NSPoint(x: rect.minX, y: rect.minY), to: NSPoint(x: rect.maxX, y: rect.minY), radius: radius)
        path.appendArc(from: NSPoint(x: rect.maxX, y: rect.minY), to: NSPoint(x: rect.maxX, y: rect.maxY), radius: radius)
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        path.close()
        return path
    }

    // MARK: 辅助功能

    override func accessibilityChildren() -> [Any]? {
        days.enumerated().map { index, day in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityLabel(Self.summary(day))
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(slot(index))
            return element
        }
    }
}
