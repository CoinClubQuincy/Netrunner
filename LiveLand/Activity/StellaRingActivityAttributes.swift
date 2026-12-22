import Foundation

#if canImport(ActivityKit)
import ActivityKit

/// Live Activity payload for Stella's ring on the Dynamic Island and the Lock Screen.
///
/// The content is a `StellaRingSnapshot`: a state, one of a fixed set of sentences and two
/// counts. Nothing from a conversation is ever put here, because the Lock Screen shows it
/// without unlocking the phone.
struct StellaRingActivityAttributes: ActivityAttributes {
    typealias ContentState = StellaRingSnapshot

    var startedAt: Date
}
#endif
