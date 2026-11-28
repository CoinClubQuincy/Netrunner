import Foundation
import SwiftUI

// The catalog describes routing, not permissions. Local-first is the default
// for an ambiguous request; Arc is only selected for a remote infrastructure target.
enum StellaSystemTarget: String, CaseIterable {
    case phone, arc, both
}
enum StellaSystemCapability: String, CaseIterable {
    case status, storage, inventory, network
}
enum StellaSystemRoute: Equatable {
    case local, arc, both, unsupported
}
enum StellaSystemRouter {
    static func route(_ capability: StellaSystemCapability, target: StellaSystemTarget) -> StellaSystemRoute {
        // A passive OS network-path observation describes this phone, not Arc.
        if capability == .network && target != .phone { return .unsupported }
        switch target {
        case .phone: return .local
        case .arc: return .arc
        case .both: return .both
        }
    }
    static func arcID(_ capability: StellaSystemCapability) -> String? {
        switch capability {
        case .status: return "system.status"
        case .storage: return "storage.status"
        case .inventory: return "system.inventory"
        case .network: return nil
        }
    }

    static func local(_ capability: StellaSystemCapability) async throws -> String {
        if capability == .network { return try await NetRunnerLocalDiagnostics.snapshot() }
        let process = ProcessInfo.processInfo
        if capability == .storage {
            let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            let values = try root?.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            guard let bytes = values?.volumeAvailableCapacityForImportantUsage else {
                return failurePayload(error: "Local available storage could not be read.")
            }
            return successPayload(result: "Phone available storage bytes (OS estimate): " + String(bytes))
        }
        var result = "Phone OS: " + process.operatingSystemVersionString
        result += "; physical memory bytes: " + String(process.physicalMemory)
        result += "; processor count: " + String(process.processorCount)
        result += "; low-power mode: " + String(process.isLowPowerModeEnabled)
        result += "; thermal state: " + String(process.thermalState.rawValue)
        return successPayload(result: result)
    }
    static func isSuccess(_ payload: String) -> Bool {
        guard let data = payload.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return object["success"] as? Bool == true
    }
    static func inspect(_ capability: StellaSystemCapability, target: StellaSystemTarget) async throws -> String {
        let route = route(capability, target: target)
        guard route != .unsupported else {
            return failurePayload(error: "That target does not expose this capability. No alternative host was contacted.")
        }
        if route == .local { return try await local(capability) }
        guard let id = arcID(capability) else { return failurePayload(error: "Unsupported Arc observation.") }
        if route == .arc {
            // ArcBridge performs its own credential, consent switch, HTTPS, and receipt checks.
            return try await ArcBridge.observe(id)
        }
        var localText: String
        var localOK = false
        do {
            localText = try await local(capability)
            localOK = isSuccess(localText)
        } catch { localText = "Local observation failed." }
        do {
            let arc = try await ArcBridge.observe(id)
            let arcOK = isSuccess(arc)
            if localOK && arcOK {
                return successPayload(result: "Phone:\n" + localText + "\nArc:\n" + arc)
            }
            return failurePayload(error: "One observation failed.", extras: ["phone": localText, "arc": arc])
        } catch {
            return failurePayload(error: "Arc observation unavailable. Local result is provided separately.",
                                  extras: ["phone": localText, "phone_succeeded": localOK])
        }
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-system-inspect",
            description: "Inspect phone status/storage/inventory/network, or the paired Arc status/storage/inventory when the requested target is remote.",
            parameters: "capability: status|storage|inventory|network; target: phone|arc|both (default phone)",
            requiredParameters: ["capability"], skipFollowUp: true, execute: { args in
                guard Set(args.keys).isSubset(of: ["capability", "target"]),
                      let raw = args["capability"] as? String,
                      let capability = StellaSystemCapability(rawValue: raw) else { throw StellaDeviceError.invalid }
                let target: StellaSystemTarget
                if let rawTarget = args["target"] {
                    guard let value = rawTarget as? String, let parsed = StellaSystemTarget(rawValue: value) else {
                        throw StellaDeviceError.invalid
                    }
                    target = parsed
                } else { target = .phone }
                return try await inspect(capability, target: target)
            }))
        registry.register(RegisteredTool(name: "stella-execution-overview",
            description: "Explain current local and optional remote capability configuration without contacting Arc or other services.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                let defaults = UserDefaults.standard
                let info: [String: Any] = [
                    "assistant": "Stella", "inference": "on-device only",
                    "network_isolation": NetRunnerNetworkPolicy.isolated,
                    "arc_enabled": !NetRunnerNetworkPolicy.isolated && defaults.bool(forKey: ArcBridge.enabledKey),
                    "configured_apis_enabled": !NetRunnerNetworkPolicy.isolated && defaults.bool(forKey: NetRunnerEndpoints.enabledKey),
                    "mcp_enabled": !NetRunnerNetworkPolicy.isolated && defaults.bool(forKey: StellaMCP.enabledKey),
                    "public_web_enabled": NetRunnerNetworkPolicy.webAllowed,
                    "location_enabled": defaults.bool(forKey: StellaDeviceActions.locationKey),
                    "local_notifications_enabled": defaults.bool(forKey: StellaDeviceActions.notificationKey),
                    "motion_enabled": defaults.bool(forKey: StellaMediaMotion.motionKey),
                    "music_enabled": defaults.bool(forKey: StellaMediaMotion.mediaKey),
                    "ble_enabled": !NetRunnerNetworkPolicy.isolated && defaults.bool(forKey: StellaBLEReader.enabledKey),
                    "approved_app_actions_enabled": !NetRunnerNetworkPolicy.isolated && defaults.bool(forKey: StellaAppActions.enabledKey),
                    "biometric_session_required": true,
                    "registered_tool_count": ToolRegistry.shared.allToolNames.count,
                    "note": "Configuration state only. OS permissions and remote reachability are checked on use."
                ]
                let data = try JSONSerialization.data(withJSONObject: info, options: [.sortedKeys])
                return successPayload(result: String(decoding: data, as: UTF8.self))
            }))
    }
}
