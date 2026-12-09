import AppKit
import DrChronoKit
import Foundation
#if canImport(Combine)
import Combine
#endif

/// The one DrChrono sign-in and the one Google sign-in, used by every part of the app, and the settings
/// the parts share. Client secrets and tokens are in the Mac Keychain and nowhere else.
@MainActor
final class Session: ObservableObject {
    @Published var shared: SharedSettings

    // DrChrono sign-in
    @Published var clientID: String
    @Published var hasSecret: Bool
    @Published var signedIn = false
    @Published var signingIn = false
    @Published var signInMessage = ""

    // Google sign-in (Gmail, for faxing)
    @Published var googleClientID: String
    @Published var hasGoogleSecret: Bool
    /// The address this Mac is signed in to Google as ("" when it is not).
    @Published var googleEmail = ""
    @Published var googleMessage = ""
    @Published var googleSigningIn = false

    let secrets: KeychainStore
    let tokens: TokenManager
    let mail: GoogleMail

    /// Run after a sign-in, and once at launch when the app is already signed in.
    var onSignedIn: [() -> Void] = []
    var onSignedOut: [() -> Void] = []
    /// Run when the shared settings were saved.
    var onSharedChange: [(SharedSettings) -> Void] = []
    /// Opens one of the app's windows ("main", "filer", "settings"). Set by whichever window appeared last.
    var openWindow: ((String) -> Void)?

    init() {
        let secrets = KeychainStore()
        self.secrets = secrets
        self.tokens = TokenManager(secrets: secrets)
        self.mail = GoogleMail(secrets: secrets)
        self.shared = SharedSettings.load()

        // First launch: the API application's details already typed into Copay Predictor or Coding Cleanup.
        if (secrets.get("client_id") ?? "").isEmpty, let borrowed = Migration.borrowedClient {
            secrets.set("client_id", borrowed.id)
            secrets.set("client_secret", borrowed.secret)
        }
        self.clientID = secrets.get("client_id") ?? ""
        self.hasSecret = !(secrets.get("client_secret") ?? "").isEmpty
        self.googleClientID = secrets.get("google_client_id") ?? ""
        self.hasGoogleSecret = !(secrets.get("google_client_secret") ?? "").isEmpty

        // The parts register their callbacks right after this, before this task gets to run.
        Task { [weak self] in
            guard let self = self else { return }
            self.googleEmail = await self.mail.signedInEmail() ?? ""
            self.signedIn = await self.tokens.isSignedIn()
            if self.signedIn { self.onSignedIn.forEach { $0() } }
        }
    }

    func open(_ window: String) {
        openWindow?(window)
        NSApp.activate(ignoringOtherApps: true)
    }

    func saveShared() {
        shared.save()
        let s = shared
        onSharedChange.forEach { $0(s) }
    }

    func describe(_ error: Error) -> String {
        if let e = error as? DCError {
            if case .authRequired(let m) = e { authLost(m) }
            return e.description
        }
        if let e = error as? MailError { return e.description }
        return error.localizedDescription
    }

    /// DrChrono no longer accepts the sign-in. Waiting does not fix that: a person has to sign in again.
    func authLost(_ message: String) {
        guard signedIn else { return }
        signedIn = false
        signInMessage = message
        onSignedOut.forEach { $0() }
    }

    // MARK: - DrChrono

    func signIn(secret: String) async {
        guard !signingIn else { return }
        signingIn = true
        defer { signingIn = false }
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let sec = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        // If the Keychain will not take the new values the old ones would be sent instead, and DrChrono
        // would refuse them: say so rather than go on to a sign-in that cannot work.
        // A different API application has its own call allowance: a wait left over from the old one
        // does not apply to it.
        if (secrets.get("client_id") ?? "") != id { await tokens.clearWait() }
        var saved = secrets.set("client_id", id)
        if !sec.isEmpty { saved = secrets.set("client_secret", sec) && saved }
        hasSecret = !(secrets.get("client_secret") ?? "").isEmpty
        guard saved else {
            signInMessage = "The client ID and secret could not be saved to this Mac's Keychain. Quit the app, open it again, and choose Always Allow when macOS asks about the Keychain. If it still fails, delete the \"DrChronoFrontDeskAssistant\" entries in the Keychain Access app and enter them again."
            return
        }
        guard !id.isEmpty, hasSecret else {
            signInMessage = "Enter the client ID and the client secret first."
            return
        }
        saveShared()
        // DrChrono has asked this Mac to wait: signing in now would be refused and would lengthen the wait.
        let wait = await tokens.waitSeconds()
        guard wait == 0 else {
            signInMessage = DCError.rateLimited(wait).description
            return
        }
        let state = UUID().uuidString
        guard var comps = URLComponents(string: TokenManager.authorizeURL) else { return }
        comps.queryItems = [
            URLQueryItem(name: "redirect_uri", value: shared.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: id),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: TokenManager.scope),
        ]
        guard let url = comps.url else { return }
        signInMessage = "Finish signing in in your browser..."
        NSWorkspace.shared.open(url)
        do {
            let answer = try await Loopback.waitForCallback(port: shared.redirectPort)
            guard answer["state"] == state, let code = answer["code"] else {
                signInMessage = "DrChrono did not approve the sign-in" + (answer["error"].map { " (\($0))" } ?? "") + "."
                return
            }
            try await tokens.exchange(code: code, redirectURI: shared.redirectURI)
            signedIn = true
            signInMessage = "Signed in."
            onSignedIn.forEach { $0() }
        } catch {
            signInMessage = (error as? DCError)?.description ?? error.localizedDescription
        }
    }

    func signOut() async {
        await tokens.signOut()
        signedIn = false
        signInMessage = "Signed out."
        onSignedOut.forEach { $0() }
    }

    // MARK: - Google

    func googleSignIn(secret: String) async {
        guard !googleSigningIn else { return }
        googleSigningIn = true
        defer { googleSigningIn = false }
        let id = googleClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let sec = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        secrets.set("google_client_id", id)
        if !sec.isEmpty { secrets.set("google_client_secret", sec) }
        hasGoogleSecret = !(secrets.get("google_client_secret") ?? "").isEmpty
        guard !id.isEmpty else {
            googleMessage = "Enter the Google client ID first."
            return
        }
        saveShared()
        let state = UUID().uuidString
        let pkce = GoogleMail.pkce()
        guard let url = GoogleMail.authorizeURL(clientID: id, redirectURI: shared.googleRedirectURI, state: state,
                                                challenge: pkce.challenge, hint: shared.faxFrom) else { return }
        googleMessage = "Finish signing in to Google in your browser..."
        NSWorkspace.shared.open(url)
        do {
            let answer = try await Loopback.waitForCallback(port: shared.googlePort)
            guard answer["state"] == state, let code = answer["code"] else {
                googleMessage = "Google did not approve the sign-in" + (answer["error"].map { " (\($0))" } ?? "") + "."
                return
            }
            let who = try await mail.exchange(code: code, redirectURI: shared.googleRedirectURI, verifier: pkce.verifier)
            googleEmail = who
            let wanted = shared.faxFrom.trimmingCharacters(in: .whitespaces).lowercased()
            if who.lowercased() == wanted {
                googleMessage = "Signed in."
            } else if shared.faxFromIsAlias {
                googleMessage = "Signed in. Faxes will be sent as the alias \(shared.faxFrom)."
            } else {
                googleMessage = "Signed in, but not as \(shared.faxFrom). Faxes are sent only when the two match, or when that address is marked as an alias of this account."
            }
        } catch {
            googleMessage = (error as? DCError)?.description ?? (error as? MailError)?.description ?? error.localizedDescription
        }
    }

    func googleSignOut() async {
        await mail.signOut()
        googleEmail = ""
        googleMessage = "Signed out."
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
