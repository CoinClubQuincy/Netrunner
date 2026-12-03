import Foundation

#if os(iOS)
// Expose the existing registry to the same directory without copying every tool
// definition into Stella's prompt. This does not bypass existing tool permissions.
struct StellaNativeRegistrySource: StellaCapabilitySource {
    let connection: StellaConnection
    func page(cursor: String?) async throws -> StellaCapabilityPage {
        guard cursor == nil else { throw StellaContinuityError.invalid }
        return try await MainActor.run {
            let registry = ToolRegistry.shared
            let tools = try registry.allToolNames.compactMap { name -> StellaCapability? in
                guard let tool = registry.find(name: name) else { return nil }
                // The legacy registry exposes prose parameters, not a JSON schema.
                // Keep this explicitly marked rather than fabricating a typed contract.
                let schema = try JSONSerialization.data(withJSONObject: ["type": "object", "description": tool.parameters, "x-netrunner-legacy-parameters": true], options: [.sortedKeys])
                return .init(connection: connection, name: name, description: tool.description,
                             schemaJSON: String(decoding: schema, as: UTF8.self))
            }
            return .init(tools: tools, nextCursor: nil)
        }
    }
}
#endif
