// Adapted from the XauXat 370 LLVC recording path. See ios/NOTICE.md.
// Model © 2023 Koe AI. MIT license in LLVC-LICENSE.txt.
import AVFoundation
import CoreML
import Foundation

/// One state per recording. Only values produced by the model leave render().
/// All work runs on the capture's existing background worker.
final class XauVoiceStealth {
    static let frames = 208
    private static let context = 32
    private static let states = ["encoder", "decoder", "synthesis", "prenet"]
    private let model: MLModel
    private let window: MLMultiArray
    private var history = [Float](repeating: 0, count: XauVoiceStealth.context)
    private var state: [String: MLMultiArray] = [:]

    init(url: URL? = Bundle.main.url(forResource: "XauXatLLVC", withExtension: "mlmodelc")) throws {
        guard let url else { throw PairedFailure.unavailable }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let loaded = try MLModel(contentsOf: url, configuration: configuration)
        model = loaded
        let inputs = loaded.modelDescription.inputDescriptionsByName
        func zeroes(_ name: String) throws -> MLMultiArray {
            guard let spec = inputs[name]?.multiArrayConstraint, spec.dataType == .float32 else {
                throw PairedFailure.invalid
            }
            let value = try MLMultiArray(shape: spec.shape, dataType: .float32)
            guard value.count > 0 else { throw PairedFailure.invalid }
            value.dataPointer.assumingMemoryBound(to: Float.self).update(repeating: 0, count: value.count)
            return value
        }
        window = try zeroes("audio")
        guard window.count == Self.context + Self.frames, window.strides.last?.intValue == 1
        else { throw PairedFailure.invalid }
        for name in Self.states { state[name] = try zeroes(name) }
    }

    /// The last short input block must be zero-padded by the caller.
    func convert(_ samples: UnsafePointer<Float>, into destination: UnsafeMutablePointer<Float>) throws {
        let audio = window.dataPointer.assumingMemoryBound(to: Float.self)
        for i in history.indices { audio[i] = history[i] }
        audio.advanced(by: Self.context).update(from: samples, count: Self.frames)
        for i in history.indices { history[i] = samples[Self.frames - Self.context + i] }
        var input = state
        input["audio"] = window
        let result = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: input))
        guard let output = result.featureValue(for: "converted")?.multiArrayValue,
              output.dataType == .float32, output.count == Self.frames,
              output.shape.last?.intValue == Self.frames, let stride = output.strides.last?.intValue,
              stride > 0 else { throw PairedFailure.invalid }
        let pcm = output.dataPointer.assumingMemoryBound(to: Float.self)
        for i in 0..<Self.frames {
            let value = pcm[i * stride]
            guard value.isFinite else { throw PairedFailure.invalid }
            destination[i] = XauVoiceEffect.limit(value)
        }
        for name in Self.states {
            guard let next = result.featureValue(for: name + "_next")?.multiArrayValue,
                  let prior = state[name], next.dataType == .float32, next.shape == prior.shape
            else { throw PairedFailure.invalid }
            state[name] = next
        }
    }

    static func render(_ source: AVAudioFile, into output: AVAudioFile, ambience: XauVoiceAmbience) throws {
        let size = AVAudioFrameCount(frames)
        let format = source.processingFormat
        guard format.sampleRate == 16_000, format.channelCount == 1,
              format.commonFormat == .pcmFormatFloat32,
              let incoming = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size),
              let outgoing = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size),
              let buffer = incoming.floatChannelData?[0], let converted = outgoing.floatChannelData?[0]
        else { throw PairedFailure.invalid }
        let processor = try XauVoiceStealth()
        var background = XauVoiceAmbience.Mixer()
        var left = source.length
        while left > 0 {
            try Task.checkCancellation()
            try source.read(into: incoming, frameCount: AVAudioFrameCount(min(Int64(frames), left)))
            let count = Int(incoming.frameLength)
            guard count > 0, count <= frames else { throw PairedFailure.invalid }
            if count < frames {
                buffer.advanced(by: count).update(repeating: 0, count: frames - count)
            }
            try autoreleasepool { try processor.convert(buffer, into: converted) }
            outgoing.frameLength = incoming.frameLength
            background.mix(UnsafeMutableBufferPointer(start: converted, count: count),
                           ambience: ambience, framesRemaining: left)
            try output.write(from: outgoing)
            left -= Int64(count)
        }
    }
}
