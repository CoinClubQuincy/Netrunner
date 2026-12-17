import SwiftUI

// Terminus pillar — native host-management screen.
//
// Manages SSHHostProfile records (the input to the proven NetRunnerTerminus.connect path:
// Citadel transport, Vault-brokered key, fail-closed trust-on-first-use host-key verification).
// CRUD here is real and persisted. Live connect to an external host additionally needs an SSH
// private key sealed in the Vault (NetRunnerVaultStore root custody bridged from
// NetRunnerKeyService / Secure Enclave) and a reachable endpoint — that key-source bridge is an
// auth/key-flow change held for explicit sign-off, and real-host reachability is hardware/endpoint
// acceptance, so the connect action states its preconditions rather than faking a session.

/// Persisted store of SSH host profiles. Codable profiles -> JSON in UserDefaults.
public final class NetRunnerHostStore: ObservableObject {
    @Published public private(set) var hosts: [SSHHostProfile] = []
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "netrunner.terminus.hosts") {
        self.defaults = defaults
        self.key = key
        load()
    }

    private func load() {
        guard let data = defaults.data(forKey: key),
              let list = try? JSONDecoder().decode([SSHHostProfile].self, from: data) else { hosts = []; return }
        hosts = list.sorted { $0.alias < $1.alias }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(hosts) { defaults.set(data, forKey: key) }
    }

    /// Validates (SSHHostProfile.validated) then upserts by id. Throws the profile's typed error.
    @discardableResult
    public func add(_ profile: SSHHostProfile) throws -> SSHHostProfile {
        let v = try profile.validated()
        hosts.removeAll { $0.id == v.id }
        hosts.append(v)
        hosts.sort { $0.alias < $1.alias }
        persist()
        return v
    }

    public func remove(id: String) { hosts.removeAll { $0.id == id }; persist() }
    public func contains(id: String) -> Bool { hosts.contains { $0.id == id } }
}

public struct NetRunnerTerminusScreen: View {
    @StateObject private var store: NetRunnerHostStore
    @State private var adding = false
    @State private var detail: SSHHostProfile?

    public init(store: NetRunnerHostStore = NetRunnerHostStore()) {
        _store = StateObject(wrappedValue: store)
    }

    public var body: some View {
        List {
            if store.hosts.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("No hosts yet", systemImage: "terminal")
                            .font(.headline).foregroundStyle(Theme.textPrimary)
                        Text("Add an SSH host to connect through Terminus.")
                            .font(.footnote).foregroundStyle(Theme.textSecondary)
                    }
                    .accessibilityIdentifier("terminus.empty")
                }
            } else {
                Section("Hosts") {
                    ForEach(store.hosts, id: \.id) { host in
                        Button { detail = host } label: { hostRow(host) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("terminus.host.\(host.id)")
                    }
                    .onDelete { offsets in
                        offsets.map { store.hosts[$0].id }.forEach(store.remove)
                    }
                }
            }
            Section {
                Text("Host-key verification is trust-on-first-use and fail-closed: a changed key is a hard reject. The private key is brokered through the Vault and never leaves it.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
            }
        }
        .navigationTitle("Terminus")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityIdentifier("terminus.add")
            }
        }
        .sheet(isPresented: $adding) { AddHostSheet(store: store) }
        .sheet(item: $detail) { host in HostDetailSheet(host: host) }
        .accessibilityIdentifier("terminus.screen")
    }

    private func hostRow(_ host: SSHHostProfile) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(host.alias).foregroundStyle(Theme.textPrimary)
                Text("\(host.username)@\(host.hostname):\(host.port)")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Text(host.compartment.rawValue).font(.caption2).foregroundStyle(Theme.textSecondary)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.textSecondary)
        }
    }
}

// SSHHostProfile is not Identifiable upstream; make it presentable in a .sheet(item:) here.
extension SSHHostProfile: Identifiable {}

private struct AddHostSheet: View {
    @ObservedObject var store: NetRunnerHostStore
    @Environment(\.dismiss) private var dismiss

    @State private var alias = ""
    @State private var hostname = ""
    @State private var port = "22"
    @State private var username = ""
    @State private var vaultRef = ""
    @State private var compartment: VaultCompartment = .personal
    @State private var formError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Host") {
                    TextField("Alias", text: $alias).accessibilityIdentifier("terminus.field.alias")
                    TextField("Hostname", text: $hostname)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("terminus.field.hostname")
                    TextField("Port", text: $port).keyboardType(.numberPad)
                        .accessibilityIdentifier("terminus.field.port")
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("terminus.field.username")
                }
                Section("Credential") {
                    TextField("Vault key reference", text: $vaultRef)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("terminus.field.ref")
                    Picker("Compartment", selection: $compartment) {
                        ForEach(VaultCompartment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Text("The reference names a key in the Vault; the key itself is never stored here.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                if let formError {
                    Section { Text(formError).foregroundStyle(Theme.warning).font(.footnote) }
                }
            }
            .navigationTitle("Add host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { save() }.accessibilityIdentifier("terminus.save")
                }
            }
        }
    }

    private func save() {
        let p = Int(port) ?? -1
        let ref = vaultRef.isEmpty ? "ssh-\(alias.lowercased())" : vaultRef
        let profile = SSHHostProfile(
            id: UUID().uuidString, alias: alias, hostname: hostname, port: p,
            username: username, auth: .vaultKey(ref: ref), compartment: compartment)
        do { try store.add(profile); dismiss() }
        catch let e as SSHHostProfile.ProfileError { formError = message(for: e) }
        catch { formError = "Could not save this host." }
    }

    private func message(for e: SSHHostProfile.ProfileError) -> String {
        switch e {
        case .emptyField(let f): return "\(f.capitalized) is required."
        case .portOutOfRange: return "Port must be between 1 and 65535."
        case .selfJump: return "A host cannot jump through itself."
        }
    }
}

private struct TerminalHandle: Identifiable { let id: String }

private struct PendingHostKey: Identifiable {
    let id = UUID()
    let fingerprint: String
}

private struct HostDetailSheet: View {
    let host: SSHHostProfile
    @Environment(\.dismiss) private var dismiss

    @StateObject private var knownHosts = NetRunnerKnownHostsStore()
    @State private var connecting = false
    @State private var session: TerminalHandle?
    @State private var connectError: String?
    @State private var pendingFirstUse: PendingHostKey?

    var body: some View {
        NavigationStack {
            List {
                Section("Target") {
                    LabeledContent("Alias", value: host.alias)
                    LabeledContent("Host", value: "\(host.hostname):\(host.port)")
                    LabeledContent("User", value: host.username)
                    LabeledContent("Compartment", value: host.compartment.rawValue)
                    if case .vaultKey(let ref) = host.auth { LabeledContent("Vault key", value: ref) }
                }
                Section("Connect") {
                    Button { connect() } label: {
                        HStack {
                            Label("Connect", systemImage: "bolt.horizontal")
                            if connecting { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(connecting)
                    .accessibilityIdentifier("terminus.connect")
                    if let connectError {
                        Text(connectError).font(.caption).foregroundStyle(Theme.warning)
                            .accessibilityIdentifier("terminus.connect.error")
                    }
                    if let fp = knownHosts.fingerprint(host: host.hostname, port: host.port) {
                        LabeledContent("Pinned host key", value: fp).font(.caption)
                    }
                    Text("Opens an SSH session through the Secure-Enclave-rooted Vault bridge. The key is brokered and never exposed. The host key is pinned on first connect only after you confirm its fingerprint, and a later change is refused as a possible interception — never silently re-trusted.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            .navigationTitle(host.alias)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .alert("Unknown host key", isPresented: Binding(
                get: { pendingFirstUse != nil },
                set: { if !$0 { pendingFirstUse = nil } })) {
                Button("Trust and connect") {
                    if let fp = pendingFirstUse?.fingerprint {
                        _ = knownHosts.confirmFirstUse(host: host.hostname, port: host.port, fingerprint: fp)
                    }
                    pendingFirstUse = nil
                    connect()
                }
                .accessibilityIdentifier("terminus.trustHostKey")
                Button("Cancel", role: .cancel) { pendingFirstUse = nil }
            } message: {
                Text("\(host.hostname):\(host.port) presented a host key that is not yet pinned:\n\n\(pendingFirstUse?.fingerprint ?? "")\n\nConfirm this fingerprint matches the server before trusting it. It will be pinned for future connects.")
            }
            .fullScreenCover(item: $session) { handle in
                NavigationStack {
                    NetRunnerTerminusSessionView(handle: handle.id, title: host.alias)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Disconnect") { disconnect(handle.id) }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button { connect() } label: { Image(systemName: "arrow.clockwise") }
                                    .disabled(connecting)
                                    .accessibilityIdentifier("terminus.reconnect")
                            }
                        }
                }
            }
        }
    }

    private func connect() {
        connecting = true
        connectError = nil
        let profile = host
        // Verify against the PERSISTED pins, fail-closed: an unpinned host is refused here and
        // surfaced for explicit owner confirmation (TOFU), never auto-trusted; a changed key is a
        // hard mismatch. The private key flows source -> broker -> operator -> Citadel only and is
        // never returned here.
        let pinned = knownHosts.store
        DispatchQueue.global().async {
            do {
                let handle = try NetRunnerVaultCustody.shared.connect(
                    profile: profile,
                    knownHosts: pinned,
                    firstUse: .reject,
                    reason: "Unlock the Vault to connect to \(profile.alias)")
                DispatchQueue.main.async {
                    connecting = false
                    session = TerminalHandle(id: handle)
                }
            } catch let NetRunnerSSHError.unknownHostKey(fingerprint) {
                DispatchQueue.main.async {
                    connecting = false
                    pendingFirstUse = PendingHostKey(fingerprint: fingerprint)
                }
            } catch let NetRunnerSSHError.hostKeyMismatch(expected, presented) {
                DispatchQueue.main.async {
                    connecting = false
                    connectError = "Host key CHANGED — refusing to connect (possible interception). Pinned \(expected); presented \(presented). If the server legitimately rekeyed, remove the pin deliberately."
                }
            } catch {
                DispatchQueue.main.async {
                    connecting = false
                    connectError = "Could not connect: \(error)"
                }
            }
        }
    }

    private func disconnect(_ handle: String) {
        session = nil
        Task { await NetRunnerSSHSessionRegistry.shared.close(handle) }
    }
}
