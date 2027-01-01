import XCTest
@testable import LiveCaption

final class CaptionCueTests: XCTestCase {
    private func cue(_ id: Int, _ key: String, _ start: Double, _ end: Double) -> Cue {
        Cue(id: id, key: key, start: start, end: end, text: "c\(id)", translated: nil)
    }

    func test_picksLatestStartedCueOfTheWatchedStream() {
        let cues = [cue(1, "a", 0, 3), cue(2, "a", 4, 7), cue(3, "a", 9, 12)]
        XCTAssertEqual(captionCue(cues, at: 5, key: "a")?.id, 2)
    }

    func test_ignoresCuesOfOtherStreamsAtTheSameTime() {
        // An ad and the real video both start at second 0.
        let cues = [cue(1, "ad", 4, 7), cue(2, "video", 1, 3)]
        XCTAssertNil(captionCue(cues, at: 6, key: "video"))
        XCTAssertEqual(captionCue(cues, at: 6, key: "ad")?.id, 1)
    }

    func test_unknownStreamUsesAnyCue() {
        XCTAssertEqual(captionCue([cue(1, "a", 4, 7)], at: 5, key: nil)?.id, 1)
    }

    func test_noCueLongAfterItEnded() {
        XCTAssertNil(captionCue([cue(1, "a", 0, 3)], at: 10, key: "a"))
    }

    func test_noCueBeforeItStarts() {
        XCTAssertNil(captionCue([cue(1, "a", 8, 10)], at: 5, key: "a"))
    }
}
