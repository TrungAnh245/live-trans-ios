import XCTest
@testable import LiveCaption

final class RemoteLogTests: XCTestCase {
    func test_hostOnlyGetsDefaultPortAndPath() {
        XCTAssertEqual(logServerURL(from: "100.64.0.1")?.absoluteString, "http://100.64.0.1:48650/log")
    }

    func test_hostAndPort() {
        XCTAssertEqual(logServerURL(from: " 100.64.0.1:9000 ")?.absoluteString, "http://100.64.0.1:9000/log")
    }

    func test_fullAddressKeepsSchemeAndDropsPath() {
        XCTAssertEqual(logServerURL(from: "http://pc.example.ts.net:9000/x?y=1")?.absoluteString, "http://pc.example.ts.net:9000/log")
    }

    func test_emptyOrBrokenIsNil() {
        XCTAssertNil(logServerURL(from: ""))
        XCTAssertNil(logServerURL(from: "a b"))
    }
}
