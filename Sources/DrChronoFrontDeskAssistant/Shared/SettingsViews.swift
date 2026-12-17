import SwiftUI
import DrChronoKit

/// The Settings window (⌘,): one sign-in for the whole app, then a tab for each part.
struct SettingsView: View {
    @EnvironmentObject var session: Session
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        TabView {
            SignInTab().tabItem { Text("Sign-In") }
            CopaySettingsTab().tabItem { Text("Copay") }
            LettersSettingsTab().tabItem { Text("Letters") }
            DocumentsSettingsTab().tabItem { Text("Documents") }
            PaymentsSettingsTab().tabItem { Text("Payments") }
            FilerSettingsTab().tabItem { Text("Chart Filer") }
        }
        .padding(12)
        .frame(minWidth: 720, minHeight: 640)
        .onAppear { session.openWindow = { id in openWindow(id: id) } }
    }
}

/// The DrChrono sign-in, the Google sign-in used for faxing, and the settings every part shares.
struct SignInTab: View {
    @State private var hourlyLimit = TokenManager.hourlyLimit
    @EnvironmentObject var session: Session
    @EnvironmentObject var filer: FilerModel
    @State private var draft = SharedSettings()
    @State private var secret = ""
    @State private var googleSecret = ""

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// Saves what was typed on this tab. Sign-in buttons do this first, so they use what is on screen.
    private func commit() {
        draft.doctorID = draft.doctorID.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.faxFrom = draft.faxFrom.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.faxDomain = draft.faxDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft != session.shared else { return }
        session.shared = draft
        session.saveShared()
    }

    var body: some View {
        Form {
            Section {
                TextField("Client ID", text: $session.clientID)
                SecureField(session.hasSecret ? "Client secret (saved; type to replace)" : "Client secret", text: $secret)
                TextField("Redirect port", value: $draft.redirectPort, format: .number.grouping(.never))
                TextField("DrChrono calls allowed an hour", value: $hourlyLimit, format: .number.grouping(.never))
                    .onChange(of: hourlyLimit) { limit in
                        UserDefaults.standard.set(limit, forKey: TokenManager.limitKey)
                        Task { await session.tokens.limitChanged() }
                    }
                note("DrChrono allows each API application 500 calls an hour unless it has agreed to more; the count starts again at the top of each hour. The app uses at most nine tenths of this and keeps half for what people do at the front desk. To ask DrChrono for a higher limit, email api@drchrono.com with the application's name, then enter the new number here.")
                note("Use the DrChrono API application the earlier apps used (Account > API). Its redirect URIs must include \(draft.redirectURI). One sign-in serves the estimates, the letters and the chart filing. Sign in as a DrChrono user with Manage Patients, Access Billing, Show Billing Tab and Access Scheduling.")
                HStack {
                    if session.signedIn {
                        Button("Sign Out") { Task { await session.signOut() } }
                    }
                    Button(session.signedIn ? "Sign In Again" : "Sign In with DrChrono") {
                        let typed = secret
                        secret = ""
                        commit()
                        Task { await session.signIn(secret: typed) }
                    }
                    .disabled(session.signingIn)
                    if session.signingIn { ProgressView().controlSize(.small) }
                    Text(session.signInMessage.isEmpty ? (session.signedIn ? "Signed in." : "Not signed in.") : session.signInMessage)
                        .font(.callout).foregroundColor(.secondary).lineLimit(3)
                }
            } header: {
                Text("DrChrono")
            }

            Section {
                TextField("Doctor ID (empty = every doctor)", text: $draft.doctorID)
            } header: {
                Text("Schedule")
            }

            Section {
                TextField("Send from", text: $draft.faxFrom)
                Toggle("\"Send from\" is a Send-mail-as alias of the signed-in Google account", isOn: $draft.faxFromIsAlias)
                TextField("Fax domain", text: $draft.faxDomain)
                TextField("Test fax number (used in test mode; blank = only simulate)", text: $draft.faxTestNumber)
                note("Faxes go out as an email to 1<fax number>@\(draft.faxDomain) through Gmail. Nextiva accepts faxes only from the fax user's own address.")
                TextField("Google client ID", text: $session.googleClientID)
                SecureField(session.hasGoogleSecret ? "Google client secret (saved; type to replace)" : "Google client secret", text: $googleSecret)
                TextField("Google redirect port", value: $draft.googlePort, format: .number.grouping(.never))
                note("A Google \"Desktop app\" client. The only permission asked for is sending mail; the app cannot read the mailbox.")
                HStack {
                    if !session.googleEmail.isEmpty {
                        Button("Sign Out") { Task { await session.googleSignOut() } }
                    }
                    Button(session.googleEmail.isEmpty ? "Sign In to Google" : "Sign In Again") {
                        let typed = googleSecret
                        googleSecret = ""
                        commit()
                        Task { await session.googleSignIn(secret: typed) }
                    }
                    .disabled(session.googleSigningIn)
                    if session.googleSigningIn { ProgressView().controlSize(.small) }
                    Text(session.googleMessage.isEmpty
                         ? (session.googleEmail.isEmpty ? "Not signed in." : "Signed in as \(session.googleEmail).")
                         : session.googleMessage)
                        .font(.callout).foregroundColor(.secondary).lineLimit(3)
                }
            } header: {
                Text("Faxing (Gmail and Nextiva)")
            }

            Section {
                HStack {
                    Button("Run the Check") { Task { await filer.runAPICheck() } }
                        .disabled(!session.signedIn)
                    note("One read of each kind the app makes; nothing is changed. 200 means the call works. 403 means the signed-in DrChrono user lacks a permission.")
                }
                ForEach(filer.checkResults, id: \.self) { line in
                    Text(line).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            } header: {
                Text("Check DrChrono access")
            }

            Section {
                HStack {
                    note("Client secrets and sign-ins are kept in the Mac Keychain.")
                    Spacer()
                    Button("Save") { commit() }
                        .disabled(draft == session.shared)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { draft = session.shared }
        .onDisappear { commit() }
    }
}
