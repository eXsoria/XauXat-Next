import Foundation

/// Scoped to a single call. No profile global, shared preference or remote
/// signal can enable capture, switch off a mask or select a sound.
struct XauCallVoice: Equatable, Sendable {
    let effect: XauVoiceEffect
    let ambience: XauVoiceAmbience

    static let original = Self(effect: .natural, ambience: .off)

    func allowed(plus: Bool) -> Bool {
        effect == .natural || effect == .stealth || (plus && XauVoiceEffect.filters(plus: true).contains(effect))
    }
}

/// Updated on the device state queue. Publishing a new choice invalidates
/// pending render callbacks before WebRTC starts rebuilding its audio graph.
struct XauCallInput: Equatable, Sendable {
    private(set) var generation: UInt64 = 0
    private(set) var playing = false
    private(set) var recording = false
    private(set) var voice = XauCallVoice.original
    private(set) var failed = false

    mutating func activate(_ voice: XauCallVoice, muted: Bool) {
        generation &+= 1
        self.voice = voice
        playing = true
        recording = !muted && voice.allowed(plus: true)
        failed = false
    }

    mutating func suspend() {
        generation &+= 1
        playing = false
        recording = false
        voice = .original
        failed = false
    }

    mutating func resetRoute() {
        generation &+= 1
    }

    mutating func fail(_ expected: UInt64) -> Bool {
        guard generation == expected, playing, !failed else { return false }
        recording = false
        failed = true
        return true
    }

    func accepts(_ expected: UInt64) -> Bool {
        recording && playing && !failed && generation == expected
    }
}

/// WebRTC requests signed interleaved audio at the native route rate.
/// Generate the same mono bed as voice notes and mix it into each channel.
struct XauCallBackground {
    private var generator = XauVoiceAmbience.Mixer()
    private let ratio: Double
    private var phase = 1.0
    private var value: Float = 0

    init(sampleRate: Double) {
        ratio = sampleRate.isFinite && sampleRate >= 8_000 ? 16_000 / sampleRate : 0
    }

    mutating func mix(_ samples: UnsafeMutableBufferPointer<Int16>, channels: Int, selection: XauVoiceAmbience) {
        guard ratio > 0, selection != .off, (1...2).contains(channels), samples.count % channels == 0 else { return }
        for start in stride(from: 0, to: samples.count, by: channels) {
            while phase >= 1 {
                value = generator.liveSample(selection)
                phase -= 1
            }
            phase += ratio
            let delta = Int(value * 32_767)
            for index in start..<(start + channels) {
                samples[index] = Int16(clamping: Int(samples[index]) + delta)
            }
        }
    }
}
