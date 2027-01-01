import XCTest
@testable import LiveCaption

final class PageListTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_000_000)

    func test_newestFirstAndOneEntryPerAddress() {
        var list = PageList(limit: 10)
        list.add(title: "A", url: "https://a.example", date: day)
        list.add(title: "B", url: "https://b.example", date: day)
        list.add(title: "A again", url: "https://a.example", date: day)
        XCTAssertEqual(list.pages.map(\.title), ["A again", "B"])
        XCTAssertTrue(list.contains("https://b.example"))
    }

    func test_limitDropsTheOldest() {
        var list = PageList(limit: 2)
        for name in ["1", "2", "3"] { list.add(title: name, url: "https://\(name).example", date: day) }
        XCTAssertEqual(list.pages.map(\.title), ["3", "2"])
    }

    func test_remove() {
        var list = PageList(limit: 10)
        list.add(title: "A", url: "https://a.example", date: day)
        list.remove("https://a.example")
        XCTAssertFalse(list.contains("https://a.example"))
        XCTAssertTrue(list.pages.isEmpty)
    }
}
