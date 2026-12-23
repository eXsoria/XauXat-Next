import Foundation

var voice = VoiceRecordingInteraction()
let stale = voice.begin()!
precondition(voice.release() == .cancel)
voice.reset()
let current = voice.begin()!
precondition(!voice.started(stale, at: 1))
precondition(voice.started(current, at: 1))
precondition(voice.release(touch: .init(beganAt: 0, endedAt: 1.1)) == .cancel)
voice.reset()
let held = voice.begin()!
precondition(voice.started(held, at: 1))
precondition(voice.move(x: -88, y: -76) == .cancel)
voice.reset()
let recording = voice.begin()!
precondition(voice.started(recording, at: 1))
precondition(voice.move(x: 0, y: -76) == .lock)
precondition(voice.phase == .locked && voice.release() == .none)
voice.prepareToFinish()
precondition(!voice.started(recording, at: 2))
voice.finish()
precondition(voice.phase == .preview && !voice.active)
voice.resume()
precondition(voice.phase == .locked && voice.ready)
voice.prepareToFinish()
voice.finishFailed()
precondition(voice.active && voice.ready && voice.phase == .locked)
voice.reset()
let retry = voice.begin()!
precondition(!voice.started(retry, at: .nan))
precondition(voice.started(retry, at: 1))
precondition(voice.release(touch: .init(beganAt: 0, endedAt: 2)) == .finish)
