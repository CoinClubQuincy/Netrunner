import Foundation
import LocalAuthentication

/// The device's biometric modality, detected from LocalAuthentication at runtime and never assumed.
///
/// The Duo authenticates with Touch ID (fingerprint); other devices may use Face ID or Optic ID.
/// Every user-facing biometric label, prompt and icon derives from here so the wording always
/// matches the hardware. The authorization policy itself
/// (`.deviceOwnerAuthenticationWithBiometrics`) is already modality-agnostic: iOS draws the native
/// fingerprint or face sheet. This type only governs NetRunner's own text and symbols.
///
/// Pure mapping with no UIKit dependency, so it is host-testable.
enum NetRunnerBiometricModality {
    /// Name for prompts and messages: "Touch ID", "Face ID", "Optic ID", or the neutral
    /// "Biometrics" when the device reports no biometric sensor.
    static func name(for type: LABiometryType) -> String {
        switch type {
        case .touchID: return "Touch ID"
        case .faceID: return "Face ID"
        case .opticID: return "Optic ID"
        case .none: return "Biometrics"
        @unknown default: return "Biometrics"
        }
    }

    /// SF Symbol for the modality. A plain lock when no sensor is present, never a misleading face.
    static func symbol(for type: LABiometryType) -> String {
        switch type {
        case .touchID: return "touchid"
        case .faceID: return "faceid"
        case .opticID: return "opticid"
        case .none: return "lock.fill"
        @unknown default: return "lock.fill"
        }
    }

    /// This device's modality. `biometryType` is only populated after `canEvaluatePolicy` runs, and
    /// it reports the sensor even when nothing is enrolled. So an unenrolled Touch ID device still
    /// says "Touch ID", while the unlock path separately fail-closes on the missing enrollment.
    static func current() -> LABiometryType {
        let ctx = LAContext()
        var error: NSError?
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        return ctx.biometryType
    }

    /// This device's modality name ("Touch ID" on the Duo).
    static var currentName: String { name(for: current()) }
}
