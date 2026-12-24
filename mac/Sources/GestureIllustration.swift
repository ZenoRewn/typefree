// Author: Zeno Ren
import AppKit

/// 探索页每个用法前的小示意图：画出该在哪里按、按下去得到什么。颜色跟随主题和深浅色。
final class GestureIllustration: NSView {
    enum Kind { case dictate, ask, translate }
    private let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 124, height: 78) }

    override func draw(_ dirtyRect: NSRect) {
        let window = bounds.insetBy(dx: 0.5, dy: 0.5)
        fill(window, radius: 8, .textBackgroundColor)
        stroke(window, radius: 8, .separatorColor)
        switch kind {
        case .dictate:
            line(x: 12, y: 13, width: 58); line(x: 12, y: 21, width: 40)
            capsule(center: NSPoint(x: 62, y: 38))
            let field = NSRect(x: 12, y: 54, width: 100, height: 15)
            fill(field, radius: 4, .quaternarySystemFill)
            stroke(field, radius: 4, VPTheme.automatic.accent)
            press(at: NSPoint(x: 78, y: 61))
        case .ask:
            line(x: 12, y: 13, width: 46); line(x: 12, y: 21, width: 34); line(x: 12, y: 29, width: 42)
            let answer = NSRect(x: 66, y: 12, width: 47, height: 37)
            fill(answer, radius: 6, VPTheme.tint(VPTheme.automatic.accent, 0.16))
            symbol("sparkles", size: 9, VPTheme.automatic.accent, center: NSPoint(x: 75, y: 21))
            line(x: 82, y: 19, width: 23, VPTheme.automatic.accent)
            line(x: 72, y: 29, width: 33, VPTheme.tint(VPTheme.automatic.accent, 0.45))
            line(x: 72, y: 37, width: 24, VPTheme.tint(VPTheme.automatic.accent, 0.45))
            press(at: NSPoint(x: 38, y: 55))
            if let key = MouseHoldToTalkSettings.askKeySymbol { keycap(key, center: NSPoint(x: 17, y: 57)) }
        case .translate:
            let said = NSRect(x: 12, y: 13, width: 54, height: 21)
            fill(said, radius: 7, .tertiarySystemFill)
            text("明天见", .secondaryLabelColor, in: said)
            symbol("arrow.turn.down.right", size: 11, .secondaryLabelColor, center: NSPoint(x: 26, y: 52))
            let output = NSRect(x: 38, y: 42, width: 74, height: 21)
            fill(output, radius: 7, VPTheme.tint(VPTheme.automatic.accent, 0.16))
            text("See you", .labelColor, in: output)
        }
    }

    // MARK: 图形

    private func fill(_ rect: NSRect, radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    private func stroke(_ rect: NSRect, radius: CGFloat, _ color: NSColor) {
        color.setStroke()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).stroke()
    }

    /// 一行假文字
    private func line(x: CGFloat, y: CGFloat, width: CGFloat, _ color: NSColor = .tertiarySystemFill) {
        fill(NSRect(x: x, y: y, width: width, height: 4), radius: 2, color)
    }

    /// 录音胶囊，和真实浮窗一样是深底白波
    private func capsule(center: NSPoint) {
        let rect = NSRect(x: center.x - 23, y: center.y - 7, width: 46, height: 14)
        fill(rect, radius: 7, NSColor(white: 0.1, alpha: 1))
        for (index, height) in [3, 5, 8, 6, 9, 5, 7, 4, 3].enumerated() {
            let x = rect.minX + 9 + CGFloat(index) * 3.4
            fill(NSRect(x: x, y: center.y - CGFloat(height) / 2, width: 1.6, height: CGFloat(height)), radius: 0.8, .white)
        }
    }

    /// 按住鼠标：指针尖端一圈光晕
    private func press(at point: NSPoint) {
        for (radius, alpha) in [(11, 0.16), (6, 0.32)] as [(CGFloat, CGFloat)] {
            VPTheme.tint(VPTheme.automatic.accent, alpha).setFill()
            NSBezierPath(ovalIn: NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)).fill()
        }
        symbol("cursorarrow", size: 14, .labelColor, center: NSPoint(x: point.x + 4, y: point.y + 6))
    }

    /// 按鼠标前先按住的键
    private func keycap(_ key: String, center: NSPoint) {
        let rect = NSRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18)
        fill(rect, radius: 5, .controlBackgroundColor)
        stroke(rect, radius: 5, .tertiaryLabelColor)
        text(key, .labelColor, in: rect)
    }

    private func symbol(_ name: String, size: CGFloat, _ color: NSColor, center: NSPoint) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            .applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }
        image.draw(in: NSRect(x: center.x - image.size.width / 2, y: center.y - image.size.height / 2,
                              width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func text(_ string: String, _ color: NSColor, in rect: NSRect) {
        let value = NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: color])
        let size = value.size()
        value.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}
