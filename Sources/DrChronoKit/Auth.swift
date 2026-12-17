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
            return "DrChrono's call limit was reached and it asked this Mac to wait. Nothing is wrong with the sign-in: leave the app alone and try again in about \(max(1, (s + 59) / 60)) min."
        case .http(let s, let what, _):
            switch s {
            case 400: return "\(what) answered 400: DrChrono refused what was sent"
            case 401: return "\(what) answered 401 even after the sign-in was renewed: DrChrono refused this one request. The sign-in itself is still good, so the app stays signed in; try again in a moment"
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
///
/// Everything is kept in ONE Keychain item and read once each time the app starts. macOS asks for the
/// Keychain password for every item an app reads after the app has been rebuilt, so with one item it
/// asks once, where a separate item for each secret meant a dozen prompts.
public final class KeychainStore: SecretStore, @unchecked Sendable {
    private let service: String
    private let lock = NSLock()
    /// The secrets, once read. nil until the first use.
    private var cache: [String: String]?
    private static let vault = "all-secrets"

    public init(service: String = "DrChronoFrontDeskAssistant") { self.service = service }

    private func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    private func read(_ key: String) -> (value: Data?, status: OSStatus) {
        var q = base(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        return (status == errSecSuccess ? out as? Data : nil, status)
    }

    @discardableResult
    private func write(_ key: String, _ data: Data) -> Bool {
        // Update in place when the item exists, so there is never a moment with no value stored.
        let update = SecItemUpdate(base(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        if update != errSecItemNotFound {
            // The item is there but cannot be changed, which happens when an earlier build of the app made
            // it and macOS no longer counts this build as its owner. Replace it rather than keep a value
            // nobody can update (a stale client secret would make every sign-in fail).
            guard SecItemDelete(base(key) as CFDictionary) == errSecSuccess else { return false }
        }
        var add = base(key)
        add[kSecValueData as String] = data
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// The names of the separate items earlier builds kept, so they can be gathered into the one item.
    private func oldAccounts() -> [String] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let rows = out as? [[String: Any]] else { return [] }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }.filter { $0 != Self.vault }
    }

    /// Reads the one item. The first time after an update from an earlier build, the separate items are
    /// read (macOS asks for each, that once) and gathered into it. Must be called with the lock held.
    private func load() -> [String: String] {
        if let c = cache { return c }
        let found = read(Self.vault)
        if let data = found.value {
            // Something unreadable in the item is of no use to anyone: start again from empty.
            let all = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
            cache = all
            return all
        }
        // Refused or unreadable: use nothing this time, and do not write over what is stored.
        guard found.status == errSecItemNotFound else { return [:] }
        var all: [String: String] = [:]
        for account in oldAccounts() {
            if let data = read(account).value, let text = String(data: data, encoding: .utf8) { all[account] = text }
        }
        cache = all
        if !all.isEmpty, let data = try? JSONEncoder().encode(all) { write(Self.vault, data) }
        return all
    }

    public func get(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return load()[key]
    }

    @discardableResult
    public func set(_ key: String, _ value: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var all = load()
        // When the Keychain could not be read just now, nothing is saved: writing would wipe what is there.
        guard cache != nil else { return false }
        if all[key] == value { return true }
        all[key] = value
        guard let data = try? JSONEncoder().encode(all), write(Self.vault, data) else { return false }
        cache = all
        return true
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
    /// Everything the app asks DrChrono for at sign-in. `settings` has to be asked for by name: without it
    /// the names of the Vital Flowsheet entries (/api/custom_vitals) cannot be read. The rest are the reads
    /// the schedule needs and the writes for filing documents, tasks, EOBs, new charts and payments.
    public static let scope = ["user:read", "user:write", "calendar:read", "calendar:write",
                               "patients:read", "patients:write", "patients:summary:read", "patients:summary:write",
                               "billing:read", "billing:write", "billing:patient-payment:read", "billing:patient-payment:write",
                               "clinical:read", "clinical:write", "tasks:read", "tasks:write",
                               "settings:read"].joined(separator: " ")
    private static let tokenURL = URL(string: "https://drchrono.com/o/token/")!   // the trailing slash matters

    /// What to tell a person when DrChrono's token address answers 400 or 401, by the reason it gives.
    static func refusal(status: Int, error: String, signingIn: Bool) -> String {
        let code = error.isEmpty ? "\(status)" : "\(status), \(error)"
        switch error {
        case "invalid_client":
            return "DrChrono does not recognise the client ID and client secret stored on this Mac (\(code)). Enter both again in Settings > Sign-In, exactly as shown on DrChrono's API page, then sign in."
        case "invalid_grant" where signingIn:
            return "DrChrono refused to finish the sign-in (\(code)). The redirect address in Settings > Sign-In must match the one registered for the API application exactly. Check it, then sign in again."
        case "invalid_grant":
            return "The saved DrChrono sign-in is no longer valid (\(code)). Sign in again in Settings > Sign-In."
        default:
            return "DrChrono rejected the sign-in (\(code)). Waiting will not fix it: check the client ID and secret, then sign in again."
        }
    }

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
        // DrChrono said to wait (429, from any part of the app): nothing is sent until the wait is over.
        // Every call it would have refused counts against the allowance and keeps this Mac locked out.
        let wait = waitSeconds()
        if wait > 0 { throw DCError.rateLimited(wait) }
        // Every part of the app asks here before each call, so this is where calls are spaced out and
        // counted against the hour's allowance (see CallPacer).
        switch takeTurn() {
        case .wait(let seconds):
            block(seconds)
            throw DCError.rateLimited(seconds)
        case .go(let after):
            if after > 0 { try await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000)) }
        }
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

    // When DrChrono's token address answers 429 it wants this Mac to stop asking for a while. Asking
    // again (every waiting file and every refresh of the schedule would) only keeps the block going, so
    // nothing is sent there until the wait is over. Remembered across restarts of the app.
    private static let waitKey = "drchrono.tokenAddressBlockedUntil"

    /// How many seconds DrChrono still wants this Mac to wait before signing in or refreshing; 0 when free.
    public func waitSeconds() -> Int {
        let until = UserDefaults.standard.double(forKey: Self.waitKey)
        return max(0, Int((until - Date().timeIntervalSince1970).rounded(.up)))
    }

    /// Any part of the app that gets a 429 from DrChrono reports it here, with the Retry-After it was
    /// given (0 when none). Everything then stops calling DrChrono for that long: at least two minutes,
    /// ten when DrChrono gave no time, at most an hour. Returns the seconds to wait.
    @discardableResult
    public func limited(retryAfter: Int) -> Int {
        // A short Retry-After means "too fast": wait just that long. A long one means the hour's allowance
        // is gone: wait it out. With none given, a minute.
        block(retryAfter > 0 ? min(retryAfter + 2, 3600) : 60)
        return waitSeconds()
    }

    private func block(_ seconds: Int) {
        let until = Date().timeIntervalSince1970 + Double(seconds)
        if until > UserDefaults.standard.double(forKey: Self.waitKey) {
            UserDefaults.standard.set(until, forKey: Self.waitKey)
        }
    }

    // The pacer, with the last hour's calls kept on disk so that quitting and reopening the app does not
    // forget what has already been spent.
    private static let callsKey = "drchrono.callTimes"
    private var pacer: CallPacer?
    private var unsaved = 0
    private var savedAt = 0.0

    private func readPacer(_ now: Double) {
        guard pacer == nil else { return }
        let kept = (UserDefaults.standard.array(forKey: Self.callsKey) as? [Double]) ?? []
        pacer = CallPacer(limit: Self.hourlyLimit, recent: kept.filter { $0 > now - 3600 && $0 <= now + 120 })
    }

    /// DrChrono's hourly limit for the API application this Mac signs in with: 500 unless DrChrono has
    /// raised it (Settings > Sign-In).
    public static let limitKey = "drchrono.hourlyLimit"
    public static var hourlyLimit: Int {
        let set = UserDefaults.standard.integer(forKey: limitKey)
        return set >= 100 ? min(set, 100_000) : 500
    }

    /// Takes a newly entered limit into use.
    public func limitChanged() {
        pacer?.limit = Self.hourlyLimit
    }

    /// Whether work nobody is waiting for (a refresh, a sync, a held batch) may start now: not while
    /// DrChrono has asked for a wait, and not once about half of the hour's calls are spent.
    public func roomForUnattended() -> Bool {
        let now = Date().timeIntervalSince1970
        readPacer(now)
        return waitSeconds() == 0 && (pacer?.roomForUnattended(now: now) ?? true)
    }

    private func takeTurn() -> CallPacer.Turn {
        let now = Date().timeIntervalSince1970
        readPacer(now)
        let turn = pacer!.next(now: now)
        unsaved += 1
        if unsaved >= 15 || now - savedAt > 10 {
            UserDefaults.standard.set(pacer!.recent, forKey: Self.callsKey)
            unsaved = 0
            savedAt = now
        }
        return turn
    }

    /// How many calls the app has made to DrChrono since the top of the hour, and how many it allows itself.
    public func callsThisHour() -> (used: Int, allowed: Int) {
        let now = Date().timeIntervalSince1970
        readPacer(now)
        return (pacer?.used(now: now) ?? 0, pacer?.allowed ?? 450)
    }

    /// A person says the wait is over (they have checked, or switched to another DrChrono application).
    public func clearWait() {
        UserDefaults.standard.removeObject(forKey: Self.waitKey)
        UserDefaults.standard.removeObject(forKey: Self.callsKey)
        pacer = nil
    }

    private func redeem(_ params: [String: String]) async throws -> String {
        let wait = waitSeconds()
        if wait > 0 { throw DCError.rateLimited(wait) }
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
        if status == 429 {
            let asked = Int((result.1 as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0
            let seconds = min(max(asked, 600), 3600)          // at least ten minutes, at most an hour
            UserDefaults.standard.set(Date().timeIntervalSince1970 + Double(seconds), forKey: Self.waitKey)
            throw DCError.rateLimited(seconds)
        }
        if status == 400 || status == 401 {
            // DrChrono's own word for what was wrong (invalid_client, invalid_grant ...). Never a patient detail.
            let word = ((try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any])?["error"] as? String ?? ""
            throw DCError.authRequired(Self.refusal(status: status, error: word, signingIn: params["grant_type"] == "authorization_code"))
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
