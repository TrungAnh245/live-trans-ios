import AVFoundation
import Foundation
import WebKit

/// Rebuilds decodable MP4 files from the byte chunks a page appends to an audio SourceBuffer.
/// Chunks can be cut anywhere, so bytes are buffered until whole top-level boxes are available.
/// Every finished fragment (moof + mdat) is returned as one file: init segment + fragment.
struct FragmentAssembler {
    private var pending: [UInt8] = []
    private var ftyp: [UInt8] = []
    private var moof: [UInt8]?
    private(set) var initSegment: [UInt8]?

    /// Forget partial data (the page aborted its append); the init segment stays valid.
    mutating func reset() {
        pending.removeAll()
        moof = nil
    }

    mutating func append(_ data: Data) -> [Data] {
        pending.append(contentsOf: data)
        var out: [Data] = []
        while pending.count >= 8 {
            var size = Int(pending[0]) << 24 | Int(pending[1]) << 16 | Int(pending[2]) << 8 | Int(pending[3])
            let typeBytes = pending[4..<8]
            guard typeBytes.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x20 }) else {
                // Not at a box boundary (garbage or an unsupported container): drop what we have.
                reset()
                break
            }
            if size == 1 {
                guard pending.count >= 16 else { break }
                size = pending[8..<16].reduce(0) { $0 << 8 | Int($1) }
            }
            guard size >= 8 else { reset(); break }
            guard pending.count >= size else { break }
            let box = Array(pending[0..<size])
            pending.removeFirst(size)
            switch String(decoding: typeBytes, as: UTF8.self) {
            case "ftyp":
                ftyp = box
            case "moov":
                initSegment = ftyp + box
                moof = nil
            case "moof":
                moof = box
            case "mdat":
                if let m = moof, let i = initSegment { out.append(Data(i + m + box)) }
                moof = nil
            default:
                break
            }
        }
        return out
    }
}

private func be32(_ b: [UInt8], _ i: Int) -> UInt64 {
    UInt64(b[i]) << 24 | UInt64(b[i + 1]) << 16 | UInt64(b[i + 2]) << 8 | UInt64(b[i + 3])
}

/// The payload of the first box of `type` among the boxes in `range`.
private func childBox(_ b: [UInt8], in range: Range<Int>, type: String) -> Range<Int>? {
    var i = range.lowerBound
    while i + 8 <= range.upperBound {
        var size = Int(be32(b, i))
        var header = 8
        if size == 1 {
            guard i + 16 <= range.upperBound else { return nil }
            size = Int(truncatingIfNeeded: be32(b, i + 8) << 32 | be32(b, i + 12))
            header = 16
        } else if size == 0 {
            size = range.upperBound - i
        }
        guard size >= header, size <= range.upperBound - i else { return nil }
        if String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self) == type { return (i + header)..<(i + size) }
        i += size
    }
    return nil
}

/// Where a fragment sits on the media timeline, in seconds: its decode time (moof/traf/tfdt) over the
/// track's timescale (moov/trak/mdia/mdhd). The system reader starts every single-fragment file at zero,
/// so this has to be read from the boxes.
func mp4FragmentStart(_ file: Data) -> Double? {
    let b = [UInt8](file)
    var r = 0..<b.count
    for type in ["moov", "trak", "mdia", "mdhd"] {
        guard let next = childBox(b, in: r, type: type) else { return nil }
        r = next
    }
    guard r.count >= 4 else { return nil }
    let scaleAt = r.lowerBound + 4 + (b[r.lowerBound] == 1 ? 16 : 8)
    guard scaleAt + 4 <= r.upperBound else { return nil }
    let timescale = be32(b, scaleAt)
    guard timescale > 0 else { return nil }
    var f = 0..<b.count
    for type in ["moof", "traf", "tfdt"] {
        guard let next = childBox(b, in: f, type: type) else { return nil }
        f = next
    }
    guard f.count >= 8 else { return nil }
    let at = f.lowerBound + 4
    let base: UInt64
    if b[f.lowerBound] == 1 {
        guard f.count >= 12 else { return nil }
        base = be32(b, at) << 32 | be32(b, at + 4)
    } else {
        base = be32(b, at)
    }
    return Double(base) / Double(timescale)
}

enum PageAudioError: LocalizedError {
    case noAudioTrack
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .noAudioTrack: "không có rãnh âm thanh"
        case .readFailed(let m): m
        }
    }
}

private func describe(_ error: Error?) -> String? {
    guard let e = error as NSError? else { return nil }
    var text = "\(e.localizedDescription) [\(e.domain) \(e.code)]"
    if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError { text += " <- [\(u.domain) \(u.code)]" }
    if let reason = e.localizedFailureReason { text += " \(reason)" }
    return text
}

/// Decodes one assembled MP4 fragment to 16 kHz mono Int16 PCM. `start` is the fragment's media time in seconds.
func decodePageFragment(_ file: Data) async throws -> (pcm: Data, start: Double) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    try file.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw PageAudioError.noAudioTrack }
    let reader = try AVAssetReader(asset: asset)
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: AudioBridge.sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    reader.add(output)
    guard reader.startReading() else { throw PageAudioError.readFailed(describe(reader.error) ?? "không đọc được") }
    var pcm = Data()
    var start: Double?
    while let sample = output.copyNextSampleBuffer() {
        if start == nil {
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if t.isFinite { start = t }
        }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { continue }
        var chunk = Data(count: length)
        let status = chunk.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        if status == kCMBlockBufferNoErr { pcm.append(chunk) }
    }
    if reader.status == .failed { throw PageAudioError.readFailed(describe(reader.error) ?? "đọc lỗi") }
    // The reader's own timestamps start at zero for each file; the boxes hold the real position.
    return (pcm, mp4FragmentStart(file) ?? start ?? 0)
}

/// Picks which frame's playing video the captions follow when several frames report one:
/// the one most likely being watched (audible, known stream) wins, and a quiet one takes over only
/// after the current one stopped reporting.
struct WatchedFrame {
    private var frame: String?
    private var score = 0
    private var seen = 0.0

    mutating func follow(frame candidate: String, score candidateScore: Int, now: Double) -> Bool {
        if candidate == frame || frame == nil || candidateScore > score || now - seen > 1.0 {
            frame = candidate
            score = candidateScore
            seen = now
            return true
        }
        return false
    }
}

/// Receives the audio data the injected script copies from the page, and the video's playback time.
@MainActor
final class PageAudioBridge: NSObject, WKScriptMessageHandler {
    /// Gives a finished fragment to the pipeline. Returns false when the pipeline is not listening yet.
    /// Arguments: fragment file, timestamp offset, stream key.
    var sink: ((Data, Double, String) -> Bool)?
    /// Playback position, and the key of the playing video's audio stream when the page could tell.
    var onTime: ((Double, String?, DirectSource?) -> Void)?
    /// The browser left the page.
    var onReset: (() -> Void)?

    /// Keeps the streams of different tabs apart (two tabs can show the same site).
    private let tab = String(UUID().uuidString.prefix(4))
    private var assemblers: [String: FragmentAssembler] = [:]
    private var watched = WatchedFrame()
    /// Fragments that arrived before the user pressed Start, replayed by `drain()`.
    private var waiting: [(file: Data, offset: Double, key: String)] = []
    private let maxWaiting = 60

    func install(in controller: WKUserContentController) {
        controller.add(self, contentWorld: .page, name: "lcAudio")
    }

    func reset() {
        assemblers = [:]
        waiting = []
        onReset?()
    }

    func drain() {
        let items = waiting
        waiting = []
        for item in items { deliver(item.file, item.offset, item.key) }
    }

    private func deliver(_ file: Data, _ offset: Double, _ key: String) {
        if sink?(file, offset, key) != true {
            waiting.append((file, offset, key))
            if waiting.count > maxWaiting { waiting.removeFirst(waiting.count - maxWaiting) }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["kind"] as? String else { return }
        let host = tab + ":" + (message.frameInfo.request.url?.host ?? "")
        if kind == "time" {
            let id = (body["id"] as? NSNumber)?.intValue ?? 0
            guard let t = (body["t"] as? NSNumber)?.doubleValue else { return }
            // Several frames can play at once (a muted advert beside the video): follow one of them.
            let frame = "\(host)|\(message.frameInfo.isMainFrame)"
            guard watched.follow(frame: frame, score: (body["score"] as? NSNumber)?.intValue ?? 0, now: Date().timeIntervalSinceReferenceDate) else { return }
            if id == 0, let text = body["src"] as? String, let url = URL(string: text) {
                let key = "\(host)#file\(abs(text.hashValue))"
                onTime?(t, key, DirectSource(url: url, referer: message.frameInfo.request.url, userAgent: body["ua"] as? String, key: key))
            } else {
                onTime?(t, id > 0 ? "\(host)#\(id)" : nil, nil)
            }
            return
        }
        let key = "\(host)#\((body["id"] as? NSNumber)?.intValue ?? 0)"
        switch kind {
        case "new":
            // A page often opens several streams (ad, previews, the real video): they are kept apart by key.
            assemblers[key] = FragmentAssembler()
            rlog("new audio buffer key=\(key) mime=\(body["mime"] as? String ?? "?")")
        case "abort":
            assemblers[key]?.reset()
            rlog("abort key=\(key)")
        case "append":
            guard let b64 = body["data"] as? String, let data = Data(base64Encoded: b64) else { return }
            let offset = (body["offset"] as? NSNumber)?.doubleValue ?? 0
            var assembler = assemblers[key] ?? FragmentAssembler()
            let files = assembler.append(data)
            assemblers[key] = assembler
            rlog("append key=\(key) bytes=\(data.count) offset=\(offset) -> \(files.count) fragment(s)")
            for file in files { deliver(file, offset, key) }
        default:
            break
        }
    }
}
