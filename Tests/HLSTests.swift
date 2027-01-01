import XCTest
@testable import LiveCaption

final class HLSPlaylistTests: XCTestCase {
    func test_attributes() {
        let line = #"#EXT-X-KEY:METHOD=AES-128,URI="https://k.example/key?a=1,b=2",IV=0x0A"#
        XCTAssertEqual(hlsAttribute(line, "METHOD"), "AES-128")
        XCTAssertEqual(hlsAttribute(line, "URI"), "https://k.example/key?a=1,b=2")
        XCTAssertEqual(hlsAttribute(line, "IV"), "0x0A")
        XCTAssertNil(hlsAttribute(line, "MISSING"))
    }

    func test_masterPrefersSeparateAudio() {
        let text = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Other",DEFAULT=NO,URI="audio/other.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Main",DEFAULT=YES,URI="audio/main.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,AUDIO="a"
        hi.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=500000,AUDIO="a"
        lo.m3u8
        """
        XCTAssertEqual(parseHLS(text), .master(HLSMasterPlaylist(audioURI: "audio/main.m3u8", variantURIs: ["lo.m3u8", "hi.m3u8"])))
    }

    func test_mediaPlaylist() {
        let text = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:7
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="700@0"
        #EXT-X-KEY:METHOD=AES-128,URI="k.bin"
        #EXTINF:6.0,
        #EXT-X-BYTERANGE:1000@700
        a.m4s
        #EXTINF:4.5,title
        #EXT-X-BYTERANGE:500
        a.m4s
        #EXT-X-KEY:METHOD=NONE
        #EXTINF:3,
        b.m4s
        #EXT-X-ENDLIST
        """
        guard case .media(let m)? = parseHLS(text) else { return XCTFail("not a media playlist") }
        XCTAssertTrue(m.ended)
        XCTAssertEqual(m.mapURI, "init.mp4")
        XCTAssertEqual(m.mapRangeLength, 700)
        XCTAssertEqual(m.segments, [
            HLSSegment(uri: "a.m4s", start: 0, duration: 6, rangeLength: 1000, rangeOffset: 700, keyURI: "k.bin", iv: nil, sequence: 7),
            HLSSegment(uri: "a.m4s", start: 6, duration: 4.5, rangeLength: 500, rangeOffset: 1700, keyURI: "k.bin", iv: nil, sequence: 8),
            HLSSegment(uri: "b.m4s", start: 10.5, duration: 3, rangeLength: nil, rangeOffset: nil, keyURI: nil, iv: nil, sequence: 9),
        ])
    }

    func test_liveAndUnsupportedKey() {
        let text = "#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://x\"\n#EXTINF:6,\ns1.ts\n"
        guard case .media(let m)? = parseHLS(text) else { return XCTFail("not a media playlist") }
        XCTAssertFalse(m.ended)
        XCTAssertEqual(m.unsupportedKey, "SAMPLE-AES")
    }

    func test_notAPlaylist() {
        XCTAssertNil(parseHLS("<html></html>"))
    }
}

final class TSDemuxTests: XCTestCase {
    private func packet(_ head: [UInt8], fill: UInt8) -> [UInt8] {
        head + [UInt8](repeating: fill, count: 188 - head.count)
    }

    func test_extractsTheAudioStream() {
        let pat = packet([0x47, 0x40, 0x00, 0x10, 0x00, 0x00, 0xB0, 0x0D, 0x00, 0x01, 0xC1, 0x00, 0x00, 0x00, 0x01, 0xE1, 0x00, 1, 2, 3, 4], fill: 0xFF)
        let pmt = packet([0x47, 0x41, 0x00, 0x10, 0x00, 0x02, 0xB0, 0x17, 0x00, 0x01, 0xC1, 0x00, 0x00, 0xE1, 0x01, 0xF0, 0x00,
                          0x1B, 0xE1, 0x01, 0xF0, 0x00, 0x0F, 0xE1, 0x02, 0xF0, 0x00, 1, 2, 3, 4], fill: 0xFF)
        let video = packet([0x47, 0x41, 0x01, 0x10], fill: 0x11)
        let first = packet([0x47, 0x41, 0x02, 0x10, 0x00, 0x00, 0x01, 0xC0, 0x00, 0x00, 0x80, 0x80, 0x05, 9, 9, 9, 9, 9], fill: 0xAA)
        let second = packet([0x47, 0x01, 0x02, 0x10], fill: 0xBB)
        let third = packet([0x47, 0x01, 0x02, 0x30, 0x0A, 0x00] + [UInt8](repeating: 0xFF, count: 9), fill: 0xCC)
        let out = demuxTSAudio(Data(pat + pmt + video + first + second + video + third))
        XCTAssertEqual(out?.isMP3, false)
        XCTAssertEqual(out.map { [UInt8]($0.audio) },
                       [UInt8](repeating: 0xAA, count: 170) + [UInt8](repeating: 0xBB, count: 184) + [UInt8](repeating: 0xCC, count: 173))
    }

    func test_findsPacketsBehindAFakePictureHeader() {
        let packets = (0..<4).flatMap { _ in packet([0x47, 0x01, 0x02, 0x10], fill: 0x00) }
        let fake: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x47, 0x00, 0x01]
        XCTAssertEqual(tsSyncOffset(Data(fake + packets)), fake.count)
        XCTAssertEqual(tsSyncOffset(Data(packets)), 0)
        XCTAssertNil(tsSyncOffset(Data([UInt8](repeating: 0x11, count: 1000))))
    }

    func test_noAudioGivesNil() {
        XCTAssertNil(demuxTSAudio(Data([UInt8](repeating: 0, count: 400))))
    }
}

final class AESTests: XCTestCase {
    private func bytes(_ hex: String) -> Data {
        var out: [UInt8] = []
        var rest = Substring(hex)
        while rest.count >= 2 {
            out.append(UInt8(rest.prefix(2), radix: 16)!)
            rest = rest.dropFirst(2)
        }
        return Data(out)
    }

    func test_decryptsAKnownMessage() {
        // Made with: openssl enc -aes-128-cbc -K 000102…0f -iv 0f0e0d…00
        let clear = aes128CBCDecrypt(bytes("7489e0ff37e2516488c0cceb0018ab04f456fa223c11ddced3683d55599268b3"),
                                     key: bytes("000102030405060708090a0b0c0d0e0f"), iv: bytes("0f0e0d0c0b0a09080706050403020100"))
        XCTAssertEqual(clear.map { String(decoding: $0, as: UTF8.self) }, "hello hls segment")
    }

    func test_wrongKeyLengthGivesNil() {
        XCTAssertNil(aes128CBCDecrypt(Data(count: 16), key: Data(count: 3), iv: Data(count: 16)))
    }
}
