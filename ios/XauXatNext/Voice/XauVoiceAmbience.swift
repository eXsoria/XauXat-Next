// Local synthesis for voice notes. No microphone audio, recordings or
// network assets are used by the generator. One mixer per 16 kHz stream.
import Foundation

enum XauVoiceAmbience: String, CaseIterable, Sendable {
    case off, rain, traffic

    var title: String {
        switch self {
        case .off: return "Desligado"
        case .rain: return "Chuva"
        case .traffic: return "Exterior"
        }
    }

    struct Mixer {
        private var position: Int64 = 0
        private var random: UInt32 = 0xC4A5_2026
        private var bass: Float = 0
        private var middle: Float = 0
        private var treble: Float = 0
        private var previous: Float = 0
        private var splash: Float = 0
        private var ring: Float = 0
        private var ringStep: Float = 0
        private var ringFrequency: Float = 1
        private var trafficPhase: Float = 0.17
        private var carGain: Float = 1
        private var enginePhase: Float = 0

        // Fixed noise sequence for all devices. The output is independent
        // of the profile and has no periodic boundary between render blocks.
        private mutating func noise() -> Float {
            random = 1_664_525 &* random &+ 1_013_904_223
            return Float(random >> 8) * (1.0 / 8_388_608.0) - 1
        }

        private mutating func next(_ ambience: XauVoiceAmbience) -> Float {
            let white = noise()
            bass += 0.045 * (white - bass)
            middle += 0.21 * (white - middle)
            treble += 0.76 * (white - treble)
            let air = treble - previous
            previous += 0.38 * (treble - previous)
            switch ambience {
            case .off: return 0
            case .rain:
                // A diffuse band of water with individually damped drops.
                let event = noise()
                if event > 0.995 {
                    splash = 0.22 + 0.78 * abs(white)
                    ringFrequency = 0.72 + 0.86 * abs(noise())
                    ring = 0.55
                    ringStep = 0
                }
                splash *= 0.978
                let drop = ringFrequency * ring - 0.972 * ringStep
                ringStep = ring
                ring = drop
                return 0.031 * air + 0.043 * middle + 0.022 * bass +
                    splash * (0.057 * air + 0.045 * drop)
            case .traffic:
                // A passing engine and tyre noise. The first and last
                // portion of each pass have zero gain to avoid clicks.
                trafficPhase += 1.0 / 79_000.0
                if trafficPhase >= 1 {
                    trafficPhase -= 1
                    carGain = 0.45 + 0.55 * abs(noise())
                }
                let offset = trafficPhase * 2 - 1
                let distance = 1 / (1 + 27 * offset * offset)
                let gain = carGain * distance * (1 - offset * offset)
                enginePhase += 0.0059 - 0.00072 * offset
                if enginePhase >= 1 { enginePhase -= 1 }
                let hum = 1 - 4 * abs(enginePhase - 0.5)
                return 0.083 * bass + 0.013 * middle + gain *
                    (0.13 * bass + 0.042 * middle + 0.011 * air + 0.008 * hum)
            }
        }

        mutating func liveSample(_ ambience: XauVoiceAmbience) -> Float {
            let fade = Float(min(320, position)) / 320
            let sample = min(0.10, max(-0.10, next(ambience))) * fade
            position += 1
            return sample
        }

        mutating func mix(_ buffer: UnsafeMutableBufferPointer<Float>,
                          ambience: XauVoiceAmbience, framesRemaining: Int64) {
            guard ambience != .off, framesRemaining > 0 else { return }
            for i in buffer.indices {
                let left = max(0, framesRemaining - Int64(i) - 1)
                let fade = Float(min(320, min(position, left))) / 320
                let bed = min(0.10, max(-0.10, next(ambience))) * fade
                buffer[i] = min(1, max(-1, buffer[i] + bed))
                position += 1
            }
        }
    }
}
