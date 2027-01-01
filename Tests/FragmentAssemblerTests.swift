import XCTest
@testable import LiveCaption

final class FragmentAssemblerTests: XCTestCase {
    private func box(_ type: String, payload: Int, fill: UInt8) -> [UInt8] {
        let size = 8 + payload
        return [UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]
            + Array(type.utf8) + [UInt8](repeating: fill, count: payload)
    }

    func test_initThenFragment_givesOneFile() {
        let ftyp = box("ftyp", payload: 12, fill: 1), moov = box("moov", payload: 40, fill: 2)
        let moof = box("moof", payload: 20, fill: 3), mdat = box("mdat", payload: 100, fill: 4)
        var a = FragmentAssembler()
        let out = a.append(Data(ftyp + moov + moof + mdat))
        XCTAssertEqual(out, [Data(ftyp + moov + moof + mdat)])
    }

    func test_chunksCutAnywhere_giveTheSameFiles() {
        let ftyp = box("ftyp", payload: 12, fill: 1), moov = box("moov", payload: 40, fill: 2)
        let f1 = box("moof", payload: 20, fill: 3) + box("mdat", payload: 100, fill: 4)
        let f2 = box("styp", payload: 8, fill: 9) + box("sidx", payload: 16, fill: 9) + box("moof", payload: 24, fill: 5) + box("mdat", payload: 60, fill: 6)
        let all = ftyp + moov + f1 + f2
        var a = FragmentAssembler()
        var out: [Data] = []
        var i = 0
        while i < all.count {
            let end = min(i + 7, all.count)
            out += a.append(Data(all[i..<end]))
            i = end
        }
        let secondFragment = box("moof", payload: 24, fill: 5) + box("mdat", payload: 60, fill: 6)
        XCTAssertEqual(out, [Data(ftyp + moov + f1), Data(ftyp + moov + secondFragment)])
    }

    func test_fragmentWithoutInit_givesNothing() {
        var a = FragmentAssembler()
        XCTAssertEqual(a.append(Data(box("moof", payload: 20, fill: 3) + box("mdat", payload: 50, fill: 4))), [])
    }

    func test_garbage_isDroppedAndLaterDataStillWorks() {
        var a = FragmentAssembler()
        XCTAssertEqual(a.append(Data([0x1A, 0x45, 0xDF, 0xA3, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00])), [])
        let ftyp = box("ftyp", payload: 12, fill: 1), moov = box("moov", payload: 40, fill: 2)
        let frag = box("moof", payload: 20, fill: 3) + box("mdat", payload: 30, fill: 4)
        XCTAssertEqual(a.append(Data(ftyp + moov + frag)), [Data(ftyp + moov + frag)])
    }

    func test_resetMidBox_keepsInitSegment() {
        let ftyp = box("ftyp", payload: 12, fill: 1), moov = box("moov", payload: 40, fill: 2)
        var a = FragmentAssembler()
        _ = a.append(Data(ftyp + moov + box("moof", payload: 20, fill: 3).prefix(10)))
        a.reset()
        let frag = box("moof", payload: 20, fill: 7) + box("mdat", payload: 30, fill: 8)
        XCTAssertEqual(a.append(Data(frag)), [Data(ftyp + moov + frag)])
    }
}
