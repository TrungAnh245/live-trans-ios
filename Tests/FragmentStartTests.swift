import XCTest
@testable import LiveCaption

final class FragmentStartTests: XCTestCase {
    private func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let size = 8 + payload.count
        return [UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)] + Array(type.utf8) + payload
    }
    private func be(_ v: UInt64, bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8(v >> UInt64(8 * (bytes - 1 - $0)) & 0xFF) }
    }
    private func initSegment(timescale: UInt64, version: UInt8 = 0) -> [UInt8] {
        let times = version == 1 ? 16 : 8
        let mdhd = box("mdhd", [version, 0, 0, 0] + [UInt8](repeating: 0, count: times) + be(timescale, bytes: 4) + be(0, bytes: version == 1 ? 8 : 4))
        let trak = box("trak", box("tkhd", [UInt8](repeating: 0, count: 20)) + box("mdia", mdhd + box("hdlr", [0, 0, 0, 0])))
        return box("ftyp", [1, 2, 3, 4]) + box("moov", box("mvhd", [UInt8](repeating: 0, count: 24)) + trak)
    }
    private func fragment(decodeTime: UInt64, version: UInt8) -> [UInt8] {
        let tfdt = box("tfdt", [version, 0, 0, 0] + be(decodeTime, bytes: version == 1 ? 8 : 4))
        let traf = box("traf", box("tfhd", [0, 0, 0, 0, 0, 0, 0, 1]) + tfdt + box("trun", [0, 0, 0, 0]))
        return box("moof", box("mfhd", [0, 0, 0, 0, 0, 0, 0, 1]) + traf) + box("mdat", [9, 9, 9])
    }

    func test_decodeTimeOverTimescale() {
        let file = Data(initSegment(timescale: 44100) + fragment(decodeTime: 441_000, version: 0))
        XCTAssertEqual(mp4FragmentStart(file) ?? -1, 10.0, accuracy: 0.0001)
    }

    func test_64BitDecodeTimeAndVersion1Header() {
        let file = Data(initSegment(timescale: 48000, version: 1) + fragment(decodeTime: 48000 * 7200, version: 1))
        XCTAssertEqual(mp4FragmentStart(file) ?? -1, 7200.0, accuracy: 0.0001)
    }

    func test_missingBoxesGiveNil() {
        XCTAssertNil(mp4FragmentStart(Data(initSegment(timescale: 44100))))
        XCTAssertNil(mp4FragmentStart(Data(fragment(decodeTime: 5, version: 0))))
        XCTAssertNil(mp4FragmentStart(Data([0, 0, 0, 3, 1, 2])))
    }
}
