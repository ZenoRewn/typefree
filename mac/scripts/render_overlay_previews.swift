// Author: Zeno Ren
// Compile with Sources/OverlayWindow.swift. Uses the production layer renderer,
// synthetic levels, and no microphone/network access or preference changes.
import AppKit
import QuartzCore

@main
struct OverlayPreviewRenderer {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            fatalError("Usage: overlay-preview /path/to/preview.png")
        }
        _ = NSApplication.shared
        let width = 820, height = 430
        let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: canvas)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: 2, y: 2)
        NSColor(white: 0.09, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 14, color: NSColor = .white) {
            (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color
            ])
        }
        label("Typcho · 录音浮窗", x: 28, y: 386, size: 21)
        let scenarios: [(String, OverlayState)] = [("录音", .recording), ("处理中", .processing(message: "整理中")), ("失败", .error(message: "测试"))]
        for (column, style) in OverlayStyle.allCases.enumerated() {
            let x = CGFloat(150 + column * 224)
            label(style.title, x: x + 27, y: 348)
            for (row, scenario) in scenarios.enumerated() {
                let y = CGFloat(249 - row * 92)
                if column == 0 { label(scenario.0, x: 28, y: y + 37, size: 13, color: .lightGray) }
                let view = SiriCapsuleView(frame: NSRect(x: 0, y: 0, width: 176, height: 90), style: style, controlsMode: .buttons)
                view.recordingControls = .hidden
                view.update(state: scenario.1)
                view.updateAudioLevel(0.5)
                RunLoop.current.run(until: Date().addingTimeInterval(0.18))
                view.layoutSubtreeIfNeeded()
                CATransaction.flush()
                context.cgContext.saveGState()
                context.cgContext.translateBy(x: x, y: y)
                view.layer?.render(in: context.cgContext)
                context.cgContext.restoreGState()
                view.stopAnimations()
            }
        }
        label("Author: Zeno Ren · Production renderer / synthetic audio level", x: 28, y: 18, size: 11, color: .lightGray)
        NSGraphicsContext.restoreGraphicsState()
        try canvas.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}
