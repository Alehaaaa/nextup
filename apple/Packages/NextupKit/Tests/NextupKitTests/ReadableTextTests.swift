import XCTest
@testable import NextupKit

final class ReadableTextTests: XCTestCase {
    func testRepairsUTF8ReadAsWindows1252() {
        XCTAssertEqual("CafÃ©".readable, "Café")
        XCTAssertEqual("La seÃ±ora".readable, "La señora")
        XCTAssertEqual("Itâ€™s".readable, "It’s")
    }

    func testLeavesCorrectTextAlone() {
        XCTAssertEqual("Ärger".readable, "Ärger")
        XCTAssertEqual("Café".readable, "Café")
        XCTAssertEqual("Tom & Jerry".readable, "Tom & Jerry")
    }

    func testDecodesHTMLEntities() {
        XCTAssertEqual("Fast &amp; Furious".readable, "Fast & Furious")
        XCTAssertEqual("It&#39;s".readable, "It's")
        XCTAssertEqual("Am&eacute;lie &#x2014; Paris".readable, "Amélie — Paris")
    }
}
