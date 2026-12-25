import Foundation
import Network
import IrisCore

/// One user-selected renderer, one file and a fresh URL for each viewing session.
@MainActor final class CastRelay {
    private let listener: NWListener
    private let peer: IPv4Address
    private let media: CastMedia
    private let total: Int64
    private let path: String
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private(set) var delivered = false
    private(set) var failed = false
    private var ready = false
    private var closed = false

    init(peer: IPv4Address, media: CastMedia, total: Int64) throws {
        self.peer = peer
        self.media = media
        self.total = total
        path = "/\(UUID().uuidString).\(media.suffix)"
        listener = try NWListener(using: .tcp)
    }

    func start(address: String) async throws -> String {
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, !self.closed,
                      case let .hostPort(.ipv4(sender), _) = connection.endpoint,
                      sender.rawValue == self.peer.rawValue else { connection.cancel(); return }
                await self.serve(connection)
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .ready: self?.ready = true
                case .failed: self?.failed = true
                default: break
                }
            }
        }
        listener.start(queue: .main)
        let timeout = ContinuousClock.now + .seconds(5)
        while !ready {
            if closed || failed || ContinuousClock.now >= timeout { throw URLError(.cannotConnectToHost) }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let port = listener.port, port.rawValue > 0 else { throw URLError(.cannotConnectToHost) }
        return "http://\(address):\(port.rawValue)\(path)"
    }

    func close() {
        closed = true
        listener.cancel()
        for client in clients.values { client.cancel() }
        clients.removeAll()
    }

    private func serve(_ c: NWConnection) async {
        let id = ObjectIdentifier(c)
        clients[id] = c
        c.start(queue: .main)
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            c.cancel()
        }
        defer { timeout.cancel(); clients[id] = nil; c.cancel() }
        do {
            var header = Data()
            while header.range(of: Data("\r\n\r\n".utf8)) == nil {
                guard header.count < 16384 else { return }
                let part: Data = try await withCheckedThrowingContinuation { continuation in
                    c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { bytes, _, _, error in
                        if let bytes, !bytes.isEmpty { continuation.resume(returning: bytes) }
                        else { continuation.resume(throwing: error ?? NWError.posix(.ECONNRESET)) }
                    }
                }
                header.append(part)
            }
            timeout.cancel()
            let lines = String(decoding: header, as: UTF8.self).components(separatedBy: "\r\n")
            let request = lines[0].split(separator: " ")
            guard request.count == 3, request[1] == path, ["GET", "HEAD"].contains(String(request[0])) else {
                try await send(c, Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
                return
            }
            let range = lines.first { $0.lowercased().hasPrefix("range:") }?.dropFirst(6).trimmingCharacters(in: .whitespaces)
            guard let bytes = CastMedia.bytes(range, total: total) else {
                try await send(c, Data("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(total)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
                return
            }
            let status = range == nil ? "200 OK" : "206 Partial Content\r\nContent-Range: bytes \(bytes.lowerBound)-\(bytes.upperBound-1)/\(total)"
            let response = "HTTP/1.1 \(status)\r\nContent-Type: video/mpeg\r\nAccept-Ranges: bytes\r\nContent-Length: \(bytes.count)\r\ntransferMode.dlna.org: Streaming\r\nConnection: close\r\n\r\n"
            try await send(c, Data(response.utf8))
            guard request[0] == "GET" else { return }
            var at = bytes.lowerBound
            while !closed && at < bytes.upperBound {
                let block: Data
                do { block = try await media.read(at..<bytes.upperBound, total: total) }
                catch { failed = true; return }
                guard !closed else { return }
                try await send(c, block)
                delivered = true
                at += Int64(block.count)
            }
        } catch { /* A new Range request often replaces a connection during seeking. */ }
    }

    private func send(_ c: NWConnection, _ bytes: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            c.send(content: bytes, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }
}
