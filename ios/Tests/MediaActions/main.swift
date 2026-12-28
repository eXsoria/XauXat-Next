import Foundation

// A short tap can offer hands-free recording, but must never send a clip.
var gesture = VoiceRecordingInteraction()
let id = gesture.begin()!
precondition(gesture.started(id, at: 10))
let tap = VoiceRecordingTouchTiming(beganAt: 10, endedAt: 10.1)
precondition(tap.isTap && gesture.release(touch: tap) == .cancel)
precondition(!VoiceRecordingTouchTiming(beganAt: 11, endedAt: 10).isTap)
precondition(!VoiceRecordingTouchTiming(beganAt: 0, endedAt: .nan).isTap)
let hold = VoiceRecordingTouchTiming(beganAt: 10, endedAt: 11)
precondition(!hold.isTap && gesture.release(touch: hold) == .finish)
gesture.reset()
precondition(!gesture.started(id, at: 12))
let locked = gesture.begin(locked: true)!
precondition(gesture.started(locked, at: 12))
precondition(gesture.release(touch: hold) == .none && gesture.phase == .locked)

let name = "sticker_\(UUID().uuidString).png"
precondition(XauXatExpression.sticker(name: name, kind: "image", caption: "", available: true))
precondition(XauXatExpression.sticker(name: name, kind: "image", caption: name, available: true))
precondition(!XauXatExpression.sticker(name: name, kind: "image", caption: "", available: false))
let digest = Data(repeating: 3, count: 32)
let sticker = XauXatExpression(id: UUID(), kind: .sticker, title: "Teste", builtin: false,
                               duration: 0, stickerDigest: digest)
let sound = XauXatExpression(id: UUID(), kind: .sound, title: "Som", builtin: false,
                             duration: 1, favorite: true)
let items = XauXatExpression.favorite(digest, among: [sticker, sound])!
precondition(XauXatExpression.favorite(digest, among: items) == items)
precondition(XauXatExpression.visible(items, kind: .sticker, pack: "favorites", query: "").map(\.id) == [sticker.id])
precondition(XauXatExpression.visible(items, kind: .sound, pack: "favorites", query: "") == [sound])
