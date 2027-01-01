import AVFoundation
import CommonCrypto
import Foundation

// MARK: Playlists

struct HLSSegment: Equatable {
    var uri: String
    /// Position on the video's timeline, seconds.
    var start: Double
    var duration: Double
    var rangeLength: Int?
    var rangeOffset: Int?
    /// AES-128 key address and IV (hex) when the segment is encrypted.
    var keyURI: String?
    var iv: String?
    var sequence: Int
}

struct HLSMediaPlaylist: Equatable {
    var segments: [HLSSegment] = []
    var mapURI: String?
    var mapRangeLength: Int?
    var mapRangeOffset: Int?
    /// False for a live stream (the list keeps growing).
    var ended = false
    /// An encryption method this app cannot undo (for example SAMPLE-AES).
    var unsupportedKey: String?
}

struct HLSMasterPlaylist: Equatable {
    /// A separate audio-only rendition, when the stream has one.
    var audioURI: String?
    /// Variants, smallest bandwidth first.
    var variantURIs: [String]
}

enum HLSPlaylist: Equatable {
    case master(HLSMasterPlaylist)
    case media(HLSMediaPlaylist)
}

/// Value of one attribute of a tag line such as `#EXT-X-KEY:METHOD=AES-128,URI="k.bin"`.
func hlsAttribute(_ line: String, _ name: String) -> String? {
    guard let colon = line.firstIndex(of: ":") else { return nil }
    var rest = line[line.index(after: colon)...]
    while let eq = rest.firstIndex(of: "=") {
        let key = rest[..<eq].trimmingCharacters(in: .whitespaces)
        var after = rest[rest.index(after: eq)...]
        let value: Substring
        if after.first == "\"" {
            after = after.dropFirst()
            let end = after.firstIndex(of: "\"") ?? after.endIndex
            value = after[..<end]
            rest = end < after.endIndex ? after[after.index(after: end)...] : Substring()
            if rest.first == "," { rest = rest.dropFirst() }
        } else {
            let end = after.firstIndex(of: ",") ?? after.endIndex
            value = after[..<end]
            rest = end < after.endIndex ? after[after.index(after: end)...] : Substring()
        }
        if key == name { return String(value) }
    }
    return nil
}

/// "length@offset" or "length".
private func hlsRange(_ text: String) -> (length: Int, offset: Int?)? {
    let parts = text.split(separator: "@")
    guard let first = parts.first, let length = Int(first) else { return nil }
    return (length, parts.count > 1 ? Int(parts[1]) : nil)
}

func parseHLS(_ text: String) -> HLSPlaylist? {
    let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard lines.first?.hasPrefix("#EXTM3U") == true else { return nil }

    if lines.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }) {
        var audio: String?
        var audioIsDefault = false
        var variants: [(bandwidth: Int, uri: String)] = []
        var pending: Int?
        for line in lines {
            if line.hasPrefix("#EXT-X-MEDIA:") {
                guard hlsAttribute(line, "TYPE") == "AUDIO", let uri = hlsAttribute(line, "URI") else { continue }
                let isDefault = hlsAttribute(line, "DEFAULT") == "YES"
                if audio == nil || (isDefault && !audioIsDefault) {
                    audio = uri
                    audioIsDefault = isDefault
                }
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pending = Int(hlsAttribute(line, "BANDWIDTH") ?? "") ?? 0
            } else if !line.hasPrefix("#"), let bandwidth = pending {
                variants.append((bandwidth, line))
                pending = nil
            }
        }
        return .master(HLSMasterPlaylist(audioURI: audio, variantURIs: variants.sorted { $0.bandwidth < $1.bandwidth }.map(\.uri)))
    }

    var media = HLSMediaPlaylist()
    var time = 0.0
    var duration: Double?
    var sequence = 0
    var keyURI: String?
    var iv: String?
    var range: (length: Int, offset: Int?)?
    var lastRangeEnd = 0
    for line in lines {
        if line.hasPrefix("#EXTINF:") {
            duration = Double(String(line.dropFirst(8).prefix { $0 != "," }).trimmingCharacters(in: .whitespaces)) ?? 0
        } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
            sequence = Int(line.dropFirst(22).trimmingCharacters(in: .whitespaces)) ?? 0
        } else if line.hasPrefix("#EXT-X-ENDLIST") {
            media.ended = true
        } else if line.hasPrefix("#EXT-X-MAP:") {
            media.mapURI = hlsAttribute(line, "URI")
            if let r = hlsAttribute(line, "BYTERANGE").flatMap(hlsRange) {
                media.mapRangeLength = r.length
                media.mapRangeOffset = r.offset ?? 0
            }
        } else if line.hasPrefix("#EXT-X-KEY:") {
            let method = hlsAttribute(line, "METHOD") ?? "NONE"
            keyURI = nil
            iv = nil
            if method == "AES-128" {
                keyURI = hlsAttribute(line, "URI")
                iv = hlsAttribute(line, "IV").map { $0.lowercased().hasPrefix("0x") ? String($0.dropFirst(2)) : $0 }
            } else if method != "NONE" {
                media.unsupportedKey = method
            }
        } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
            range = hlsRange(String(line.dropFirst(17)))
        } else if !line.hasPrefix("#"), let d = duration {
            var segment = HLSSegment(uri: line, start: time, duration: d, rangeLength: nil, rangeOffset: nil, keyURI: keyURI, iv: iv, sequence: sequence)
            if let r = range {
                let offset = r.offset ?? lastRangeEnd
                segment.rangeLength = r.length
                segment.rangeOffset = offset
                lastRangeEnd = offset + r.length
            }
            media.segments.append(segment)
            time += d
            sequence += 1
            duration = nil
            range = nil
        }
    }
    return .media(media)
}

// MARK: MPEG-TS

/// Pulls the audio stream (AAC in ADTS frames, or MP3) out of MPEG transport stream data.
func demuxTSAudio(_ ts: Data) -> (audio: Data, isMP3: Bool)? {
    let b = [UInt8](ts)
    var pmtPID: Int?
    var audioPID: Int?
    var isMP3 = false
    var out: [UInt8] = []
    out.reserveCapacity(b.count / 4)
    var i = 0
    while i + 188 <= b.count {
        guard b[i] == 0x47 else { i += 1; continue }
        let at = i
        let end = at + 188
        i = end
        let unitStart = b[at + 1] & 0x40 != 0
        let pid = Int(b[at + 1] & 0x1F) << 8 | Int(b[at + 2])
        let adaptation = (b[at + 3] >> 4) & 3
        var p = at + 4
        if adaptation & 2 != 0 { p += 1 + Int(b[at + 4]) }
        if adaptation & 1 == 0 || p >= end { continue }
        if pid == 0 || pid == pmtPID {
            guard unitStart else { continue }
            p += 1 + Int(b[p])
            guard p + 12 <= end else { continue }
            let sectionLength = Int(b[p + 1] & 0x0F) << 8 | Int(b[p + 2])
            let sectionEnd = min(p + 3 + sectionLength - 4, end)
            if pid == 0 {
                var q = p + 8
                while q + 4 <= sectionEnd {
                    if Int(b[q]) << 8 | Int(b[q + 1]) != 0 {
                        pmtPID = Int(b[q + 2] & 0x1F) << 8 | Int(b[q + 3])
                        break
                    }
                    q += 4
                }
            } else if audioPID == nil {
                var q = p + 12 + (Int(b[p + 10] & 0x0F) << 8 | Int(b[p + 11]))
                while q + 5 <= sectionEnd {
                    let type = b[q]
                    if type == 0x0F || type == 0x03 || type == 0x04 {
                        audioPID = Int(b[q + 1] & 0x1F) << 8 | Int(b[q + 2])
                        isMP3 = type != 0x0F
                        break
                    }
                    q += 5 + (Int(b[q + 3] & 0x0F) << 8 | Int(b[q + 4]))
                }
            }
        } else if pid == audioPID {
            if unitStart {
                guard p + 9 <= end, b[p] == 0, b[p + 1] == 0, b[p + 2] == 1 else { continue }
                p += 9 + Int(b[p + 8])
            }
            if p < end { out.append(contentsOf: b[p..<end]) }
        }
    }
    return out.isEmpty ? nil : (Data(out), isMP3)
}

/// Where transport-stream packets begin. Some sites put a fake picture header in front of each segment.
func tsSyncOffset(_ data: Data, searchLimit: Int = 2_000_000) -> Int? {
    let count = data.count
    guard count >= 188 * 3 else { return nil }
    return data.withUnsafeBytes { raw -> Int? in
        let b = raw.bindMemory(to: UInt8.self)
        var i = 0
        let last = min(count - 188 * 2 - 1, searchLimit)
        while i <= last {
            if b[i] == 0x47, b[i + 188] == 0x47, b[i + 376] == 0x47 { return i }
            i += 1
        }
        return nil
    }
}

/// One line describing transport-stream data, for the log when no audio could be taken from it.
func tsSummary(_ ts: Data) -> String {
    let b = [UInt8](ts)
    var pids: [Int: Int] = [:]
    var pmtPID: Int?
    var types: [String] = []
    var i = 0
    while i + 188 <= b.count {
        guard b[i] == 0x47 else { i += 1; continue }
        let at = i
        let end = at + 188
        i = end
        let pid = Int(b[at + 1] & 0x1F) << 8 | Int(b[at + 2])
        pids[pid, default: 0] += 1
        guard b[at + 1] & 0x40 != 0, (b[at + 3] >> 4) & 1 != 0, pid == 0 || pid == pmtPID else { continue }
        var p = at + 4
        if (b[at + 3] >> 4) & 2 != 0 { p += 1 + Int(b[at + 4]) }
        guard p < end else { continue }
        p += 1 + Int(b[p])
        guard p + 12 <= end else { continue }
        let sectionEnd = min(p + 3 + (Int(b[p + 1] & 0x0F) << 8 | Int(b[p + 2])) - 4, end)
        if pid == 0 {
            if p + 12 <= sectionEnd + 4 { pmtPID = Int(b[p + 10] & 0x1F) << 8 | Int(b[p + 11]) }
        } else if types.isEmpty {
            var q = p + 12 + (Int(b[p + 10] & 0x0F) << 8 | Int(b[p + 11]))
            while q + 5 <= sectionEnd {
                types.append(String(format: "0x%02x@%d", b[q], Int(b[q + 1] & 0x1F) << 8 | Int(b[q + 2])))
                q += 5 + (Int(b[q + 3] & 0x0F) << 8 | Int(b[q + 4]))
            }
        }
    }
    let top = pids.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key)×\($0.value)" }.joined(separator: ",")
    return "packets=\(pids.values.reduce(0, +)) pids=\(top) pmt=\(pmtPID.map(String.init) ?? "-") streams=\(types.joined(separator: ","))"
}

// MARK: Decoding

enum HLSError: LocalizedError {
    case http(Int)
    case unknownFormat(String)
    case decrypt
    case noAudio

    var errorDescription: String? {
        switch self {
        case .http(let code): "máy chủ trả mã \(code)"
        case .unknownFormat(let head): "định dạng lạ (\(head))"
        case .decrypt: "không giải mã khoá được"
        case .noAudio: "không có âm thanh trong đoạn"
        }
    }
}

func aes128CBCDecrypt(_ data: Data, key: Data, iv: Data) -> Data? {
    guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { return nil }
    var out = Data(count: data.count + kCCBlockSizeAES128)
    let capacity = out.count
    var moved = 0
    let status = out.withUnsafeMutableBytes { o in
        data.withUnsafeBytes { d in
            key.withUnsafeBytes { k in
                iv.withUnsafeBytes { v in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, key.count, v.baseAddress, d.baseAddress, data.count, o.baseAddress, capacity, &moved)
                }
            }
        }
    }
    guard status == kCCSuccess else { return nil }
    return out.prefix(moved)
}

private func dataFromHex(_ hex: String) -> Data? {
    var bytes: [UInt8] = []
    var chars = Array(hex)
    if chars.count % 2 == 1 { chars.insert("0", at: 0) }
    var i = 0
    while i < chars.count {
        guard let v = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
        bytes.append(v)
        i += 2
    }
    return Data(bytes)
}

/// Decodes a sound file held in memory (ADTS AAC or MP3) to 16 kHz mono PCM.
private func decodeAudioData(_ data: Data, fileExtension: String) throws -> Data {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + fileExtension)
    try data.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let file = try AVAudioFile(forReading: url)
    guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw HLSError.noAudio }
    try file.read(into: buffer)
    guard let pcm = PCMConverter().convert(pcm: buffer) else { throw HLSError.noAudio }
    return pcm
}

/// Decodes one HLS segment (transport stream, fragmented MP4, or plain AAC/MP3) to 16 kHz mono PCM.
func decodeHLSSegment(_ segment: Data, initData: Data?) async throws -> Data {
    var data = segment
    // Audio-only segments start with an ID3 tag holding a timestamp.
    if data.count > 10, data.prefix(3) == Data("ID3".utf8) {
        let b = [UInt8](data.prefix(10))
        let size = Int(b[6] & 0x7F) << 21 | Int(b[7] & 0x7F) << 14 | Int(b[8] & 0x7F) << 7 | Int(b[9] & 0x7F)
        data = data.dropFirst(10 + size)
        data = Data(data)
    }
    let head = [UInt8](data.prefix(12))
    guard head.count >= 8 else { throw HLSError.noAudio }
    if head[0] == 0x47, data.count >= 376, data[data.startIndex + 188] == 0x47 {
        guard let audio = demuxTSAudio(data) else { throw HLSError.noAudio }
        return try decodeAudioData(audio.audio, fileExtension: audio.isMP3 ? "mp3" : "aac")
    }
    let boxType = String(decoding: head[4..<8], as: UTF8.self)
    if ["styp", "moof", "ftyp", "sidx", "moov", "emsg", "prft"].contains(boxType) {
        return try await decodePageFragment((initData ?? Data()) + data).pcm
    }
    if head[0] == 0xFF, head[1] & 0xF6 == 0xF0 {
        return try decodeAudioData(data, fileExtension: "aac")
    }
    if head[0] == 0xFF, head[1] & 0xE0 == 0xE0 {
        return try decodeAudioData(data, fileExtension: "mp3")
    }
    // A transport stream hidden behind another file's header.
    let hex = head.map { String(format: "%02x", $0) }.joined()
    guard let offset = tsSyncOffset(data) else { throw HLSError.unknownFormat("\(hex) size=\(data.count) no packets found") }
    let stream = Data(data.dropFirst(offset))
    guard let audio = demuxTSAudio(stream) else { throw HLSError.unknownFormat("\(hex) size=\(data.count) packets at \(offset): \(tsSummary(stream))") }
    return try decodeAudioData(audio.audio, fileExtension: audio.isMP3 ? "mp3" : "aac")
}

// MARK: Engine

/// For pages that play an HLS stream with the system player: downloads the stream's audio itself, a little
/// ahead of where the page is, and passes it on for recognition.
@MainActor
final class HLSAudio {
    /// 16 kHz mono PCM and its position in the video, seconds.
    var onAudio: ((Data, Double) -> Void)?

    private let session: URLSession
    private let headers: [String: String]
    private var task: Task<Void, Never>?
    private var pageTime = 0.0
    private var lastUpdate = Date.distantPast

    init(source: DirectSource, cookies: [HTTPCookie]) {
        let config = URLSessionConfiguration.ephemeral
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
        var h: [String: String] = [:]
        if let referer = source.referer {
            h["Referer"] = referer.absoluteString
            if let scheme = referer.scheme, let host = referer.host { h["Origin"] = "\(scheme)://\(host)" }
        }
        if let agent = source.userAgent { h["User-Agent"] = agent }
        headers = h
    }

    func update(pageTime: Double) {
        self.pageTime = pageTime
        lastUpdate = .now
    }

    func stop() {
        task?.cancel()
        task = nil
        session.invalidateAndCancel()
    }

    /// Different servers of one stream expect different request headers, so a refused segment is asked for
    /// again in another style: 0 = like the page's scripts, 1 = like the system player, 2 = bare.
    static let styleCount = 3

    private func headers(style: Int) -> [String: String] {
        switch style {
        case 1:
            var h = ["User-Agent": "AppleCoreMedia/1.0.0.23A000 (iPhone; U; CPU OS 26_0 like Mac OS X; en_us)", "Accept": "*/*"]
            if let referer = headers["Referer"] { h["Referer"] = referer }
            return h
        case 2:
            return headers["User-Agent"].map { ["User-Agent": $0] } ?? [:]
        default:
            return headers
        }
    }

    func fetch(_ url: URL, length: Int? = nil, offset: Int = 0, style: Int = 0) async throws -> (data: Data, response: HTTPURLResponse?) {
        var request = URLRequest(url: url)
        for (name, value) in headers(style: style) { request.setValue(value, forHTTPHeaderField: name) }
        if let length { request.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range") }
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        if let code = http?.statusCode, !(200..<300).contains(code) { throw HLSError.http(code) }
        return (data, http)
    }

    func start(url: URL) {
        task?.cancel()
        task = Task { [weak self] in await self?.run(url) }
    }

    private func playlist(at url: URL) async throws -> HLSPlaylist? {
        parseHLS(String(decoding: try await fetch(url).data, as: UTF8.self))
    }

    private func run(_ first: URL) async {
        do {
            var url = first
            guard var list = try await playlist(at: url) else {
                rlog("hls: not a playlist")
                return
            }
            if case .master(let master) = list {
                rlog("hls master: audio rendition=\(master.audioURI != nil) variants=\(master.variantURIs.count)")
                guard let uri = master.audioURI ?? master.variantURIs.first, let next = URL(string: uri, relativeTo: url)?.absoluteURL,
                      let inner = try await playlist(at: next) else {
                    rlog("hls: no usable variant")
                    return
                }
                url = next
                list = inner
            }
            guard case .media(let media) = list else {
                rlog("hls: nested master playlist")
                return
            }
            let total = media.segments.last.map { $0.start + $0.duration } ?? 0
            rlog("hls media: segments=\(media.segments.count) total=\(Int(total))s ended=\(media.ended) map=\(media.mapURI != nil) key=\(media.segments.first?.keyURI != nil) unsupported=\(media.unsupportedKey ?? "-")")
            guard media.ended else {
                rlog("hls: live stream, not supported yet")
                return
            }
            guard media.unsupportedKey == nil, !media.segments.isEmpty else { return }
            var initData: Data?
            if let map = media.mapURI, let mapURL = URL(string: map, relativeTo: url)?.absoluteURL {
                initData = try await fetch(mapURL, length: media.mapRangeLength, offset: media.mapRangeOffset ?? 0).data
            }
            var keys: [String: Data] = [:]
            var styleForHost: [String: Int] = [:]
            var done: Set<Int> = []
            var next: Int?
            var failures = 0
            let segments = media.segments
            while !Task.isCancelled {
                let t = pageTime
                // The page stops reporting when its video pauses.
                if Date().timeIntervalSince(lastUpdate) > 2 {
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
                let containing = segments.lastIndex { $0.start <= t } ?? 0
                var i = next ?? containing
                if i >= segments.count || segments[i].start > t + 45 || segments[i].start + segments[i].duration < t - 0.5 { i = containing }
                while i < segments.count, done.contains(i) { i += 1 }
                // Stay about half a minute ahead of the page.
                guard i < segments.count, segments[i].start < t + 30 else {
                    next = i
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
                let segment = segments[i]
                next = i + 1
                done.insert(i)
                guard let segmentURL = URL(string: segment.uri, relativeTo: url)?.absoluteURL else { continue }
                let host = segmentURL.host ?? "?"
                let first = styleForHost[host] ?? 0
                let styles = [first] + (0..<Self.styleCount).filter { $0 != first }
                var attempt = 0
                while !Task.isCancelled {
                  let style = styles[attempt]
                  attempt += 1
                  var answer = "-"
                  do {
                    let got = try await fetch(segmentURL, length: segment.rangeLength, offset: segment.rangeOffset ?? 0, style: style)
                    answer = "status=\(got.response?.statusCode ?? 0) type=\(got.response?.value(forHTTPHeaderField: "Content-Type") ?? "-")"
                    var data = got.data
                    if let keyURI = segment.keyURI {
                        if keys[keyURI] == nil, let keyURL = URL(string: keyURI, relativeTo: url)?.absoluteURL {
                            keys[keyURI] = try await fetch(keyURL).data
                        }
                        var ivData = segment.iv.flatMap(dataFromHex)
                        if ivData == nil {
                            var bytes = [UInt8](repeating: 0, count: 16)
                            for n in 0..<8 { bytes[15 - n] = UInt8(truncatingIfNeeded: segment.sequence >> (8 * n)) }
                            ivData = Data(bytes)
                        }
                        guard let key = keys[keyURI], let ivData, let clear = aes128CBCDecrypt(data, key: key, iv: ivData) else { throw HLSError.decrypt }
                        data = clear
                    }
                    let bytes = data.count
                    let pcm = try await decodeHLSSegment(data, initData: initData)
                    guard !Task.isCancelled else { return }
                    failures = 0
                    if styleForHost[host] != style {
                        styleForHost[host] = style
                        rlog("hls host \(host) answers style \(style)")
                    }
                    rlog(String(format: "hls segment %d at %.2f dur=%.2f bytes=%d decoded=%.2fs", i, segment.start, segment.duration, bytes, Double(pcm.count / 2) / AudioBridge.sampleRate))
                    onAudio?(pcm, segment.start)
                    break
                  } catch {
                    rlog("hls segment \(i) host=\(host) style=\(style) \(answer) error: \(error)")
                    if attempt < styles.count { continue }
                    failures += 1
                    if failures >= 8 {
                        rlog("hls: giving up after repeated errors")
                        return
                    }
                    break
                  }
                }
            }
        } catch {
            rlog("hls error: \(error)")
        }
    }
}
