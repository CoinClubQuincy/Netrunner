import Foundation
import SwiftUI
import UIKit
import Citadel
import NIOCore
import NIOSSH
import SwiftTerm

// NetRunner Terminus — the native terminal surface.
//
// Bridges a live, Vault-authenticated SSH session (resolved from an opaque handle in
// NetRunnerSSHSessionRegistry — never from credential material) to a SwiftTerm TerminalView:
//   • SSH stdout/stderr  -> terminalView.feed(byteArray:)
//   • user keystrokes    -> TTYStdinWriter.write(...)  (TerminalViewDelegate.send)
//   • resize             -> TTYStdinWriter.changeSize(...)
// The private key is never in scope here; this layer only ever holds a session handle.

@MainActor
public final class NetRunnerSSHTerminalController: NSObject, TerminalViewDelegate {
    public let terminalView: TerminalView
    private let registry: NetRunnerSSHSessionRegistry
    private var writer: TTYStdinWriter?
    private var ptyTask: Task<Void, Never>?
    public private(set) var isConnected = false
    public var onClosed: (() -> Void)?

    public init(frame: CGRect = CGRect(x: 0, y: 0, width: 480, height: 640),
                registry: NetRunnerSSHSessionRegistry = .shared) {
        self.terminalView = TerminalView(frame: frame, font: nil)
        self.registry = registry
        super.init()
        self.terminalView.terminalDelegate = self
    }

    /// Opens an interactive PTY over the session named by `handle`.
    public func start(handle: String) {
        guard ptyTask == nil else { return }
        guard let client = registry.client(for: handle) else {
            terminalView.feed(text: "\r\n[netrunner] ssh session not found\r\n")
            return
        }
        let term = terminalView.getTerminal()
        let cols = term.cols
        let rows = term.rows
        ptyTask = Task { [weak self] in
            await self?.runPTY(client: client, cols: cols, rows: rows)
        }
    }

    public func stop() {
        ptyTask?.cancel()
        ptyTask = nil
        writer = nil
    }

    private func runPTY(client: SSHClient, cols: Int, rows: Int) async {
        let request = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: "xterm-256color",
            terminalCharacterWidth: cols,
            terminalRowHeight: rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])
        )
        do {
            try await client.withPTY(request) { inbound, outbound in
                await MainActor.run {
                    self.writer = outbound
                    self.isConnected = true
                }
                for try await chunk in inbound {
                    let buffer: ByteBuffer
                    switch chunk {
                    case .stdout(let b): buffer = b
                    case .stderr(let b): buffer = b
                    }
                    let bytes = buffer.getBytes(at: buffer.readerIndex, length: buffer.readableBytes) ?? []
                    await MainActor.run {
                        self.terminalView.feed(byteArray: ArraySlice(bytes))
                    }
                }
            }
        } catch {
            await MainActor.run {
                self.terminalView.feed(text: "\r\n[netrunner] ssh session ended: \(error)\r\n")
            }
        }
        await MainActor.run {
            self.isConnected = false
            self.writer = nil
            self.onClosed?()
        }
    }

    // MARK: - TerminalViewDelegate

    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard let writer else { return }
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)
        Task { try? await writer.write(buffer) }
    }

    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard let writer else { return }
        Task { try? await writer.changeSize(cols: newCols, rows: newRows, pixelWidth: 0, pixelHeight: 0) }
    }

    public func setTerminalTitle(source: TerminalView, title: String) {}
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    public func scrolled(source: TerminalView, position: Double) {}
    public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    public func bell(source: TerminalView) {}
    public func clipboardCopy(source: TerminalView, content: Data) {}
    public func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// SwiftUI wrapper for the SwiftTerm terminal.
public struct NetRunnerTerminalRepresentable: UIViewRepresentable {
    let controller: NetRunnerSSHTerminalController
    public init(controller: NetRunnerSSHTerminalController) { self.controller = controller }
    public func makeUIView(context: Context) -> TerminalView { controller.terminalView }
    public func updateUIView(_ uiView: TerminalView, context: Context) {}
}

@MainActor
public final class NetRunnerTerminusSessionModel: ObservableObject {
    public let controller: NetRunnerSSHTerminalController
    private let handle: String
    public init(handle: String) {
        self.handle = handle
        self.controller = NetRunnerSSHTerminalController()
    }
    public func start() { controller.start(handle: handle) }
    public func stop() { controller.stop() }
}

/// A full interactive terminal view bound to an SSH session handle.
public struct NetRunnerTerminusSessionView: View {
    private let title: String
    @StateObject private var model: NetRunnerTerminusSessionModel

    public init(handle: String, title: String) {
        self.title = title
        _model = StateObject(wrappedValue: NetRunnerTerminusSessionModel(handle: handle))
    }

    public var body: some View {
        NetRunnerTerminalRepresentable(controller: model.controller)
            .background(Color.black)
            .ignoresSafeArea(.container, edges: .bottom)
            .navigationTitle(title)
            .onAppear { model.start() }
            .onDisappear { model.stop() }
    }
}
