import Foundation
import SwiftUI
import CoreMotion
import MediaPlayer
import Photos
import UIKit

enum StellaMediaMotion {
    static let motionKey = "stella.permission.motion"
    static let mediaKey = "stella.permission.media"

    static func motionStatus() -> String {
        guard CMPedometer.isStepCountingAvailable() else { return "Unavailable on this device" }
        switch CMPedometer.authorizationStatus() {
        case .authorized: return "Authorized"
        case .notDetermined: return "Not requested"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        @unknown default: return "Unknown"
        }
    }

    static func mediaStatus() -> String {
        switch MPMediaLibrary.authorizationStatus() {
        case .authorized: return "Authorized"
        case .notDetermined: return "Not requested"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        @unknown default: return "Unknown"
        }
    }

    @MainActor
    static func steps(hours: Int) async throws -> String {
        try await StellaAppLock.requireUnlocked()
        guard UserDefaults.standard.bool(forKey: motionKey), CMPedometer.isStepCountingAvailable(),
              (1...24).contains(hours) else { throw StellaDeviceError.permission }
        guard CMPedometer.authorizationStatus() == .authorized || CMPedometer.authorizationStatus() == .notDetermined else {
            throw StellaDeviceError.permission
        }
        guard await StellaNativeConsent.ask(title: "Read motion activity?", detail: "Read step count for the last \(hours) hours using the iPhone motion sensor.") else {
            throw StellaDeviceError.cancelled
        }
        let pedometer = CMPedometer()
        let end = Date()
        let start = end.addingTimeInterval(-Double(hours) * 3600)
        let result: CMPedometerData = try await withCheckedThrowingContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: end) { data, error in
                if let error { continuation.resume(throwing: error) }
                else if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: StellaDeviceError.unavailable) }
            }
        }
        try await StellaAppLock.requireUnlocked()
        guard !Task.isCancelled, UserDefaults.standard.bool(forKey: motionKey) else { throw StellaDeviceError.cancelled }
        var values: [String: Any] = ["steps": result.numberOfSteps.intValue,
            "from": ISO8601DateFormatter().string(from: result.startDate),
            "to": ISO8601DateFormatter().string(from: result.endDate)]
        if let distance = result.distance { values["distance_meters"] = distance.doubleValue }
        if let floors = result.floorsAscended { values["floors_ascended"] = floors.intValue }
        return successPayload(result: jsonString(values))
    }

    @MainActor
    static func nowPlaying() async throws -> String {
        try await StellaAppLock.requireUnlocked()
        guard UserDefaults.standard.bool(forKey: mediaKey),
              MPMediaLibrary.authorizationStatus() == .authorized else { throw StellaDeviceError.permission }
        let player = MPMusicPlayerController.systemMusicPlayer
        var result: [String: Any] = ["playback_state": player.playbackState.rawValue]
        if let item = player.nowPlayingItem {
            result["title"] = item.title ?? ""
            result["artist"] = item.artist ?? ""
            result["album"] = item.albumTitle ?? ""
        }
        return successPayload(result: jsonString(result), extras: ["untrusted_media_metadata": true])
    }

    @MainActor
    static func pause() async throws -> String {
        try await StellaAppLock.requireUnlocked()
        guard UserDefaults.standard.bool(forKey: mediaKey),
              MPMediaLibrary.authorizationStatus() == .authorized else { throw StellaDeviceError.permission }
        guard await StellaNativeConsent.ask(title: "Pause Music playback?", detail: "Pause the system Music player."),
              !Task.isCancelled, UserDefaults.standard.bool(forKey: mediaKey) else { throw StellaDeviceError.cancelled }
        try await StellaAppLock.requireUnlocked()
        MPMusicPlayerController.systemMusicPlayer.pause()
        return successPayload(result: "Requested pause in the system Music player. Check the playback state to verify.")
    }

    @MainActor
    static func requestMediaPermission() async -> String {
        guard StellaAppLock.shared.unlocked else { return "Locked" }
        let status: MPMediaLibraryAuthorizationStatus = await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { continuation.resume(returning: $0) }
        }
        return status == .authorized ? "Authorized" : mediaStatus()
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-motion-steps", description: "Read iPhone motion steps for an approved time range up to 24 hours.",
            parameters: "hours: integer 1 to 24", requiredParameters: ["hours"], skipFollowUp: true, execute: { args in
                guard args.count == 1, let hours = (args["hours"] as? Int) ?? (args["hours"] as? String).flatMap(Int.init) else {
                    throw StellaDeviceError.invalid
                }
                return try await steps(hours: hours)
            }))
        registry.register(RegisteredTool(name: "stella-music-now-playing", description: "Read Music player's playback state and current track metadata.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in try await nowPlaying() }))
        registry.register(RegisteredTool(name: "stella-music-pause", description: "Request pause of Music player after owner confirmation.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in try await pause() }))
    }
}

struct StellaPermissionCenter: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(StellaMediaMotion.motionKey) private var motion = false
    @AppStorage(StellaMediaMotion.mediaKey) private var media = false
    @State private var existing: [AppPermissionKind: AppPermissionStatus] = [:]
    @State private var motionStatus = ""
    @State private var mediaStatus = ""
    @State private var message = ""
    @State private var requesting = false

    private let names: [AppPermissionKind: String] = [
        .microphone: "Microphone", .camera: "Camera", .calendar: "Calendar write",
        .calendarRead: "Calendar read", .reminders: "Reminders", .contacts: "Contacts", .health: "Health read request"
    ]
    private func label(_ kind: AppPermissionKind) -> String {
        switch existing[kind] {
        case .granted: return kind == .health ? "Requested; read access may be limited" : "Authorized or limited"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not requested"
        case nil: return "Unknown"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Native permission center").font(.headline)
            Text("Permissions are granted by iOS, not Stella. Enable only the capabilities you want. Photos and files use owner-selected import; network, location and notifications have separate controls.").font(.caption)
            ForEach(AppPermissionKind.allCases) { kind in
                HStack {
                    VStack(alignment: .leading) {
                        Text(names[kind] ?? kind.rawValue)
                        Text(label(kind)).font(.caption)
                    }
                    Spacer()
                    Button("Request") {
                        requesting = true
                        Task {
                            do {
                                try await StellaAppLock.requireUnlocked()
                                let granted = try await ToolRegistry.shared.requestAccess(for: kind)
                                message = granted ? "Permission request returned success; actual data access may be limited." : "Permission was not granted."
                            } catch { message = error.localizedDescription }
                            requesting = false
                            refresh()
                        }
                    }.disabled(requesting)
                }
            }
            Divider()
            Toggle("Allow motion history", isOn: $motion)
            Text(motionStatus).font(.caption)
            Text("Ask Stella to read your steps to trigger the native Motion & Fitness prompt if required.").font(.caption)
            Toggle("Allow Music integration", isOn: $media)
            Text(mediaStatus).font(.caption)
            Button("Request Music permission") {
                requesting = true
                Task {
                    message = await StellaMediaMotion.requestMediaPermission()
                    requesting = false
                    refresh()
                }
            }.disabled(!media || requesting)
            Button("Open iOS app settings") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onAppear { refresh() }
        .onChange(of: scenePhase) { _, value in if value == .active { refresh() } }
    }
    private func refresh() {
        existing = ToolRegistry.shared.allPermissionStatuses()
        motionStatus = StellaMediaMotion.motionStatus()
        mediaStatus = StellaMediaMotion.mediaStatus()
    }
}
