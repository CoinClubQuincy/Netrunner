import Foundation

// Hang up, ring back, and turn a missed call into a notice that opens the
// matching text chat. Stella keeps asking until the item is done, taken with
// a time, or dropped by a director. She rings only when she cannot finish it
// herself or needs a direction.

enum CallNeedState: String, Equatable, Sendable {
    case open
    case done
    case taken
    case dropped
}

struct CallNotice: Equatable, Sendable {
    var chatID: String
    var text: String
}

struct StellaCallLifecycle: Equatable, Sendable {
    private(set) var ringing = false
    private(set) var missed: CallNotice?
    private(set) var state: CallNeedState = .open

    mutating func hangUp() {
        ringing = false
    }

    mutating func ringBack(canFinishAlone: Bool, needsDirection: Bool, chatID: String, text: String) {
        guard state == .open else { ringing = false; return }
        guard !canFinishAlone || needsDirection else { ringing = false; return }
        ringing = true
        missed = CallNotice(chatID: chatID, text: text)
    }

    mutating func miss() -> CallNotice? {
        guard ringing else { return nil }
        ringing = false
        return missed
    }

    mutating func mark(_ next: CallNeedState) {
        state = next
        if next != .open { ringing = false }
    }

    var shouldKeepAsking: Bool { state == .open }
}
