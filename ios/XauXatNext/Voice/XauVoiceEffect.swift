// Presets and soft limiter adapted on 2026-12-23 from XauXat 370,
// AudioRecPlay.swift (Evgeny, Copyright © 2022 SimpleX Chat). See ios/NOTICE.md.
import Foundation

struct XauVoiceEffect: Equatable, Sendable {
    private enum Preset: String, Sendable {
        case natural, veil, alloy, hollow, wisp, stealth, unavailable
    }

    private let preset: Preset
    let ambience: XauVoiceAmbience

    private init(_ preset: Preset, ambience: XauVoiceAmbience = .off) {
        self.preset = preset
        self.ambience = ambience
    }

    init?(rawValue: String) {
        guard let preset = Preset(rawValue: rawValue) else { return nil }
        self.init(preset)
    }

    var rawValue: String { preset.rawValue }
    static let natural = Self(.natural)
    static let veil = Self(.veil)
    static let alloy = Self(.alloy)
    static let hollow = Self(.hollow)
    static let wisp = Self(.wisp)
    static let stealth = Self(.stealth)
    static let unavailable = Self(.unavailable)
    var usesModel: Bool { preset == .stealth }
    var requiresRendering: Bool { usesModel || pitch != nil }

    static let enabledKey = "xauxatVoiceNoteMaskEnabled"
    static let presetKey = "xauxat.voiceMask.defaultPreset"
    static let backgroundKey = "xauxatVoiceNoteAmbience"

    static func filters(plus: Bool) -> [Self] {
        plus ? [.veil, .alloy, .hollow, .wisp, .stealth] : [.veil, .stealth]
    }

    /// The original voice is permitted only by an explicit unmasked selection.
    /// In particular a setting inherited from the 370 may require a missing model.
    static func selection(enabled: Bool, preset: String, background: String, plus: Bool) -> Self {
        guard enabled else { return .natural }
        guard let ambience = XauVoiceAmbience(rawValue: background), let effect = Self(rawValue: preset),
              filters(plus: plus).contains(effect) else { return .unavailable }
        return Self(effect.preset, ambience: ambience)
    }

    var name: String {
        switch preset {
        case .natural: return "Original"
        case .veil: return "Veil"
        case .alloy: return "Alloy"
        case .hollow: return "Hollow"
        case .wisp: return "Wisp"
        case .stealth: return "Stealth"
        case .unavailable: return "Indisponível"
        }
    }

    var pitch: Float? {
        switch preset {
        case .veil: return -420
        case .alloy: return 320
        case .hollow: return -700
        case .wisp: return 610
        case .natural, .stealth, .unavailable: return nil
        }
    }

    static func limit(_ sample: Float) -> Float {
        let amplified = sample * 1.585
        let magnitude = abs(amplified)
        guard magnitude > 0.70 else { return amplified }
        let excess = magnitude - 0.70
        let limited = 0.70 + 0.20 * excess / (0.20 + excess)
        return amplified < 0 ? -limited : limited
    }
}

/// Keep the unmodified recording private for edits and resuming. Each new
/// source or filter invalidates all older renders, including failed attempts.
struct XauVoiceDraft {
    private(set) var source: XauPickedAttachment
    private(set) var effect: XauVoiceEffect
    private(set) var revision = UUID()
    private var rendered: XauPickedAttachment?

    init(source: XauPickedAttachment, effect: XauVoiceEffect) {
        self.source = source
        self.effect = effect
    }

    var playable: XauPickedAttachment? {
        switch effect {
        case .natural: return source
        case .unavailable: return nil
        default: return rendered
        }
    }

    mutating func select(_ effect: XauVoiceEffect) {
        self.effect = effect
        revision = UUID()
        rendered = nil
    }

    mutating func apply(_ audio: Data, revision: UUID) -> Bool {
        guard revision == self.revision, effect.requiresRendering, !audio.isEmpty, audio != source.data,
              audio.count <= XauPickedAttachment.maxBytes else { return false }
        rendered = XauPickedAttachment(name: source.name, kind: source.kind, data: audio,
                                       preview: nil, duration: source.duration)
        return true
    }
}
