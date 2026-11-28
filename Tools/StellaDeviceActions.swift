import Foundation
import SwiftUI
import UserNotifications
import CoreLocation
#if canImport(UIKit)
import UIKit
#endif

enum StellaDeviceError: LocalizedError {
    case invalid, permission, cancelled, unavailable, busy, timeout
    var errorDescription: String? {
        switch self {
        case .invalid: return "Invalid device action arguments."
        case .permission: return "Enable the relevant permission in Stella settings first."
        case .cancelled: return "The owner did not approve the action."
        case .unavailable: return "This system capability is unavailable."
        case .busy: return "Another native action is already in progress."
        case .timeout: return "The local operation timed out."
        }
    }
}
#if canImport(UIKit)
@MainActor
enum StellaNativeConsent {
    static func presenter() -> UIViewController? {
        guard StellaAppLock.shared.unlocked, UIApplication.shared.applicationState == .active,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              var view = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return nil }
        while let next = view.presentedViewController { view = next }
        guard !(view is UIAlertController), view.viewIfLoaded?.window != nil else { return nil }
        return view
    }
    static func ask(title: String, detail: String) async -> Bool {
        guard let view = presenter() else { return false }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: title, message: detail, preferredStyle: .alert)
            var done = false
            func finish(_ accepted: Bool) {
                guard !done else { return }
                done = true
                continuation.resume(returning: accepted && UIApplication.shared.applicationState == .active)
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in finish(false) })
            alert.addAction(UIAlertAction(title: "Allow", style: .default) { _ in finish(true) })
            view.present(alert, animated: true)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !done { alert.dismiss(animated: true); finish(false) }
            }
        }
    }
    static func share(_ text: String) async throws -> String {
        guard !text.isEmpty, text.count <= 8000 else { throw StellaDeviceError.invalid }
        guard let view = presenter() else { throw StellaDeviceError.unavailable }
        let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = view.view
            popover.sourceRect = CGRect(x: view.view.bounds.midX, y: view.view.bounds.midY, width: 1, height: 1)
        }
        // The user chooses a destination and reviews content in the system UI.
        // Presenting the sheet is not evidence that a message was sent.
        view.present(controller, animated: true)
        return successPayload(result: "Opened the iOS share sheet. Choose a destination and review the content; sending is not verified.")
    }
}

@MainActor
final class StellaLocationReader: NSObject, CLLocationManagerDelegate {
    static let shared = StellaLocationReader()
    private let manager = CLLocationManager()
    private var pending: CheckedContinuation<CLLocation, Error>?
    private var operation: UUID?
    private var startedAt: Date?
    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }
    func requestPermission() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }
    func current() async throws -> CLLocation {
        guard pending == nil else { throw StellaDeviceError.busy }
        guard manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways else {
            throw StellaDeviceError.permission
        }
        let ident = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            operation = ident
            startedAt = Date()
            manager.requestLocation()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if operation == ident { finish(.failure(StellaDeviceError.timeout)) }
            }
        }
    }
    private func finish(_ result: Result<CLLocation, Error>) {
        let old = pending
        pending = nil
        operation = nil
        startedAt = nil
        manager.stopUpdatingLocation()
        old?.resume(with: result)
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard pending != nil else { return }
        guard let start = startedAt, let location = locations.last, location.horizontalAccuracy >= 0,
              location.timestamp >= start.addingTimeInterval(-10), abs(location.timestamp.timeIntervalSinceNow) <= 120 else {
            finish(.failure(StellaDeviceError.unavailable)); return
        }
        finish(.success(location))
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(.failure(error))
    }
}
#endif

enum StellaDeviceActions {
    static let notificationPrefix = "stella.local."
    static let locationKey = "stella.device.location"
    static let notificationKey = "stella.device.notifications"

    static func notifications() async throws -> String {
        let center = UNUserNotificationCenter.current()
        guard UserDefaults.standard.bool(forKey: notificationKey) else { throw StellaDeviceError.permission }
        let pending = await center.pendingNotificationRequests()
        let rows = pending.filter { $0.identifier.hasPrefix(notificationPrefix) }.prefix(25).map { request in
            let date = (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate()
            return ["id": request.identifier, "title": request.content.title,
                    "next": date.map { ISO8601DateFormatter().string(from: $0) } ?? "unknown"]
        }
        let data = try JSONSerialization.data(withJSONObject: Array(rows), options: [.sortedKeys])
        return successPayload(result: String(decoding: data, as: UTF8.self))
    }
    static func schedule(_ title: String, minutes: Int) async throws -> String {
        guard UserDefaults.standard.bool(forKey: notificationKey) else { throw StellaDeviceError.permission }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 140,
              (1...10080).contains(minutes) else { throw StellaDeviceError.invalid }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else {
            throw StellaDeviceError.permission
        }
        #if canImport(UIKit)
        guard await StellaNativeConsent.ask(title: "Schedule local notification?",
                 detail: title + "\nIn \(minutes) minutes. The title may appear on the lock screen."),
              !Task.isCancelled, UserDefaults.standard.bool(forKey: notificationKey) else { throw StellaDeviceError.cancelled }
        #else
        throw StellaDeviceError.unavailable
        #endif
        let pending = await center.pendingNotificationRequests()
        guard pending.filter({ $0.identifier.hasPrefix(notificationPrefix) }).count < 25 else {
            throw StellaDeviceError.busy
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.sound = .default
        let id = notificationPrefix + UUID().uuidString.lowercased()
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Double(minutes) * 60, repeats: false)
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        return successPayload(result: "iOS accepted the notification schedule. ID: \(id). Delivery depends on device settings.")
    }
    static func cancel(_ id: String) async throws -> String {
        guard UserDefaults.standard.bool(forKey: notificationKey), id.hasPrefix(notificationPrefix),
              UUID(uuidString: String(id.dropFirst(notificationPrefix.count))) != nil else { throw StellaDeviceError.invalid }
        let center = UNUserNotificationCenter.current()
        guard await center.pendingNotificationRequests().contains(where: { $0.identifier == id }) else {
            throw StellaDeviceError.unavailable
        }
        #if canImport(UIKit)
        guard await StellaNativeConsent.ask(title: "Cancel scheduled notification?", detail: id),
              !Task.isCancelled, UserDefaults.standard.bool(forKey: notificationKey) else { throw StellaDeviceError.cancelled }
        #else
        throw StellaDeviceError.unavailable
        #endif
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let stillPending = await center.pendingNotificationRequests().contains { $0.identifier == id }
        return stillPending ? failurePayload(error: "Cancellation could not be verified.") :
            successPayload(result: "The notification is no longer pending. This cannot determine whether it already delivered.")
    }
    static func location() async throws -> String {
        guard UserDefaults.standard.bool(forKey: locationKey) else { throw StellaDeviceError.permission }
        #if canImport(UIKit)
        guard await StellaNativeConsent.ask(title: "Read current device location?",
                    detail: "Use one location fix for this conversation. It will not be sent to Arc or another service by this tool."),
              !Task.isCancelled, UserDefaults.standard.bool(forKey: locationKey) else { throw StellaDeviceError.cancelled }
        let location = try await StellaLocationReader.shared.current()
        guard !Task.isCancelled, UserDefaults.standard.bool(forKey: locationKey) else { throw StellaDeviceError.cancelled }
        return successPayload(result: "Latitude \(location.coordinate.latitude), longitude \(location.coordinate.longitude), estimated accuracy \(Int(location.horizontalAccuracy)) m, fix time \(ISO8601DateFormatter().string(from: location.timestamp)). No reverse-geocoding was requested.")
        #else
        throw StellaDeviceError.unavailable
        #endif
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-location-once", description: "Read a single device location fix with owner confirmation and OS permission.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in try await location() }))
        registry.register(RegisteredTool(name: "stella-notifications-list", description: "List Stella's pending local notifications only.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in try await notifications() }))
        registry.register(RegisteredTool(name: "stella-notification-schedule", description: "Schedule one local notification after owner confirmation.",
            parameters: "title: notification text; minutes: integer 1 to 10080", requiredParameters: ["title", "minutes"], skipFollowUp: true, execute: { args in
                guard args.count == 2, let title = args["title"] as? String,
                      let minutes = (args["minutes"] as? Int) ?? (args["minutes"] as? String).flatMap(Int.init)
                else { throw StellaDeviceError.invalid }
                return try await schedule(title, minutes: minutes)
            }))
        registry.register(RegisteredTool(name: "stella-notification-cancel", description: "Cancel a specific pending Stella notification with confirmation.",
            parameters: "id: exact pending notification ID", requiredParameters: ["id"], skipFollowUp: true, execute: { args in
                guard args.count == 1, let id = args["id"] as? String else { throw StellaDeviceError.invalid }
                return try await cancel(id)
            }))
        registry.register(RegisteredTool(name: "stella-share-text", description: "Open the native iOS share sheet for owner-reviewed text.",
            parameters: "text: exact text to review and share", requiredParameters: ["text"], skipFollowUp: true, execute: { args in
                guard args.count == 1, let text = args["text"] as? String else { throw StellaDeviceError.invalid }
                #if canImport(UIKit)
                return try await StellaNativeConsent.share(text)
                #else
                throw StellaDeviceError.unavailable
                #endif
            }))
    }
}

struct StellaDeviceSettings: View {
    @AppStorage(StellaDeviceActions.locationKey) private var location = false
    @AppStorage(StellaDeviceActions.notificationKey) private var notifications = false
    @State private var message = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stella device actions").font(.headline)
            Toggle("Allow one-time location requests", isOn: $location)
            #if canImport(UIKit)
            Button("Request location permission") { StellaLocationReader.shared.requestPermission() }
            #endif
            Toggle("Allow Stella local notifications", isOn: $notifications)
            Button("Request notification permission") {
                Task {
                    do {
                        let ok = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                        message = ok ? "Notification permission granted." : "Notification permission not granted."
                    } catch { message = error.localizedDescription }
                }
            }
            Text("No background location tracking. Notification and share actions are reviewed through native iOS controls. Turning a switch off prevents new requests; it does not remove existing notifications.").font(.caption)
            if !message.isEmpty { Text(message).font(.caption) }
        }
    }
}
