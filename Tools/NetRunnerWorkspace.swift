import Foundation
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import PDFKit
import Vision
import ImageIO
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

// User-selected imports are copied into an app-owned, offline workspace.
// No ambient access to other applications or arbitrary filesystem paths.
enum NetRunnerWorkspaceError: LocalizedError {
    case invalidName, unsupported, tooLarge, missing, exists, invalidArgument
    var errorDescription: String? {
        switch self {
        case .invalidName: return "Use a single workspace filename, without paths."
        case .unsupported: return "This document format is not supported for text extraction."
        case .tooLarge: return "The requested file exceeds the workspace size limit."
        case .missing: return "No matching regular workspace file."
        case .exists: return "A file with that name already exists. Choose another name."
        case .invalidArgument: return "A required argument is invalid."
        }
    }
}

actor NetRunnerWorkspace {
    static let shared = NetRunnerWorkspace()
    static let maxBytes = 16 * 1024 * 1024
    static let maxText = 12000

    private func directory() throws -> URL {
        var root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return root
    }

    private func file(_ name: String) throws -> URL {
        guard !name.isEmpty, name.utf8.count <= 200, name != ".", name != "..",
              !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw NetRunnerWorkspaceError.invalidName
        }
        return try directory().appendingPathComponent(name, isDirectory: false)
    }

    private func check(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw NetRunnerWorkspaceError.missing
        }
        guard let size = values.fileSize, size <= Self.maxBytes else { throw NetRunnerWorkspaceError.tooLarge }
    }

    private func boundedRead(_ url: URL) throws -> Data {
        try check(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maxBytes + 1) ?? Data()
        guard data.count <= Self.maxBytes else { throw NetRunnerWorkspaceError.tooLarge }
        return data
    }

    func importFile(_ source: URL) throws -> String {
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        let dest = try file(source.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: dest.path) else { throw NetRunnerWorkspaceError.exists }
        // Document providers (including an SMB server selected in Files) may
        // vend a coordinated copy rather than an immediately local file.
        var coordinationError: NSError?
        var readResult: Result<Data, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [],
            error: &coordinationError) { url in
                readResult = Result { try self.boundedRead(url) }
            }
        if let coordinationError { throw coordinationError }
        guard let readResult else { throw NetRunnerWorkspaceError.missing }
        let data = try readResult.get()
        try data.write(to: dest, options: [.withoutOverwriting, .completeFileProtection])
        return dest.lastPathComponent
    }

    func importSelectedPhoto(_ data: Data) throws -> String {
        guard !data.isEmpty, data.count <= Self.maxBytes else { throw NetRunnerWorkspaceError.tooLarge }
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              let imageType = CGImageSourceGetType(imageSource),
              let type = UTType(imageType as String),
              let ext = type.preferredFilenameExtension,
              ["png", "jpg", "jpeg", "heic", "tiff"].contains(ext.lowercased()) else {
            throw NetRunnerWorkspaceError.unsupported
        }
        let name = "photo-" + UUID().uuidString.lowercased() + "." + ext
        let dest = try file(name)
        try data.write(to: dest, options: [.withoutOverwriting, .completeFileProtection])
        return name
    }

    func list() throws -> [String] {
        let urls = try FileManager.default.contentsOfDirectory(at: directory(),
                     includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        return Array(urls.filter { (try? check($0)) != nil }.map(\.lastPathComponent).sorted().prefix(200))
    }

    func extract(_ name: String) throws -> String {
        let url = try file(name)
        let data = try boundedRead(url)
        let text: String
        switch url.pathExtension.lowercased() {
        case "txt", "md", "csv", "json", "log", "xml", "yaml", "yml", "html", "htm":
            guard let decoded = String(data: data, encoding: .utf8) else { throw NetRunnerWorkspaceError.unsupported }
            text = decoded
        case "pdf":
            guard let pdf = PDFDocument(data: data), !pdf.isLocked else { throw NetRunnerWorkspaceError.unsupported }
            var pages: [String] = []
            var chars = 0
            for index in 0..<min(pdf.pageCount, 40) {
                let page = String((pdf.page(at: index)?.string ?? "").prefix(Self.maxText))
                pages.append(page)
                chars += page.count
                if chars >= Self.maxText { break }
            }
            text = pages.joined(separator: "\n")
        case "png", "jpg", "jpeg", "heic", "tiff":
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0,
                      [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 2048,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else {
                throw NetRunnerWorkspaceError.unsupported
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        default: throw NetRunnerWorkspaceError.unsupported
        }
        return String(text.prefix(Self.maxText))
    }

    // Decode only user-imported images, without opening or following their payloads.
    func qrPayloads(_ name: String) throws -> [String] {
        let data = try boundedRead(file(name))
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0,
                  [kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: 2048,
                   kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else {
            throw NetRunnerWorkspaceError.unsupported
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue).prefix(10)
            .map { String($0.prefix(1000)) }
    }

    func create(_ name: String, text: String) throws -> String {
        let url = try file(name)
        guard ["txt", "md", "json", "csv"].contains(url.pathExtension.lowercased()) else {
            throw NetRunnerWorkspaceError.unsupported
        }
        let data = Data(text.utf8)
        guard data.count <= 256 * 1024 else { throw NetRunnerWorkspaceError.tooLarge }
        guard !FileManager.default.fileExists(atPath: url.path) else { throw NetRunnerWorkspaceError.exists }
        try data.write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        return name
    }

    func search(_ query: String) throws -> [[String: String]] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.count <= 256 else {
            throw NetRunnerWorkspaceError.invalidArgument
        }
        var results: [[String: String]] = []
        for name in try list().prefix(50) {
            // Keep searches predictable: no implicit OCR/PDF processing across all files.
            guard ["txt", "md", "json", "csv", "log", "xml", "yaml", "yml"].contains(
                URL(fileURLWithPath: name).pathExtension.lowercased()) else { continue }
            guard let text = try? extract(name),
                  let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            let start = text.index(range.lowerBound, offsetBy: -100, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 180, limitedBy: text.endIndex) ?? text.endIndex
            results.append(["name": name, "excerpt": String(text[start..<end])])
            if results.count == 10 { break }
        }
        return results
    }

    func metadata(_ name: String) throws -> [String: String] {
        let url = try file(name)
        try check(url)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        var result = ["name": name, "bytes": String(values.fileSize ?? 0)]
        if let modified = values.contentModificationDate {
            result["modified"] = ISO8601DateFormatter().string(from: modified)
        }
        return result
    }

    func checksum(_ name: String) throws -> String {
        let data = try boundedRead(file(name))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func duplicate(_ name: String, as destination: String) throws -> String {
        let source = try file(name)
        let target = try file(destination)
        let data = try boundedRead(source)
        guard !FileManager.default.fileExists(atPath: target.path) else { throw NetRunnerWorkspaceError.exists }
        try data.write(to: target, options: [.withoutOverwriting, .completeFileProtection])
        return destination
    }

    func deleteFromUI(_ name: String) throws {
        let url = try file(name)
        try check(url)
        try FileManager.default.removeItem(at: url)
    }

    func readForOwnerExport(_ name: String) throws -> Data {
        try boundedRead(file(name))
    }

    func exportURL(_ name: String) throws -> URL {
        let url = try file(name)
        try check(url)
        return url
    }
}

enum NetRunnerNativeTools {
    private static func value(_ args: [String: Any], _ key: String) throws -> String {
        guard let v = args[key] as? String, !v.isEmpty else { throw NetRunnerWorkspaceError.invalidArgument }
        return v
    }

    private static func json(_ value: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        return successPayload(result: String(decoding: data, as: UTF8.self), extras: value)
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "workspace-list", description: "List user-imported and locally created files.",
            parameters: "{}", isParameterless: true, execute: { _ in
                try await json(["files": NetRunnerWorkspace.shared.list()])
            }))
        registry.register(RegisteredTool(name: "workspace-read", description: "Read text, PDF text or offline image OCR from a workspace file.",
            parameters: "name: exact workspace filename", requiredParameters: ["name"], execute: { args in
                let name = try value(args, "name")
                let text = try await NetRunnerWorkspace.shared.extract(name)
                return try json(["name": name, "content": text, "character_limit": NetRunnerWorkspace.maxText,
                                 "may_be_truncated": true, "untrusted_document": true])
            }))
        registry.register(RegisteredTool(name: "workspace-search", description: "Search a bounded collection of local text files.",
            parameters: "query: literal text", requiredParameters: ["query"], execute: { args in
                let matches = try await NetRunnerWorkspace.shared.search(value(args, "query"))
                return try json(["matches": matches, "coverage": "first 50 workspace entries, first 12000 extracted characters per text file"])
            }))
        registry.register(RegisteredTool(name: "workspace-read-qr", description: "Decode QR text from one user-imported workspace image offline. Does not open links.",
            parameters: "name: exact workspace filename", requiredParameters: ["name"], skipFollowUp: true, execute: { args in
                guard args.count == 1 else { throw NetRunnerWorkspaceError.invalidArgument }
                let name = try value(args, "name")
                let payloads = try await NetRunnerWorkspace.shared.qrPayloads(name)
                return try json(["name": name, "qr_payloads": payloads, "untrusted_document": true,
                                 "note": "At most ten payloads, each bounded to 1000 characters. No link was opened."])
            }))
        registry.register(RegisteredTool(name: "workspace-create", description: "Create a new local note or text report; never overwrites.",
            parameters: "name: filename ending txt, md, csv or json; text: content", requiredParameters: ["name", "text"],
            skipFollowUp: true, execute: { args in
                let name = try await NetRunnerWorkspace.shared.create(value(args, "name"), text: value(args, "text"))
                return try json(["success": true, "file": name])
            }))
        registry.register(RegisteredTool(name: "workspace-metadata", description: "Read file size and modification date in the local workspace.",
            parameters: "name: exact workspace filename", requiredParameters: ["name"], execute: { args in
                let metadata = try await NetRunnerWorkspace.shared.metadata(value(args, "name"))
                return try json(["metadata": metadata])
            }))
        registry.register(RegisteredTool(name: "workspace-sha256", description: "Compute a local file SHA-256 integrity checksum.",
            parameters: "name: exact workspace filename", requiredParameters: ["name"], execute: { args in
                let name = try value(args, "name")
                let digest = try await NetRunnerWorkspace.shared.checksum(name)
                return try json(["name": name, "sha256": digest])
            }))
        registry.register(RegisteredTool(name: "workspace-copy", description: "Copy an existing workspace file to a new filename; no overwrite.",
            parameters: "name: source filename; destination: new filename", requiredParameters: ["name", "destination"],
            skipFollowUp: true, execute: { args in
                let name = try await NetRunnerWorkspace.shared.duplicate(value(args, "name"), as: value(args, "destination"))
                return try json(["file": name])
            }))
        registry.register(RegisteredTool(name: "device-local-status", description: "Report local OS, available disk space, memory and battery.",
            parameters: "{}", isParameterless: true, execute: { _ in
                let process = ProcessInfo.processInfo
                let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                let capacity = try root?.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage
                var result: [String: Any] = ["os": process.operatingSystemVersionString,
                    "physical_memory_bytes": process.physicalMemory, "processor_count": process.processorCount,
                    "low_power_mode": process.isLowPowerModeEnabled, "thermal_state": process.thermalState.rawValue]
                if let capacity { result["available_storage_bytes"] = capacity }
                #if canImport(UIKit)
                let battery = await MainActor.run { () -> Float in
                    let device = UIDevice.current
                    let previous = device.isBatteryMonitoringEnabled
                    device.isBatteryMonitoringEnabled = true
                    defer { device.isBatteryMonitoringEnabled = previous }
                    return device.batteryLevel
                }
                if battery >= 0 { result["battery_fraction"] = battery }
                #endif
                return try json(result)
            }))
    }
}

// Import/delete/export require direct user interaction, not model-supplied paths.
struct NetRunnerWorkspaceExport: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents,
              bytes.count <= NetRunnerWorkspace.maxBytes else { throw NetRunnerWorkspaceError.tooLarge }
        self.bytes = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct NetRunnerWorkspaceSettings: View {
    @State private var files: [String] = []
    @State private var importing = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var message = ""
    @State private var pendingDelete: String?
    @State private var selectedExport: URL?
    @State private var fileDocument: NetRunnerWorkspaceExport?
    @State private var exportName = ""
    @State private var exportType: UTType = .data
    @State private var exporting = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Offline workspace").font(.headline)
            Text("Import files you want the agent to access. Copies stay in the app container and are excluded from backups.")
                .font(.caption)
            Button("Import documents or images") { importing = true }
            Text("In the Files picker, you can choose local storage or a file provider you configured, including a connected SMB server. NetRunner does not establish a server session; the selected provider may use the network even in Stella isolation mode.").font(.caption)
            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                Text("Import selected photo")
            }
            ForEach(files, id: \.self) { name in
                HStack {
                    Text(name).lineLimit(1)
                    Spacer()
                    Button("Save to Files") {
                        Task {
                            do {
                                let ticket = try await StellaAppLock.sessionTicket()
                                let data = try await NetRunnerWorkspace.shared.readForOwnerExport(name)
                                try await StellaAppLock.validateTicket(ticket)
                                exportName = name
                                exportType = UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension) ?? .data
                                fileDocument = NetRunnerWorkspaceExport(bytes: data)
                                exporting = true
                            } catch { message = error.localizedDescription }
                        }
                    }
                    Button("Share") {
                        Task {
                            do {
                                let ticket = try await StellaAppLock.sessionTicket()
                                let url = try await NetRunnerWorkspace.shared.exportURL(name)
                                try await StellaAppLock.validateTicket(ticket)
                                selectedExport = url
                            }
                            catch { message = error.localizedDescription }
                        }
                    }
                    Button(role: .destructive) { pendingDelete = name } label: {
                        Image(systemName: "trash")
                    }.accessibilityLabel("Delete " + name)
                }
            }
            if let selectedExport { ShareLink(item: selectedExport) { Text("Share selected file") } }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .task { await reload() }
        .fileExporter(isPresented: $exporting, document: fileDocument, contentType: exportType,
                      defaultFilename: exportName) { result in
            fileDocument = nil
            switch result {
            case .success: message = "The selected Files provider accepted the export."
            case .failure: message = "File export did not complete."
            }
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            Task {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw NetRunnerWorkspaceError.unsupported
                    }
                    let name = try await NetRunnerWorkspace.shared.importSelectedPhoto(data)
                    message = "Imported " + name + "."
                } catch { message = error.localizedDescription }
                selectedPhoto = nil
                await reload()
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            Task {
                do {
                    let urls = try result.get()
                    let ticket = try await StellaAppLock.sessionTicket()
                    var imported = 0
                    for url in urls.prefix(20) {
                        try await StellaAppLock.validateTicket(ticket)
                        do { _ = try await NetRunnerWorkspace.shared.importFile(url); imported += 1 }
                        catch { message = error.localizedDescription }
                    }
                    message = "Imported \(imported) of \(urls.count) selected files. Existing names are not overwritten."
                } catch { message = error.localizedDescription }
                await reload()
            }
        }
        .confirmationDialog("Delete local copy?", isPresented: Binding(get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                guard let name = pendingDelete else { return }
                pendingDelete = nil
                selectedExport = nil
                Task {
                    do {
                        try await NetRunnerWorkspace.shared.deleteFromUI(name)
                        try await StellaKnowledgeStore.shared.invalidateDocument(name)
                        await reload()
                    }
                    catch { message = error.localizedDescription; await reload() }
                }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        }
    }

    private func reload() async {
        do { files = try await NetRunnerWorkspace.shared.list() }
        catch { message = error.localizedDescription }
    }
}


// iOS exposes only Shortcuts and application actions that the owner has configured.
// The model cannot edit this list or supply an arbitrary URL or shortcut input.
enum NetRunnerShortcuts {
    static let allowlistKey = "netrunner.shortcuts.allowlist"

    static func names() -> [String] {
        let raw = UserDefaults.standard.string(forKey: allowlistKey) ?? ""
        var seen = Set<String>()
        return Array(raw.components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter {
            !$0.isEmpty && $0.utf8.count <= 160 &&
                !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) &&
                seen.insert($0).inserted
        }.prefix(30))
    }

    #if canImport(UIKit)
    @MainActor
    private static func confirmLaunch(_ name: String) async -> Bool {
        guard StellaAppLock.shared.unlocked, UIApplication.shared.applicationState == .active,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              var presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return false }
        while let next = presenter.presentedViewController { presenter = next }
        guard !(presenter is UIAlertController), presenter.viewIfLoaded?.window != nil else { return false }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: "Run approved Shortcut?",
                message: name + "\nThe Shortcut may access other apps or the network. Its actions and output are outside NetRunner's control.",
                preferredStyle: .alert)
            // A bounded confirmation is fail-closed if the view is dismissed or the app backgrounds.
            var resolved = false
            func finish(_ approved: Bool) {
                guard !resolved else { return }
                resolved = true
                continuation.resume(returning: approved)
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in finish(false) })
            alert.addAction(UIAlertAction(title: "Run", style: .default) { _ in finish(true) })
            presenter.present(alert, animated: true)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !resolved {
                    alert.dismiss(animated: true)
                    finish(false)
                }
            }
        }
    }

    @MainActor
    private static func launch(_ name: String) async throws -> String {
        try await StellaAppLock.requireUnlocked()
        guard names().contains(name), await confirmLaunch(name), names().contains(name),
              UIApplication.shared.applicationState == .active, !Task.isCancelled else {
            return failurePayload(error: "Shortcut was not approved or is not available.")
        }
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "run-shortcut"
        parts.queryItems = [URLQueryItem(name: "name", value: name)]
        guard let url = parts.url else { return failurePayload(error: "Invalid Shortcut name.") }
        try await StellaAppLock.requireUnlocked()
        let launched = await UIApplication.shared.open(url)
        return launched ? successPayload(result: "iOS accepted the Shortcut launch. Completion and output have not been verified.")
                        : failurePayload(error: "iOS did not open the Shortcut.")
    }
    #endif

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "shortcuts-list-approved", description: "List user-approved Shortcut names.",
            parameters: "{}", isParameterless: true, execute: { _ in
                successPayload(result: names().joined(separator: ", "), extras: ["approved_names": names()])
            }))
        registry.register(RegisteredTool(name: "shortcuts-launch-approved", description: "Request launch of one owner-approved Shortcut; requires an in-app confirmation.",
            parameters: "name: exact approved Shortcut name", requiredParameters: ["name"], skipFollowUp: true, execute: { args in
                guard let name = args["name"] as? String else { return failurePayload(error: "Missing Shortcut name.") }
                #if canImport(UIKit)
                return try await launch(name)
                #else
                return failurePayload(error: "Shortcut launch is only supported on iOS.")
                #endif
            }))
    }
}

struct NetRunnerShortcutsSettings: View {
    @AppStorage(NetRunnerShortcuts.allowlistKey) private var stored = ""
    @State private var draft = ""
    @State private var message = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Approved Shortcuts").font(.headline)
            Text("Enter exact names, one per line. NetRunner can ask to launch only these Shortcuts, without sending model-supplied input. Each launch requires confirmation.").font(.caption)
            NRSpokenField("Draft", text: $draft, multiline: true).frame(minHeight: 84)
                .accessibilityLabel("Approved Shortcut names")
            Button("Save approved Shortcuts") {
                stored = String(draft.prefix(5000))
                message = "Saved " + String(NetRunnerShortcuts.names().count) + " approved names."
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onAppear { draft = stored }
    }
}
