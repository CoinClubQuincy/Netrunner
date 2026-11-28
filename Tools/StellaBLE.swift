import Foundation
import SwiftUI
import CoreBluetooth
import UIKit

// Read-only access to an explicitly owner-configured BLE service/characteristic.
// No generic scanning, pairing bypass, writes or background discovery.
struct StellaBLEProfile: Codable, Equatable {
    let service: String
    let characteristic: String
    let peripheral: UUID
}

struct StellaBLEDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
}
@MainActor
final class StellaBLEReader: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = StellaBLEReader()
    nonisolated static let enabledKey = "stella.ble.enabled"
    nonisolated static let profileKey = "stella.ble.profile"
    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var discovery: CheckedContinuation<[StellaBLEDevice], Error>?
    private var reading: CheckedContinuation<Data, Error>?
    private var serviceID: CBUUID?
    private var characteristicID: CBUUID?
    private var target: UUID?
    private var operation: UUID?
    private var devices: [UUID: StellaBLEDevice] = [:]
    private var connectStarted = false

    nonisolated static func validatedUUID(_ text: String) -> String? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if normalized.count == 4 || normalized.count == 8 {
            return normalized.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) } ? normalized : nil
        }
        return UUID(uuidString: normalized)?.uuidString
    }
    nonisolated static func savedProfile() -> StellaBLEProfile? {
        guard let data = UserDefaults.standard.data(forKey: profileKey),
              let value = try? JSONDecoder().decode(StellaBLEProfile.self, from: data),
              validatedUUID(value.service) != nil, validatedUUID(value.characteristic) != nil else { return nil }
        return value
    }
    private var permitted: Bool {
        StellaAppLock.shared.unlocked && UIApplication.shared.applicationState == .active &&
        !NetRunnerNetworkPolicy.isolated && UserDefaults.standard.bool(forKey: Self.enabledKey)
    }
    private func prepare(service: String) throws -> UUID {
        guard permitted, operation == nil else { throw StellaDeviceError.permission }
        guard let validated = Self.validatedUUID(service) else { throw StellaDeviceError.invalid }
        let id = UUID()
        operation = id
        serviceID = CBUUID(string: validated)
        devices = [:]
        connectStarted = false
        return id
    }
    func discover(service: String) async throws -> [StellaBLEDevice] {
        let id = try prepare(service: service)
        return try await withCheckedThrowingContinuation { continuation in
            discovery = continuation
            manager = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: false])
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard operation == id else { return }
                if manager?.state == .poweredOn && permitted {
                    finishDiscovery(.success(Array(devices.values.sorted { $0.name < $1.name }.prefix(20))))
                } else { fail(StellaDeviceError.permission) }
            }
        }
    }
    func read(_ profile: StellaBLEProfile) async throws -> Data {
        guard let char = Self.validatedUUID(profile.characteristic), Self.savedProfile() == profile else {
            throw StellaDeviceError.invalid
        }
        try Task.checkCancellation()
        let id = try prepare(service: profile.service)
        target = profile.peripheral
        characteristicID = CBUUID(string: char)
        return try await withCheckedThrowingContinuation { continuation in
            reading = continuation
            manager = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: false])
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if operation == id { fail(StellaDeviceError.timeout) }
            }
        }
    }
    func cancel() { if operation != nil { fail(StellaDeviceError.cancelled) } }
    private func reset() {
        manager?.stopScan()
        if let peripheral { manager?.cancelPeripheralConnection(peripheral) }
        peripheral?.delegate = nil
        peripheral = nil
        manager?.delegate = nil
        manager = nil
        operation = nil
        target = nil
        serviceID = nil
        characteristicID = nil
        connectStarted = false
    }
    private func finishDiscovery(_ result: Result<[StellaBLEDevice], Error>) {
        let continuation = discovery
        discovery = nil
        reset()
        continuation?.resume(with: result)
    }
    private func finishRead(_ result: Result<Data, Error>) {
        let continuation = reading
        reading = nil
        reset()
        continuation?.resume(with: result)
    }
    private func fail(_ error: Error) {
        if discovery != nil { finishDiscovery(.failure(error)) }
        else { finishRead(.failure(error)) }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager, operation != nil else { return }
        if central.state == .unknown || central.state == .resetting { return }
        // The initial OS Bluetooth permission prompt can make the app inactive.
        guard StellaAppLock.shared.unlocked, !NetRunnerNetworkPolicy.isolated,
              UserDefaults.standard.bool(forKey: Self.enabledKey),
              central.state == .poweredOn, let serviceID else { fail(StellaDeviceError.permission); return }
        if UIApplication.shared.applicationState != .active {
            let id = operation
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard operation == id, central === manager else { return }
                if permitted { beginScan(central, serviceID) }
                else { fail(StellaDeviceError.permission) }
            }
            return
        }
        beginScan(central, serviceID)
    }
    private func beginScan(_ central: CBCentralManager, _ service: CBUUID) {
        guard permitted, !central.isScanning, !connectStarted else { return }
        central.scanForPeripherals(withServices: [service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }
    func centralManager(_ central: CBCentralManager, didDiscover item: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === manager, permitted, operation != nil else { return }
        if discovery != nil {
            guard devices.count < 20 else { return }
            let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? item.name ?? "Unnamed accessory"
            devices[item.identifier] = StellaBLEDevice(id: item.identifier, name: String(name.prefix(100)))
            return
        }
        guard item.identifier == target, !connectStarted else { return }
        connectStarted = true
        peripheral = item
        central.stopScan()
        item.delegate = self
        central.connect(item)
    }
    func centralManager(_ central: CBCentralManager, didConnect item: CBPeripheral) {
        guard central === manager, item === peripheral, permitted, let serviceID else {
            if central === manager { fail(StellaDeviceError.cancelled) }
            return
        }
        item.discoverServices([serviceID])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect item: CBPeripheral, error: Error?) {
        if central === manager, item === peripheral { fail(error ?? StellaDeviceError.unavailable) }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral item: CBPeripheral, error: Error?) {
        if central === manager, item === peripheral { fail(error ?? StellaDeviceError.unavailable) }
    }
    func peripheral(_ item: CBPeripheral, didDiscoverServices error: Error?) {
        guard item === peripheral, permitted, let serviceID, let characteristicID else { return }
        guard error == nil, let service = item.services?.first(where: { $0.uuid == serviceID }) else {
            fail(error ?? StellaDeviceError.unavailable); return
        }
        item.discoverCharacteristics([characteristicID], for: service)
    }
    func peripheral(_ item: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard item === peripheral, permitted, let characteristicID, service.uuid == serviceID else { return }
        guard error == nil, let characteristic = service.characteristics?.first(where: { $0.uuid == characteristicID }),
              characteristic.properties.contains(.read) else { fail(error ?? StellaDeviceError.unavailable); return }
        item.readValue(for: characteristic)
    }
    func peripheral(_ item: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard item === peripheral, permitted, characteristic.uuid == characteristicID else { return }
        guard error == nil, let data = characteristic.value, data.count <= 4096 else {
            fail(error ?? StellaDeviceError.unavailable); return
        }
        finishRead(.success(data))
    }
}
enum StellaBLETools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-ble-read-approved", description: "Read the single Bluetooth LE characteristic configured by the owner for their selected accessory.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                try await StellaAppLock.requireUnlocked()
                guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: StellaBLEReader.enabledKey),
                      let profile = StellaBLEReader.savedProfile(),
                      await StellaNativeConsent.ask(title: "Read approved Bluetooth accessory?",
                          detail: "Connect to the selected accessory and read its configured characteristic. No writes.") else {
                    throw StellaDeviceError.cancelled
                }
                try Task.checkCancellation()
                let data = try await StellaBLEReader.shared.read(profile)
                try await StellaAppLock.requireUnlocked()
                return successPayload(result: "Read \(data.count) bytes from the approved characteristic. Base64: " + data.base64EncodedString(),
                                      extras: ["untrusted_accessory_data": true])
            }))
    }
}
struct StellaBLESettings: View {
    @Environment(\.scenePhase) private var phase
    @AppStorage(StellaBLEReader.enabledKey) private var enabled = false
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @State private var service = ""
    @State private var characteristic = ""
    @State private var discovered: [StellaBLEDevice] = []
    @State private var selected: UUID?
    @State private var message = ""
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Bluetooth LE accessory").font(.headline)
            Toggle("Allow approved BLE accessory reads", isOn: $enabled).disabled(isolated)
            Text("Use the documented service and characteristic UUIDs of an accessory you own. Choose the accessory in this screen. No generic scan or writes. iOS may request Bluetooth permission.").font(.caption)
            NRSpokenField("Documented service UUID", text: $service, exact: true).autocorrectionDisabled().textInputAutocapitalization(.characters).disabled(busy)
            NRSpokenField("Documented characteristic UUID", text: $characteristic, exact: true).autocorrectionDisabled().textInputAutocapitalization(.characters).disabled(busy)
            Button("Find accessories advertising this service") {
                busy = true
                selected = nil
                Task {
                    do { discovered = try await StellaBLEReader.shared.discover(service: service); message = "Select your own accessory from the unverified advertisements." }
                    catch { message = error.localizedDescription }
                    busy = false
                }
            }.disabled(!enabled || isolated || busy || StellaBLEReader.validatedUUID(service) == nil)
            ForEach(discovered) { item in
                Button {
                    selected = item.id
                } label: {
                    Label(item.name, systemImage: selected == item.id ? "checkmark.circle.fill" : "circle")
                }
            }
            Button("Save selected accessory profile") {
                guard let selected, discovered.contains(where: { $0.id == selected }),
                      let service = StellaBLEReader.validatedUUID(service),
                      let characteristic = StellaBLEReader.validatedUUID(characteristic) else { return }
                let profile = StellaBLEProfile(service: service, characteristic: characteristic, peripheral: selected)
                do {
                    UserDefaults.standard.set(try JSONEncoder().encode(profile), forKey: StellaBLEReader.profileKey)
                    message = "Saved. Ask Stella to read the approved Bluetooth accessory."
                } catch { message = error.localizedDescription }
            }.disabled(!enabled || isolated || busy || selected == nil)
            Button("Remove saved accessory", role: .destructive) {
                StellaBLEReader.shared.cancel()
                UserDefaults.standard.removeObject(forKey: StellaBLEReader.profileKey)
                message = "Removed saved accessory profile."
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onChange(of: service) { _, _ in discovered = []; selected = nil }
        .onChange(of: enabled) { _, value in if !value { StellaBLEReader.shared.cancel(); discovered = []; selected = nil } }
        .onChange(of: isolated) { _, value in if value { StellaBLEReader.shared.cancel(); discovered = []; selected = nil } }
        .onChange(of: phase) { _, value in if value == .background { StellaBLEReader.shared.cancel() } }
        .onDisappear { StellaBLEReader.shared.cancel() }
    }
}
