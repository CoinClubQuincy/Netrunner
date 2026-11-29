import Foundation
import SwiftUI
import UIKit
import MessageUI
import MapKit

// User reviews and sends messages inside Apple's native composer; no silent send.
@MainActor
final class StellaCommunicationPresenter: NSObject, MFMailComposeViewControllerDelegate, MFMessageComposeViewControllerDelegate {
    static let shared = StellaCommunicationPresenter()
    private weak var presented: UIViewController?

    private func checkText(_ value: String, limit: Int) throws {
        guard value.count <= limit, !value.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t"
        }) else { throw StellaDeviceError.invalid }
    }
    private func presenter() throws -> UIViewController {
        guard presented == nil, let root = StellaNativeConsent.presenter() else { throw StellaDeviceError.busy }
        return root
    }
    func mail(to: String, subject: String, body: String) async throws -> String {
        try await StellaAppLock.requireUnlocked()
        guard MFMailComposeViewController.canSendMail() else { throw StellaDeviceError.unavailable }
        try checkText(to, limit: 254)
        try checkText(subject, limit: 200)
        try checkText(body, limit: 12000)
        guard to.contains("@"), !to.contains(","), !to.contains(";"), !to.contains(where: { $0.isWhitespace }) else {
            throw StellaDeviceError.invalid
        }
        if let reason = AuthorityRuntime.nativeMailBlock(to: to, subject: subject, body: body) {
            return failurePayload(error: reason)
        }
        guard await StellaNativeConsent.ask(title: "Open email draft?", detail: "To: " + to + "\nSubject: " + subject),
              !Task.isCancelled else { throw StellaDeviceError.cancelled }
        try await StellaAppLock.requireUnlocked()
        guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: StellaCommunicationTools.enabledKey) else { throw StellaDeviceError.cancelled }
        let root = try presenter()
        let composer = MFMailComposeViewController()
        composer.mailComposeDelegate = self
        composer.setToRecipients([to])
        composer.setSubject(subject)
        composer.setMessageBody(body, isHTML: false)
        presented = composer
        root.present(composer, animated: true)
        return successPayload(result: "Opened the native email composer. Review the recipient and message and choose whether to send. Sending has not been verified.")
    }
    func message(to: String, body: String) async throws -> String {
        try await StellaAppLock.requireUnlocked()
        guard MFMessageComposeViewController.canSendText() else { throw StellaDeviceError.unavailable }
        try checkText(to, limit: 40)
        try checkText(body, limit: 4000)
        guard (3...40).contains(to.count), to.contains(where: { $0.isNumber }),
              to.utf8.allSatisfy({ (48...57).contains($0) || [43, 32, 40, 41, 45, 46].contains($0) }) else {
            throw StellaDeviceError.invalid
        }
        guard await StellaNativeConsent.ask(title: "Open message draft?", detail: "Recipient: " + to),
              !Task.isCancelled else { throw StellaDeviceError.cancelled }
        try await StellaAppLock.requireUnlocked()
        let root = try presenter()
        let composer = MFMessageComposeViewController()
        composer.messageComposeDelegate = self
        composer.recipients = [to]
        composer.body = body
        presented = composer
        root.present(composer, animated: true)
        return successPayload(result: "Opened the native Messages composer. Review the recipient and content before sending. Sending has not been verified.")
    }
    func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
        if presented === controller { presented = nil }
        controller.dismiss(animated: true)
    }
    func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
        if presented === controller { presented = nil }
        controller.dismiss(animated: true)
    }
    func dismissOnLock() {
        presented?.dismiss(animated: false)
        presented = nil
    }
}

enum StellaCommunicationTools {
    static let enabledKey = "stella.communications.enabled"
    @MainActor
    static func openMaps(latitude: Double, longitude: Double, name: String) async throws -> String {
        try await StellaAppLock.requireUnlocked()
        guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: enabledKey),
              latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude),
              (-180...180).contains(longitude), !name.isEmpty, name.count <= 120 else {
            throw StellaDeviceError.invalid
        }
        guard await StellaNativeConsent.ask(title: "Open location in Maps?",
                detail: "\(name)\n\(latitude), \(longitude)\nMaps may use its own network connection."),
              !Task.isCancelled, !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: enabledKey) else {
            throw StellaDeviceError.cancelled
        }
        try await StellaAppLock.requireUnlocked()
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = name
        let opened = item.openInMaps(launchOptions: nil)
        return opened ? successPayload(result: "iOS accepted the Maps handoff. Routing or arrival has not been verified.") :
            failurePayload(error: "Maps did not accept the handoff.")
    }
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-compose-email", description: "Open an owner-reviewed native email draft. Cannot send silently.",
            parameters: "to: exact recipient email; subject: text; body: plain text", requiredParameters: ["to", "subject", "body"], skipFollowUp: true, execute: { args in
                guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: enabledKey),
                      args.count == 3, let to = args["to"] as? String, let subject = args["subject"] as? String,
                      let body = args["body"] as? String else { throw StellaDeviceError.permission }
                return try await StellaCommunicationPresenter.shared.mail(to: to, subject: subject, body: body)
            }))
        registry.register(RegisteredTool(name: "stella-compose-message", description: "Open an owner-reviewed native Messages draft. Cannot send silently.",
            parameters: "to: exact phone number; body: text", requiredParameters: ["to", "body"], skipFollowUp: true, execute: { args in
                guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: enabledKey),
                      args.count == 2, let to = args["to"] as? String, let body = args["body"] as? String else {
                    throw StellaDeviceError.permission
                }
                return try await StellaCommunicationPresenter.shared.message(to: to, body: body)
            }))
        registry.register(RegisteredTool(name: "stella-open-map-location", description: "Open a specific approved coordinate in native Maps.",
            parameters: "latitude: decimal; longitude: decimal; name: label", requiredParameters: ["latitude", "longitude", "name"], skipFollowUp: true, execute: { args in
                guard args.count == 3, let name = args["name"] as? String,
                      let latitude = (args["latitude"] as? Double) ?? (args["latitude"] as? String).flatMap(Double.init),
                      let longitude = (args["longitude"] as? Double) ?? (args["longitude"] as? String).flatMap(Double.init) else {
                    throw StellaDeviceError.invalid
                }
                return try await openMaps(latitude: latitude, longitude: longitude, name: name)
            }))
    }
}
struct StellaCommunicationSettings: View {
    @AppStorage(StellaCommunicationTools.enabledKey) private var enabled = false
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("System communication and Maps").font(.headline)
            Toggle("Allow native Mail, Messages and Maps handoffs", isOn: $enabled).disabled(isolated)
            Text("Stella opens native review interfaces only. You choose whether to send. Maps and communication services may use their own connectivity.").font(.caption)
        }
    }
}
