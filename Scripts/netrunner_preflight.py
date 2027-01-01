#!/usr/bin/env python3
"""NetRunner source preflight. Does not sign, install, or contact Arc."""
import argparse
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile


# Registered but not yet exposed by any skill (known gap, Local Authority lane; ledger).
KNOWN_UNEXPOSED = {"stella-authority-context", "stella-authority-record-decision",
                   "stella-authority-propose-correction", "stella-governed-email"}


def tool_registrations(root):
    """(file, head-of-call text, literal name) for every RegisteredTool(...) call."""
    out = []
    for f in sorted(list((root / "Tools").rglob("*.swift")) + list((root / "Agent").rglob("*.swift"))):
        s = f.read_text()
        for m in re.finditer(r"RegisteredTool\(", s):
            i, depth, j = m.end(), 1, m.end()
            while depth and j < len(s):
                c = s[j]
                if c == "(":
                    depth += 1
                elif c == ")":
                    depth -= 1
                elif c == '"':
                    k = j + 1
                    while k < len(s) and s[k] != '"':
                        k += 2 if s[k] == "\\" else 1
                    j = k
                j += 1
            head = s[i:j - 1].split("execute:")[0]
            name = re.search(r'name:\s*"([^"]+)"(?!\s*\+)', head)
            out.append((f.name, head, name.group(1) if name else None))
    return out


def tool_contract_failures(root):
    """Discovery, arguments and exposure for every tool; cheap, no build."""
    failures = []
    exposed = set()
    for sk in (root / "Skills/Library").glob("*/SKILL.md"):
        m = re.search(r"allowed-tools:\s*\n((?:\s*-\s*.+\n)+)", sk.read_text())
        if m:
            exposed |= {l.strip().lstrip("-").strip().strip('"') for l in m.group(1).splitlines() if l.strip()}
    for fname, head, name in tool_registrations(root):
        if name is None:
            continue  # computed names (ARC catalog, Quickhack constant) are checked by their own tests
        if not re.search(r'description:\s*(tr\(|"[^"]{20,})', head):
            failures.append(f"{name}: description missing or too short ({fname})")
        required = re.findall(r'"([^"]+)"', (re.search(r"requiredParameters:\s*(\[[^\]]*\])", head) or [None, "[]"])[1])
        params = re.search(r"parameters:\s*(.*)", head, re.S)
        params_text = params.group(1) if params else ""
        for key in required:
            if key not in params_text:
                failures.append(f"{name}: required '{key}' not described in parameters ({fname})")
        if name not in exposed and name not in KNOWN_UNEXPOSED:
            failures.append(f"{name}: registered but exposed by no skill ({fname})")
    return failures


def test_unlock_failures(root):
    """The simulator test unlock must only exist inside DEBUG && simulator code."""
    failures = []
    for f in list((root / "Tools").rglob("*.swift")) + list((root / "App").rglob("*.swift")) + list((root / "UI").rglob("*.swift")) + list((root / "Agent").rglob("*.swift")):
        lines = f.read_text().splitlines()
        for n, line in enumerate(lines):
            if "NRTestUnlock" not in line:
                continue
            guard = None
            for back in range(n - 1, -1, -1):
                l = lines[back].strip()
                if l.startswith("#endif"):
                    break
                if l.startswith("#if"):
                    guard = l
                    break
            if guard is None or "DEBUG" not in guard or "targetEnvironment(simulator)" not in guard:
                failures.append(f"NRTestUnlock outside #if DEBUG && targetEnvironment(simulator): {f.name}:{n + 1}")
    return failures


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--xcode-build", action="store_true", help="Run an unsigned device build on macOS after dependencies are installed.")
    parser.add_argument("--swift-tests", action="store_true", help="Compile and run standalone Swift contract tests.")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    project = (root / "PhoneClaw.xcodeproj/project.pbxproj").read_text()
    registry = (root / "Tools/ToolRegistry.swift").read_text()
    skills = (root / "Skills/SkillRegistry.swift").read_text()
    failures = []
    failures += tool_contract_failures(root)
    failures += test_unlock_failures(root)
    for filename, registration in (
        ("ArcBridge.swift", "ArcBridge.register(into: self)"),
        ("NetRunnerWorkspace.swift", "NetRunnerNativeTools.register(into: self)"),
        ("NetRunnerEndpoints.swift", "NetRunnerEndpoints.register(into: self)"),
        ("NetRunnerOperations.swift", "NetRunnerWorkflowTools.register(into: self)"),
        ("StellaKnowledge.swift", "StellaKnowledgeTools.register(into: self)"),
        ("StellaDeviceActions.swift", "StellaDeviceActions.register(into: self)"),
        ("StellaSystemRouter.swift", "StellaSystemRouter.register(into: self)"),
        ("StellaPlans.swift", "StellaPlanTools.register(into: self)"),
        ("StellaArcDiscovery.swift", "StellaDiscoveryTools.register(into: self)"),
        ("StellaMediaMotion.swift", "StellaMediaMotion.register(into: self)"),
        ("StellaBLE.swift", "StellaBLETools.register(into: self)"),
        ("StellaAppActions.swift", "StellaAppActions.register(into: self)"),
        ("StellaCommunications.swift", "StellaCommunicationTools.register(into: self)"),
        ("StellaHome.swift", "StellaHomeTools.register(into: self)"),
        ("StellaNFC.swift", "StellaNFCTools.register(into: self)"),
        ("StellaMCP.swift", "StellaMCP.register(into: self)"),
    ):
        if not (root / "Tools" / filename).is_file() or filename + " in Sources" not in project or registration not in registry:
            failures.append(filename)
    if not (root / "Tools/StellaToolAudit.swift").is_file() or "StellaToolAudit.swift in Sources" not in project or registry.count("StellaToolAudit.shared.begin(name)") != 2:
        failures.append("StellaToolAudit.swift or handler coverage")
    for name in ("StellaOAuthCodec.swift", "StellaOAuth.swift"):
        if not (root / "Tools" / name).is_file() or name + " in Sources" not in project:
            failures.append(name)
    if not (root / "Tools/StellaMCPCodec.swift").is_file() or "StellaMCPCodec.swift in Sources" not in project:
        failures.append("StellaMCPCodec.swift")
    if not (root / "Tools/StellaAPIFields.swift").is_file() or "StellaAPIFields.swift in Sources" not in project:
        failures.append("StellaAPIFields.swift")
    if not (root / "Tools/StellaPlanRules.swift").is_file() or "StellaPlanRules.swift in Sources" not in project:
        failures.append("StellaPlanRules.swift")
    if not (root / "Tools/NetRunnerAgentRoster.swift").is_file() or "NetRunnerAgentRoster.swift in Sources" not in project:
        failures.append("NetRunnerAgentRoster.swift")
    if "NetRunnerEndpoints.register(into: self)" not in registry or "NetRunnerShortcuts.register(into: self)" not in registry:
        failures.append("native tool registration")
    for name in ("arc-status", "offline-workspace", "approved-shortcuts", "configured-api", "local-operations", "stella-knowledge", "stella-device", "stella-system", "stella-plans", "stella-arc-discovery", "stella-media-motion", "stella-ble", "stella-app-actions", "stella-communications", "stella-home", "stella-nfc", "stella-mcp", "netrunner-cyberdeck", "netrunner-claude-code", "netrunner-quickhack"):
        path = root / "Skills/Library" / name / "SKILL.md"
        if not path.is_file() or 'registerBuiltIn(id: "' + name + '")' not in skills:
            failures.append(name)
    with (root / "Info.plist").open("rb") as handle:
        plist = plistlib.load(handle)
    if plist.get("CFBundleDisplayName") != "NetRunner" or not plist.get("NSLocalNetworkUsageDescription") or not plist.get("NSLocationWhenInUseUsageDescription"):
        failures.append("application metadata")
    if not any("com.coinclubquincy.netrunner.oauth" in entry.get("CFBundleURLSchemes", []) for entry in plist.get("CFBundleURLTypes", [])):
        failures.append("OAuth redirect scheme")
    if "_netrunner-arc._tcp" not in plist.get("NSBonjourServices", []):
        failures.append("Arc Bonjour service declaration")
    for key in ("NSFaceIDUsageDescription", "NSBluetoothAlwaysUsageDescription", "NSMotionUsageDescription", "NSAppleMusicUsageDescription", "NSHomeKitUsageDescription", "NFCReaderUsageDescription"):
        if not plist.get(key):
            failures.append(key)
    lock_path = root / "Tools/StellaAppLock.swift"
    if not lock_path.is_file() or "StellaAppLock.swift in Sources" not in project:
        failures.append("biometric lock target membership")
    else:
        lock = lock_path.read_text()
        app = (root / "App/PhoneClawApp.swift").read_text()
        if ("StellaLockedRoot()" not in app or ".deviceOwnerAuthenticationWithBiometrics" not in lock
                or "didEnterBackgroundNotification" not in lock or "validateTicket" not in registry
                or plist.get("UIFileSharingEnabled") is not False):
            failures.append("biometric entry points or file sharing")
    with (root / "PhoneClaw.entitlements").open("rb") as handle:
        entitlements = plistlib.load(handle)
    if entitlements.get("com.apple.developer.homekit") is not True or "TAG" not in entitlements.get("com.apple.developer.nfc.readersession.formats", []):
        failures.append("HomeKit and Core NFC entitlements")
    for path in ("Tools/NetRunnerGoalGraph.swift", "UI/NetRunnerGraphStudio.swift"):
        if not (root / path).is_file() or Path(path).name + " in Sources" not in project:
            failures.append(path)
    content_view = (root / "UI/ContentView.swift").read_text()
    if (".fullScreenCover(item: $graphStudioRequest)" not in content_view
            or "NetRunnerGraphStudio(initialPlanID: request.planID)" not in content_view):
        failures.append("Graph Studio main entry")
    if failures:
        print("Source preflight failed: " + ", ".join(failures))
        return 1
    if re.search(r"PRODUCT_BUNDLE_IDENTIFIER\s*=\s*com\.kellyvv\.phoneclaw", project):
        print("NOTICE: upstream bundle identifiers remain; reconcile signing, widget, app-group and background-task identifiers before a private install.")
    if not (root / "Tools/StellaAppIntents.swift").is_file() or "StellaAppIntents.swift in Sources" not in project:
        print("Missing Stella App Intents source registration.")
        return 1
    if "PRODUCT_BUNDLE_IDENTIFIER = com.coinclubquincy.netrunner;" not in project or "PRODUCT_BUNDLE_IDENTIFIER = com.coinclubquincy.netrunner.LiveActivityWidget;" not in project:
        print("Missing NetRunner application or widget identity.")
        return 1
    launch = (root / "LiveLand/App/LiveLaunchRouting.swift").read_text()
    background = (root / "LiveLand/Core/LiveLandBackgroundContinuation.swift").read_text()
    widget = (root / "LiveLand/Widget/PhoneClawLiveActivityWidget.swift").read_text()
    shortcuts = (root / "LiveLand/App/LiveLandShortcuts.swift").read_text()
    if ('static let scheme = "netrunner"' not in launch or "netrunner://liveland" not in widget
            or "com.coinclubquincy.netrunner.liveland-continuation" not in background
            or "com.coinclubquincy.netrunner.liveland-continuation" not in plist.get("BGTaskSchedulerPermittedIdentifiers", [])
            or not any("netrunner" in entry.get("CFBundleURLSchemes", []) for entry in plist.get("CFBundleURLTypes", []))
            or "OpenStellaIntent()" not in shortcuts or "StellaAvailableStorageIntent()" not in shortcuts):
        print("Stella identity and shortcut wiring mismatch.")
        return 1
    print("Source preflight passed. This is not a security audit or compile result.")
    if args.swift_tests:
        swiftc = shutil.which("swiftc")
        if not swiftc:
            print("swiftc is required for the standalone tests.")
            return 2
        with tempfile.TemporaryDirectory(prefix="netrunner-tests-") as tmp:
            binary = Path(tmp) / "plan-tests"
            command = [swiftc, str(root / "Tools/StellaPlanRules.swift"),
                       str(root / "Tests/NetRunnerStandalone/StellaPlanRulesTests.swift"),
                       "-o", str(binary)]
            result = subprocess.run(command, cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-graph-tests-") as tmp:
            binary = Path(tmp) / "graph-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerGoalGraph.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerGoalGraphTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-graph-fixture-tests-") as tmp:
            binary = Path(tmp) / "graph-fixture-tests"
            result = subprocess.run([swiftc, "-parse-as-library", str(root / "Tools/NetRunnerGoalGraph.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerGraphContractFixtureTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-session-tests-") as tmp:
            binary = Path(tmp) / "session-tests"
            result = subprocess.run([swiftc, str(root / "Agent/Engine/ChatMessage.swift"), str(root / "Agent/Engine/InterruptedReply.swift"),
                                     str(root / "Agent/Engine/ChatSessionStore.swift"),
                                     str(root / "Tests/NetRunnerStandalone/ChatSessionContinuityTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-agent-roster-tests-") as tmp:
            binary = Path(tmp) / "agent-roster-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerAgentRoster.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerAgentRosterTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-skill-budget-tests-") as tmp:
            binary = Path(tmp) / "skill-budget-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "LLM/Core/PromptTokenEstimator.swift"),
                                     str(root / "Agent/Engine/SkillPromptBudget.swift"),
                                     str(root / "Tests/NetRunnerStandalone/SkillPromptBudgetTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-voice-epoch-tests-") as tmp:
            binary = Path(tmp) / "voice-epoch-tests"
            result = subprocess.run([swiftc, str(root / "Live/Core/VoiceTurnController.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaVoiceTurnEpochTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-intelligence-tests-") as tmp:
            binary = Path(tmp) / "intelligence-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/NetRunnerIntelligence.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerIntelligenceTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-remote-admission-tests-") as tmp:
            binary = Path(tmp) / "remote-admission-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "LLM/Backends/Remote/NetRunnerRemoteAdmission.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerRemoteAdmissionTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-api-tests-") as tmp:
            binary = Path(tmp) / "api-tests"
            result = subprocess.run([swiftc, str(root / "Tools/StellaAPIFields.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaAPIFieldTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-mcp-tests-") as tmp:
            binary = Path(tmp) / "mcp-tests"
            result = subprocess.run([swiftc, str(root / "Tools/StellaMCPCodec.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaMCPCodecTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-oauth-tests-") as tmp:
            binary = Path(tmp) / "oauth-tests"
            result = subprocess.run([swiftc, str(root / "Tools/StellaOAuthCodec.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaOAuthCodecTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-graph-exec-tests-") as tmp:
            binary = Path(tmp) / "graph-exec-tests"
            result = subprocess.run([swiftc, "-parse-as-library", str(root / "Tools/NetRunnerGoalGraph.swift"),
                                     str(root / "Tools/NetRunnerGraphExecutor.swift"),
                                     str(root / "Shared/NRDataProtection.swift"),
                                     str(root / "Tools/StellaWorkspaceReview.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerGraphExecutorTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-workspace-tests-") as tmp:
            binary = Path(tmp) / "workspace-tests"
            result = subprocess.run([swiftc, "-swift-version", "6", str(root / "Tools/StellaWorkspaceReview.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaWorkspaceReviewTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # R-DUO-2 workspace navigation (sidebar/rail model, breakpoints, saved sidebar state).
        with tempfile.TemporaryDirectory(prefix="netrunner-nav-tests-") as tmp:
            binary = Path(tmp) / "nav-tests"
            result = subprocess.run([swiftc, "-swift-version", "6", "-parse-as-library", str(root / "UI/NRAdaptiveLayout.swift"),
                                     str(root / "UI/NRWorkspaceNav.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NRWorkspaceNavTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # App Intents slice 1 (local only): state reading, result shaping, Quickhacks off, unknown state.
        with tempfile.TemporaryDirectory(prefix="netrunner-intent-tests-") as tmp:
            binary = Path(tmp) / "intent-tests"
            result = subprocess.run([swiftc, "-swift-version", "6", "-parse-as-library", str(root / "UI/NRAdaptiveLayout.swift"),
                                     str(root / "UI/NRWorkspaceNav.swift"), str(root / "UI/NRAppIntentModel.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NRAppIntentModelTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Executive, continuity and authority contracts have separate executable entry points.
        with tempfile.TemporaryDirectory(prefix="stella-integration-tests-") as tmp:
            ledger = ["Tools/StellaAuthorityLedger.swift"]
            continuity = ledger + ["Tools/StellaCapabilityDirectory.swift", "Tools/StellaContinuityContext.swift", "Tools/StellaDelegatedStreams.swift", "Tools/StellaMCPDirectoryAdapter.swift", "Tools/StellaHTTPSAdapters.swift", "Tools/StellaNativeRegistrySource.swift"]
            executive = continuity + ["Tools/StellaExecutiveReview.swift"]
            suites = [("stella-context-bench", ["Tools/StellaTruth.swift", "Tools/StellaCoordinator.swift", "Tools/StellaMCPCoordination.swift", "Tools/StellaMCPProfiles.swift"] + continuity, "StellaContextBench.swift"),
                      ("authority-ledger", ledger, "StellaAuthorityLedgerTests.swift"), ("continuity", continuity, "StellaContinuityTests.swift"), ("gateway-directory", continuity + ["Tools/StellaGatewayTools.swift", "Tools/StellaGatewayDirectory.swift"], "StellaGatewayDirectoryTests.swift"), ("executive", executive, "StellaExecutiveReviewTests.swift"), ("journal-review", ["Tools/NetRunnerGoalGraph.swift", "Tools/NetRunnerGraphExecutor.swift", "Tools/StellaWorkspaceReview.swift", "Shared/NRDataProtection.swift"], "StellaBoardJournalTests.swift")]
            for label, sources, test in suites:
                binary = Path(tmp) / label
                result = subprocess.run([swiftc, "-swift-version", "6", *[str(root / source) for source in sources], str(root / "Tests/NetRunnerStandalone" / test), "-o", str(binary)], cwd=root)
                if result.returncode:
                    return result.returncode
                result = subprocess.run([str(binary)], cwd=root)
                if result.returncode:
                    return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-authority-tests-") as tmp:
            binary = Path(tmp) / "authority-tests"
            sources = sorted(str(p) for p in (root / "Authority").glob("*.swift"))
            result = subprocess.run([swiftc, "-parse-as-library", *sources,
                                     str(root / "Tests/NetRunnerStandalone/AuthorityTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        with tempfile.TemporaryDirectory(prefix="netrunner-vault-broker-tests-") as tmp:
            binary = Path(tmp) / "vault-broker-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerVaultBroker.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerVaultBrokerTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Gateway channel v1 (HPKE): sealing, framing, replay and the fixed cross-implementation vectors.
        with tempfile.TemporaryDirectory(prefix="netrunner-gateway-channel-tests-") as tmp:
            binary = Path(tmp) / "gateway-channel-tests"
            remote = root / "LLM/Backends/Remote"
            result = subprocess.run([swiftc, str(remote / "GatewayChannel.swift"), str(remote / "GatewayClient.swift"),
                                     str(root / "Tests/NetRunnerStandalone/GatewayChannelTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Termius pillar: SSH host model, fail-closed host-key verification, command classifier.
        with tempfile.TemporaryDirectory(prefix="netrunner-ssh-tests-") as tmp:
            binary = Path(tmp) / "ssh-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerVaultBroker.swift"),
                                     str(root / "Tools/NetRunnerSSHHosts.swift"),
                                     str(root / "Tools/NetRunnerSSHCommandPolicy.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerSSHTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Happy pillar: ACP JSON-RPC codec, session state machine, permission gate.
        with tempfile.TemporaryDirectory(prefix="netrunner-acp-tests-") as tmp:
            binary = Path(tmp) / "acp-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerACP.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerACPTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Vault pillar: RFC 4226/6238 OTP vectors, compartment isolation, broker TOTP path.
        with tempfile.TemporaryDirectory(prefix="netrunner-vault-complete-tests-") as tmp:
            binary = Path(tmp) / "vault-complete-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerVaultBroker.swift"),
                                     str(root / "Tools/NetRunnerTOTP.swift"),
                                     str(root / "Tools/NetRunnerVaultCrypto.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerVaultCompleteTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Stella Live pillar: voice session state machine, activation gate, barge-in.
        with tempfile.TemporaryDirectory(prefix="netrunner-voice-tests-") as tmp:
            binary = Path(tmp) / "voice-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerVoiceSession.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerVoiceSessionTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Transport pillar: fail-closed sealed selector + nr-screen/1 media channel.
        with tempfile.TemporaryDirectory(prefix="netrunner-transport-tests-") as tmp:
            binary = Path(tmp) / "transport-tests"
            result = subprocess.run([swiftc, str(root / "LLM/Backends/Remote/GatewayChannel.swift"),
                                     str(root / "Tools/NetRunnerRemoteTransport.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerRemoteTransportTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Sill/Skydive pillar: computer-action gate, owner-takeover FSM, stream clamping.
        with tempfile.TemporaryDirectory(prefix="netrunner-control-tests-") as tmp:
            binary = Path(tmp) / "control-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerComputerControl.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerComputerControlTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Persistent-autonomy pillar: host task ledger, recovery, notifications.
        with tempfile.TemporaryDirectory(prefix="netrunner-autonomy-tests-") as tmp:
            binary = Path(tmp) / "autonomy-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerAutonomy.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerAutonomyTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # ACP client (Happy parity): session driver over a scripted transport — lifecycle + the
        # permission gate (voice never auto-allows a consequential tool).
        with tempfile.TemporaryDirectory(prefix="netrunner-acp-client-tests-") as tmp:
            binary = Path(tmp) / "acp-client-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerACP.swift"),
                                     str(root / "LLM/Backends/Remote/ACPClient.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerACPClientTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Reach control input (Sill parity): structured device->Mac input codec composed with the
        # ComputerControlGate spine (input needs an owner grant; takeover short-circuits; tamper rejected).
        with tempfile.TemporaryDirectory(prefix="netrunner-reach-control-tests-") as tmp:
            binary = Path(tmp) / "reach-control-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerComputerControl.swift"),
                                     str(root / "LLM/Backends/Remote/ReachControlInput.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerReachControlTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Mac unlock pillar (Yosei parity): biometric-authorized remote-unlock protocol.
        with tempfile.TemporaryDirectory(prefix="netrunner-unlock-tests-") as tmp:
            binary = Path(tmp) / "unlock-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerMacUnlock.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerMacUnlockTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Mac unlock over the sealed channel: authorize/resolve keyed by GatewayChannel.unlockKey,
        # the stable pairing key both sides derive via static ECDH (nr-unlock/1).
        with tempfile.TemporaryDirectory(prefix="netrunner-unlock-channel-tests-") as tmp:
            binary = Path(tmp) / "unlock-channel-tests"
            result = subprocess.run([swiftc, str(root / "LLM/Backends/Remote/GatewayChannel.swift"),
                                     str(root / "Tools/NetRunnerMacUnlock.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerUnlockChannelTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Device half of Mac unlock: DeviceMacUnlock's wire output decodes + resolves on the Mac
        # side through the shared MacUnlockWire codec (guards against drift between the two halves).
        with tempfile.TemporaryDirectory(prefix="netrunner-device-unlock-tests-") as tmp:
            binary = Path(tmp) / "device-unlock-tests"
            result = subprocess.run([swiftc, str(root / "LLM/Backends/Remote/GatewayChannel.swift"),
                                     str(root / "LLM/Backends/Remote/GatewayClient.swift"),
                                     str(root / "LLM/Backends/Remote/GatewayCredentialVault.swift"),
                                     str(root / "LLM/Backends/Remote/NetRunnerKeyService.swift"),
                                     str(root / "Tools/NetRunnerMacUnlock.swift"),
                                     str(root / "LLM/Backends/Remote/MacUnlockWire.swift"),
                                     str(root / "LLM/Backends/Remote/DeviceMacUnlock.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerDeviceUnlockTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Vault persistence: encrypted-at-rest store + broker-through-store path.
        with tempfile.TemporaryDirectory(prefix="netrunner-vault-store-tests-") as tmp:
            binary = Path(tmp) / "vault-store-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerVaultBroker.swift"),
                                     str(root / "Tools/NetRunnerVaultCrypto.swift"),
                                     str(root / "Tools/NetRunnerTOTP.swift"),
                                     str(root / "Tools/NetRunnerVaultStore.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerVaultStoreTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Happy pillar: OpenAI-compatible chat request body + SSE streaming delta parser.
        with tempfile.TemporaryDirectory(prefix="netrunner-llmwire-tests-") as tmp:
            binary = Path(tmp) / "llmwire-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerLLMWire.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerLLMWireTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Duo-first: posture-driven mode selection (debounce/hysteresis).
        with tempfile.TemporaryDirectory(prefix="netrunner-posture-tests-") as tmp:
            binary = Path(tmp) / "posture-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerPosture.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerPostureTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # N11 design rules only. No screen-control code.
        with tempfile.TemporaryDirectory(prefix="netrunner-phone-design-tests-") as tmp:
            binary = Path(tmp) / "phone-design-tests"
            result = subprocess.run([swiftc, "-swift-version", "6", "-parse-as-library",
                                     str(root / "Tests/NetRunnerStandalone/StellaPhoneControlDesignTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # N10 design rules only. No new approval path.
        with tempfile.TemporaryDirectory(prefix="netrunner-approval-design-tests-") as tmp:
            binary = Path(tmp) / "approval-design-tests"
            result = subprocess.run([swiftc, "-swift-version", "6", "-parse-as-library",
                                     str(root / "Tests/NetRunnerStandalone/StellaApprovalDesignTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # N9 design rules only. No enrollment code.
        with tempfile.TemporaryDirectory(prefix="netrunner-voice-design-tests-") as tmp:
            binary = Path(tmp) / "voice-design-tests"
            result = subprocess.run([swiftc, "-swift-version", "6", "-parse-as-library",
                                     str(root / "Tests/NetRunnerStandalone/StellaVoiceDesignTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Other Apple surfaces keep the same fact.
        with tempfile.TemporaryDirectory(prefix="netrunner-surface-tests-") as tmp:
            binary = Path(tmp) / "surface-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaDeviceSurface.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaDeviceSurfaceTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Stella off: records stay readable and voice is unavailable.
        with tempfile.TemporaryDirectory(prefix="netrunner-off-tests-") as tmp:
            binary = Path(tmp) / "off-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaOffContinuity.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaOffContinuityTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Supervisor route: bring an answer back, report stuck, prepare a handoff.
        with tempfile.TemporaryDirectory(prefix="netrunner-route-tests-") as tmp:
            binary = Path(tmp) / "route-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaSupervisorRoute.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaSupervisorRouteTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Mood settings: public presets, versions, preview, and undo.
        with tempfile.TemporaryDirectory(prefix="netrunner-mood-settings-tests-") as tmp:
            binary = Path(tmp) / "mood-settings-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaMoodSettings.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaMoodSettingsTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Mood: seven moods from the records; an order is still carried out.
        with tempfile.TemporaryDirectory(prefix="netrunner-mood-tests-") as tmp:
            binary = Path(tmp) / "mood-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaMood.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaMoodTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Reach: shortcut, Action button, and island hold a prompt; lock refuses.
        with tempfile.TemporaryDirectory(prefix="netrunner-reach-tests-") as tmp:
            binary = Path(tmp) / "reach-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaReach.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaReachTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Call lifecycle: ring only when direction is needed; a miss opens the chat.
        with tempfile.TemporaryDirectory(prefix="netrunner-call-life-tests-") as tmp:
            binary = Path(tmp) / "call-life-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaCallLifecycle.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaCallLifecycleTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Call parts: tap a part; approval refuses voice.
        with tempfile.TemporaryDirectory(prefix="netrunner-call-part-tests-") as tmp:
            binary = Path(tmp) / "call-part-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaCallParts.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaCallPartsTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Call harness: locked call stays active; answer delay is summarized, not device-measured.
        with tempfile.TemporaryDirectory(prefix="netrunner-call-tests-") as tmp:
            binary = Path(tmp) / "call-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaCallSession.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaCallSessionTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Subjects: file the old subject, restore it, and search in three steps.
        with tempfile.TemporaryDirectory(prefix="netrunner-subject-tests-") as tmp:
            binary = Path(tmp) / "subject-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaSubjectIndex.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaSubjectIndexTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Front door: live, stuck, and needs-person facts with ages.
        with tempfile.TemporaryDirectory(prefix="netrunner-front-door-tests-") as tmp:
            binary = Path(tmp) / "front-door-tests"
            result = subprocess.run([swiftc, "-swift-version", "6",
                                     str(root / "Tools/StellaFrontDoor.swift"),
                                     str(root / "Tests/NetRunnerStandalone/StellaFrontDoorTests.swift"),
                                     "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
        # Duo-first: energy/thermal operating-profile selection + derived stream caps.
        with tempfile.TemporaryDirectory(prefix="netrunner-power-tests-") as tmp:
            binary = Path(tmp) / "power-tests"
            result = subprocess.run([swiftc, str(root / "Tools/NetRunnerComputerControl.swift"),
                                     str(root / "Tools/NetRunnerPowerProfile.swift"),
                                     str(root / "Tests/NetRunnerStandalone/NetRunnerPowerProfileTests.swift"), "-o", str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
            result = subprocess.run([str(binary)], cwd=root)
            if result.returncode:
                return result.returncode
    if args.xcode_build:
        if sys.platform != "darwin" or not shutil.which("xcodebuild"):
            print("Xcode is required on macOS.")
            return 2
        workspace = root / "NetRunner.xcworkspace"
        if not workspace.exists():
            print("Run pod install first, following upstream build instructions.")
            return 2
        cmd = ["xcodebuild", "-workspace", str(workspace), "-scheme", "NetRunner",
               "-configuration", "Debug", "-destination", "generic/platform=iOS",
               "CODE_SIGNING_ALLOWED=NO", "build"]
        return subprocess.run(cmd, cwd=root).returncode
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
