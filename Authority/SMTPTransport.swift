import Foundation
import Network

/// Implicit-TLS SMTP connection (port 465) using Network.framework.
final class SMTPNetworkTransport: SMTPLineTransport, @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let timeout: TimeInterval
    private var connection: NWConnection?
    private var buffer = Data()
    private let queue = DispatchQueue(label: "netrunner.smtp")

    init(host: String = "smtp.gmail.com", port: UInt16 = 465, timeout: TimeInterval = 30) {
        self.host = host
        self.port = port
        self.timeout = timeout
    }

    func open() async throws {
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tls)
        connection = c
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var resumed = false
            let finish: (Result<Void, Error>) -> Void = { r in
                guard !resumed else { return }
                resumed = true
                cont.resume(with: r)
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.success(()))
                case .failed(let e): finish(.failure(SMTPAdapterError.connection(e.localizedDescription)))
                case .cancelled: finish(.failure(SMTPAdapterError.connection("cancelled")))
                default: break
                }
            }
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(SMTPAdapterError.connection("timed out connecting to \(self.host)"))) }
        }
    }

    func write(_ text: String) async throws {
        guard let c = connection else { throw SMTPAdapterError.connection("not open") }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            c.send(content: Data(text.utf8), completion: .contentProcessed { error in
                if let error { cont.resume(throwing: SMTPAdapterError.connection(error.localizedDescription)) }
                else { cont.resume() }
            })
        }
    }

    private func receiveChunk() async throws -> Data {
        guard let c = connection else { throw SMTPAdapterError.connection("not open") }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            var resumed = false
            let finish: (Result<Data, Error>) -> Void = { r in
                guard !resumed else { return }
                resumed = true
                cont.resume(with: r)
            }
            c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                if let error { finish(.failure(SMTPAdapterError.connection(error.localizedDescription))) }
                else if let data, !data.isEmpty { finish(.success(data)) }
                else if complete { finish(.failure(SMTPAdapterError.connection("server closed the connection"))) }
                else { finish(.success(Data())) }
            }
            queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(SMTPAdapterError.connection("timed out waiting for the server"))) }
        }
    }

    private func readLine() async throws -> String {
        while true {
            if let range = buffer.range(of: Data("\r\n".utf8)) {
                let line = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                return line
            }
            guard buffer.count < 1_000_000 else { throw SMTPAdapterError.connection("reply too long") }
            buffer.append(try await receiveChunk())
        }
    }

    func readReply() async throws -> (code: Int, text: String) {
        var lines: [String] = []
        while true {
            let line = try await readLine()
            guard line.count >= 3, let code = Int(line.prefix(3)) else { throw SMTPAdapterError.connection("malformed reply") }
            lines.append(String(line.dropFirst(4)))
            if line.count == 3 || line[line.index(line.startIndex, offsetBy: 3)] == " " {
                return (code, lines.joined(separator: " "))
            }
        }
    }

    func close() {
        connection?.cancel()
        connection = nil
    }
}
