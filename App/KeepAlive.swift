import AVFoundation

/// Plays silence (mixed with other audio) so iOS keeps the app running in the background.
final class KeepAlive {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var attached = false

    func start() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try s.setActive(true)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        if !attached {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: fmt)
            attached = true
        }
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44100)!
        buf.frameLength = 44100
        try engine.start()
        player.scheduleBuffer(buf, at: nil, options: .loops)
        player.play()
    }

    func stop() {
        player.stop()
        engine.stop()
    }
}
