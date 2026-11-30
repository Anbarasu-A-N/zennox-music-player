#if canImport(SwiftUI) && canImport(Network)
import Foundation
import Network

/// One-shot HTTP listener on 127.0.0.1 (random port) that receives Google's OAuth redirect, as
/// Google recommends for installed apps. Accepts only GET /callback; everything else gets a page
/// and is ignored. Never reachable from other machines.
/// Thread-safe "first caller wins" flag, so a continuation is resumed exactly once.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}

final class LoopbackRedirectServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.anbarasu.zennox.oauth-loopback")
    private let lock = NSLock()
    private var waiter: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    /// Starts listening; returns the port the redirect URI must use.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let once = OnceFlag()
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if once.claim() { continuation.resume(returning: self.listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.claim() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.start(queue: queue)
        }
    }

    /// Waits for Google's redirect (or `stop()`).
    func waitForRedirect() async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(with: result)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    func stop() {
        listener.cancel()
        deliver(.failure(CancellationError()))
    }

    private func deliver(_ value: Result<URL, Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = value
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume(with: value)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let parts = (request.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
            var url: URL?
            if parts.count >= 2, parts[0] == "GET" { url = URL(string: "http://127.0.0.1" + parts[1]) }
            let isCallback = url?.path == "/callback"
            let body = isCallback
                ? "<!doctype html><meta charset=utf-8><title>Zennox</title><p style=\"font:16px -apple-system,sans-serif;margin:3em\">Done. You can return to Zennox Music Player.</p>"
                : "<!doctype html><title>Not found</title>"
            let head = "HTTP/1.1 \(isCallback ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            if isCallback, let url { self?.deliver(.success(url)) }
        }
    }
}
#endif
