import XCTest
@testable import LiveCaption

final class WatchedFrameTests: XCTestCase {
    func test_mutedAdvertBesideTheVideoIsIgnored() {
        var w = WatchedFrame()
        XCTAssertTrue(w.follow(frame: "video", score: 3, now: 0))
        XCTAssertFalse(w.follow(frame: "ad", score: 0, now: 0.1))
        XCTAssertTrue(w.follow(frame: "video", score: 3, now: 0.25))
        XCTAssertFalse(w.follow(frame: "ad", score: 3, now: 0.3))
    }

    func test_moreLikelyFrameTakesOverAtOnce() {
        var w = WatchedFrame()
        XCTAssertTrue(w.follow(frame: "ad", score: 0, now: 0))
        XCTAssertTrue(w.follow(frame: "video", score: 3, now: 0.1))
        XCTAssertFalse(w.follow(frame: "ad", score: 0, now: 0.2))
    }

    func test_otherFrameTakesOverWhenTheFirstStopsPlaying() {
        var w = WatchedFrame()
        XCTAssertTrue(w.follow(frame: "video", score: 3, now: 0))
        XCTAssertFalse(w.follow(frame: "ad", score: 1, now: 0.5))
        XCTAssertTrue(w.follow(frame: "ad", score: 1, now: 1.6))
    }
}
