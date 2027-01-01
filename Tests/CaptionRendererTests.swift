import XCTest
@testable import LiveCaption

final class CaptionRendererTests: XCTestCase {
    func test_wrap_longEnglish_keepsLastLines() {
        let lines = wrapCaption("one two three four five six seven eight nine ten", maxLines: 2, maxCharsPerLine: 10)
        XCTAssertEqual(lines, ["eight nine", "ten"])
    }
    func test_wrap_cjkWithoutSpaces_wrapsByCharacter() {
        let lines = wrapCaption("今日は天気がいいですね", maxLines: 5, maxCharsPerLine: 10)
        XCTAssertEqual(lines, ["今日は天気", "がいいです", "ね"])
    }
    func test_wrap_empty_returnsEmpty() {
        XCTAssertEqual(wrapCaption("", maxLines: 3, maxCharsPerLine: 10), [])
        XCTAssertEqual(wrapCaption("   ", maxLines: 3, maxCharsPerLine: 10), [])
    }
    func test_wrap_exactFit_noExtraLine() {
        XCTAssertEqual(wrapCaption("abcde fghij", maxLines: 3, maxCharsPerLine: 11), ["abcde fghij"])
    }
    func test_wrap_wordLongerThanLine_isSplit() {
        XCTAssertEqual(wrapCaption("abcdefghijkl", maxLines: 3, maxCharsPerLine: 5), ["abcde", "fghij", "kl"])
    }
    func test_render_returnsBufferOfExpectedSize() {
        let pb = CaptionRenderer().render(original: "hello", translated: "xin chào")
        XCTAssertNotNil(pb)
        XCTAssertEqual(CVPixelBufferGetWidth(pb!), Int(CaptionRenderer.size.width))
        XCTAssertEqual(CVPixelBufferGetHeight(pb!), Int(CaptionRenderer.size.height))
    }
}
