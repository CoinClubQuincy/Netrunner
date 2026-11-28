import Foundation
import Network
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// Opt-in discovery of explicitly advertised Arc gateway services only.
// Advertisement is not identity verification and never supplies a credential or endpoint.
struct StellaArcAdvertisement: Identifiable, Codable, Hashable {
    var id: String { name + "|" + domain }
    let name: String
    let domain: String
}
@MainActor
final class StellaArcDiscovery {
    static let shared = StellaArcDiscovery()
    nonisolated static let enabledKey = "stella.arc.discovery"
    private var browser: NWBrowser?
    private var pending: CheckedContinuation<[StellaArcAdvertisement], Error>?
    private var operation: UUID?
    private var latest: [StellaArcAdvertisement] = []

    func discover() async throws -> [StellaArcAdvertisement] {
        guard !NetRunnerNetworkPolicy.isolated,
              UserDefaults.standard.bool(forKey: Self.enabledKey) else { throw StellaDeviceError.permission }
        guard pending == nil else { throw StellaDeviceError.busy }
        let ident = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            operation = ident
            latest = []
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = false
            let instance = NWBrowser(for: .bonjour(type: "_netrunner-arc._tcp", domain: nil), using: parameters)
            browser = instance
            instance.browseResultsChangedHandler = { [weak self] results, _ in
                let rows = results.compactMap { result -> StellaArcAdvertisement? in
                    guard case let .service(name, type, domain, _) = result.endpoint,
                          type == "_netrunner-arc._tcp" || type == "_netrunner-arc._tcp." else { return nil }
                    return StellaArcAdvertisement(name: String(name.prefix(128)), domain: String(domain.prefix(128)))
                }
                Task { @MainActor in
                    guard let self, self.operation == ident else { return }
                    self.latest = Array(Set(rows).sorted { $0.id < $1.id }.prefix(20))
                }
            }
            instance.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    Task { @MainActor in
                        guard let self, self.operation == ident else { return }
                        self.finish(.failure(StellaDeviceError.unavailable))
                    }
                }
            }
            instance.start(queue: .main)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard operation == ident else { return }
                if NetRunnerNetworkPolicy.isolated || !UserDefaults.standard.bool(forKey: Self.enabledKey) {
                    finish(.failure(StellaDeviceError.cancelled))
                } else {
                    finish(.success(latest))
                }
            }
        }
    }

    func cancel() {
        if pending != nil { finish(.failure(StellaDeviceError.cancelled)) }
    }
    private func finish(_ result: Result<[StellaArcAdvertisement], Error>) {
        let continuation = pending
        pending = nil
        operation = nil
        browser?.cancel()
        browser = nil
        continuation?.resume(with: result)
    }
}

enum StellaDiscoveryTools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-discover-arc-advertisements",
            description: "Find nearby explicitly advertised NetRunner Arc gateway service names after user confirmation. Does not connect or pair.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                #if canImport(UIKit)
                guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: StellaArcDiscovery.enabledKey),
                      await StellaNativeConsent.ask(title: "Discover Arc gateway advertisements?",
                          detail: "Browse the local network for NetRunner Arc gateway advertisements for five seconds. Results are not trusted identities."),
                      !Task.isCancelled else { throw StellaDeviceError.cancelled }
                let rows = try await StellaArcDiscovery.shared.discover()
                try Task.checkCancellation()
                let data = try JSONEncoder().encode(rows)
                return successPayload(result: "Unverified advertised services: " + String(decoding: data, as: UTF8.self) +
                    "\nNo service was contacted or paired. Configure a trusted HTTPS origin independently.", extras: ["untrusted_advertisements": true])
                #else
                throw StellaDeviceError.unavailable
                #endif
            }))
    }
}
struct StellaDiscoverySettings: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(StellaArcDiscovery.enabledKey) private var enabled = false
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @State private var results: [StellaArcAdvertisement] = []
    @State private var message = ""
    @State private var running = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Arc local service discovery").font(.headline)
            Toggle("Allow Arc advertisement browsing", isOn: $enabled).disabled(isolated)
            Text("Only explicitly advertised NetRunner Arc services are listed. A service name does not establish identity. No automatic connection, pairing or credential transfer.").font(.caption)
            Button("Find Arc advertisements") {
                running = true
                Task {
                    do {
                        results = try await StellaArcDiscovery.shared.discover()
                        message = "\(results.count) unverified advertisements found."
                    } catch { message = error.localizedDescription }
                    running = false
                }
            }.disabled(!enabled || isolated || running)
            if running { Button("Cancel discovery") { StellaArcDiscovery.shared.cancel() } }
            ForEach(results) { row in Text(row.name + " · " + row.domain).font(.caption) }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onChange(of: isolated) { _, value in if value { StellaArcDiscovery.shared.cancel(); results = [] } }
        .onChange(of: enabled) { _, value in if !value { StellaArcDiscovery.shared.cancel(); results = [] } }
        .onChange(of: scenePhase) { _, value in if value != .active { StellaArcDiscovery.shared.cancel() } }
        .onDisappear { StellaArcDiscovery.shared.cancel() }
    }
}
