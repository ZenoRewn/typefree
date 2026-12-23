// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class PasteFocusTests: XCTestCase {
    private func classify(_ role: String, subrole: String = "", acceptsText: Bool = false,
                          ancestors: [(String, String)] = []) -> PasteFocus {
        var chain = ancestors.map { PasteFocus.Element(role: $0.0, subrole: $0.1) }.makeIterator()
        return PasteFocus.classify(.init(role: role, subrole: subrole, acceptsText: acceptsText)) { chain.next() }
    }

    func testAnythingThatAcceptsTextIsEditable() {
        XCTAssertEqual(classify("AXTextArea", acceptsText: true), .editable)
        XCTAssertEqual(classify("AXGroup", acceptsText: true, ancestors: [("AXWebArea", "")]), .editable)
    }

    func testFinderDesktopIsNotEditable() {
        XCTAssertEqual(classify("AXGroup", ancestors: [("AXScrollArea", ""), ("AXApplication", "")]), .notEditable)
        XCTAssertEqual(classify("AXButton", ancestors: [("AXWindow", ""), ("AXApplication", "")]), .notEditable)
    }

    func testWebContentIsJudgedAfterPasting() {
        XCTAssertEqual(classify("AXWebArea"), .webNotEditable)
        XCTAssertEqual(classify("AXGroup", subrole: "AXDocumentArticle"), .webNotEditable)
        XCTAssertEqual(classify("AXButton", ancestors: [("AXGroup", ""), ("AXGroup", "AXLandmarkMain")]), .webNotEditable)
        XCTAssertEqual(classify("AXButton", ancestors: [("AXGroup", ""), ("AXWebArea", "")]), .webNotEditable)
    }

    /// 微信这类 App 不暴露结构。读不到不等于不能粘，必须照常粘贴。
    func testAnythingUncertainKeepsTheNormalPaste() {
        for role in ["AXWindow", "AXApplication", "?"] {
            XCTAssertEqual(classify(role, ancestors: [("AXApplication", "")]), .unknown, role)
        }
        XCTAssertEqual(classify("AXGroup"), .unknown, "祖先读不到")
        XCTAssertEqual(classify("AXCustomCanvas", ancestors: [("AXWindow", ""), ("AXApplication", "")]), .unknown)
        let deep = Array(repeating: ("AXGroup", ""), count: 20) + [("AXApplication", "")]
        XCTAssertEqual(classify("AXGroup", ancestors: deep), .unknown, "层数太深，不像原生控件")
        var visited = 0
        XCTAssertEqual(PasteFocus.classify(.init(role: "AXGroup")) { visited += 1; return .init(role: "AXGroup") }, .unknown)
        XCTAssertLessThanOrEqual(visited, 40, "不能无限往上找")
    }
}
