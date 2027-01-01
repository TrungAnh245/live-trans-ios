import XCTest
@testable import LiveCaption

final class HeardRangesTests: XCTestCase {
    func test_continuousAudioIsAccepted() {
        var h = HeardRanges()
        XCTAssertTrue(h.accept(start: 5.0, duration: 0.1))
        XCTAssertTrue(h.accept(start: 5.1, duration: 0.1))
        XCTAssertTrue(h.accept(start: 5.2, duration: 0.1))
        XCTAssertEqual(h.ranges.count, 1)
        XCTAssertEqual(h.ranges[0].end, 5.3, accuracy: 0.001)
    }

    func test_goingBackOverHeardAudioIsSkippedUntilNewAudioStarts() {
        var h = HeardRanges()
        var t = 0.0
        while t < 10 { XCTAssertTrue(h.accept(start: t, duration: 0.5)); t += 0.5 }
        // Seek back to second 4.
        XCTAssertFalse(h.accept(start: 4.0, duration: 0.5))
        XCTAssertFalse(h.accept(start: 9.0, duration: 0.5))
        // Past what was heard: new again.
        XCTAssertTrue(h.accept(start: 10.0, duration: 0.5))
        XCTAssertTrue(h.accept(start: 10.5, duration: 0.5))
    }

    func test_jumpAheadStartsANewStretch() {
        var h = HeardRanges()
        XCTAssertTrue(h.accept(start: 0, duration: 1))
        XCTAssertTrue(h.accept(start: 60, duration: 1))
        XCTAssertTrue(h.accept(start: 61, duration: 1))
        XCTAssertEqual(h.ranges.count, 2)
        // Back into the first stretch.
        XCTAssertFalse(h.accept(start: 0.5, duration: 0.5))
    }
}
