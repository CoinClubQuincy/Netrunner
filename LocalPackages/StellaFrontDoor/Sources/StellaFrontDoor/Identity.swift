import Foundation

/// A person who uses Netrunner. Never a default "the owner".
public struct PersonID: Hashable, Codable, Sendable {
    public let raw: String

    public init(_ raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 128,
              trimmed.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-")).contains($0) })
        else { throw FrontDoorError.invalid }
        self.raw = trimmed
    }
}

/// What ARC says this person may see, ask, approve and spend. Netrunner does not invent a role.
public struct Role: Equatable, Codable, Sendable {
    public var name: String
    public var maySee: Set<String>
    public var mayAsk: Set<String>
    public var mayApprove: Set<String>
    public var maySpend: Bool

    public init(name: String, maySee: Set<String>, mayAsk: Set<String>, mayApprove: Set<String>, maySpend: Bool) {
        self.name = name
        self.maySee = maySee
        self.mayAsk = mayAsk
        self.mayApprove = mayApprove
        self.maySpend = maySpend
    }
}

/// One ARC address. A local server, a cloud, or several machines look the same.
/// No machine name, folder path or vendor name belongs here.
public struct ArcAddress: Equatable, Sendable {
    public let url: URL

    public init(_ string: String) throws {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/"
        else { throw FrontDoorError.invalidAddress }
        parts.path = ""
        guard let url = parts.url else { throw FrontDoorError.invalidAddress }
        self.url = url
    }
}

public enum FrontDoorError: Error, Equatable {
    case invalid
    case invalidAddress
    case unknownPerson
    case forbidden
    case unreachable
    case paidReasoningForbidden
    case unknownWorker
}
