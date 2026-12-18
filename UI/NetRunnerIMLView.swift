import SwiftUI

// Native SwiftUI renderer for a validated IML document (public MIT Interface Model Language).
//
// Security posture (from the public spec/security.md), enforced here:
//   • Fail-closed: a document that does not validate is NOT rendered — its validation codes are
//     shown instead.
//   • All document text is shown as plain SwiftUI Text (no markup, nothing executable).
//   • A `value` backed by `data` shows a neutral placeholder — the renderer never invents or shows
//     a stale value when there is no runtime read (spec: "MUST NOT show a stale or invented value").
//   • Actions are buttons that open a REVIEW of the decoded call (binding/operation/effect/inputs);
//     this renderer never performs a write itself — execution is delegated to ARC (follow-up). The
//     document's own `confirm`/`purpose` text is presented as the author's claim, apart from facts.

private struct IMLAction: Identifiable {
    let id: String
    let label: String
    let purpose: String
    let binding: String
    let operation: String
    let effect: String
    let inputs: [(String, String)]
}

public struct NetRunnerIMLView: View {
    private let documentData: Data
    private let title: String

    @State private var validation: IMLValidationResult?
    @State private var objects: [String: Any] = [:]
    @State private var root: String?
    @State private var reviewing: IMLAction?
    @State private var execOutcome: String?
    @State private var executing = false

    public init(documentData: Data, title: String = "IML") {
        self.documentData = documentData
        self.title = title
    }

    public var body: some View {
        Group {
            if let validation, !validation.isValid {
                failClosed(validation)
            } else if let root {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        render(id: root)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            } else {
                ProgressView()
            }
        }
        .onAppear(perform: load)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $reviewing) { reviewSheet($0) }
        .accessibilityIdentifier("iml.render")
    }

    private func load() {
        guard validation == nil else { return }
        let result = NetRunnerIML.validate(documentData)
        validation = result
        guard result.isValid,
              let top = (try? JSONSerialization.jsonObject(with: documentData)) as? [String: Any]
        else { return }
        let doc = (top["document"] as? [String: Any]) ?? top
        objects = (doc["objects"] as? [String: Any]) ?? [:]
        root = doc["root"] as? String
    }

    // MARK: - Recursive render

    @ViewBuilder private func render(id: String) -> AnyView {
        guard let obj = objects[id] as? [String: Any], let type = obj["type"] as? String else {
            return AnyView(EmptyView())
        }
        let label = (obj["accessibility"] as? [String: Any])?["label"] as? String ?? id
        let purpose = obj["purpose"] as? String ?? ""
        let children = (obj["children"] as? [Any])?.compactMap { $0 as? String } ?? []

        switch type {
        case "workspace", "screen", "page", "panel", "group", "list", "table", "tree", "virtual_list", "navigation":
            return AnyView(
                VStack(alignment: .leading, spacing: 10) {
                    Text(label).font(.headline).foregroundStyle(Theme.textPrimary)
                    if !purpose.isEmpty { Text(purpose).font(.caption).foregroundStyle(Theme.textSecondary) }
                    ForEach(children, id: \.self) { render(id: $0) }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bgElevated))
            )

        case "form":
            return AnyView(
                VStack(alignment: .leading, spacing: 8) {
                    Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                    ForEach(children, id: \.self) { render(id: $0) }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
            )

        case "field":
            return AnyView(fieldRow(obj["field"] as? [String: Any] ?? [:], label: label))

        case "action":
            return AnyView(actionButton(id: id, label: label, purpose: purpose,
                                        action: obj["action"] as? [String: Any] ?? [:]))

        case "metric", "status", "progress", "telemetry":
            let value = obj["value"] as? [String: Any]
            return AnyView(
                HStack {
                    Text(label).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    // No runtime read -> neutral placeholder, never an invented value.
                    Text(value?["data"] != nil ? "—" : (value?["literal"].map { "\($0)" } ?? "—"))
                        .foregroundStyle(Theme.textPrimary).monospacedDigit()
                }
                .font(.subheadline)
            )

        case "text", "document", "code", "symbol":
            return AnyView(Text(label).font(.body).foregroundStyle(Theme.textPrimary))

        default:
            // Unknown/unsupported type: still expose label + children (spec requirement).
            return AnyView(
                VStack(alignment: .leading, spacing: 6) {
                    Text(label).font(.subheadline).foregroundStyle(Theme.textPrimary)
                    ForEach(children, id: \.self) { render(id: $0) }
                }
            )
        }
    }

    @ViewBuilder private func fieldRow(_ field: [String: Any], label: String) -> some View {
        let input = field["inputType"] as? String ?? "text"
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Theme.textSecondary)
            HStack {
                Text(placeholder(for: input)).foregroundStyle(Theme.textSecondary.opacity(0.6))
                Spacer()
                Text(input).font(.caption2).foregroundStyle(Theme.textSecondary)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).stroke(Theme.border))
        }
    }

    private func placeholder(for input: String) -> String {
        switch input {
        case "amount", "number": return "0"
        case "boolean": return "false"
        case "select": return "Choose…"
        case "address": return "0x…"
        default: return "…"
        }
    }

    private func actionButton(id: String, label: String, purpose: String, action: [String: Any]) -> some View {
        let inputs = (action["inputs"] as? [String: Any])?.map { (k, v) -> (String, String) in
            let src = v as? [String: Any]
            if let f = src?["field"] as? String { return (k, "field: \(f)") }
            if let c = src?["context"] as? String { return (k, "context: \(c)") }
            if let lit = src?["literal"] { return (k, "literal: \(lit)") }
            return (k, "?")
        } ?? []
        let act = IMLAction(id: id, label: label, purpose: purpose,
                            binding: action["binding"] as? String ?? "?",
                            operation: action["operation"] as? String ?? "?",
                            effect: action["effect"] as? String ?? "?",
                            inputs: inputs)
        return Button { reviewing = act } label: {
            HStack {
                Text(label)
                Spacer()
                if act.effect != "read" { Image(systemName: "exclamationmark.shield") }
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("iml.action.\(id)")
    }

    // MARK: - Review (writes are reviewed before any execution)

    private func reviewSheet(_ action: IMLAction) -> some View {
        NavigationStack {
            List {
                Section("Decoded call") {
                    LabeledContent("Binding", value: action.binding)
                    LabeledContent("Operation", value: action.operation)
                    LabeledContent("Effect", value: action.effect)
                }
                if !action.inputs.isEmpty {
                    Section("Inputs") {
                        ForEach(action.inputs, id: \.0) { LabeledContent($0.0, value: $0.1) }
                    }
                }
                Section("The document's claim") {
                    Text(action.purpose.isEmpty ? action.label : action.purpose)
                        .foregroundStyle(Theme.textSecondary)
                }
                Section("Governed execution") {
                    Button {
                        execute(action)
                    } label: {
                        HStack {
                            Label("Execute via ARC", systemImage: "play.circle")
                            if executing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(executing)
                    .accessibilityIdentifier("iml.execute")
                    if let execOutcome {
                        Text(execOutcome).font(.footnote).foregroundStyle(Theme.textSecondary)
                            .accessibilityIdentifier("iml.exec.outcome")
                    }
                    Text("The action is delegated to ARC, the authoritative runtime. ARC advertises only governed read-only capabilities; writes and ungoverned calls are refused, fail-closed. This preview never performs the operation itself.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            .navigationTitle("Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") { reviewing = nil; execOutcome = nil } } }
        }
    }

    private func execute(_ action: IMLAction) {
        executing = true
        execOutcome = nil
        let call = NetRunnerIMLActionCall(binding: action.binding, operation: action.operation, effect: action.effect)
        Task {
            // The owner opened this review and tapped Execute: that is the explicit confirmation.
            let result = await NetRunnerIMLExecutionAdapter.execute(call, confirmed: true)
            await MainActor.run {
                executing = false
                switch result {
                case .success(let receipt): execOutcome = "Delegated to ARC. \(receipt.prefix(400))"
                case .failure(let error): execOutcome = NetRunnerIMLExecutionAdapter.describe(error)
                }
            }
        }
    }

    private func failClosed(_ result: IMLValidationResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Document refused", systemImage: "xmark.shield")
                .font(.headline).foregroundStyle(Theme.warning)
            Text("This IML document did not validate and is not rendered (fail-closed).")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
            ForEach(result.codes, id: \.rawValue) { code in
                Text(code.rawValue).font(Theme.mono(13)).foregroundStyle(Theme.textPrimary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

// A bundled, valid demo document so the IML surface renders a real native interface out of the box.
public enum NetRunnerIMLDemo {
    public static let weatherJSON = """
    {"document":{"schema":"iml/1","id":"demo.weather","version":"1.0.0","title":"Weather forecast",
    "bindings":{"api":{"kind":"openapi","server":"https://api.open-meteo.com","spec":{"inline":{"openapi":"3.0.0","info":{"title":"Open-Meteo","version":"1.0.0"},"paths":{"/v1/forecast":{"get":{"operationId":"getForecast","parameters":[{"name":"latitude","in":"query"},{"name":"longitude","in":"query"}]}}}}}}},
    "data":{"forecast":{"binding":"api","operation":"getForecast"}},
    "root":"root","objects":{
    "root":{"type":"workspace","purpose":"An interface for Weather forecast","accessibility":{"label":"Weather forecast"},"children":["panel"]},
    "panel":{"type":"panel","purpose":"Forecast","accessibility":{"label":"Forecast"},"children":["form","temp"]},
    "form":{"type":"form","purpose":"Inputs","accessibility":{"label":"Get current temperature"},"children":["lat","lon","go"]},
    "lat":{"type":"field","purpose":"Latitude","accessibility":{"label":"Latitude"},"field":{"name":"lat","inputType":"number","required":true}},
    "lon":{"type":"field","purpose":"Longitude","accessibility":{"label":"Longitude"},"field":{"name":"lon","inputType":"number","required":true}},
    "go":{"type":"action","purpose":"Runs GET /v1/forecast","accessibility":{"label":"Get current temperature"},"action":{"binding":"api","operation":"getForecast","effect":"read","inputs":{"latitude":{"field":"lat"},"longitude":{"field":"lon"}}}},
    "temp":{"type":"metric","purpose":"Current temperature","accessibility":{"label":"Temperature"},"value":{"data":"forecast"}}
    }}}
    """
    public static var weather: NetRunnerIMLView { NetRunnerIMLView(documentData: Data(weatherJSON.utf8), title: "IML · Weather") }
}
