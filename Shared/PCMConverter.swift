import AVFoundation
import CoreMedia

/// Converts ReplayKit audio sample buffers to 16 kHz mono Int16 PCM.
/// Stateful (keeps the resampler across chunks); use from one queue only.
final class PCMConverter {
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: AudioBridge.sampleRate, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var inFormat: AVAudioFormat?

    func convert(_ sb: CMSampleBuffer) -> Data? {
        guard CMSampleBufferIsValid(sb),
              let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd) else { return nil }
        let frames = CMSampleBufferGetNumSamples(sb)
        guard frames > 0 else { return nil }
        var desc = asbd.pointee
        guard let fmt = AVAudioFormat(streamDescription: &desc),
              let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        pcm.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList)
        guard status == noErr else { return nil }
        return convert(pcm: pcm)
    }

    func convert(pcm: AVAudioPCMBuffer) -> Data? {
        guard pcm.frameLength > 0 else { return nil }
        if converter == nil || inFormat != pcm.format {
            converter = AVAudioConverter(from: pcm.format, to: outFormat)
            inFormat = pcm.format
        }
        guard let conv = converter else { return nil }
        let cap = AVAudioFrameCount(Double(pcm.frameLength) * AudioBridge.sampleRate / pcm.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return nil }
        var supplied = false
        var err: NSError?
        let st = conv.convert(to: out, error: &err) { _, outStatus in
            if supplied { outStatus.pointee = .noDataNow; return nil }
            supplied = true
            outStatus.pointee = .haveData
            return pcm
        }
        guard st != .error, out.frameLength > 0, let ch = out.int16ChannelData else { return nil }
        return Data(bytes: ch[0], count: Int(out.frameLength) * 2)
    }
}
