// TimePitch capture path adapted from XauXat 370 on 23 Dec 2026.
// See ios/NOTICE.md. This engine never touches the hardware input.
import AVFoundation

// All buffers are allocated before capture; only the capture callback renders.
final class XauCallPitch {
    private static let capacity = 8192
    private let engine: AVAudioEngine
    private let output: AVAudioPCMBuffer
    private let renderBlock: AVAudioEngineManualRenderingBlock
    private let feed: Feed

    private final class Feed {
        let channels: Int
        let samples: UnsafeMutablePointer<Float>
        var read = 0
        var count = 0

        init(channels: Int) {
            self.channels = channels
            samples = .allocate(capacity: channels * XauCallPitch.capacity)
            samples.initialize(repeating: 0, count: channels * XauCallPitch.capacity)
        }

        deinit { samples.deallocate() }

        func append(_ input: UnsafePointer<AudioBufferList>, frames: Int) -> Bool {
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard frames <= XauCallPitch.capacity - count,
                  buffers.count == channels,
                  buffers.allSatisfy({ $0.mData != nil && Int($0.mDataByteSize) >= frames * MemoryLayout<Float>.stride }) else { return false }
            for channel in 0..<channels {
                let source = buffers[channel].mData!.assumingMemoryBound(to: Float.self)
                for frame in 0..<frames {
                    samples[channel * XauCallPitch.capacity + (read + count + frame) % XauCallPitch.capacity] = source[frame]
                }
            }
            count += frames
            return true
        }

        func pull(_ frames: Int, into output: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
            let buffers = UnsafeMutableAudioBufferListPointer(output)
            guard buffers.count == channels,
                  buffers.allSatisfy({ $0.mData != nil && Int($0.mDataByteSize) >= frames * MemoryLayout<Float>.stride }) else { return kAudio_ParamError }
            let available = min(frames, count)
            for channel in 0..<channels {
                let destination = buffers[channel].mData!.assumingMemoryBound(to: Float.self)
                for frame in 0..<available {
                    destination[frame] = samples[channel * XauCallPitch.capacity + (read + frame) % XauCallPitch.capacity]
                }
                // TimePitch can request lookahead while priming. Silence is the
                // only permitted substitute; never bypass the selected effect.
                if available < frames { destination.advanced(by: available).update(repeating: 0, count: frames - available) }
            }
            read = (read + available) % XauCallPitch.capacity
            count -= available
            return noErr
        }
    }

    init(format: AVAudioFormat, pitch: Float) throws {
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.capacity)) else {
            throw PairedFailure.unavailable
        }
        let engine = AVAudioEngine()
        let feed = Feed(channels: Int(format.channelCount))
        let source = AVAudioSourceNode(format: format) { _, _, frames, buffers in
            feed.pull(Int(frames), into: buffers)
        }
        let effect = AVAudioUnitTimePitch()
        effect.pitch = pitch
        effect.rate = 1
        engine.attach(source)
        engine.attach(effect)
        engine.connect(source, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.realtime, format: format, maximumFrameCount: AVAudioFrameCount(Self.capacity))
        engine.prepare()
        try engine.start()
        self.engine = engine
        self.feed = feed
        self.output = output
        renderBlock = engine.manualRenderingBlock
    }

    deinit { engine.stop() }

    func render(_ input: UnsafePointer<AudioBufferList>, frames: AVAudioFrameCount) -> UnsafeMutablePointer<AudioBufferList>? {
        guard frames > 0, frames <= AVAudioFrameCount(Self.capacity),
              feed.append(input, frames: Int(frames)) else { return nil }
        output.frameLength = frames
        var status: OSStatus = noErr
        guard renderBlock(frames, output.mutableAudioBufferList, &status) == .success, status == noErr else { return nil }
        return output.mutableAudioBufferList
    }
}
