// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class ThemePaletteTests: XCTestCase {
    private var colored: [(ThemePalette, ThemePalette.Shade)] {
        ThemePalette.all.flatMap { palette in [palette.light, palette.dark].compactMap { $0 }.map { (palette, $0) } }
    }

    func testFirstThemeIsTheSystemOneAndUnknownValuesFallBackToIt() {
        XCTAssertEqual(ThemePalette.all.first, ThemePalette.standard)
        XCTAssertNil(ThemePalette.standard.light)
        XCTAssertNil(ThemePalette.standard.dark)
        XCTAssertEqual(ThemePalette.named(nil), .standard)
        XCTAssertEqual(ThemePalette.named("已删除的主题"), .standard)
        for palette in ThemePalette.all { XCTAssertEqual(ThemePalette.named(palette.id), palette) }
    }

    func testThemesAreDistinctAndCompleteInBothAppearances() {
        XCTAssertEqual(Set(ThemePalette.all.map(\.id)).count, ThemePalette.all.count)
        XCTAssertEqual(Set(ThemePalette.all.map(\.title)).count, ThemePalette.all.count)
        for palette in ThemePalette.all.dropFirst() {
            XCTAssertNotNil(palette.light, palette.title)
            XCTAssertNotNil(palette.dark, palette.title)
        }
    }

    /// WCAG AA：文字 4.5，控件边界 3
    func testEveryThemeStaysReadable() {
        XCTAssertFalse(colored.isEmpty)
        for (palette, shade) in colored {
            XCTAssertGreaterThanOrEqual(ThemePalette.contrast(0xFFFFFF, shade.fill), 4.5, "\(palette.title)：按钮上的白字")
            XCTAssertGreaterThanOrEqual(ThemePalette.contrast(shade.tint, shade.window), 4.5, "\(palette.title)：强调色文字和图标")
            XCTAssertGreaterThanOrEqual(ThemePalette.contrast(shade.fill, shade.window), 3, "\(palette.title)：开关和按钮")
        }
    }

    func testWindowTintsStayCloseToTheSystemLightAndDarkBackgrounds() {
        for palette in ThemePalette.all {
            if let light = palette.light { XCTAssertGreaterThan(ThemePalette.contrast(light.window, 0x000000), 18, palette.title) }
            if let dark = palette.dark { XCTAssertGreaterThan(ThemePalette.contrast(dark.window, 0xFFFFFF), 13, palette.title) }
        }
    }

    func testContrastMatchesKnownValues() {
        XCTAssertEqual(ThemePalette.contrast(0x000000, 0xFFFFFF), 21, accuracy: 0.01)
        XCTAssertEqual(ThemePalette.contrast(0x777777, 0xFFFFFF), 4.48, accuracy: 0.01)
        XCTAssertEqual(ThemePalette.contrast(0x123456, 0x123456), 1, accuracy: 0.001)
    }
}
