// Offline processing adapted on 2026-12-23 from XauXat 370,
// AudioRecPlay.swift (Evgeny, Copyright © 2022 SimpleX Chat). See ios/NOTICE.md.
import AVFoundation
import Foundation

enum XauVoiceRenderer {
    static func render(_ original: Data, effect: XauVoiceEffect) throws -> Data {
        guard effect.requiresRendering, !original.isEmpty,
              original.count <= XauPickedAttachment.maxBytes else { throw PairedFailure.invalid }
        try Task.checkCancellation()
        let input = try XauVoiceFiles.location()
        let output = try XauVoiceFiles.location()
        defer {
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: output)
        }
        try original.write(to: input, options: [.completeFileProtection, .withoutOverwriting])
        let source = try AVAudioFile(forReading: input)
        let format = source.processingFormat
        guard source.length > 0, format.sampleRate == 16_000,
              format.channelCount == 1, format.commonFormat == .pcmFormatFloat32 else {
            throw PairedFailure.invalid
        }
        // Close the AAC writer before validating the container, including on iOS 15.
        try encode(source, effect: effect, to: output)
        try Task.checkCancellation()
        let seconds = Double(source.length) / format.sampleRate
        let actual = try AVAudioPlayer(contentsOf: output).duration
        guard actual.isFinite, actual >= max(0.001, seconds - 0.128),
              actual <= min(301, seconds + 0.256) else { throw PairedFailure.invalid }
        return try Data(contentsOf: output)
    }

    private static func encode(_ source: AVAudioFile, effect: XauVoiceEffect, to url: URL) throws {
        let format = source.processingFormat
        let writer = try AVAudioFile(forWriting: url, settings: XauVoiceFiles.settings,
                                     commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        try XauVoiceFiles.protect(url)
        defer { if #available(iOS 18, *) { writer.close() } }
        let ambience = effect.ambience
        if effect.usesModel {
            try XauVoiceStealth.render(source, into: writer, ambience: ambience)
            return
        }
        guard let pitch = effect.pitch else { throw PairedFailure.invalid }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let filter = AVAudioUnitTimePitch()
        filter.pitch = pitch
        engine.attach(player)
        engine.attach(filter)
        engine.connect(player, to: filter, format: format)
        engine.connect(filter, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else {
            throw PairedFailure.unavailable
        }
        player.scheduleFile(source, at: nil)
        try engine.start()
        player.play()
        defer {
            player.stop()
            engine.stop()
        }
        var stalled = 0
        var background = XauVoiceAmbience.Mixer()
        while engine.manualRenderingSampleTime < source.length {
            try Task.checkCancellation()
            let before = engine.manualRenderingSampleTime
            let count = AVAudioFrameCount(min(4096, source.length - before))
            switch try engine.renderOffline(count, to: buffer) {
            case .success:
                guard buffer.frameLength > 0, engine.manualRenderingSampleTime > before,
                      let samples = buffer.floatChannelData?[0] else { throw PairedFailure.invalid }
                for n in 0..<Int(buffer.frameLength) {
                    samples[n] = XauVoiceEffect.limit(samples[n])
                }
                background.mix(UnsafeMutableBufferPointer(start: samples, count: Int(buffer.frameLength)),
                               ambience: ambience, framesRemaining: source.length - before)
                try writer.write(from: buffer)
                stalled = 0
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                stalled += 1
                if stalled > 20 { throw PairedFailure.unavailable }
            case .error: throw PairedFailure.unavailable
            @unknown default: throw PairedFailure.unavailable
            }
        }
    }
}
