import ReplayKit

final class SampleHandler: RPBroadcastSampleHandler {
    private let converter = PCMConverter()
    private let sender = AudioSender()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        sender.start()
    }

    override func broadcastFinished() {
        sender.stop()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .audioApp, let pcm = converter.convert(sampleBuffer) else { return }
        sender.send(pcm)
    }
}
