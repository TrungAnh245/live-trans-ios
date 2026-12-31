import AVKit
import CoreMedia
import SwiftUI

/// Floats captions over other apps by rendering text frames into a Picture-in-Picture window.
@MainActor
final class CaptionPiP: NSObject {
    let displayLayer = AVSampleBufferDisplayLayer()
    var textProvider: () -> (original: String, translated: String) = { ("", "") }
    private(set) var lastError: String?

    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var frameTask: Task<Void, Never>?
    private let renderer = CaptionRenderer()

    func start() {
        guard controller == nil else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            lastError = "Máy không hỗ trợ Picture-in-Picture"
            return
        }
        displayLayer.videoGravity = .resizeAspect
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.canStartPictureInPictureAutomaticallyFromInline = true
        c.delegate = self
        controller = c
        frameTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.pushFrame()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        possibleObservation = c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { controller, _ in
            Task { @MainActor in
                if controller.isPictureInPicturePossible, !controller.isPictureInPictureActive {
                    controller.startPictureInPicture()
                }
            }
        }
    }

    func stop() {
        frameTask?.cancel()
        frameTask = nil
        possibleObservation = nil
        controller?.stopPictureInPicture()
        controller = nil
        displayLayer.sampleBufferRenderer.flush()
    }

    private func pushFrame() {
        let t = textProvider()
        guard let pixelBuffer = renderer.render(original: t.original, translated: t.translated) else { return }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        let r = displayLayer.sampleBufferRenderer
        if r.status == .failed { r.flush() }
        r.enqueue(sample)
    }
}

extension CaptionPiP: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

extension CaptionPiP: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.lastError = "PiP không bật được: \(message)" }
    }
}

/// Hosts the PiP source layer in the app's view hierarchy (required for PiP to start).
struct CaptionLayerView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    final class Host: UIView {
        var hosted: CALayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            hosted?.frame = bounds
        }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.backgroundColor = .black
        v.hosted = layer
        v.layer.addSublayer(layer)
        return v
    }

    func updateUIView(_ uiView: Host, context: Context) {}
}
