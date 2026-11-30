import DrChronoKit
import Foundation
import Network
import UserNotifications

/// Catches the redirect after a browser sign-in, on this Mac only (127.0.0.1), and only while a sign-in is running.
enum Loopback {
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func first() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if fired { return false }
            fired = true
            return true
        }
    }

    static func waitForCallback(port: Int, timeout: TimeInterval = 240) async throws -> [String: String] {
        guard (1024...65535).contains(port), let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw DCError.unexpected("the redirect port must be between 1024 and 65535")
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: nwPort)
        let listener: NWListener
        do {
            listener = try NWListener(using: params)
        } catch {
            throw DCError.unexpected("port \(port) could not be opened for the sign-in (is Coding Cleanup or one of the earlier apps signing in right now?): \(error.localizedDescription)")
        }
        let gate = Gate()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String: String], Error>) in
            let finish: (Result<[String: String], Error>) -> Void = { result in
                guard gate.first() else { return }
                listener.cancel()
                cont.resume(with: result)
            }
            listener.newConnectionHandler = { conn in
                conn.start(queue: .global())
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                    let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let firstLine = request.components(separatedBy: "\r\n").first ?? ""
                    let parts = firstLine.components(separatedBy: " ")
                    var found: [String: String] = [:]
                    if parts.count >= 2, let comps = URLComponents(string: "http://localhost" + parts[1]),
                       comps.path == "/callback" {
                        for q in comps.queryItems ?? [] { found[q.name] = q.value ?? "" }
                    }
                    let done = found["code"] != nil || found["error"] != nil
                    let body = found["code"] != nil
                        ? "<h3>Signed in. You can close this tab and go back to Front Desk Assistant.</h3>"
                        : "<h3>The sign-in did not finish. Go back to Front Desk Assistant and try again.</h3>"
                    let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                        + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in conn.cancel() })
                    if done { finish(.success(found)) }
                }
            }
            listener.stateUpdateHandler = { state in
                if case .failed(let e) = state {
                    finish(.failure(DCError.unexpected("the sign-in listener failed (is another app using port \(port)?): \(e.localizedDescription)")))
                }
            }
            listener.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                finish(.failure(DCError.unexpected("the sign-in was not finished within \(Int(timeout / 60)) minutes")))
            }
        }
    }
}

/// macOS notifications. They need the built app (a bare `swift run` has no bundle and stays silent).
enum Notifier {
    static var available: Bool { Bundle.main.bundleIdentifier != nil }

    static func askPermission() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// The text never contains a patient's name or a file name: a notification can show on a locked screen.
    static func post(title: String, body: String) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}
