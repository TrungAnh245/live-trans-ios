import AVFoundation
import Observation
import ReplayKit
import Speech

/// Where the audio comes from.
enum AudioSource: CaseIterable, Sendable {
    /// ReplayKit in-app capture: one system permission prompt, no broadcast step.
    case inApp
    /// The broadcast extension (system-wide capture), started from the broadcast picker.
    case broadcast

    var displayName: String {
        switch self {
        case .inApp: "Trong app"
        case .broadcast: "Phát sóng màn hình"
        }
    }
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

    @ObservationIgnored private var translationContinuation: AsyncStream<String>.Continuation?

    @ObservationIgnored private let receiver = AudioReceiver()
    @ObservationIgnored private let meter = AudioMeter()
    @ObservationIgnored private var capturingInApp = false
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var feeder: AnalyzerFeeder?
    @ObservationIgnored private var resultsTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var lastSent = ""
    @ObservationIgnored private var lastSentAt = Date.distantPast
    @ObservationIgnored private var lastChunkCount = 0
    @ObservationIgnored private var lastChunkChangeAt = Date.distantPast

    /// A fresh stream of texts to translate for one run of the SwiftUI translationTask.
    /// A stream dies when its consuming task is cancelled, so each run needs its own.
    func makeTranslationStream() -> AsyncStream<String> {
        translationContinuation?.finish()
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        translationContinuation = continuation
        return stream
    }

    func start(pair: LanguagePair, audioSource: AudioSource) async {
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
            switch audioSource {
            case .inApp:
                try await startInAppCapture(sink: sink)
                capturingInApp = true
            case .broadcast:
                receiver.onChunk = sink
                try receiver.start()
            }
            stats = SoakStats(startedAt: .now, lastCaptionAt: nil, chunks: 0, dropped: 0)
            translationsRequested = 0
            translationsDone = 0
            lastChunkCount = 0
            lastChunkChangeAt = .now
            startTicking()
            status = .listening
        } catch {
            stop()
            status = .error(error.localizedDescription)
        }
    }

    /// Captures this app's own audio (the web page's video) with ReplayKit; video frames are ignored.
    private func startInAppCapture(sink: @escaping @Sendable (Data) -> Void) async throws {
        let recorder = RPScreenRecorder.shared()
        recorder.isMicrophoneEnabled = false
        let converter = PCMConverter()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            recorder.startCapture(handler: { sample, type, error in
                guard error == nil, type == .audioApp, let pcm = converter.convert(sample) else { return }
                sink(pcm)
            }, completionHandler: { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func stop() {
        if capturingInApp {
            capturingInApp = false
            RPScreenRecorder.shared().stopCapture { _ in }
        }
        receiver.stop()
        receiver.onChunk = nil
        feeder?.finish()
        feeder = nil
        resultsTask?.cancel()
        resultsTask = nil
        tickTask?.cancel()
        tickTask = nil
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

    func setTranslated(_ text: String, for source: String) {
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
