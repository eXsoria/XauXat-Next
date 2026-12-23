import Foundation

enum Command: Int64 { case open = 1, ping, poll, cancel, close }
enum Event: Equatable { case idle, pong(Int64) }
enum Failure: Int64, Error { case invalid = -1, closed = -2, busy = -3, absent = -4, unavailable = -5 }

func call(_ op: Command, _ id: Int64 = 0, _ ticket: Int64 = 0) throws -> Int64 {
    let result = xau_v1(op.rawValue, id, ticket)
    guard result >= 0 else { throw Failure(rawValue: result) ?? .unavailable }
    return result
}

func event(_ id: Int64) throws -> Event {
    let value = try call(.poll, id)
    return value == 0 ? .idle : .pong(value)
}

func closeAndCheck(_ id: Int64) throws {
    _ = try call(.close, id)
    do { _ = try event(id); fatalError("stale handle") }
    catch Failure.closed { }
}

func cycle() throws {
    let id = try call(.open)
    var closed = false
    defer { if !closed { _ = try? call(.close, id) } }
    _ = try call(.ping, id, 11)
    do { _ = try call(.ping, id, 11); fatalError("duplicate") }
    catch Failure.invalid { }
    _ = try call(.cancel, id, 11)
    _ = try call(.ping, id, 12)
    let first = try event(id)
    let last = try event(id)
    precondition(first == .pong(12) && last == .idle)
    try closeAndCheck(id)
    closed = true
}

func stressSessions() async throws {
    // More cycles than the entire process capacity. Four independent
    // clients exercise the native registry and reclaim their slots.
    try await withThrowingTaskGroup(of: Void.self) { tasks in
        for _ in 0..<4 {
            tasks.addTask { for _ in 0..<32 { try cycle() } }
        }
        try await tasks.waitForAll()
    }
}

#if !PROBE_UI
@main struct Probe {
    static func main() async throws {
        try await stressSessions()
        print("swift-session-ok")
    }
}
#endif
