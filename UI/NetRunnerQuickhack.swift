import Foundation
import SwiftUI
import Network
import CoreBluetooth
import CoreNFC

// MARK: - Quickhack (optional, off by default)
//
// A plain list of tools. Controls appear only inside a tool.
// Every run needs an explicit scope confirmation, writes a local receipt, and
// is cancelled by Stop all. Tools that need ARC or external radios say so and
// do nothing else. Nothing here transmits, writes tags or connects to devices.

enum NRHardware {
    static var nfcAvailable: Bool { NFCNDEFReaderSession.readingAvailable }
}

struct NRReceipt: Codable, Identifiable {
    var id = UUID()
    let date: Date
    let tool: String
    let scope: String
    let result: String
}

@MainActor
final class NRQuickhackLog: ObservableObject {
    static let shared = NRQuickhackLog()
    @Published private(set) var receipts: [NRReceipt] = []

    private var url: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerQuickhack.json")
    }

    init() {
        if let url, let data = try? Data(contentsOf: url),
           let r = try? JSONDecoder().decode([NRReceipt].self, from: data) { receipts = r }
    }

    func add(_ tool: String, scope: String, result: String) {
        receipts.insert(NRReceipt(date: Date(), tool: tool, scope: scope, result: result), at: 0)
        receipts = Array(receipts.prefix(200))
        if let url, let data = try? JSONEncoder().encode(receipts) {
            try? data.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }
}

// MARK: Network discovery (Bonjour, passive)

@MainActor
final class NRBonjourScanner: ObservableObject {
    struct Found: Identifiable, Hashable { let id: String; let name: String; let type: String }
    @Published private(set) var found: [Found] = []
    @Published private(set) var running = false
    private var browsers: [NWBrowser] = []

    static let types: [String] = ["_http._tcp", "_https._tcp", "_ssh._tcp", "_sftp-ssh._tcp", "_smb._tcp",
                                  "_afpovertcp._tcp", "_ipp._tcp", "_printer._tcp", "_airplay._tcp", "_raop._tcp",
                                  "_hap._tcp", "_googlecast._tcp", "_companion-link._tcp", "_workstation._tcp",
                                  "_device-info._tcp", "_netrunner-arc._tcp"]

    func start() {
        stop()
        found = []
        running = true
        for t in Self.types {
            let b = NWBrowser(for: .bonjour(type: t, domain: "local."), using: .tcp)
            b.browseResultsChangedHandler = { [weak self] results, _ in
                let items = results.compactMap { r -> Found? in
                    if case let .service(name, type, _, _) = r.endpoint { return Found(id: name + type, name: name, type: type) }
                    return nil
                }
                Task { @MainActor in
                    guard let self else { return }
                    var set = Set(self.found)
                    items.forEach { set.insert($0) }
                    self.found = set.sorted { $0.name < $1.name }
                }
            }
            b.start(queue: .main)
            browsers.append(b)
        }
    }

    func stop() {
        browsers.forEach { $0.cancel() }
        browsers = []
        running = false
    }
}

// MARK: Bluetooth (BLE advertisements, passive)

@MainActor
final class NRBLEScanner: NSObject, ObservableObject, CBCentralManagerDelegate {
    struct Found: Identifiable { let id: UUID; var name: String; var rssi: Int }
    @Published private(set) var found: [UUID: Found] = [:]
    @Published private(set) var running = false
    @Published private(set) var stateText = ""
    private var manager: CBCentralManager?

    func start() {
        found = [:]
        running = true
        if let m = manager, m.state == .poweredOn { m.scanForPeripherals(withServices: nil); return }
        manager = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func stop() {
        manager?.stopScan()
        running = false
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            switch state {
            case .poweredOn:
                stateText = ""
                if running { central.scanForPeripherals(withServices: nil) }
            case .unauthorized: stateText = "Bluetooth permission is off for NetRunner."; running = false
            case .poweredOff: stateText = "Bluetooth is turned off."; running = false
            case .unsupported: stateText = "Bluetooth LE isn't supported."; running = false
            default: break
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "Unnamed"
        let rssi = RSSI.intValue
        Task { @MainActor in
            guard running, found.count < 200 || found[id] != nil else { return }
            found[id] = Found(id: id, name: String(name.prefix(60)), rssi: rssi)
        }
    }
}

// MARK: NFC (read only)

@MainActor
final class NRNFCReader: NSObject, ObservableObject, NFCNDEFReaderSessionDelegate {
    @Published private(set) var records: [String] = []
    @Published private(set) var message = ""
    private var session: NFCNDEFReaderSession?

    func start() {
        guard NFCNDEFReaderSession.readingAvailable else { message = "NFC reading isn't available on this iPhone."; return }
        records = []
        message = ""
        session = NFCNDEFReaderSession(delegate: self, queue: .main, invalidateAfterFirstRead: true)
        session?.alertMessage = "Hold the top of your iPhone near your tag."
        session?.begin()
    }

    func stop() { session?.invalidate(); session = nil }

    nonisolated func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        let code = (error as? NFCReaderError)?.code
        Task { @MainActor in
            if code != .readerSessionInvalidationErrorFirstNDEFTagRead && code != .readerSessionInvalidationErrorUserCanceled {
                message = error.localizedDescription
            }
            self.session = nil
        }
    }

    nonisolated func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        var out: [String] = []
        for m in messages {
            for r in m.records {
                let type = String(data: r.type, encoding: .utf8) ?? "?"
                if let url = r.wellKnownTypeURIPayload() { out.append("URI  \(url.absoluteString)") }
                else {
                    let (text, _) = r.wellKnownTypeTextPayload()
                    if let text { out.append("Text  \(text)") }
                    else { out.append("\(type)  \(r.payload.count) bytes") }
                }
            }
        }
        Task { @MainActor in
            records = out.isEmpty ? ["Tag has no NDEF records."] : out
            NRQuickhackLog.shared.add("NFC read", scope: "Tag held to this iPhone", result: "\(out.count) record(s)")
        }
    }
}

// MARK: - Screen

/// The Quickhack tools in use and where the owner is in them. Owned by NetRunnerRoot, above the
/// compact/expanded switch: Quickhacks are a full-screen cover when folded and a workspace beside
/// Stella when unfolded, and a running scan or the open tool must survive that change. Closing
/// Quickhacks (Close, a tab switch, activating a Quickhack) still stops every tool and clears the
/// scope confirmations, and so does leaving the unlocked app (NetRunnerRoot.onDisappear).
@MainActor
final class NRQuickhackTools: ObservableObject {
    let bonjour = NRBonjourScanner()
    let ble = NRBLEScanner()
    let nfc = NRNFCReader()
    /// Where the owner is: the open tool (stack path) or, in the expanded workspace, the
    /// Quickhack shown beside the library (workflow + revision history). One value, so a tool and
    /// a selected Quickhack are never open at once (NRQuickhackSelection, unit tested).
    @Published var selection = NRQuickhackSelection<StellaQuickhack, NRQuickhackTool>()
    var path: [NRQuickhackTool] { selection.path }
    var selectedQuickhack: StellaQuickhack? { selection.selected }
    @Published var networkScopeConfirmed = false
    @Published var bleScopeConfirmed = false

    func stopAll() {
        let wasRunning = bonjour.running || ble.running
        bonjour.stop(); ble.stop(); nfc.stop()
        if wasRunning { NRQuickhackLog.shared.add("Stop all", scope: "All tools", result: "Stopped") }
    }

    /// Quickhacks closed: stop every tool and forget the scope confirmations and the open tool,
    /// so the next opening starts unconfirmed, exactly as a fresh screen did before.
    func closeAll() {
        stopAll()
        networkScopeConfirmed = false
        bleScopeConfirmed = false
        selection.close()
    }
}

enum NRQuickhackTool: String, Hashable, CaseIterable {
    case library, network, bluetooth, nfc, radio, infrastructure, securityLab, cloud, activity
}

struct NRQuickhackView: View {
    @ObservedObject private var tools: NRQuickhackTools
    @ObservedObject private var bonjour: NRBonjourScanner
    @ObservedObject private var ble: NRBLEScanner
    @ObservedObject private var nfc: NRNFCReader
    @ObservedObject private var log = NRQuickhackLog.shared
    /// Tool list beside the open tool (expanded workspace) instead of a navigation stack.
    private let split: Bool
    private let close: () -> Void

    init(tools: NRQuickhackTools, split: Bool = false, close: @escaping () -> Void) {
        _tools = ObservedObject(wrappedValue: tools)
        _bonjour = ObservedObject(wrappedValue: tools.bonjour)
        _ble = ObservedObject(wrappedValue: tools.ble)
        _nfc = ObservedObject(wrappedValue: tools.nfc)
        self.split = split
        self.close = close
    }

    var body: some View {
        Group {
            if split {
                HStack(spacing: 0) {
                    NavigationStack { toolList }
                        .frame(width: 340)
                    Rectangle().fill(Theme.border).frame(width: 1)
                    if let quickhack = tools.selectedQuickhack {
                        selectedWorkflow(quickhack)
                            .frame(maxWidth: .infinity)
                    } else {
                    NavigationStack {
                        if let tool = tools.path.last {
                            destination(tool)
                        } else {
                            ContentUnavailableView("Choose a tool", systemImage: "hexagon",
                                                   description: Text("Pick a Quickhack or a tool on the left."))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Theme.bg)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    }
                }
            } else {
                NavigationStack(path: $tools.selection.path) {
                    toolList.navigationDestination(for: NRQuickhackTool.self) { destination($0) }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var toolList: some View {
        List {
            Section {
                // One row with several elements (tiles + Create tile), so each tile keeps its
                // own accessibility frame (4.14).
                NRQuickhackHexLibrary(onActivate: activate, onPrompt: prompt,
                                      onSelect: split ? { q in tools.selection.select(q) } : nil,
                                      selectedID: split ? tools.selectedQuickhack?.id : nil)
                .listRowBackground(Color.clear)
                link(.library) { Text("Edit, history and export") }
            } header: { Text("Your Quickhacks") }
            Section {
                link(.network) { toolRow("Network", "Find services on your network", bonjour.running ? "Running" : nil) }
                link(.bluetooth) { toolRow("Bluetooth", "Nearby Bluetooth LE devices", ble.running ? "Running" : nil) }
                link(.nfc) { toolRow("NFC", "Read a tag", NRHardware.nfcAvailable ? nil : "Unavailable") }
            } header: { Text("On this iPhone") }
            Section {
                link(.radio) { toolRow("Radio accessories", "Sub-GHz, IR, 125 kHz RFID", "None paired") }
                link(.infrastructure) { toolRow("Infrastructure", "SSH and host administration", "Needs ARC") }
                link(.securityLab) { toolRow("Security lab", "Controlled assessments", "Needs ARC") }
                link(.cloud) { toolRow("Cloud", "IAM and exposure audits", "Needs ARC") }
            } header: { Text("Needs hardware or ARC") }
            Section {
                link(.activity) { toolRow("Activity", "Every action, with time and scope", "\(log.receipts.count)") }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Quickhacks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("Close") { tools.closeAll(); close() } }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Stop all", role: .destructive) { tools.stopAll() }.tint(Theme.accent)
            }
        }
    }

    /// Activation loads the Quickhack into Stella and runs nothing (N07; NRQuickhackActivation,
    /// unit tested). Running needs the owner's confirmation in Stella.
    private func activate(_ q: StellaQuickhack) {
        for effect in NRQuickhackActivation.effects(name: q.name) {
            switch effect {
            case .closeTools:
                tools.closeAll()
                close()
            case .showStella:
                NotificationCenter.default.post(name: .nrSelectMode, object: NRMode.stella)
            case .loadIntoStella(let name):
                // Stella's conversation view lives for the whole session, so it receives
                // this immediately; no timing delay (nav defect 8).
                NotificationCenter.default.post(name: .nrActivateQuickhack, object: nil, userInfo: ["name": name])
            }
        }
    }

    /// Create / Edit: Stella with a spoken request, no form (4.13).
    private func prompt(_ text: String) {
        tools.closeAll()
        close()
        NRStellaPrompt.open(text)
    }

    /// Expanded: the selected Quickhack's workflow (what it does, Activate, Edit) above its
    /// revision history, beside the library.
    private func selectedWorkflow(_ q: StellaQuickhack) -> some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                NRQuickhackInspectSheet(quickhack: q, onActivate: { activate(q) }, onEdit: { prompt(NRStellaPrompt.edit(q)) })
                    .frame(height: geo.size.height * 0.56)
                    .id(q.id)
                HStack {
                    Text("REVISION HISTORY").font(Theme.mono(11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 16).frame(height: 32)
                .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
                NavigationStack {
                    StellaQuickhackHistory(quickhack: q, embedded: true)
                        .scrollContentBackground(.hidden)
                        .background(Theme.bg)
                        .toolbar(.hidden, for: .navigationBar)
                }
                .id("history-" + q.id.uuidString)
            }
        }
        .accessibilityIdentifier("quickhack.selectedWorkflow")
    }

    /// A tool row: a navigation link when stacked, a selection button beside the detail when split.
    @ViewBuilder
    private func link<Label: View>(_ tool: NRQuickhackTool, @ViewBuilder label: () -> Label) -> some View {
        if split {
            let selected = tools.selectedQuickhack == nil && tools.path.last == tool
            Button { tools.selection.open(tool) } label: {
                HStack {
                    label()
                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(selected ? Theme.bgHover : Theme.bgElevated)
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            NavigationLink(value: tool) { label() }
        }
    }

    @ViewBuilder
    private func destination(_ tool: NRQuickhackTool) -> some View {
        switch tool {
        case .library: StellaQuickhackLibrary()
        case .network: network
        case .bluetooth: bluetooth
        case .nfc: nfcView
        case .radio:
            unavailable("Radio accessories", "Sub-GHz, infrared and 125 kHz RFID need an external device such as a Flipper Zero paired over Bluetooth. No accessory is paired, so these tools are off.")
        case .infrastructure:
            unavailable("Infrastructure", "SSH, service checks and resource monitoring run on your ARC server. The ARC link is on hold until NetRunner passes device certification.")
        case .securityLab:
            unavailable("Security lab", "Scans and configuration tests against your registered lab run on ARC. The ARC link is on hold.")
        case .cloud:
            unavailable("Cloud", "IAM and exposure audits run on ARC with your cloud credentials. The ARC link is on hold.")
        case .activity: activity
        }
    }

    /// Local Authority gate: global forbid rules block the scan; every attempt is audited.
    private func authorityAllows(_ capability: String, scope: String) -> Bool {
        guard let (_, gateway) = AuthorityRuntime.shared() else {
            log.add(capability, scope: scope, result: "Blocked: Local Authority unavailable"); return false
        }
        if let block = try? gateway.checkLocal(capability: capability, scope: scope, actor: "owner") {
            log.add(capability, scope: scope, result: "Blocked: " + block); return false
        }
        return true
    }

    private func toolRow(_ title: String, _ detail: String, _ status: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.textPrimary)
                Text(detail).font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
            }
            Spacer()
            if let status { Text(status).font(.system(size: 13)).foregroundStyle(status == "Running" ? Theme.accent : Theme.textTertiary) }
        }
    }

    private func unavailable(_ title: String, _ text: String) -> some View {
        List { Section { Text(text).foregroundStyle(Theme.textSecondary) } }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(title)
    }

    // Network
    private var network: some View {
        List {
            Section {
                Toggle("I own this network or am authorized to test it", isOn: $tools.networkScopeConfirmed).tint(Theme.accent)
            } footer: { Text("Listens for services that devices on your current network announce. Sends no probes.") }
            Section {
                Button(bonjour.running ? "Stop" : "Start discovery") {
                    if bonjour.running {
                        bonjour.stop()
                        log.add("Network discovery", scope: "Current network", result: "\(bonjour.found.count) service(s)")
                    } else if authorityAllows("quickhack.bonjour", scope: "bonjour scan") { bonjour.start() }
                }
                .disabled(!tools.networkScopeConfirmed || NetRunnerNetworkPolicy.isolated)
                if NetRunnerNetworkPolicy.isolated { Text("Offline mode is on. Network tools are disabled.").foregroundStyle(Theme.textTertiary) }
            }
            if !bonjour.found.isEmpty {
                Section("Found \(bonjour.found.count)") {
                    ForEach(bonjour.found) { f in
                        LabeledContent(f.name, value: f.type).font(.system(size: 14))
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("Network")
    }

    // Bluetooth
    private var bluetooth: some View {
        List {
            Section {
                Toggle("I'm inspecting my own devices or have permission", isOn: $tools.bleScopeConfirmed).tint(Theme.accent)
            } footer: { Text("Lists Bluetooth LE advertisements nearby. Doesn't connect to anything.") }
            Section {
                Button(ble.running ? "Stop" : "Start scan") {
                    if ble.running {
                        ble.stop()
                        log.add("Bluetooth scan", scope: "Nearby", result: "\(ble.found.count) device(s)")
                    } else if authorityAllows("quickhack.ble", scope: "ble scan") { ble.start() }
                }.disabled(!tools.bleScopeConfirmed)
                if !ble.stateText.isEmpty { Text(ble.stateText).foregroundStyle(Theme.warning) }
            }
            if !ble.found.isEmpty {
                Section("Found \(ble.found.count)") {
                    ForEach(ble.found.values.sorted { $0.rssi > $1.rssi }) { d in
                        LabeledContent(d.name, value: "\(d.rssi) dBm").font(.system(size: 14))
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("Bluetooth")
    }

    // NFC
    private var nfcView: some View {
        List {
            Section {
                Button("Read a tag") { if authorityAllows("quickhack.nfc", scope: "NFC tag read") { nfc.start() } }.disabled(!NRHardware.nfcAvailable)
                if !nfc.message.isEmpty { Text(nfc.message).foregroundStyle(Theme.warning) }
            } footer: { Text("Reads NDEF records from a 13.56 MHz tag. Writing is not enabled.") }
            if !nfc.records.isEmpty {
                Section("Records") { ForEach(nfc.records, id: \.self) { Text($0).font(Theme.mono(13)).textSelection(.enabled) } }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("NFC")
    }

    private var activity: some View {
        List {
            if log.receipts.isEmpty { Text("No activity yet.").foregroundStyle(Theme.textTertiary) }
            ForEach(log.receipts) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.tool).foregroundStyle(Theme.textPrimary)
                    Text("\(r.scope) · \(r.result)").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    Text(r.date.formatted(date: .abbreviated, time: .standard)).font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("Activity")
    }
}
