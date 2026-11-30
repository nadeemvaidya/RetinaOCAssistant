import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

// Gmail, for faxing: an email with the PDF attached, sent to 1<ten digits>@nextivafax.com from the fax
// user's own address. One Google sign-in serves both the referral letters and ChartFiler's surgery-center faxes.

public enum MailError: Error, CustomStringConvertible {
    case notSignedIn(String)
    case rejected(Int)
    /// No answer came back, so the email may or may not have gone out.
    case unknownOutcome(String)
    case network(String)

    public var description: String {
        switch self {
        case .notSignedIn(let m): return m
        case .rejected(let s): return s == 403
            ? "Gmail answered 403: this Google account is not allowed to send through the Gmail API"
            : "Gmail answered \(s)"
        case .unknownOutcome(let m): return "Gmail did not answer (\(m)); the fax may or may not have been sent - check the Sent folder before sending it again"
        case .network(let m): return "network problem: \(m)"
        }
    }
}

struct GoogleTokens: Codable {
    var access: String
    var refresh: String
    var expiresAt: Date
    var email: String
}

/// Gmail sign-in (Google's flow for desktop apps, with PKCE) and sending.
/// The only Gmail permission asked for is "send email"; the app cannot read the mailbox.
public actor GoogleMail {
    public static let scope = "openid email https://www.googleapis.com/auth/gmail.send"
    private static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    private static let userInfoURL = URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!
    private static let sendURL = URL(string: "https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/send?uploadType=media")!

    private let secrets: SecretStore
    private let session: URLSession

    public init(secrets: SecretStore) {
        self.secrets = secrets
        self.session = URLSession(configuration: .ephemeral)
    }

    private func load() -> GoogleTokens? {
        guard let s = secrets.get("google_tokens"), let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(GoogleTokens.self, from: d)
    }

    private func save(_ t: GoogleTokens) throws {
        guard let d = try? JSONEncoder().encode(t), let s = String(data: d, encoding: .utf8),
              secrets.set("google_tokens", s) else {
            throw MailError.notSignedIn("The Google sign-in could not be saved to the Keychain.")
        }
    }

    /// The address this Mac is signed in to Google as, or nil.
    public func signedInEmail() -> String? { load()?.email }

    public func signOut() { secrets.set("google_tokens", nil) }

    #if canImport(CryptoKit)
    /// A random secret for one sign-in and the value derived from it that goes in the sign-in address.
    public static func pkce() -> (verifier: String, challenge: String) {
        func url64(_ d: Data) -> String {
            d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        var bytes = [UInt8](repeating: 0, count: 48)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        let verifier = url64(Data(bytes))
        let challenge = url64(Data(SHA256.hash(data: Data(verifier.utf8))))
        return (verifier, challenge)
    }
    #endif

    public static func authorizeURL(clientID: String, redirectURI: String, state: String, challenge: String, hint: String) -> URL? {
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        c?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "login_hint", value: hint),
        ]
        return c?.url
    }

    private func credentials() throws -> (id: String, secret: String) {
        guard let id = secrets.get("google_client_id"), !id.isEmpty else {
            throw MailError.notSignedIn("The Google client ID is not set.")
        }
        return (id, secrets.get("google_client_secret") ?? "")
    }

    private func post(_ params: [String: String]) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: Self.tokenURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode(params).data(using: .utf8)
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: req)
        } catch {
            throw MailError.network(error.localizedDescription)
        }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        let obj = ((try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]) ?? [:]
        return (status, obj)
    }

    /// Finishes a browser sign-in. Returns the address that signed in.
    public func exchange(code: String, redirectURI: String, verifier: String) async throws -> String {
        let cred = try credentials()
        var params = ["grant_type": "authorization_code", "code": code, "redirect_uri": redirectURI,
                      "client_id": cred.id, "code_verifier": verifier]
        if !cred.secret.isEmpty { params["client_secret"] = cred.secret }
        let (status, obj) = try await post(params)
        guard (200..<300).contains(status), let access = obj["access_token"] as? String else {
            throw MailError.notSignedIn("Google did not accept the sign-in (\(status)). Check the Google client ID and secret.")
        }
        guard let refresh = obj["refresh_token"] as? String else {
            throw MailError.notSignedIn("Google did not give this app permission to keep sending. Sign in again and approve the request.")
        }
        var req = URLRequest(url: Self.userInfoURL)
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let info: (Data, URLResponse)
        do {
            info = try await session.data(for: req)
        } catch {
            throw MailError.network(error.localizedDescription)
        }
        let who = ((try? JSONSerialization.jsonObject(with: info.0)) as? [String: Any])?["email"] as? String ?? ""
        guard !who.isEmpty else { throw MailError.notSignedIn("Google did not say which address signed in.") }
        let seconds = (obj["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        try save(GoogleTokens(access: access, refresh: refresh, expiresAt: Date().addingTimeInterval(seconds), email: who))
        return who
    }

    private func refreshed(_ t: GoogleTokens) async throws -> GoogleTokens {
        let cred = try credentials()
        var params = ["grant_type": "refresh_token", "refresh_token": t.refresh, "client_id": cred.id]
        if !cred.secret.isEmpty { params["client_secret"] = cred.secret }
        let (status, obj) = try await post(params)
        if status == 400 || status == 401 {
            throw MailError.notSignedIn("Google no longer accepts the saved sign-in. Sign in to Google again in Settings.")
        }
        guard (200..<300).contains(status), let access = obj["access_token"] as? String else {
            throw MailError.rejected(status)
        }
        var next = t
        next.access = access
        next.expiresAt = Date().addingTimeInterval((obj["expires_in"] as? NSNumber)?.doubleValue ?? 3600)
        if let r = obj["refresh_token"] as? String { next.refresh = r }     // Google usually keeps the old one
        try save(next)
        return next
    }

    /// Hands one finished email to Gmail. Returns Gmail's message ID.
    /// It is sent once: when no answer comes back the outcome is reported as unknown, never retried.
    public func send(mime: Data) async throws -> String {
        guard var t = load() else { throw MailError.notSignedIn("This Mac is not signed in to Google.") }
        if t.expiresAt.timeIntervalSinceNow < 120 { t = try await refreshed(t) }
        for attempt in 0..<2 {
            var req = URLRequest(url: Self.sendURL)
            req.httpMethod = "POST"
            req.timeoutInterval = 180
            req.setValue("Bearer \(t.access)", forHTTPHeaderField: "Authorization")
            req.setValue("message/rfc822", forHTTPHeaderField: "Content-Type")
            req.httpBody = mime
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: req)
            } catch {
                let neverSent: [URLError.Code] = [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed]
                if let code = (error as? URLError)?.code, neverSent.contains(code) {
                    throw MailError.network(error.localizedDescription)
                }
                throw MailError.unknownOutcome(error.localizedDescription)
            }
            let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 && attempt == 0 {
                t = try await refreshed(t)      // a 401 means Gmail took nothing, so one more try is safe
                continue
            }
            guard (200..<300).contains(status) else { throw MailError.rejected(status) }
            let obj = ((try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]) ?? [:]
            return (obj["id"] as? String) ?? "sent"
        }
        throw MailError.rejected(401)
    }
}
