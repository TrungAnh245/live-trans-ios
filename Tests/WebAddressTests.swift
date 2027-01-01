import XCTest
@testable import LiveCaption

final class WebAddressTests: XCTestCase {
    func test_bareDomain_getsHttps() {
        XCTAssertEqual(webAddress(from: "youtube.com")?.absoluteString, "https://youtube.com")
    }
    func test_fullURL_isKept() {
        XCTAssertEqual(webAddress(from: "https://m.youtube.com/watch?v=abc")?.absoluteString, "https://m.youtube.com/watch?v=abc")
        XCTAssertEqual(webAddress(from: "http://example.com")?.absoluteString, "http://example.com")
    }
    func test_surroundingSpaces_areTrimmed() {
        XCTAssertEqual(webAddress(from: "  youtube.com \n")?.absoluteString, "https://youtube.com")
    }
    func test_words_becomeSearch() {
        let url = webAddress(from: "học tiếng anh")
        XCTAssertEqual(url?.host, "www.google.com")
        XCTAssertEqual(URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value, "học tiếng anh")
    }
    func test_singleWordWithoutDot_becomesSearch() {
        XCTAssertEqual(webAddress(from: "youtube")?.host, "www.google.com")
    }
    func test_empty_isNil() {
        XCTAssertNil(webAddress(from: ""))
        XCTAssertNil(webAddress(from: "   "))
    }
}
