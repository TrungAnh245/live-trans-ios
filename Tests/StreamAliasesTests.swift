import XCTest
@testable import LiveCaption

final class StreamAliasesTests: XCTestCase {
    func test_sameContentThroughNewStream_isTheOldStream() {
        var s = StreamAliases()
        XCTAssertNil(s.note(key: "a", contentID: "0/x"))
        XCTAssertNil(s.note(key: "a", contentID: "100/y"))
        XCTAssertEqual(s.note(key: "b", contentID: "100/y"), "a")
        XCTAssertEqual(s.canonical("b"), "a")
        // Reported once only.
        XCTAssertNil(s.note(key: "b", contentID: "0/x"))
    }

    func test_differentContent_staysSeparate() {
        var s = StreamAliases()
        XCTAssertNil(s.note(key: "ad", contentID: "0/x"))
        XCTAssertNil(s.note(key: "video", contentID: "0/z"))
        XCTAssertEqual(s.canonical("video"), "video")
    }

    func test_repeatFoundLate_movesEarlierContentToo() {
        var s = StreamAliases()
        XCTAssertNil(s.note(key: "a", contentID: "100/y"))
        XCTAssertNil(s.note(key: "b", contentID: "200/new"))
        XCTAssertEqual(s.note(key: "b", contentID: "100/y"), "a")
        // What b brought first now belongs to a: a third stream repeating it joins a.
        XCTAssertEqual(s.note(key: "c", contentID: "200/new"), "a")
    }

    func test_sameStreamRepeatingItself_isNotAnAlias() {
        var s = StreamAliases()
        XCTAssertNil(s.note(key: "a", contentID: "0/x"))
        XCTAssertNil(s.note(key: "a", contentID: "0/x"))
        XCTAssertEqual(s.canonical("a"), "a")
    }
}
