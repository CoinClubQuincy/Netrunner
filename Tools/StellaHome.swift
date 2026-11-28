import Foundation
import SwiftUI
import HomeKit
import UIKit

// HomeKit uses the owner's existing Apple Home configuration. This adapter never
// provisions accessories, discovers arbitrary network hosts, or modifies security
// devices, locks, alarms, cameras, thermostats, outlets, or garage doors.
struct StellaHomeChoice: Identifiable, Equatable {
    let id: String
    let label: String
    let writableLight: Bool
}
@MainActor
final class StellaHome: NSObject, ObservableObject, HMHomeManagerDelegate {
    static let shared = StellaHome()
    nonisolated static let enabledKey = "stella.home.enabled"
    nonisolated static let selectionKey = "stella.home.selected"
    @Published private(set) var choices: [StellaHomeChoice] = []
    @Published private(set) var ready = false
    private var manager: HMHomeManager?
    private var characteristics: [String: HMCharacteristic] = [:]
    private var busy = false
    private let allowed: Set<String> = [
        HMCharacteristicTypePowerState, HMCharacteristicTypeBrightness,
        HMCharacteristicTypeCurrentTemperature, HMCharacteristicTypeCurrentRelativeHumidity,
        HMCharacteristicTypeCurrentLightLevel, HMCharacteristicTypeBatteryLevel
    ]
    private override init() { super.init() }

    func activate() throws {
        _ = try StellaAppLock.sessionTicket()
        guard UserDefaults.standard.bool(forKey: Self.enabledKey), !NetRunnerNetworkPolicy.isolated else {
            throw StellaDeviceError.permission
        }
        if manager == nil {
            let instance = HMHomeManager()
            manager = instance
            instance.delegate = self
        } else { refresh() }
    }
    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        guard self.manager === manager else { return }
        ready = true
        refresh()
    }
    func refresh() {
        guard StellaAppLock.shared.unlocked, !NetRunnerNetworkPolicy.isolated,
              UserDefaults.standard.bool(forKey: Self.enabledKey), let manager else {
            choices = []; characteristics = [:]; return
        }
        var found: [StellaHomeChoice] = []
        var map: [String: HMCharacteristic] = [:]
        for home in manager.homes {
            for accessory in home.accessories {
                for service in accessory.services {
                    for characteristic in service.characteristics {
                        guard allowed.contains(characteristic.characteristicType),
                              characteristic.properties.contains(HMCharacteristicPropertyReadable) else { continue }
                        // Only power state of an actual light is eligible for write.
                        let writeLight = service.serviceType == HMServiceTypeLightbulb &&
                            characteristic.characteristicType == HMCharacteristicTypePowerState &&
                            characteristic.properties.contains(HMCharacteristicPropertyWritable)
                        let id = characteristic.uniqueIdentifier.uuidString
                        let kind: String
                        switch characteristic.characteristicType {
                        case HMCharacteristicTypePowerState: kind = "power"
                        case HMCharacteristicTypeBrightness: kind = "brightness"
                        case HMCharacteristicTypeCurrentTemperature: kind = "temperature"
                        case HMCharacteristicTypeCurrentRelativeHumidity: kind = "humidity"
                        case HMCharacteristicTypeCurrentLightLevel: kind = "light level"
                        case HMCharacteristicTypeBatteryLevel: kind = "battery"
                        default: continue
                        }
                        if map[id] != nil || found.count >= 100 { continue }
                        let label = [home.name, accessory.name, service.name, kind].joined(separator: " / ")
                        found.append(StellaHomeChoice(id: id, label: String(label.prefix(240)), writableLight: writeLight))
                        map[id] = characteristic
                    }
                }
            }
        }
        choices = found.sorted { $0.label < $1.label }
        characteristics = map
    }
    func clear() {
        choices = []; characteristics = [:]
        manager?.delegate = nil
        manager = nil
        ready = false
    }
    private func selected() throws -> (StellaHomeChoice, HMCharacteristic) {
        guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: Self.enabledKey),
              let id = UserDefaults.standard.string(forKey: Self.selectionKey),
              let choice = choices.first(where: { $0.id == id }), let characteristic = characteristics[id]
        else { throw StellaDeviceError.permission }
        return (choice, characteristic)
    }

    private func read(_ characteristic: HMCharacteristic) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            var resolved = false
            func finish(_ result: Result<String, Error>) {
                guard !resolved else { return }
                resolved = true
                continuation.resume(with: result)
            }
            characteristic.readValue { error in
                Task { @MainActor in
                    if let error { finish(.failure(error)); return }
                    if let value = characteristic.value as? NSNumber {
                        finish(.success(value.stringValue))
                    } else { finish(.failure(StellaDeviceError.unavailable)) }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                finish(.failure(StellaDeviceError.timeout))
            }
        }
    }
    func inspect() async throws -> String {
        let ticket = try StellaAppLock.sessionTicket()
        guard !busy else { throw StellaDeviceError.busy }
        let (choice, _) = try selected()
        busy = true
        defer { busy = false }
        guard await StellaNativeConsent.ask(title: "Read selected Home accessory?",
            detail: choice.label + "\nApple Home may use a home hub or its own network transport. The result stays in Stella's conversation.") else { throw StellaDeviceError.cancelled }
        try StellaAppLock.validateTicket(ticket)
        try Task.checkCancellation()
        let (current, characteristic) = try selected()
        guard current == choice else { throw StellaDeviceError.cancelled }
        let value = try await read(characteristic)
        try StellaAppLock.validateTicket(ticket)
        try Task.checkCancellation()
        guard try selected().0 == choice else { throw StellaDeviceError.cancelled }
        return successPayload(result: choice.label + ": " + value + " (HomeKit read response).")
    }
    func setLight(_ on: Bool) async throws -> String {
        let ticket = try StellaAppLock.sessionTicket()
        guard !busy else { throw StellaDeviceError.busy }
        let (choice, _) = try selected()
        guard choice.writableLight else { throw StellaDeviceError.invalid }
        busy = true
        defer { busy = false }
        guard await StellaNativeConsent.ask(title: on ? "Turn selected light on?" : "Turn selected light off?",
                                           detail: choice.label) else { throw StellaDeviceError.cancelled }
        try StellaAppLock.validateTicket(ticket)
        try Task.checkCancellation()
        let (current, characteristic) = try selected()
        guard current == choice, current.writableLight,
              characteristic.characteristicType == HMCharacteristicTypePowerState,
              characteristic.properties.contains(HMCharacteristicPropertyWritable)
        else { throw StellaDeviceError.cancelled }
        let accepted: Bool = await withCheckedContinuation { continuation in
            var resolved = false
            func finish(_ ok: Bool) {
                guard !resolved else { return }
                resolved = true
                continuation.resume(returning: ok)
            }
            characteristic.writeValue(NSNumber(value: on)) { error in
                Task { @MainActor in finish(error == nil) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                finish(false)
            }
        }
        try StellaAppLock.validateTicket(ticket)
        try Task.checkCancellation()
        guard accepted else {
            return failurePayload(error: "The HomeKit write was rejected or timed out. Its final effect is unknown. Do not automatically retry.")
        }
        do {
            guard try selected().0 == choice else { throw StellaDeviceError.cancelled }
            let readback = try await read(characteristic)
            try StellaAppLock.validateTicket(ticket)
            try Task.checkCancellation()
            guard try selected().0 == choice else { throw StellaDeviceError.cancelled }
            guard readback == (on ? "1" : "0") else {
                return failurePayload(error: "HomeKit accepted the write but the readback did not match. Check the accessory separately.")
            }
            return successPayload(result: "Selected light " + (on ? "on" : "off") + "; HomeKit readback matched.")
        } catch {
            return failurePayload(error: "HomeKit accepted the write, but the final state could not be verified. Do not automatically retry.")
        }
    }
}
enum StellaHomeTools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-home-read-selected",
            description: "Read the one HomeKit characteristic selected by the owner; requires confirmation.",
            parameters: "{}", isParameterless: true, skipFollowUp: true,
            execute: { _ in try await StellaHome.shared.inspect() }))
        registry.register(RegisteredTool(name: "stella-home-light",
            description: "Turn the owner-selected HomeKit light on or off, with direct confirmation and readback.",
            parameters: "state: on|off", requiredParameters: ["state"], skipFollowUp: true,
            execute: { args in
                guard args.count == 1, let state = args["state"] as? String, ["on", "off"].contains(state) else {
                    throw StellaDeviceError.invalid
                }
                return try await StellaHome.shared.setLight(state == "on")
            }))
    }
}
struct StellaHomeSettings: View {
    @StateObject private var home = StellaHome.shared
    @AppStorage(StellaHome.enabledKey) private var enabled = false
    @AppStorage(StellaHome.selectionKey) private var selected = ""
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @State private var message = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apple Home").font(.headline)
            Toggle("Allow selected HomeKit accessory", isOn: $enabled).disabled(isolated)
            Text("Apple Home permission and a compatible signed entitlement are required. Select one existing characteristic. Reads and light power changes need confirmation; Apple may use its own home hub transport.").font(.caption)
            Button("Load or refresh Apple Home") {
                do { try home.activate(); message = home.ready ? "Home list refreshed." : "Waiting for the HomeKit permission or database response." }
                catch { message = error.localizedDescription }
            }.disabled(!enabled || isolated)
            if enabled && !isolated {
                Picker("Selected characteristic", selection: $selected) {
                    Text("None").tag("")
                    ForEach(home.choices) { choice in Text(choice.label).tag(choice.id) }
                }
                if home.ready && home.choices.isEmpty { Text("No supported characteristics visible. Check Home permission and configuration.").font(.caption) }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onChange(of: enabled) { _, value in if !value { home.clear(); selected = "" } }
        .onChange(of: isolated) { _, value in if value { home.clear() } }
    }
}
