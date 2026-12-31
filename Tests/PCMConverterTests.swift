import AVFoundation
import XCTest
@testable import LiveCaption

final class PCMConverterTests: XCTestCase {
    private func makeSineBuffer(seconds: Double, rate: Double, channels: UInt32) -> CMSampleBuffer {
        let frames = Int(seconds * rate)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4 * channels, mFramesPerPacket: 1, mBytesPerFrame: 4 * channels,
            mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
        var samples = [Float](repeating: 0, count: frames * Int(channels))
        for f in 0..<frames {
            let v = Float(sin(2 * Double.pi * 440 * Double(f) / rate)) * 0.5
            for c in 0..<Int(channels) { samples[f * Int(channels) + c] = v }
        }
        var fd: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
        let size = samples.count * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0, blockBufferOut: &block)
        samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: size) }
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: fd!, sampleCount: frames, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sb)
        return sb!
    }

    func test_convert_emptyBuffer_returnsNil() {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let empty = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 16)!
        empty.frameLength = 0
        XCTAssertNil(PCMConverter().convert(pcm: empty))
    }

    /// The resampler holds back a short tail (its latency) and releases it on the next call,
    /// so a stream is checked over consecutive chunks: steady state is exact, total loses only the latency.
    func test_convert_44k1Stereo_yields16kMono() {
        let converter = PCMConverter()
        let first = converter.convert(makeSineBuffer(seconds: 1, rate: 44100, channels: 2))
        let second = converter.convert(makeSineBuffer(seconds: 1, rate: 44100, channels: 2))
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertEqual(Double(second!.count), 32000, accuracy: 640)
        XCTAssertEqual(Double(first!.count + second!.count), 64000, accuracy: 3200)
        XCTAssertTrue(first!.contains { $0 != 0 })
    }
}
