import Foundation
#if canImport(Security)
import Security
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking

// Linux only (used to compile and self-test these modules away from a Mac).
extension URLSession {
    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { cont in
            dataTask(with: request) { data, response, error in
                if let data = data, let response = response {
                    cont.resume(returning: (data, response))
                } else {
                    cont.resume(throwing: error ?? URLError(.unknown))
                }
            }.resume()
        }
    }
}
#endif

// One DrChrono sign-in for the whole app. Copay Predictor, Referral Letters and ChartFiler all use this
// token manager, so there is one authorization and one place the tokens are kept (the Mac Keychain):
//  - one refresh at a time, and both new tokens are saved together at once;
//  - 400/401 from the token endpoint means a person must sign in again;
//  - 429 is never retried in a loop;
//  - nothing here logs names, dates of birth or response bodies.

public enum DCError: Error, CustomStringConvertible {
    case authRequired(String)
    case rateLimited(Int)
    /// status, "METHOD /api/path", DrChrono's explanation (shown on screen, never written to the log)
    case http(Int, String, String)
    case network(String)
    case unexpected(String)

    /// Safe for the log: no response bodies.
    public var description: String {
        switch self {
        case .authRequired(let m): return m
        case .rateLimited(let s):
            return "DrChrono's hourly call limit was reached. Try again in about \(max(1, s / 60)) min."
        case .http(let s, let what, _):
            switch s {
            case 400: return "\(what) answered 400: DrChrono refused what was sent"
            case 403: return "\(what) answered 403: the DrChrono user this app signed in as is not allowed to do this, or the API application lacks the permission (sign out and in again)"
            case 404: return "\(what) answered 404: wrong address or ID"
            default: return "\(what) answered \(s)"
            }
        case .network(let m): return "Network problem: \(m)"
        case .unexpected(let m): return m
        }
    }

    /// DrChrono's own explanation (shown on screen, never written to the log).
    public var detail: String {
        if case .http(_, _, let d) = self { return d }
        return ""
    }
}

// MARK: - Secrets

public protocol SecretStore: Sendable {
    func get(_ key: String) -> String?
    @discardableResult func set(_ key: String, _ value: String?) -> Bool
}

#if canImport(Security)
/// The Mac Keychain. Client secrets and sign-in tokens are kept here and nowhere else.
public final class KeychainStore: SecretStore, @unchecked Sendable {
    private let service: String

    public init(service: String = "DrChronoFrontDeskAssistant") { self.service = service }

    private func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    public func get(_ key: String) -> String? {
        var q = base(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    public func set(_ key: String, _ value: String?) -> Bool {
        guard let value = value, let data = value.data(using: .utf8) else {
            let s = SecItemDelete(base(key) as CFDictionary)
            return s == errSecSuccess || s == errSecItemNotFound
        }
        // Update in place when the item exists, so there is never a moment with no value stored.
        let update = SecItemUpdate(base(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var add = base(key)
        add[kSecValueData as String] = data
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
#endif

/// For the self-tests.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    public init() {}
    public func get(_ key: String) -> String? { values[key] }
    @discardableResult public func set(_ key: String, _ value: String?) -> Bool { values[key] = value; return true }
}

public func formEncode(_ p: [String: String]) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return p.sorted { $0.key < $1.key }
        .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
        .joined(separator: "&")
}

// MARK: - Tokens

struct Tokens: Codable {
    var access: String
    var refresh: String
    var expiresAt: Date
}

public actor TokenManager {
    public static let authorizeURL = "https://drchrono.com/o/authorize/"
    // No scope is sent with the sign-in, so DrChrono offers every scope the API application has.
    // The app needs: calendar, clinical, patients, billing, user (reads), and for ChartFiler's filing
    // documents, tasks, EOBs, billing notes and patient insurance (writes).
    private static let tokenURL = URL(string: "https://drchrono.com/o/token/")!   // the trailing slash matters

    private let secrets: SecretStore
    private let session: URLSession
    private var refreshing: Task<String, Error>?

    public init(secrets: SecretStore) {
        self.secrets = secrets
        self.session = URLSession(configuration: .ephemeral)
    }

    private func load() -> Tokens? {
        guard let s = secrets.get("tokens"), let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Tokens.self, from: d)
    }

    public func isSignedIn() -> Bool { load() != nil }

    public func signOut() { secrets.set("tokens", nil) }

    /// A usable access token, refreshed first when it is about to expire.
    public func access() async throws -> String {
        guard let t = load() else { throw DCError.authRequired("The app is not signed in to DrChrono.") }
        if t.expiresAt.timeIntervalSinceNow < 300 { return try await refresh(ifStillUsing: t.access) }
        return t.access
    }

    /// Called after a 401. Only one refresh runs at a time; everyone else waits for it and uses its result.
    public func refresh(ifStillUsing old: String) async throws -> String {
        if let running = refreshing { return try await running.value }
        guard let t = load() else { throw DCError.authRequired("The app is not signed in to DrChrono.") }
        if t.access != old { return t.access }          // somebody already refreshed
        let task = Task { () throws -> String in
            try await self.redeem(["grant_type": "refresh_token", "refresh_token": t.refresh])
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    /// Finishes a browser sign-in.
    public func exchange(code: String, redirectURI: String) async throws {
        _ = try await redeem(["grant_type": "authorization_code", "code": code, "redirect_uri": redirectURI])
    }

    private func redeem(_ params: [String: String]) async throws -> String {
        guard let cid = secrets.get("client_id"), !cid.isEmpty,
              let secret = secrets.get("client_secret"), !secret.isEmpty else {
            throw DCError.authRequired("The DrChrono client ID and client secret are not set.")
        }
        var p = params
        p["client_id"] = cid
        p["client_secret"] = secret
        var req = URLRequest(url: Self.tokenURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode(p).data(using: .utf8)

        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: req)
        } catch {
            throw DCError.network(error.localizedDescription)
        }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        if status == 400 || status == 401 {
            throw DCError.authRequired("DrChrono rejected the sign-in (\(status)). Waiting will not fix it: check the client ID and secret, then sign in again.")
        }
        guard (200..<300).contains(status),
              let obj = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any],
              let access = obj["access_token"] as? String,
              let refresh = obj["refresh_token"] as? String else {
            throw DCError.http(status, "POST /o/token/", "")
        }
        let seconds = (obj["expires_in"] as? NSNumber)?.doubleValue ?? 172_800
        // Both tokens are stored together, immediately: the old refresh token is already dead.
        let tokens = Tokens(access: access, refresh: refresh, expiresAt: Date().addingTimeInterval(seconds))
        guard let json = try? JSONEncoder().encode(tokens), let text = String(data: json, encoding: .utf8),
              secrets.set("tokens", text) else {
            throw DCError.unexpected("The new DrChrono tokens could not be saved to the Keychain.")
        }
        return access
    }
}

// MARK: - HTTP

/// Reading values out of DrChrono's JSON, where an ID may arrive as a number or as text.
public enum J {
    public static func int(_ v: Any?) -> Int? {
        if let s = v as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let n = v as? NSNumber { return n.intValue }
        return nil
    }

    public static func str(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let i = v as? Int { return String(i) }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    public static func bool(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let s = v as? String { return s.lowercased() == "true" }
        return false
    }
}
