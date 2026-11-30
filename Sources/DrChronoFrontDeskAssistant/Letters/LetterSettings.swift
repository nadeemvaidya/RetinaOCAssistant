import LetterCore
import SwiftUI

/// Settings for the referral letters (the Letters tab of the Settings window).
struct LettersSettingsTab: View {
    @EnvironmentObject var session: Session
    @EnvironmentObject var model: LettersModel
    @State private var letterheadMessage = ""

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Test mode", isOn: $model.cfg.testMode)
                TextField("Email subject", text: $model.cfg.faxSubject)
                note("In test mode no letter goes to a real recipient. With a test fax number on the Sign-In tab, each letter is faxed to that number instead; with none, sending is only simulated. Each fax is an email to 1<fax number>@\(model.cfg.faxDomain) with the letter attached as Letter.pdf. Keep the subject free of patient names.")
            } header: {
                Text("Faxing")
            }

            Section {
                Toggle("Allow saving a looked-up doctor as the chart's referring doctor", isOn: $model.cfg.writeReferringDoctor)
                note("Off: the letters part never writes to DrChrono. On: a button on the contact card fills in the Referring Doctor section of the patient's chart, only when that section is empty. DrChrono's Contacts list itself cannot be written by any app, so new referrers are listed under \"To enter in DrChrono\" in the main window.")
            } header: {
                Text("Writing to DrChrono (optional)")
            }

            Section {
                TextField("Practice name", text: $model.cfg.letter.practiceName)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Address, phone and fax (one per line)")
                    TextEditor(text: $model.cfg.letter.practiceLines)
                        .frame(height: 64)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                }
                HStack {
                    Button("Fill In from DrChrono") {
                        Task { letterheadMessage = await model.fillLetterhead() }
                    }
                    .disabled(!session.signedIn)
                    note(letterheadMessage)
                }
            } header: {
                Text("Letterhead")
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Opening sentence")
                    TextEditor(text: $model.cfg.letter.intro)
                        .frame(height: 54)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                    note("{patient} becomes the patient's name and {date} the date of the visit.")
                }
                TextField("Closing sentence", text: $model.cfg.letter.closing)
                TextField("Sign-off", text: $model.cfg.letter.signOff)
                TextField("Signature (empty = the visit's doctor in DrChrono)", text: $model.cfg.letter.signature)
                Toggle("Show ICD-10 codes after each diagnosis", isOn: $model.cfg.letter.showCodes)
                TextField("Footer on every page", text: $model.cfg.letter.footer)
            } header: {
                Text("Wording")
            }

            Section {
                TextField("Key words", text: Binding(
                    get: { model.cfg.fields.keywords.joined(separator: ", ") },
                    set: { text in
                        model.cfg.fields.keywords = text.split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    }))
                note("A note field goes in letters when its name, or its template's name, contains one of these words, unless you ticked or unticked it yourself under \"Fields from the note\" on a letter. \(model.cfg.fields.include.count) ticked and \(model.cfg.fields.exclude.count) unticked by hand.")
                Button("Forget My Ticks") {
                    model.cfg.fields.include = []
                    model.cfg.fields.exclude = []
                    model.saveConfig()
                }
                .disabled(model.cfg.fields.include.isEmpty && model.cfg.fields.exclude.isEmpty)
            } header: {
                Text("Which note fields go in the letter")
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.cfg) { _ in model.saveConfig() }
    }
}
