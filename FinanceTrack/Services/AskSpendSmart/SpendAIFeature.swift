import Foundation

/// The ONE switch for whether SpendAI is reachable. It is a compile-time constant: DEBUG builds (Xcode runs,
/// the simulator, your own device installs) have SpendAI; Release / App Store builds do not show any entry
/// point to it. To ship SpendAI later, change this to `true` for Release — nothing else needs to move.
enum SpendAIFeature {
    #if DEBUG
    static let isEnabled = true
    #else
    static let isEnabled = false
    #endif
}
