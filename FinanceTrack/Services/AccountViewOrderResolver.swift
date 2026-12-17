import Foundation

/// ACCOUNT VIEW ORDER PHASE — the ONE authoritative place any account-selection surface (Dashboard
/// Recent Activity, Weekly Daily Breakdown) applies Scott's preferred display order
/// (`FavoritesSettings.orderedAccountKeys`). Pure and stateless — never reads/writes SwiftData
/// itself, so every call site stays a simple pass-through with no copy-pasted sort logic.
enum AccountViewOrderResolver {
    /// Sorts `options` so any whose `key(_:)` matches a `preferredKeys` entry come first, in the
    /// order Scott defined; every other option keeps its original relative order and is appended
    /// after. An empty `preferredKeys` (no explicit preference yet) returns `options` completely
    /// unchanged, preserving whatever canonical order that surface already had. A stale
    /// `preferredKeys` entry that matches no current option is simply never looked up — it neither
    /// crashes nor needs separate pruning.
    static func ordered<T>(_ options: [T], preferredKeys: [String], key: (T) -> String) -> [T] {
        guard !preferredKeys.isEmpty else { return options }
        var indexByKey: [String: Int] = [:]
        for (index, preferredKey) in preferredKeys.enumerated() {
            indexByKey[preferredKey] = index
        }
        let indexed: [(sortIndex: Int, element: T)] = options.enumerated().map { offset, element in
            if let preferredIndex = indexByKey[key(element)] {
                return (preferredIndex, element)
            }
            return (preferredKeys.count + offset, element)
        }
        return indexed.sorted { $0.sortIndex < $1.sortIndex }.map { $0.element }
    }
}
