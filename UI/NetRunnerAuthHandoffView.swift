import SwiftUI

// Authentication-handoff presentation surface (requirement #5 — "present the secure interaction through
// NetRunner... resume the original operation after authentication succeeds; never bypass authentication or
// export protected credentials"). This is the UI half of the handoff; the state machine + fail-closed
// invariants are NetRunnerAuthHandoff (inc79). When a delegated operation hits an authentication challenge,
// it appears here; the owner authenticates locally (biometric), and only then does the operation resume.
//
// Live challenges arrive from ARC (owner/infra-gated); in DEBUG+simulator a launch fixture
// (-NRAuthHandoffFixture YES) injects a representative challenge so the present -> authenticate -> resume
// flow is exercisable. The surface never relays or stores a credential (structural, per NRAuthMethod).
struct NetRunnerAuthHandoffView: View {
    @State private var handoff: NRAuthHandoff?
    @State private var resumedOperation: UUID?
    @State private var note: String?

    var body: some View {
        List {
            if let handoff {
                let c = handoff.challenge
                Section {
                    labeled("Origin", c.origin)
                    labeled("Reason", c.reason)
                    labeled("Method", c.method.rawValue)
                    labeled("Status", phaseLabel(handoff.phase))
                } header: {
                    Text("Authentication requested")
                } footer: {
                    Text(c.method.requiresNativeInterface
                         ? "This method completes in the service's own secure interface. NetRunner never relays or stores your credential."
                         : "NetRunner never relays or stores your credential.")
                        .font(.caption2).foregroundStyle(Theme.textTertiary)
                }

                if let resumedOperation {
                    Section {
                        Text("Operation resumed")
                            .foregroundStyle(Theme.accentGreen)
                            .accessibilityIdentifier("authhandoff.resumed")
                        Text(resumedOperation.uuidString).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                } else if handoff.phase == .declined {
                    Section {
                        Text("Declined — the operation was not resumed.")
                            .foregroundStyle(Theme.warning)
                            .accessibilityIdentifier("authhandoff.declined")
                    }
                } else if handoff.phase == .expired {
                    Section {
                        Text("Expired — the request lapsed before authentication. The operation was not resumed; the service must ask again.")
                            .foregroundStyle(Theme.warning)
                            .accessibilityIdentifier("authhandoff.expired")
                    }
                } else {
                    Section {
                        Button("Authenticate") { Task { await authenticate() } }
                            .foregroundStyle(Theme.accent)
                        Button("Decline", role: .destructive) { decline() }
                    }
                }

                if let note {
                    Section {
                        Text(note).font(.footnote).foregroundStyle(Theme.warning)
                            .accessibilityIdentifier("authhandoff.note")
                    }
                }
            } else {
                Section {
                    Text("No pending authentication requests.").foregroundStyle(Theme.textSecondary)
                } footer: {
                    Text("When a delegated operation needs you to authenticate, it appears here. You authenticate locally; NetRunner resumes the operation and never exports your credential.")
                        .font(.caption2).foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Authentication Handoff")
        .task { loadFixtureIfRequested() }
    }

    @ViewBuilder private func labeled(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(v).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.trailing)
        }
    }

    private func phaseLabel(_ p: NRAuthPhase) -> String {
        switch p {
        case .pending: return "pending"
        case .presented: return "awaiting your authentication"
        case .ownerAuthenticated: return "authenticated"
        case .resumed: return "resumed"
        case .declined: return "declined"
        case .expired: return "expired"
        }
    }

    private func authenticate() async {
        guard let current = handoff else { return }
        // Never ask for a biometric on a request that has already lapsed.
        if expireIfLapsed(current) { return }
        let ok = await StellaAppLock.confirmWithBiometrics("Authenticate to resume: \(current.challenge.reason)")
        guard ok else {
            await MainActor.run {
                note = "\(NetRunnerBiometricModality.currentName) was not completed. Nothing was resumed."
            }
            return
        }
        do {
            let authed = try current.authenticated(attestation: "owner:biometric", now: Date())
            let (resumed, ticket) = try authed.resume(expectedOperation: current.challenge.operationID, now: Date())
            await MainActor.run { handoff = resumed; resumedOperation = ticket.operationID; note = nil }
        } catch NRAuthError.expired {
            // The deadline passed while the owner was authenticating: the late biometric resumes nothing.
            await MainActor.run { _ = expireIfLapsed(current) }
        } catch {
            await MainActor.run { note = "The authentication could not be completed securely." }
        }
    }

    /// Moves a lapsed challenge to the terminal expired phase. Returns true when it had lapsed.
    @discardableResult
    private func expireIfLapsed(_ current: NRAuthHandoff) -> Bool {
        guard let lapsed = try? current.expired(now: Date()) else { return false }
        handoff = lapsed
        note = nil
        return true
    }

    private func decline() {
        guard let current = handoff else { return }
        handoff = try? current.declined()
    }

    private func loadFixtureIfRequested() {
        #if DEBUG
        #if targetEnvironment(simulator)
        guard handoff == nil, UserDefaults.standard.bool(forKey: "NRAuthHandoffFixture") else { return }
        let now = Date()
        // -NRAuthHandoffFixtureTTL <seconds> shortens the fixture's lifetime so expiry is exercisable.
        let ttl = UserDefaults.standard.double(forKey: "NRAuthHandoffFixtureTTL")
        let challenge = NRAuthChallenge(
            origin: "procurement.example.gov",
            reason: "Registration requires you to authenticate",
            method: .biometric, operationID: UUID(),
            createdAt: now, expiresAt: now.addingTimeInterval(ttl > 0 ? ttl : 300))
        if let presented = try? NRAuthHandoff(challenge: challenge).presented(now: now) {
            handoff = presented
        }
        #endif
        #endif
    }
}
