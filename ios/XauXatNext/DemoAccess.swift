// UI de demonstração. Usa apenas valores fictícios e descarta tudo ao fechar.
// Percursos do XauXat 141caa446, LocalAuth/ConversationAccess.swift.
// Estas regras não são um mecanismo de autenticação ou armazenamento de produção.
import Foundation

struct DemoAccess {
    enum Scope: Hashable {
        case app, archive, thread(String), decoy, duress
    }

    private var examples: [Scope: String] = [:]
    private var failures: [Scope: Int] = [:]
    private var blockedUntil: [Scope: TimeInterval] = [:]
    private(set) var linkedArchive = false
    private(set) var appPINVersion = UUID()
    private var approvedRequest: UUID?

    // O estado da aplicação pertence à sessão. Uma autorização pendente nunca
    // passa para outra caixa, mesmo quando os identificadores coincidem.
    mutating func adoptAppLock(from source: DemoAccess) {
        for scope in [Scope.app, .decoy, .duress] {
            examples[scope] = source.examples[scope]
            failures[scope] = source.failures[scope]
            blockedUntil[scope] = source.blockedUntil[scope]
        }
        appPINVersion = source.appPINVersion
        approvedRequest = nil
    }

    // Only the application's lock screen can choose an environment.
    func forAlternateProfile() -> DemoAccess {
        var access = DemoAccess()
        access.examples[.app] = examples[.decoy]
        access.appPINVersion = appPINVersion
        return access
    }

    mutating func promoteAlternate() -> Bool {
        guard let pin = examples[.duress], let alternate = examples[.decoy] else { return false }
        self = DemoAccess()
        examples[.app] = pin
        examples[.decoy] = alternate
        return true
    }

    mutating func consumeApproval(for request: UUID) -> Bool {
        guard request == approvedRequest else { return false }
        approvedRequest = nil
        return true
    }

    private mutating func invalidateAppApproval() {
        appPINVersion = UUID()
        approvedRequest = nil
    }

    func has(_ scope: Scope) -> Bool { examples[key(scope)] != nil }

    private func key(_ scope: Scope) -> Scope {
        scope == .archive && linkedArchive ? .app : scope
    }

    static func valid(_ value: String) -> Bool {
        value.utf8.count == 6 && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    mutating func set(_ value: String, for scope: Scope) -> Bool {
        if scope == .duress && !has(.decoy) { return false }
        if scope == .decoy && !has(.app) { return false }
        guard Self.valid(value), !examples.contains(where: { $0.key != scope && $0.value == value }) else {
            return false
        }
        if scope == .archive { linkedArchive = false }
        examples[scope] = value
        if scope == .app { invalidateAppApproval() }
        reset(scope)
        return true
    }

    // A staged PIN cannot overwrite a more recent profile or reset unrelated failures.
    mutating func commitNewVaultPIN(_ id: String, from staged: DemoAccess) -> Bool {
        let scope = Scope.thread(id)
        guard !has(scope), let value = staged.examples[scope] else { return false }
        return set(value, for: scope)
    }

    mutating func linkArchive() {
        guard has(.app) else { return }
        remove(.archive)
        linkedArchive = true
    }

    mutating func remove(_ scope: Scope) {
        if scope == .app && linkedArchive { return }
        if scope == .archive { linkedArchive = false }
        examples.removeValue(forKey: scope)
        if scope == .app { invalidateAppApproval() }
        reset(scope)
    }

    private mutating func reset(_ scope: Scope) {
        failures.removeValue(forKey: scope)
        blockedUntil.removeValue(forKey: scope)
    }

    enum Result: Equatable { case ok, retry(Int), suspended, decoy, duress }

    mutating func check(_ input: String, for scope: Scope, atLockScreen: Bool = false,
                        now: TimeInterval = ProcessInfo.processInfo.systemUptime, approving request: UUID? = nil) -> Result {
        let target = key(scope)
        approvedRequest = nil
        if let until = blockedUntil[target] {
            guard now >= until else { return .suspended }
            reset(target)
        }
        if Self.valid(input) {
            if examples[target] == input {
                if scope == .app && !atLockScreen { approvedRequest = request }
                reset(target)
                return .ok
            }
            if scope == .app && atLockScreen {
                if examples[.decoy] == input { reset(target); return .decoy }
                if examples[.duress] == input { return .duress }
            }
        }
        failures[target, default: 0] += 1
        let remaining = 3 - failures[target, default: 0]
        if remaining > 0 { return .retry(remaining) }
        blockedUntil[target] = now + 3600
        return .suspended
    }
}
