import XCTest
@testable import LiveCaption

final class MediaProbeTests: XCTestCase {
    func test_mseReport_listsMediaAndBuffers() {
        let json = #"{"frame":"m.youtube.com","media":[{"tag":"video","kind":"blob","host":"","paused":false,"t":12}],"mse":{"audio/mp4; codecs=\"mp4a.40.2\"":{"bytes":204800,"appends":5}},"net":{},"api":{"mse":false,"mms":true}}"#
        let lines = probeSummaryLines(fromJSON: json)
        XCTAssertEqual(lines, [
            "video: nạp qua JavaScript (MSE), đang phát, giây 12",
            "MSE audio/mp4; codecs=\"mp4a.40.2\": 200 KB, 5 lần nạp",
            "API: MediaSource không, ManagedMediaSource có",
        ])
    }
    func test_nativeHLSReport_showsHostAndNetworkCounts() {
        let json = #"{"frame":"example.com","media":[{"tag":"video","kind":"m3u8","host":"cdn.example.com","paused":true,"t":0}],"mse":{},"net":{"m3u8":2,"ts":7}}"#
        let lines = probeSummaryLines(fromJSON: json)
        XCTAssertEqual(lines, [
            "video: HLS gốc của iOS từ cdn.example.com, dừng, giây 0",
            "Tải qua JavaScript: m3u8×2, ts×7",
        ])
    }
    func test_invalidJSON_givesNoLines() {
        XCTAssertEqual(probeSummaryLines(fromJSON: "not json"), [])
    }
}
