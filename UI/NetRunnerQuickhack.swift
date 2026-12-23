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

struct NRQuickhackView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var bonjour = NRBonjourScanner()
    @StateObject private var ble = NRBLEScanner()
    @StateObject private var nfc = NRNFCReader()
    @ObservedObject private var log = NRQuickhackLog.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // One row with several elements (tiles + Create tile), so each tile keeps its
                    // own accessibility frame (4.14).
                    NRQuickhackHexLibrary(onActivate: { q in
                        stopAll()
                        dismiss()
                        NotificationCenter.default.post(name: .nrSelectMode, object: NRMode.stella)
                        // Stella's conversation view lives for the whole session, so it receives
                        // this immediately; no timing delay (nav defect 8).
                        NotificationCenter.default.post(name: .nrActivateQuickhack, object: nil,
                                                        userInfo: ["name": q.name])
                    }, onPrompt: { text in
                        // Create / Edit: Stella with a spoken request, no form (4.13).
                        stopAll()
                        dismiss()
                        NRStellaPrompt.open(text)
                    })
                    .listRowBackground(Color.clear)
                    NavigationLink("Shared Quickhack definitions") { NRIntelligenceView(kind: .quickhack) }
                    NavigationLink("Edit, history and export") { StellaQuickhackLibrary() }
                } header: { Text("Your Quickhacks") }
                Section {
                    NavigationLink { network } label: { toolRow("Network", "Find services on your network", bonjour.running ? "Running" : nil) }
                    NavigationLink { bluetooth } label: { toolRow("Bluetooth", "Nearby Bluetooth LE devices", ble.running ? "Running" : nil) }
                    NavigationLink { nfcView } label: { toolRow("NFC", "Read a tag", NRHardware.nfcAvailable ? nil : "Unavailable") }
                } header: { Text("On this iPhone") }
                Section {
                    NavigationLink { unavailable("Radio accessories", "Sub-GHz, infrared and 125 kHz RFID need an external device such as a Flipper Zero paired over Bluetooth. No accessory is paired, so these tools are off.") } label: {
                        toolRow("Radio accessories", "Sub-GHz, IR, 125 kHz RFID", "None paired")
                    }
                    NavigationLink { unavailable("Infrastructure", "SSH, service checks and resource monitoring run on your ARC server. The ARC link is on hold until NetRunner passes device certification.") } label: {
                        toolRow("Infrastructure", "SSH and host administration", "Needs ARC")
                    }
                    NavigationLink { unavailable("Security lab", "Scans and configuration tests against your registered lab run on ARC. The ARC link is on hold.") } label: {
                        toolRow("Security lab", "Controlled assessments", "Needs ARC")
                    }
                    NavigationLink { unavailable("Cloud", "IAM and exposure audits run on ARC with your cloud credentials. The ARC link is on hold.") } label: {
                        toolRow("Cloud", "IAM and exposure audits", "Needs ARC")
                    }
                } header: { Text("Needs hardware or ARC") }
                Section {
                    NavigationLink { activity } label: { toolRow("Activity", "Every action, with time and scope", "\(log.receipts.count)") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Quickhacks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close") { stopAll(); dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Stop all", role: .destructive) { stopAll() }.tint(Theme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear { stopAll() }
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

    private func stopAll() {
        let wasRunning = bonjour.running || ble.running
        bonjour.stop(); ble.stop(); nfc.stop()
        if wasRunning { log.add("Stop all", scope: "All tools", result: "Stopped") }
    }

    private func toolRow(_ title: String, _ detail: String, _ status: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.textPrimary)
                Text(detail).font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
            }
            Spacer()
            if let status { Text(status).font(.system(size: 13)).foregroundStyle(status == "Running" ? NRState.working.color : Theme.textTertiary) }
        }
    }

    private func unavailable(_ title: String, _ text: String) -> some View {
        List { Section { Text(text).foregroundStyle(Theme.textSecondary) } }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(title)
    }

    // Network
    @State private var networkScopeConfirmed = false
    private var network: some View {
        List {
            Section {
                Toggle("I own this network or am authorized to test it", isOn: $networkScopeConfirmed).tint(Theme.accent)
            } footer: { Text("Listens for services that devices on your current network announce. Sends no probes.") }
            Section {
                Button(bonjour.running ? "Stop" : "Start discovery") {
                    if bonjour.running {
                        bonjour.stop()
                        log.add("Network discovery", scope: "Current network", result: "\(bonjour.found.count) service(s)")
                    } else if authorityAllows("quickhack.bonjour", scope: "bonjour scan") { bonjour.start() }
                }
                .disabled(!networkScopeConfirmed || NetRunnerNetworkPolicy.isolated)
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
    @State private var bleScopeConfirmed = false
    private var bluetooth: some View {
        List {
            Section {
                Toggle("I'm inspecting my own devices or have permission", isOn: $bleScopeConfirmed).tint(Theme.accent)
            } footer: { Text("Lists Bluetooth LE advertisements nearby. Doesn't connect to anything.") }
            Section {
                Button(ble.running ? "Stop" : "Start scan") {
                    if ble.running {
                        ble.stop()
                        log.add("Bluetooth scan", scope: "Nearby", result: "\(ble.found.count) device(s)")
                    } else if authorityAllows("quickhack.ble", scope: "ble scan") { ble.start() }
                }.disabled(!bleScopeConfirmed)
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
