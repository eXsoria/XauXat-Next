import Foundation

/// One confirmed item is removed before the first irreversible operation.
/// A durable or ambiguous result can never put the item back in the inbox.
enum XauShareCommit: Error, Equatable {
    case pending, restored, unavailable, uncertain

    static func send<Item: Equatable>(_ reviewed: Item, consume: () throws -> Item,
                                      submit: () throws -> Void, restore: (Item) throws -> Void,
                                      finish: () -> Void) throws {
        let item: Item
        do { item = try consume() }
        catch { throw Self.pending }
        defer { finish() }
        guard item == reviewed else { throw Self.unavailable }
        do { try submit() }
        catch {
            switch error as? PairedFailure {
            case .invalid, .full, .refused, .network, .blocked: break
            default:
                guard error is CancellationError else { throw Self.uncertain }
            }
            do { try restore(item) }
            catch { throw Self.unavailable }
            throw Self.restored
        }
    }
}
