import Foundation
import SwiftUI
import UIKit

// App-to-app interoperability through public URL routes chosen by the owner.
// This is not an inventory of installed apps or permission to inspect their data.
struct StellaAppAction: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let route: String
}
enum StellaAppActions {
    static let key = "stella.app-actions.catalog"
    static let enabledKey = "stella.app-actions.enabled"

    static func list() -> [StellaAppAction] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let rows = try? JSONDecoder().decode([StellaAppAction].self, from: data),
              rows.count <= 50 else { return [] }
        return rows
    }
    static func validate(_ action: StellaAppAction) throws -> URL {
        guard !action.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              action.name.count <= 80, action.route.utf8.count <= 2048,
              !action.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !action.route.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: action.route),
              let scheme = components.scheme?.lowercased(), !scheme.isEmpty,
              components.user == nil, components.password == nil,
              !["file", "data", "javascript", "http", "blob", "about", "netrunner",
                "phoneclaw", "prefs", "app-prefs", "x-apple.systempreferences",
                "shortcuts", "tel", "telprompt", "sms", "mailto", "facetime",
                "facetime-audio"].contains(scheme),
              let url = components.url else { throw StellaDeviceError.invalid }
        if scheme == "https" {
            guard let host = components.host, !host.isEmpty else { throw StellaDeviceError.invalid }
        }
        return url
    }
    @MainActor
    static func save(name: String, route: String) throws {
        guard StellaAppLock.shared.unlocked else { throw StellaDeviceError.permission }
        let item = StellaAppAction(id: UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines), route: route)
        _ = try validate(item)
        var rows = list()
        guard rows.count < 50, !rows.contains(where: { $0.name.caseInsensitiveCompare(item.name) == .orderedSame }) else {
            throw StellaDeviceError.invalid
        }
        rows.append(item)
        UserDefaults.standard.set(try JSONEncoder().encode(rows), forKey: key)
    }
    @MainActor
    static func remove(_ id: UUID) throws {
        guard StellaAppLock.shared.unlocked else { throw StellaDeviceError.permission }
        UserDefaults.standard.set(try JSONEncoder().encode(list().filter { $0.id != id }), forKey: key)
    }
    @MainActor
    static func launch(_ name: String) async throws -> String {
        try await StellaAppLock.requireUnlocked()
        guard UserDefaults.standard.bool(forKey: enabledKey), !NetRunnerNetworkPolicy.isolated,
              let action = list().first(where: { $0.name == name }) else { throw StellaDeviceError.permission }
        let url = try validate(action)
        guard await StellaNativeConsent.ask(title: "Open approved app action?",
                detail: action.name + "\n" + action.route + "\nThe receiving app may perform its own actions or use the network. NetRunner cannot verify those downstream effects."),
              !Task.isCancelled, !NetRunnerNetworkPolicy.isolated,
              UserDefaults.standard.bool(forKey: enabledKey), list().contains(action) else {
            throw StellaDeviceError.cancelled
        }
        try await StellaAppLock.requireUnlocked()
        let opened = await UIApplication.shared.open(url)
        return opened ? successPayload(result: "iOS accepted the approved app route. No downstream action or result has been verified.") :
                        failurePayload(error: "iOS did not open the approved route.")
    }
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-app-actions-list", description: "List owner-configured app-action names, not installed apps or private routes.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                successPayload(result: list().map(\.name).joined(separator: "\n"))
            }))
        registry.register(RegisteredTool(name: "stella-app-action-open", description: "Open an exact owner-configured third-party app route after native confirmation.",
            parameters: "name: exact configured action name", requiredParameters: ["name"], skipFollowUp: true, execute: { args in
                guard args.count == 1, let name = args["name"] as? String else { throw StellaDeviceError.invalid }
                return try await launch(name)
            }))
    }
}
struct StellaAppActionSettings: View {
    @AppStorage(StellaAppActions.enabledKey) private var enabled = false
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @State private var rows: [StellaAppAction] = []
    @State private var name = ""
    @State private var route = ""
    @State private var message = ""
    @State private var removeID: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Approved third-party app actions").font(.headline)
            Toggle("Allow approved app routes", isOn: $enabled).disabled(isolated)
            Text("Add a documented public deep link or HTTPS universal link from an app you use. No credentials or private data in the route. Stella can select its name but cannot change its destination or arguments. iOS does not provide unrestricted access to the receiving app.").font(.caption)
            NRSpokenField("Action name", text: $name)
            NRSpokenField("Documented app route", text: $route, exact: true).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save action") {
                do {
                    try StellaAppActions.save(name: name, route: route)
                    rows = StellaAppActions.list()
                    name = ""; route = ""; message = "Saved."
                } catch { message = error.localizedDescription }
            }
            ForEach(rows) { item in
                HStack {
                    Text(item.name)
                    Spacer()
                    Button("Remove", role: .destructive) { removeID = item.id }
                }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onAppear { rows = StellaAppActions.list() }
        .confirmationDialog("Remove approved app action?", isPresented: Binding(get: { removeID != nil },
            set: { if !$0 { removeID = nil } })) {
                Button("Remove", role: .destructive) {
                    guard let id = removeID else { return }
                    removeID = nil
                    do { try StellaAppActions.remove(id); rows = StellaAppActions.list() }
                    catch { message = error.localizedDescription }
                }
            }
    }
}
