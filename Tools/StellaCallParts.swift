import Foundation

// Tappable parts that can appear during a call. An approval part never
// completes from a voice turn. The host must supply a face or watch confirmation.

enum CallPartKind: String, Equatable, Sendable {
    case approval
    case session
    case reading
    case dashboard
}

enum CallConfirm: String, Equatable, Sendable {
    case voice
    case face
    case watch
}

struct CallPart: Equatable, Sendable {
    var id: String
    var kind: CallPartKind
    var title: String
}

enum CallPartResult: Equatable, Sendable {
    case shown
    case approved
    case refused
}

enum StellaCallParts {
    static func tap(_ part: CallPart, confirm: CallConfirm?) -> CallPartResult {
        guard part.kind == .approval else { return .shown }
        switch confirm {
        case .face, .watch:
            return .approved
        case .voice, .none:
            return .refused
        }
    }
}
