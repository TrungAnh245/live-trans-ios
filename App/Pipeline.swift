import AVFoundation
import Observation
import Speech
import Translation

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

    @ObservationIgnored private var translationContinuation: AsyncStream<String>.Continuation?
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
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        translationContinuation = continuation
        translationInfo = "sẵn sàng"
        translateTask = Task { [weak self] in
            for await text in stream {
                guard let self else { return }
                self.translationPendingSince = .now
                do {
                    let response = try await session.translate(text)
                    self.translationPendingSince = nil
                    self.setTranslated(response.targetText)
                    self.translationInfo = "đang dịch"
                } catch {
                    self.translationPendingSince = nil
                    self.translationInfo = "dịch lỗi: \(error.localizedDescription)"
                }
            }
        }
    }

    func start(pair: LanguagePair) async {
        stop()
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
                        self?.handle(text: text, isFinal: result.isFinal)
                    }
                } catch {
                    self?.status = .error("Nhận dạng lỗi: \(error.localizedDescription)")
                }
            }

            meter.reset()
            let meter = self.meter
            let sink: @Sendable (Data) -> Void = { data in
                meter.note(data)
                feeder.feed(data)
            }
            receiver.onChunk = sink
            try receiver.start()
            stats = SoakStats(startedAt: .now, lastCaptionAt: nil, chunks: 0, dropped: 0)
            translationsRequested = 0
            translationsDone = 0
            lastChunkCount = 0
            lastChunkChangeAt = .now
            startTicking()
            status = .listening
            currentPair = pair
            await setUpTranslation(pair: pair)
        } catch {
            stop()
            status = .error(error.localizedDescription)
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

    private func handle(text: String, isFinal: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stats.lastCaptionAt = .now
        originalText = trimmed
        let now = Date()
        if isFinal || (trimmed != lastSent && now.timeIntervalSince(lastSentAt) >= 1.0) {
            lastSent = trimmed
            lastSentAt = now
            if let translationContinuation {
                translationsRequested += 1
                translationContinuation.yield(trimmed)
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
                if let last = self.stats.lastCaptionAt, now.timeIntervalSince(last) > 5 {
                    self.originalText = ""
                    self.translatedText = ""
                }
            }
        }
    }
}
