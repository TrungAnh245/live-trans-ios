import AVFoundation
import CryptoKit
import Observation
import Speech
import Translation

/// Where the audio comes from.
enum AudioSource: CaseIterable, Sendable {
    /// Audio data copied from the page as it feeds its player (no screen broadcast, works for MSE pages).
    case page
    /// The broadcast extension (system-wide capture): works for every page, needs the broadcast step.
    case broadcast

    var displayName: String {
        switch self {
        case .page: "Từ trang web"
        case .broadcast: "Phát sóng màn hình"
        }
    }
}

/// One subtitle placed on the video's own timeline (seconds of media time).
struct Cue {
    let id: Int
    /// Which of the page's audio streams this was heard in (a page can hold an ad, previews and the real video).
    var key: String
    var start: Double
    var end: Double
    var text: String
    var translated: String?
}

/// The cue to show at `now` for the stream being watched. `key` nil means the stream is unknown: any stream counts.
func captionCue(_ cues: [Cue], at now: Double, key: String?) -> Cue? {
    let current = cues.filter { (key == nil || $0.key == key) && $0.start <= now + 0.2 }.max { $0.start < $1.start }
    guard let current, now < current.end + 2.5 else { return nil }
    return current
}

/// Tells when a page feeds the same audio again through a new stream (players reopen their stream while
/// the same video keeps playing), so the new stream is treated as the old one instead of being heard twice.
struct StreamAliases {
    private var owners: [String: String] = [:]
    private var aliases: [String: String] = [:]

    /// The stream this one stands for (itself when it is not a repeat).
    func canonical(_ key: String) -> String { aliases[key] ?? key }

    /// Note a fragment of `key`, identified by its content and media time. Returns the stream `key` was just
    /// found to repeat, if any: the caller then moves what it stored under `key` to that stream.
    mutating func note(key: String, contentID: String) -> String? {
        let current = canonical(key)
        if let owner = owners[contentID] {
            guard owner != current, aliases[key] == nil else { return nil }
            aliases[key] = owner
            for (id, k) in owners where k == key { owners[id] = owner }
            return owner
        }
        owners[contentID] = current
        return nil
    }
}

private struct TranslationJob {
    let cueID: Int?
    let text: String
}

/// Thread-safe counters for incoming audio: how many chunks, and how loud the latest one was.
final class AudioMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var _chunks = 0
    private var _peak = 0

    func note(_ data: Data) {
        var peak = 0
        data.withUnsafeBytes { raw in
            for v in raw.bindMemory(to: Int16.self) { peak = max(peak, abs(Int(v))) }
        }
        lock.lock(); _chunks += 1; _peak = peak; lock.unlock()
    }

    func reset() { lock.lock(); _chunks = 0; _peak = 0; lock.unlock() }

    var snapshot: (chunks: Int, peak: Int) {
        lock.lock(); defer { lock.unlock() }
        return (_chunks, _peak)
    }
}

enum PipelineStatus: Equatable {
    case idle
    case preparing
    case listening
    case needsLanguagePack(String)
    case error(String)
}

struct SoakStats {
    var startedAt: Date
    var lastCaptionAt: Date?
    var chunks: Int
    var dropped: Int
}

/// Feeds 16 kHz Int16 PCM chunks to the speech analyzer in the format it wants.
/// Called from the receiver's serial queue only.
final class AnalyzerFeeder: @unchecked Sendable {
    private let inFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: AudioBridge.sampleRate, channels: 1, interleaved: true)!
    private let outFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let continuation: AsyncStream<AnalyzerInput>.Continuation

    init(format: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation) {
        outFormat = format
        self.continuation = continuation
        converter = format == inFormat ? nil : AVAudioConverter(from: inFormat, to: format)
    }

    func feed(_ data: Data) {
        let frames = data.count / 2
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(frames)),
              let dst = buf.int16ChannelData else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { src in
            if let base = src.baseAddress { memcpy(dst[0], base, frames * 2) }
        }
        guard let converter else {
            continuation.yield(AnalyzerInput(buffer: buf))
            return
        }
        let cap = AVAudioFrameCount(Double(frames) * outFormat.sampleRate / inFormat.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
        var supplied = false
        var err: NSError?
        let st = converter.convert(to: out, error: &err) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buf
        }
        if st != .error, out.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: out)) }
    }

    func finish() { continuation.finish() }
}

@MainActor
@Observable
final class Pipeline {
    var originalText = ""
    var translatedText = ""
    var status: PipelineStatus = .idle
    var audioActive = false
    /// Loudness of the latest audio chunk, 0...32767. Zero while chunks arrive means silence is being captured.
    var audioPeak = 0
    var stats = SoakStats(startedAt: .now, lastCaptionAt: nil, chunks: 0, dropped: 0)

    /// Translation diagnostics shown in the status section.
    var translationInfo = "chưa bắt đầu"
    var translationsRequested = 0
    var translationsDone = 0
    /// True while the translation language pack has to be downloaded; the view then shows the system download sheet.
    var needsTranslationDownload = false

    /// Page-audio mode.
    var audioSource: AudioSource = .page
    /// Language of the audio in the current run; decides whether the heard text is shown.
    var sourceLanguage: SourceLanguage = .english
    var pageFragments = 0
    var pageInfo = "chưa có dữ liệu"
    var cueCount = 0
    var acceptsPageAudio: Bool { status == .listening && audioSource == .page }

    @ObservationIgnored private var cues: [Cue] = []
    @ObservationIgnored private var nextCueID = 0
    /// Which stretch of the recognizer's timeline holds which stretch of media time.
    @ObservationIgnored private var mapping: [(analyzerStart: Double, mediaStart: Double, duration: Double, epoch: Int, key: String)] = []
    @ObservationIgnored private var fedSeconds = 0.0
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var processed: Set<String> = []
    @ObservationIgnored private var pageNow = 0.0
    /// The audio stream of the video that is playing, as reported by the page; nil when the page could not tell.
    @ObservationIgnored private var activeKey: String?
    @ObservationIgnored private var lastFedKey: String?
    @ObservationIgnored private var pageKeys: Set<String> = []
    @ObservationIgnored private var streams = StreamAliases()
    @ObservationIgnored private var dumpedKeys: Set<String> = []
    @ObservationIgnored private var heard: [String: HeardRanges] = [:]
    @ObservationIgnored private var lastPCMEnd: (key: String, end: Double)?
    @ObservationIgnored private var pageSeconds = 0.0
    @ObservationIgnored private var fragmentContinuation: AsyncStream<(Data, Double, String)>.Continuation?
    @ObservationIgnored private var decodeTask: Task<Void, Never>?

    @ObservationIgnored private var translationContinuation: AsyncStream<TranslationJob>.Continuation?
    @ObservationIgnored private var translateTask: Task<Void, Never>?
    @ObservationIgnored private var translationPendingSince: Date?
    @ObservationIgnored private var currentPair: LanguagePair?

    @ObservationIgnored private let receiver = AudioReceiver()
    @ObservationIgnored private let meter = AudioMeter()
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var feeder: AnalyzerFeeder?
    @ObservationIgnored private var resultsTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var lastSent = ""
    @ObservationIgnored private var lastSentAt = Date.distantPast
    @ObservationIgnored private var lastChunkCount = 0
    @ObservationIgnored private var lastChunkChangeAt = Date.distantPast

    /// Picks how to translate: directly if the language pack is installed, otherwise ask the view to download it first.
    private func setUpTranslation(pair: LanguagePair) async {
        let status = await LanguageAvailability().status(from: pair.source.translationLanguage, to: pair.target.translationLanguage)
        guard self.status != .idle else { return }
        switch status {
        case .installed:
            startTranslating(pair: pair)
        case .supported:
            translationInfo = "gói dịch chưa tải, đang mở hộp thoại tải…"
            needsTranslationDownload = true
        case .unsupported:
            translationInfo = "cặp ngôn ngữ này máy không hỗ trợ dịch"
        @unknown default:
            translationInfo = "không rõ trạng thái gói dịch"
        }
    }

    /// Called by the view after the system finished downloading the translation pack.
    func translationPackReady() {
        needsTranslationDownload = false
        if let pair = currentPair, status != .idle { startTranslating(pair: pair) }
    }

    func translationPackFailed(_ message: String) {
        needsTranslationDownload = false
        translationInfo = "tải gói dịch lỗi: \(message)"
    }

    /// Owns the translation session itself (not tied to a view), and translates texts one at a time, newest first.
    private func startTranslating(pair: LanguagePair) {
        translateTask?.cancel()
        translationContinuation?.finish()
        let session = TranslationSession(installedSource: pair.source.translationLanguage, target: pair.target.translationLanguage)
        // Live audio only needs the newest text; page audio is ahead of playback, so every cue is translated in order.
        let policy: AsyncStream<TranslationJob>.Continuation.BufferingPolicy = audioSource == .page ? .unbounded : .bufferingNewest(1)
        let (stream, continuation) = AsyncStream<TranslationJob>.makeStream(bufferingPolicy: policy)
        translationContinuation = continuation
        translationInfo = "sẵn sàng"
        // Cues recognized before the translation session was ready.
        for cue in cues where cue.translated == nil {
            translationsRequested += 1
            continuation.yield(TranslationJob(cueID: cue.id, text: cue.text))
        }
        translateTask = Task { [weak self] in
            for await job in stream {
                guard let self else { return }
                self.translationPendingSince = .now
                do {
                    let response = try await session.translate(job.text)
                    self.translationPendingSince = nil
                    rlog("translated cue=\(job.cueID ?? 0) \"\(response.targetText)\"")
                    if let id = job.cueID {
                        if let index = self.cues.firstIndex(where: { $0.id == id }) { self.cues[index].translated = response.targetText }
                        self.translationsDone += 1
                        self.refreshPageCaption()
                    } else {
                        self.setTranslated(response.targetText)
                    }
                    self.translationInfo = "đang dịch"
                } catch {
                    self.translationPendingSince = nil
                    self.translationInfo = "dịch lỗi: \(error.localizedDescription)"
                    rlog("translate error: \(error)")
                }
            }
        }
    }

    func start(pair: LanguagePair, audioSource: AudioSource) async {
        stop()
        self.audioSource = audioSource
        sourceLanguage = pair.source
        status = .preparing
        do {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: pair.source.locale) else {
                status = .error("Máy không hỗ trợ nhận dạng \(pair.source.displayName) trên thiết bị")
                return
            }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                status = .needsLanguagePack(pair.source.displayName)
                try await request.downloadAndInstall()
                status = .preparing
            }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                status = .error("Không có định dạng âm thanh phù hợp")
                return
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let feeder = AnalyzerFeeder(format: format, continuation: continuation)
            try await analyzer.start(inputSequence: inputs)
            self.analyzer = analyzer
            self.feeder = feeder

            resultsTask = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        self?.handle(text: text, isFinal: result.isFinal, range: result.range)
                    }
                } catch {
                    self?.status = .error("Nhận dạng lỗi: \(error.localizedDescription)")
                    rlog("recognizer error: \(error)")
                }
            }

            meter.reset()
            let meter = self.meter
            let sink: @Sendable (Data) -> Void = { data in
                meter.note(data)
                feeder.feed(data)
            }
            switch audioSource {
            case .broadcast:
                receiver.onChunk = sink
                try receiver.start()
            case .page:
                let (fragments, fragmentContinuation) = AsyncStream<(Data, Double, String)>.makeStream()
                self.fragmentContinuation = fragmentContinuation
                decodeTask = Task { [weak self] in
                    for await (file, offset, key) in fragments {
                        await self?.process(file: file, offset: offset, key: key, feeder: feeder)
                    }
                }
            }
            stats = SoakStats(startedAt: .now, lastCaptionAt: nil, chunks: 0, dropped: 0)
            translationsRequested = 0
            translationsDone = 0
            lastChunkCount = 0
            lastChunkChangeAt = .now
            startTicking()
            status = .listening
            rlog("start source=\(audioSource) pair=\(pair.source)->\(pair.target) analyzerFormat=\(format)")
            currentPair = pair
            await setUpTranslation(pair: pair)
        } catch {
            stop()
            status = .error(error.localizedDescription)
            rlog("start error: \(error)")
        }
    }

    func stop() {
        receiver.stop()
        receiver.onChunk = nil
        feeder?.finish()
        feeder = nil
        resultsTask?.cancel()
        resultsTask = nil
        tickTask?.cancel()
        tickTask = nil
        decodeTask?.cancel()
        decodeTask = nil
        fragmentContinuation?.finish()
        fragmentContinuation = nil
        cues = []
        cueCount = 0
        mapping = []
        processed = []
        pageKeys = []
        streams = StreamAliases()
        heard = [:]
        lastPCMEnd = nil
        activeKey = nil
        lastFedKey = nil
        fedSeconds = 0
        pageSeconds = 0
        pageFragments = 0
        pageInfo = "chưa có dữ liệu"
        translateTask?.cancel()
        translateTask = nil
        translationContinuation?.finish()
        translationContinuation = nil
        translationPendingSince = nil
        needsTranslationDownload = false
        currentPair = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
        originalText = ""
        translatedText = ""
        audioActive = false
        audioPeak = 0
        lastSent = ""
        status = .idle
    }

    private func setTranslated(_ text: String) {
        guard status == .listening else { return }
        translationsDone += 1
        translatedText = text
    }

    // MARK: Page audio

    /// Queue one MP4 fragment copied from the page. `offset` is the SourceBuffer's timestampOffset.
    func ingestPageFragment(_ file: Data, offset: Double, key: String) {
        fragmentContinuation?.yield((file, offset, key))
    }

    /// The browser went to another page: its streams are gone, so earlier cues no longer apply.
    func resetPage() {
        rlog("resetPage (navigation)")
        epoch += 1
        cues = []
        cueCount = 0
        processed = []
        pageKeys = []
        streams = StreamAliases()
        dumpedKeys = []
        heard = [:]
        lastPCMEnd = nil
        activeKey = nil
        lastFedKey = nil
        pageNow = 0
        if audioSource == .page {
            originalText = ""
            translatedText = ""
        }
    }

    /// The watched video's current playback position.
    func pageTime(_ t: Double, key: String?) {
        pageNow = t
        activeKey = key.map { streams.canonical($0) }
        refreshPageCaption()
    }

    /// Sound of a video the page plays straight from a file, already decoded: 16 kHz mono PCM at `mediaStart`.
    func ingestPCM(_ pcm: Data, mediaStart: Double, key: String) {
        guard acceptsPageAudio, let feeder else { return }
        let duration = Double(pcm.count / 2) / AudioBridge.sampleRate
        guard duration > 0, heard[key, default: HeardRanges()].accept(start: mediaStart, duration: duration) else { return }
        if lastPCMEnd?.key != key || abs((lastPCMEnd?.end ?? 0) - mediaStart) > 0.3 {
            rlog(String(format: "direct audio from %.2f key=%@", mediaStart, key))
        }
        lastPCMEnd = (key, mediaStart + duration)
        pageKeys.insert(key)
        lastFedKey = key
        mapping.append((fedSeconds, mediaStart, duration, epoch, key))
        if mapping.count > 4000 { mapping.removeFirst(mapping.count - 4000) }
        fedSeconds += duration
        pageSeconds += duration
        pageInfo = "\(pageKeys.count) luồng · tự tải · \(Int(pageSeconds)) giây · mới nhất: giây \(Int(mediaStart))"
        meter.note(pcm)
        var i = 0
        while i < pcm.count {
            let end = min(i + 32000, pcm.count)
            feeder.feed(pcm.subdata(in: i..<end))
            i = end
        }
    }

    private func process(file: Data, offset: Double, key rawKey: String, feeder: AnalyzerFeeder) async {
        let startedEpoch = epoch
        var key = streams.canonical(rawKey)
        if let boxStart = mp4FragmentStart(file) {
            // Known position: spot repeats before spending time on decoding.
            let tenth = Int(((boxStart + offset) * 10).rounded())
            let digest = SHA256.hash(data: file).prefix(8).map { String(format: "%02x", $0) }.joined()
            if let owner = streams.note(key: rawKey, contentID: "\(tenth)/\(digest)") {
                rlog("stream \(rawKey) repeats \(owner): merged")
                for i in cues.indices where cues[i].key == rawKey { cues[i].key = owner }
                for i in mapping.indices where mapping[i].key == rawKey { mapping[i].key = owner }
                pageKeys.remove(rawKey)
                if activeKey == rawKey { activeKey = owner }
                if lastFedKey == rawKey { lastFedKey = owner }
                key = owner
            }
            if processed.contains("\(key)@\(tenth)") {
                rlog("fragment skipped (already heard) \(key)@\(tenth)")
                return
            }
        }
        do {
            let decoded = try await decodePageFragment(file)
            guard startedEpoch == epoch, status == .listening else { return }
            let duration = Double(decoded.pcm.count / 2) / AudioBridge.sampleRate
            rlog(String(format: "fragment key=%@ bytes=%d pts=%.3f offset=%.3f dur=%.3f fed=%.3f", key, file.count, decoded.start, offset, duration, fedSeconds))
            guard duration > 0 else { return }
            let mediaStart = decoded.start + offset
            let seen = "\(key)@\(Int((mediaStart * 10).rounded()))"
            guard !processed.contains(seen) else { rlog("fragment skipped (already seen) \(seen)"); return }
            processed.insert(seen)
            pageKeys.insert(key)
            lastFedKey = key
            mapping.append((fedSeconds, mediaStart, duration, epoch, key))
            if mapping.count > 4000 { mapping.removeFirst(mapping.count - 4000) }
            fedSeconds += duration
            pageSeconds += duration
            pageFragments += 1
            pageInfo = "\(pageKeys.count) luồng · \(pageFragments) đoạn · \(Int(pageSeconds)) giây · mới nhất: giây \(Int(mediaStart))–\(Int(mediaStart + duration))"
            meter.note(decoded.pcm)
            var i = 0
            while i < decoded.pcm.count {
                let end = min(i + 32000, decoded.pcm.count)
                feeder.feed(decoded.pcm.subdata(in: i..<end))
                i = end
            }
        } catch {
            pageInfo = "giải mã lỗi: \(error.localizedDescription)"
            rlog("decode error key=\(key) bytes=\(file.count): \(error)")
            if !dumpedKeys.contains(key) {
                // Once per stream: the start of the file (init segment + fragment header), to see why it cannot be read.
                dumpedKeys.insert(key)
                rlog("decode error dump key=\(key) head=\(file.prefix(6000).base64EncodedString())")
            }
        }
    }

    /// Media time for a moment on the recognizer's timeline, if that audio belongs to the current video.
    private func mediaTime(forAnalyzerTime t: Double) -> (time: Double, key: String)? {
        guard let entry = mapping.last(where: { $0.analyzerStart <= t + 0.001 }), entry.epoch == epoch else { return nil }
        return (entry.mediaStart + min(t - entry.analyzerStart, entry.duration), entry.key)
    }

    private func addCue(text: String, range: CMTimeRange) {
        let a0 = range.start.seconds, a1 = range.end.seconds
        guard a0.isFinite, a1.isFinite, let from = mediaTime(forAnalyzerTime: a0) else {
            rlog("final dropped (no mapping) range=\(a0)-\(a1) \"\(text)\"")
            return
        }
        let start = from.time
        // A sentence that runs into another stream ends where its own stream's audio ended.
        let to = mediaTime(forAnalyzerTime: max(a0, a1 - 0.01))
        // After a jump in the video the sentence's last audio can sit far away: never outlast the sentence's own length.
        let end = min(max(to?.key == from.key ? to!.time : start, start + 0.5), start + max(a1 - a0, 0.5) + 0.5)
        nextCueID += 1
        let cue = Cue(id: nextCueID, key: from.key, start: start, end: end, text: text, translated: nil)
        cues.append(cue)
        rlog(String(format: "cue id=%d key=%@ media=%.2f-%.2f analyzer=%.2f-%.2f \"%@\"", cue.id, cue.key, start, end, a0, a1, text))
        if cues.count > 3000 { cues.removeFirst(cues.count - 3000) }
        cueCount = cues.count
        stats.lastCaptionAt = .now
        if let translationContinuation {
            translationsRequested += 1
            translationContinuation.yield(TranslationJob(cueID: cue.id, text: text))
        }
        refreshPageCaption()
    }

    /// Show the cue that belongs to the video's current position.
    private func refreshPageCaption() {
        guard audioSource == .page, status == .listening else { return }
        if let current = captionCue(cues, at: pageNow, key: activeKey ?? lastFedKey) {
            originalText = current.text
            translatedText = current.translated ?? ""
        } else {
            originalText = ""
            translatedText = ""
        }
    }

    private func handle(text: String, isFinal: Bool, range: CMTimeRange) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal { rlog(String(format: "final range=%.2f-%.2f \"%@\"", range.start.seconds, range.end.seconds, trimmed)) }
        guard !trimmed.isEmpty else { return }
        if audioSource == .page {
            // Page audio is recognized ahead of playback: only finished sentences become cues.
            if isFinal { addCue(text: trimmed, range: range) }
            return
        }
        stats.lastCaptionAt = .now
        originalText = trimmed
        let now = Date()
        if isFinal || (trimmed != lastSent && now.timeIntervalSince(lastSentAt) >= 1.0) {
            lastSent = trimmed
            lastSentAt = now
            if let translationContinuation {
                translationsRequested += 1
                translationContinuation.yield(TranslationJob(cueID: nil, text: trimmed))
            }
        }
    }

    /// Once a second: refresh counters, detect "no audio" and clear stale captions.
    private func startTicking() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let m = self.meter.snapshot
                let s = (chunks: m.chunks, dropped: self.receiver.stats.dropped)
                self.stats.chunks = s.chunks
                self.stats.dropped = s.dropped
                self.audioPeak = m.peak
                if let since = self.translationPendingSince, Date().timeIntervalSince(since) > 5 {
                    self.translationInfo = "bộ dịch không trả lời (\(Int(Date().timeIntervalSince(since))) giây)"
                }
                let now = Date()
                if s.chunks != self.lastChunkCount {
                    self.lastChunkCount = s.chunks
                    self.lastChunkChangeAt = now
                }
                self.audioActive = now.timeIntervalSince(self.lastChunkChangeAt) < 3
                rlog(String(format: "tick t=%.2f active=%@ lastFed=%@ chunks=%d peak=%d cues=%d tr=%d/%d shown=\"%@\" | \"%@\"", self.pageNow, self.activeKey ?? "-", self.lastFedKey ?? "-", s.chunks, m.peak, self.cues.count, self.translationsDone, self.translationsRequested, self.originalText, self.translatedText))
                if self.audioSource == .broadcast, let last = self.stats.lastCaptionAt, now.timeIntervalSince(last) > 5 {
                    self.originalText = ""
                    self.translatedText = ""
                }
            }
        }
    }
}
