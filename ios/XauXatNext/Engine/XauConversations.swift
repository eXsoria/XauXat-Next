import Combine
import Foundation
import UIKit

// The Rust ABI admits eight live clients, one per folder. Discover only this
// profile's known accounts. Missing slots stay dormant until "+"/QR is tapped.
enum XauContactSlots {
    static let count = 8

    static func slot(profile: UUID, position: Int) -> LocalThreadSlot {
        precondition((0..<count).contains(position))
        // Preserve the profile-scoped address from the first single-chat build.
        let suffix = position == 0 ? "" : ".\(position)"
        return LocalThreadSlot(account: "profile-\(profile.uuidString)\(suffix)", paired: true)
    }
}

@MainActor
final class XauConversations: ObservableObject {
    let access: PairedAccess?
    @Published private(set) var sessions: [PairedConversation] = []
    @Published private(set) var restoring = true
    private var activeProfile: UUID?
    private var epoch = UUID()
    private var observations = Set<AnyCancellable>()

    init(access: PairedAccess? = PairedAccess.bundled()) {
        self.access = access
    }

    var connected: Bool { sessions.contains { $0.connected } }

    func lock() {
        epoch = UUID()
        observations.removeAll()
        sessions.forEach { $0.closeSheet() }
        sessions = []
        activeProfile = nil
        restoring = true
    }

    private func ready(_ profile: XauProfile) -> Bool {
        guard profile.name != nil, profile.slotID != nil, !Task.isCancelled,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return false }
        return access.map { profile.isApproved($0) } ?? true
    }

    func activate(_ profile: XauProfile) async {
        guard ready(profile), let id = profile.slotID else { return }
        if activeProfile != id {
            lock()
            activeProfile = id
            sessions = (0..<XauContactSlots.count).map { index in
                let session = PairedConversation(access: access)
                session.bind(to: id, position: index)
                observe(session)
                return session
            }
        }
        let current = UUID()
        epoch = current
        restoring = true
        // Serial opening avoids simultaneous large history buffers at unlock.
        if access != nil {
            for (position, session) in sessions.enumerated() {
                guard current == epoch, ready(profile) else { return }
                if session.stage == .permission {
                    await session.restore(required: position == 0)
                } else if session.stage == .locked {
                    await session.reopen()
                }
            }
        }
        guard current == epoch, ready(profile) else { return }
        restoring = false
    }

    // Only an empty, opened slot or one known to be unused can be reserved.
    // Failures and missing histories must remain visible for explicit recovery.
    func available() -> PairedConversation? {
        guard !restoring else { return nil }
        return sessions.first { $0.stage == .ready && $0.snapshot == nil && !$0.busy }
            ?? sessions.first { $0.stage == .permission }
    }

    func prepare(_ session: PairedConversation, profile: XauProfile) async {
        guard ready(profile), profile.slotID == activeProfile, access != nil,
              sessions.contains(where: { $0 === session }), session.stage == .permission else { return }
        await session.restore(required: true)
    }

    private func observe(_ session: PairedConversation) {
        // Draft text updates belong to the composer, not the entire tab view.
        session.$snapshot.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
        session.$stage.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
        session.$connected.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
    }
}
