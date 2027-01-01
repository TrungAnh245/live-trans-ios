import AVFoundation
import MediaToolbox
import WebKit

/// Which stretches of a video's timeline were already heard, so going back over them is not heard twice.
struct HeardRanges {
    private(set) var ranges: [(start: Double, end: Double)] = []
    private var current: Int?

    /// True when this chunk is new audio and should be recognized.
    mutating func accept(start: Double, duration: Double) -> Bool {
        if let c = current, abs(start - ranges[c].end) < 0.3 {
            ranges[c].end = max(ranges[c].end, start + duration)
            return true
        }
        // A jump: audio inside a stretch heard before is skipped.
        if ranges.indices.contains(where: { $0 != current && start >= ranges[$0].start - 0.1 && start < ranges[$0].end - 0.05 })
            || (current.map { start >= ranges[$0].start - 0.1 && start < ranges[$0].end - 0.3 } ?? false) {
            current = nil
            return false
        }
        ranges.append((start, start + duration))
        current = ranges.count - 1
        return true
    }
}

/// A video the page plays straight from a file address (no JavaScript feeding), as the injected script reports it.
struct DirectSource {
    let url: URL
    let referer: URL?
    let userAgent: String?
    let key: String
}

/// Receives the tap's audio on the audio thread and hands 16 kHz mono PCM to the main thread.
private final class TapContext {
    private var format: AVAudioFormat?
    private let queue = DispatchQueue(label: "lc.direct-audio")
    private let converter = PCMConverter()
    private let onAudio: @MainActor (Data, Double) -> Void

    init(onAudio: @escaping @MainActor (Data, Double) -> Void) { self.onAudio = onAudio }

    func prepare(_ asbd: AudioStreamBasicDescription) {
        var d = asbd
        format = AVAudioFormat(streamDescription: &d)
        rlog("direct tap format rate=\(asbd.mSampleRate) ch=\(asbd.mChannelsPerFrame) flags=\(asbd.mFormatFlags) bits=\(asbd.mBitsPerChannel)")
    }

    func consume(_ list: UnsafeMutablePointer<AudioBufferList>, frames: CMItemCount, start: Double) {
        guard let format, frames > 0, start.isFinite,
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        copy.frameLength = AVAudioFrameCount(frames)
        let src = UnsafeMutableAudioBufferListPointer(list)
        let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for i in 0..<min(src.count, dst.count) {
            guard let s = src[i].mData, let d = dst[i].mData else { continue }
            memcpy(d, s, Int(min(src[i].mDataByteSize, dst[i].mDataByteSize)))
        }
        let onAudio = self.onAudio
        queue.async { [converter] in
            guard let pcm = converter.convert(pcm: copy) else { return }
            Task { @MainActor in onAudio(pcm, start) }
        }
    }
}

private func tapContext(_ tap: MTAudioProcessingTap) -> TapContext {
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}
private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}
private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    tapContext(tap).prepare(format.pointee)
}
private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { _ in }
private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
    var range = CMTimeRange.zero
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, &range, framesOut) == noErr else { return }
    tapContext(tap).consume(bufferList, frames: framesOut.pointee, start: range.start.seconds)
    // This second player must stay silent: the viewer hears the page's own player.
    for buffer in UnsafeMutableAudioBufferListPointer(bufferList) {
        if let p = buffer.mData { memset(p, 0, Int(buffer.mDataByteSize)) }
    }
}

/// For pages that play a video file directly: plays the same file a second time, silently and a few seconds
/// ahead of the page, and passes its sound on for recognition.
@MainActor
final class DirectAudio {
    /// 16 kHz mono PCM, its position in the video (seconds), and the stream key.
    var onAudio: ((Data, Double, String) -> Void)?

    /// How far ahead of the page this player runs, so captions are ready when the page gets there.
    private let lead = 5.0
    private var source: DirectSource?
    private var player: AVPlayer?
    private var hls: HLSAudio?
    private var statusWatch: NSKeyValueObservation?
    private var lastUpdate = Date.distantPast
    private var watchdog: Task<Void, Never>?
    private var generation = 0

    /// Called several times a second while the page's video plays, with its position.
    func update(_ source: DirectSource, pageTime: Double) {
        lastUpdate = .now
        if self.source?.url != source.url {
            open(source, at: pageTime + lead)
            return
        }
        if let hls {
            hls.update(pageTime: pageTime)
            return
        }
        guard let player, player.currentItem?.status == .readyToPlay else { return }
        let here = player.currentTime().seconds
        if !here.isFinite || abs(here - (pageTime + lead)) > 2.5 {
            rlog(String(format: "direct resync player=%.2f page=%.2f", here, pageTime))
            player.seek(to: CMTime(seconds: pageTime + lead, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if player.rate == 0 { player.play() }
    }

    func stop() {
        generation += 1
        watchdog?.cancel()
        watchdog = nil
        statusWatch = nil
        hls?.stop()
        hls = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        source = nil
    }

    private func open(_ source: DirectSource, at time: Double) {
        stop()
        self.source = source
        generation += 1
        let mine = generation
        rlog("direct open host=\(source.url.host ?? "?") key=\(source.key)")
        Task {
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            guard mine == generation else { return }
            // Look at the first bytes: an HLS playlist is text and is fetched piece by piece; anything else is played.
            let key = source.key
            let engine = HLSAudio(source: source, cookies: cookies)
            engine.onAudio = { [weak self] pcm, start in
                guard let self, mine == self.generation else { return }
                self.onAudio?(pcm, start, key)
            }
            engine.update(pageTime: time - lead)
            var looksLikeHLS = source.url.pathExtension.lowercased() == "m3u8"
            do {
                let head = try await engine.fetch(source.url, length: 2048)
                let start = head.data.prefix(12)
                if String(decoding: head.data.prefix(7), as: UTF8.self) == "#EXTM3U" { looksLikeHLS = true }
                rlog("direct sniff status=\(head.response?.statusCode ?? 0) type=\(head.response?.value(forHTTPHeaderField: "Content-Type") ?? "-") head=\(start.map { String(format: "%02x", $0) }.joined()) hls=\(looksLikeHLS)")
            } catch {
                rlog("direct sniff error: \(error)")
            }
            guard mine == generation else { engine.stop(); return }
            if looksLikeHLS {
                hls = engine
                engine.start(url: source.url)
                return
            }
            var headers: [String: String] = [:]
            if let referer = source.referer { headers["Referer"] = referer.absoluteString }
            if let agent = source.userAgent { headers["User-Agent"] = agent }
            let asset = AVURLAsset(url: source.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers, AVURLAssetHTTPCookiesKey: cookies])
            do {
                guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                    // Streams report no tracks up front: try it as a playlist before giving up.
                    rlog("direct: no audio track, trying as a stream")
                    guard mine == generation else { return }
                    hls = engine
                    engine.start(url: source.url)
                    return
                }
                guard mine == generation else { return }
                engine.stop()
                let context = TapContext { [weak self] pcm, start in
                    guard let self, mine == self.generation else { return }
                    self.onAudio?(pcm, start, key)
                }
                var callbacks = MTAudioProcessingTapCallbacks(
                    version: kMTAudioProcessingTapCallbacksVersion_0,
                    clientInfo: Unmanaged.passRetained(context).toOpaque(),
                    init: tapInit, finalize: tapFinalize, prepare: tapPrepare, unprepare: tapUnprepare, process: tapProcess)
                var tap: MTAudioProcessingTap?
                let created = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
                guard created == noErr, let tap else {
                    rlog("direct: tap create failed \(created)")
                    return
                }
                let input = AVMutableAudioMixInputParameters(track: track)
                input.audioTapProcessor = tap
                let mix = AVMutableAudioMix()
                mix.inputParameters = [input]
                let item = AVPlayerItem(asset: asset)
                item.audioMix = mix
                // Play alongside the page's sound instead of interrupting it.
                try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
                let player = AVPlayer(playerItem: item)
                player.automaticallyWaitsToMinimizeStalling = true
                statusWatch = item.observe(\.status) { item, _ in
                    let status = item.status.rawValue
                    let error = item.error.map { "\($0)" } ?? "-"
                    rlog("direct item status=\(status) error=\(error)")
                }
                self.player = player
                await player.seek(to: CMTime(seconds: max(0, time), preferredTimescale: 600))
                guard mine == generation else { return }
                player.play()
                startWatchdog()
            } catch {
                rlog("direct open error: \(error)")
            }
        }
    }

    /// The page stops reporting its position when its video pauses: pause this player too.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if Date().timeIntervalSince(self.lastUpdate) > 1.2, let player = self.player, player.rate != 0 {
                    player.pause()
                    rlog("direct paused (page not playing)")
                }
            }
        }
    }
}
