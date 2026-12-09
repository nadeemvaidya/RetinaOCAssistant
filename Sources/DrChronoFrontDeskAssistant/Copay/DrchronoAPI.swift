import CopayCore
import DrChronoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Files the copay part keeps: ~/Library/Application Support/DrChronoFrontDeskAssistant/Copay
enum AppFiles {
    static var folder: URL { FrontDeskPaths.folder("Copay") }

    static func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// Write a file readable only by this user.
    static func writePrivate(_ data: Data, to name: String) {
        let target = url(name)
        try? data.write(to: target, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }
}

/// The copay part's own settings. The sign-in and the doctor ID are shared (see Session).
struct CopayConfig: Codable, Equatable {
    var hotAmount: Double = 300                   // amounts at or above this show the hottest colour
    var ignoredCodes: [String] = CodeFilter.defaults
    /// Codes that always count, even when a pattern above would leave them out.
    var keptCodes: [String] = CodeFilter.defaultKept
    /// The M, G and F patterns were added to the list once (a list saved before they existed gains them).
    var patternDefaultsAdded = true

    init() {}

    // Read each setting if present, so a config saved by an older version still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hotAmount = try c.decodeIfPresent(Double.self, forKey: .hotAmount) ?? 300
        ignoredCodes = try c.decodeIfPresent([String].self, forKey: .ignoredCodes) ?? CodeFilter.defaults
        keptCodes = try c.decodeIfPresent([String].self, forKey: .keptCodes) ?? CodeFilter.defaultKept
        patternDefaultsAdded = try c.decodeIfPresent(Bool.self, forKey: .patternDefaultsAdded) ?? false
        if !patternDefaultsAdded {
            for p in ["M*", "G*", "*F"] where !ignoredCodes.contains(p) { ignoredCodes.append(p) }
            patternDefaultsAdded = true
        }
    }

    static func load() -> CopayConfig {
        if let data = try? Data(contentsOf: AppFiles.url("config.json")),
           let config = try? JSONDecoder().decode(CopayConfig.self, from: data) {
            return config
        }
        return CopayConfig()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { AppFiles.writePrivate(data, to: "config.json") }
    }
}

/// The reads the copay estimates need, and the one write the payments part makes (`post`). Used from
/// the main actor only. It signs in through the app's one token manager.
@MainActor
final class DrchronoAPI {
    static let base = "https://app.drchrono.com"

    private let tokens: TokenManager
    private let session = URLSession(configuration: .ephemeral)

    init(tokens: TokenManager) {
        self.tokens = tokens
    }

    // MARK: Requests

    func get(_ path: String, query: [String: String] = [:]) async throws -> Any? {
        let full = path.hasPrefix("http") ? path : Self.base + path
        // Never send the token anywhere but drchrono.
        guard full.hasPrefix(Self.base + "/"), var components = URLComponents(string: full) else {
            throw AppError("Refusing to call \(full)")
        }
        if !query.isEmpty {
            components.queryItems = (components.queryItems ?? [])
                + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else { throw AppError("Refusing to call \(full)") }
        let label = "GET \(components.path)"
        var access = try await tokens.access()
        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 60
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request)
            } catch {
                throw DCError.network(error.localizedDescription)
            }
            let http = result.1 as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 401 {
                // One token refresh and one more try.
                if attempt == 0 {
                    access = try await tokens.refresh(ifStillUsing: access)
                    continue
                }
                throw DCError.authRequired("DrChrono rejected the access token even after a refresh. Sign in again.")
            }
            if status == 429 {
                throw DCError.rateLimited(await tokens.limited(retryAfter: Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0))
            }
            guard (200..<300).contains(status) else {
                throw DCError.http(status, label, String(String(data: result.0, encoding: .utf8)?.prefix(300) ?? ""))
            }
            if result.0.isEmpty { return nil }
            return try? JSONSerialization.jsonObject(with: result.0)
        }
        throw DCError.unexpected("request failed")
    }

    /// Thrown when a write was sent and no answer came back: it may or may not have gone through.
    struct NoAnswer: Error {}

    /// The one write this client makes: creating a record (a patient payment). Sent once. A 401 means
    /// nothing was written, so the token is refreshed and it is sent again; a dropped connection is
    /// reported as `NoAnswer` and never repeated here.
    func post(_ path: String, json body: [String: Any]) async throws -> [String: Any] {
        guard path.hasPrefix("/api/"), let url = URL(string: Self.base + path) else { throw AppError("Refusing to call \(path)") }
        let payload = try JSONSerialization.data(withJSONObject: body)
        var access = try await tokens.access()
        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 60
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = payload
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request)
            } catch {
                throw NoAnswer()
            }
            let http = result.1 as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 401 {
                if attempt == 0 {
                    access = try await tokens.refresh(ifStillUsing: access)
                    continue
                }
                throw DCError.authRequired("DrChrono rejected the access token even after a refresh. Sign in again.")
            }
            if status == 429 {
                throw DCError.rateLimited(await tokens.limited(retryAfter: Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0))
            }
            guard (200..<300).contains(status) else {
                throw DCError.http(status, "POST \(path)", String(String(data: result.0, encoding: .utf8)?.prefix(300) ?? ""))
            }
            return ((try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]) ?? [:]
        }
        throw DCError.unexpected("request failed")
    }

    /// Walk a list endpoint page by page. `each` gets the page's rows and the URL of the
    /// page after it (nil on the last page); return false from it to stop early.
    func forEachPage(_ path: String, query: [String: String] = [:],
                     each: ([[String: Any]], String?) -> Bool) async throws {
        var page = try await get(path, query: query) as? [String: Any]
        while let current = page {
            let rows = (current["results"] as? [[String: Any]]) ?? (current["data"] as? [[String: Any]]) ?? []
            let next = (current["next"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if !each(rows, next) { return }
            if let next = next {
                page = try await get(next) as? [String: Any]
            } else {
                page = nil
            }
        }
    }

    /// All pages of a list endpoint.
    func getAll(_ path: String, query: [String: String] = [:]) async throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        try await forEachPage(path, query: query) { rows, _ in
            out += rows
            return true
        }
        return out
    }
}
