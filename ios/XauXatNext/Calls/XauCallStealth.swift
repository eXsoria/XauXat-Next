// Live ring buffers and resampling adapted from XauXat 370 (23 Dec 2026).
// See ios/NOTICE.md and LLVC-LICENSE.txt. Inference is shared with voice
// notes but this call owns its own processor and never writes an audio file.
import AVFoundation
import Foundation

final class XauCallStealth {
    private static let chunk = XauVoiceStealth.frames
    private static let sendCapacity = 8192
    private enum Failure: Error { case samples, overrun }

    private let lock = NSLock()
    private let work: DispatchSourceUserDataAdd
    private let onFailure: (UInt64, String) -> Void
    private let hardwareChunk: Int
    private let channels: Int
    private let capture: AVAudioPCMBuffer
    private let reduced: AVAudioPCMBuffer
    private let converted: AVAudioPCMBuffer
    private let uplink: AVAudioPCMBuffer
    private let downsample: AVAudioConverter?
    private let upsample: AVAudioConverter
    private let send: UnsafeMutablePointer<Int16>
    private var input: Ring<Float>
    private var output: Ring<Int16>
    private var generation: UInt64?
    private var ready = false
    private var primed = false
    private var failed = false

    // Only the worker accesses the model inputs and streaming state.
    private var processor: XauVoiceStealth?
    private var workerGeneration: UInt64?

    init?(format: AVAudioFormat, channels: Int, onFailure: @escaping (UInt64, String) -> Void) {
        let rate = format.sampleRate
        // Only exact, fixed-size resampling ratios can feed this stream.
        guard (1...2).contains(channels), (rate == 48000 || rate == 16000), format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              let hardware = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let model = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let uplinkFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true) else {
            return nil
        }
        let frames = Int(rate / 16000) * Self.chunk
        guard let capture = AVAudioPCMBuffer(pcmFormat: hardware, frameCapacity: AVAudioFrameCount(frames)),
              let reduced = AVAudioPCMBuffer(pcmFormat: model, frameCapacity: AVAudioFrameCount(Self.chunk)),
              let converted = AVAudioPCMBuffer(pcmFormat: model, frameCapacity: AVAudioFrameCount(Self.chunk)),
              let uplink = AVAudioPCMBuffer(pcmFormat: uplinkFormat, frameCapacity: AVAudioFrameCount(frames)),
              let upsample = AVAudioConverter(from: model, to: uplinkFormat) else { return nil }
        let downsample = rate == 16000 ? nil : AVAudioConverter(from: hardware, to: model)
        guard rate == 16000 || downsample != nil else { return nil }
        downsample?.primeMethod = .none
        upsample.primeMethod = .none
        self.capture = capture
        self.reduced = reduced
        self.converted = converted
        self.uplink = uplink
        self.downsample = downsample
        self.upsample = upsample
        self.hardwareChunk = frames
        self.channels = channels
        self.onFailure = onFailure
        send = UnsafeMutablePointer<Int16>.allocate(capacity: Self.sendCapacity)
        input = Ring(capacity: frames * 8, zero: 0)
        output = Ring(capacity: frames * 8, zero: 0)
        work = DispatchSource.makeUserDataAddSource(queue: DispatchQueue(label: "pt.exsoria.xauxat.next.call.stealth", qos: .userInitiated))
        work.setEventHandler { [weak self] in self?.drain() }
        work.activate()
    }

    deinit {
        work.cancel()
        send.deallocate()
    }

    func render(_ buffers: UnsafePointer<AudioBufferList>, count: Int, generation next: UInt64) -> AudioBufferList? {
        guard count > 0, count <= Self.sendCapacity / channels,
              buffers.pointee.mNumberBuffers > 0,
              buffers.pointee.mBuffers.mDataByteSize >= count * MemoryLayout<Float>.stride,
              let samples = buffers.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) else { return nil }
        let sampleCount = count * channels
        send.update(repeating: 0, count: sampleCount)
        if lock.try() {
            if generation != next {
                generation = next
                ready = false
                primed = false
                failed = false
                input.clear()
                output.clear()
            }
            if ready && !failed {
                if output.count >= (primed ? count : max(count, 2 * hardwareChunk)) {
                    primed = true
                    for frame in 0..<count {
                        let sample = output.pop()
                        for channel in 0..<channels { send[frame * channels + channel] = sample }
                    }
                } else {
                    primed = false
                }
                if input.space >= count {
                    for index in 0..<count { input.push(samples[index]) }
                } else {
                    failed = true
                    send.update(repeating: 0, count: sampleCount)
                }
            }
            lock.unlock()
            work.add(data: 1)
        }
        return AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: UInt32(channels), mDataByteSize: UInt32(sampleCount * MemoryLayout<Int16>.stride), mData: send
        ))
    }

    private func drain() {
        lock.lock()
        let active = generation
        let overrun = failed
        lock.unlock()
        guard let active else { return }
        do {
            if overrun { throw Failure.overrun }
            if workerGeneration != active {
                processor = try XauVoiceStealth()
                downsample?.reset()
                upsample.reset()
                workerGeneration = active
                lock.lock()
                if generation == active { ready = true }
                lock.unlock()
            }
            guard let model = processor else { throw Failure.samples }
            while true {
                lock.lock()
                guard generation == active, !failed, input.count >= hardwareChunk else {
                    lock.unlock()
                    return
                }
                let source = capture.floatChannelData![0]
                for index in 0..<hardwareChunk { source[index] = input.pop() }
                lock.unlock()
                capture.frameLength = AVAudioFrameCount(hardwareChunk)
                try autoreleasepool { try process(model) }
                let samples = uplink.int16ChannelData![0]
                lock.lock()
                if generation == active && !failed {
                    guard output.space >= hardwareChunk else {
                        lock.unlock()
                        throw Failure.overrun
                    }
                    for index in 0..<hardwareChunk { output.push(samples[index]) }
                }
                lock.unlock()
            }
        } catch {
            lock.lock()
            let isCurrent = generation == active
            if isCurrent {
                generation = nil
                ready = false
                failed = true
            }
            lock.unlock()
            if isCurrent { onFailure(active, error.localizedDescription) }
        }
    }

    private func process(_ model: XauVoiceStealth) throws {
        if let downsample {
            try resample(downsample, from: capture, to: reduced, frames: Self.chunk)
        }
        let samples = (downsample == nil ? capture : reduced).floatChannelData![0]
        try model.convert(samples, into: converted.floatChannelData![0])
        converted.frameLength = AVAudioFrameCount(Self.chunk)
        try resample(upsample, from: converted, to: uplink, frames: hardwareChunk)
    }

    private func resample(_ converter: AVAudioConverter, from input: AVAudioPCMBuffer, to output: AVAudioPCMBuffer, frames: Int) throws {
        output.frameLength = 0
        var provided = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in
            status.pointee = provided ? .noDataNow : .haveData
            if provided { return nil }
            provided = true
            return input
        }
        if let error { throw error }
        guard status != .error, output.frameLength == frames else { throw Failure.samples }
    }

    private struct Ring<Sample> {
        private var values: [Sample]
        private var head = 0
        private var tail = 0
        private(set) var count = 0
        var space: Int { values.count - count }

        init(capacity: Int, zero: Sample) { values = [Sample](repeating: zero, count: capacity) }

        mutating func clear() {
            head = 0
            tail = 0
            count = 0
        }

        mutating func push(_ sample: Sample) {
            values[tail] = sample
            tail = (tail + 1) % values.count
            count += 1
        }

        mutating func pop() -> Sample {
            let sample = values[head]
            head = (head + 1) % values.count
            count -= 1
            return sample
        }
    }
}
