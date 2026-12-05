import DrChronoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LetterCore
import SwiftUI

/// The document being made for one visit.
struct DocTarget: Identifiable, Equatable {
    let id = UUID()
    let type: DocumentType
    let appointment: Int
    let patientID: Int
    let patientName: String
    /// The visit's day, YYYY-MM-DD.
    let day: String
}

/// A finished PDF and what may be done with it.
struct OutputJob: Identifiable {
    let id = UUID()
    var type: DocumentType
    var patientID: Int
    var day: String
    var pdf: Data
    /// The patient's email address, to start the Email field with.
    var emailTo = ""
    /// Set when there is something to fax: who to, and what (which may differ from what the patient gets).
    var faxTo: Contact?
    var faxPDF: Data?
    /// Where this kind of form is sent (Settings > Documents), by fax or by email; nil when nowhere is set.
    var sendTo: FormChoice?
}

/// One line of what was done with a document.
struct OutputNote: Identifiable {
    let id = UUID()
    var text: String
    var failed = false
}

/// The documents made from a visit: reads what they need, builds the PDF, and prints, saves, emails,
/// faxes or files it. Nothing leaves the Mac until one of those buttons is clicked.
@MainActor
final class DocumentsModel: ObservableObject {
    @Published var settings: DocSettings
    @Published var imported: [DirectoryDoctor]

    // The open document
    @Published var target: DocTarget?
    @Published var patient: PatientDemographics?
    @Published var loading = false
    @Published var loadError: String?
    @Published var notice = ""
    @Published var job: OutputJob?

    // What was done with the finished PDF on screen
    @Published var notes: [OutputNote] = []
    @Published var busy = false
    @Published var savedToChart = false
    @Published var faxed = false
    @Published var sentToPlace = false
    /// Set by the preview on screen: gives the PDF with whatever has been typed into its boxes.
    var livePDF: (() -> Data?)?

    let session: Session
    let letters: LettersModel
    private var vision: [String: String] = [:]
    private var doctorName = ""

    init(session: Session, letters: LettersModel) {
        self.session = session
        self.letters = letters
        self.settings = DocSettings.load(from: AppPaths.documents)
        self.imported = ReferralDirectory.load(from: AppPaths.directory)
        session.onSignedOut.append { [weak self] in self?.close() }
    }

    var testMode: Bool { letters.cfg.testMode }

    func saveSettings() { settings.save(to: AppPaths.documents) }

    // MARK: - Files kept in Settings

    private func url(_ file: String) -> URL? {
        // Only a plain file name inside the Templates folder is ever opened.
        guard !file.isEmpty, !file.contains("/"), !file.contains("..") else { return nil }
        return AppPaths.templates.appendingPathComponent(file)
    }

    func data(_ file: String) -> Data? { url(file).flatMap { try? Data(contentsOf: $0) } }

    /// Copies a chosen file into the Templates folder and returns the name it was stored under.
    func store(_ source: URL) -> String? {
        let ext = source.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let name = UUID().uuidString + "." + (ext.isEmpty ? "pdf" : ext)
        do {
            try FileManager.default.copyItem(at: source, to: AppPaths.templates.appendingPathComponent(name))
            return name
        } catch {
            return nil
        }
    }

    /// A newly chosen form, with each field matched to the variable its name suggests.
    func newTemplate(from source: URL, label: String) -> TemplateFile? {
        guard let name = store(source), let pdf = data(name) else { return nil }
        var mapping: [String: String] = [:]
        for field in DocPDF.fieldNames(of: pdf) {
            if let key = FormVariables.guess(field: field) { mapping[field] = key }
        }
        return TemplateFile(label: label, file: name, mapping: mapping)
    }

    func fieldNames(_ t: TemplateFile) -> [String] { data(t.file).map { DocPDF.fieldNames(of: $0) } ?? [] }

    // MARK: - The referral directory

    var pool: [DirectoryDoctor] { ReferralDirectory.pool(imported: imported, book: letters.book.contacts) }

    /// Reads a CSV list of doctors into the directory. Returns what to tell the person.
    func importDoctors(from url: URL, group: String) -> String {
        guard let data = try? Data(contentsOf: url) else { return "The file could not be read." }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return "The file is not text. Save the spreadsheet as CSV first."
        }
        let found = ReferralDirectory.parse(csv: text, group: group)
        guard !found.isEmpty else {
            return "No doctors were found. The first row must name the columns (Name, Specialty, Group, Phone, Fax, Address, City, Zip)."
        }
        imported = ReferralDirectory.merge(imported, adding: found)
        ReferralDirectory.save(imported, to: AppPaths.directory)
        return "Read \(found.count) doctors. The directory now holds \(imported.count)."
    }

    func clearImported() {
        imported = []
        ReferralDirectory.save(imported, to: AppPaths.directory)
    }

    // MARK: - Opening a document

    func open(_ type: DocumentType, appointment: Int, patientID: Int, patientName: String, day: String) {
        resetOutput()
        patient = nil
        loadError = nil
        notice = ""
        vision = [:]
        target = DocTarget(type: type, appointment: appointment, patientID: patientID, patientName: patientName, day: day)
    }

    func close() {
        target = nil
        patient = nil
        job = nil
        resetOutput()
    }

    private func resetOutput() {
        job = nil
        notes = []
        busy = false
        savedToChart = false
        faxed = false
        sentToPlace = false
        livePDF = nil
    }

    /// The words of the locked note's PDF. The link is DrChrono's own short-lived download address, so it is
    /// fetched without the sign-in token.
    private static func noteText(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let text = DocPDF.text(of: data)
        return text.isEmpty ? nil : text
    }

    /// Reads the patient's details (and, for forms that use them, the vision values from the visit).
    func load() async {
        guard let wanted = target else { return }
        loading = true
        loadError = nil
        defer { if target == wanted { loading = false } }
        do {
            let p = try await letters.api.demographics(patient: wanted.patientID)
            var found: [String: String] = [:]
            var problem = ""
            if wanted.type.usesVision {
                // Looked for in turn: the Vital Flowsheet, note fields with those names, the wording of
                // the note's fields, and last the locked note's own PDF.
                func add(_ more: [String: String]) { for (k, v) in more where found[k] == nil { found[k] = v } }
                var complete: Bool { FormVariables.vision.allSatisfy { found[$0] != nil } }
                var failures: [String] = []
                var notePDF: URL?
                do {
                    let sheet = try await letters.api.flowsheet(appointment: wanted.appointment)
                    notePDF = sheet.notePDF
                    add(FormVariables.vision(note: sheet.vitals, names: settings.visionFields))
                    if sheet.unnamed {
                        failures.append("The Vital Flowsheet could not be read: sign out and sign in again in Settings > Sign-In so DrChrono grants the settings permission.")
                    }
                } catch { failures.append(session.describe(error)) }
                if !complete {
                    do {
                        let values = try await letters.api.noteValues(appointment: wanted.appointment)
                        let filled = values.filter { !$0.value.isEmpty }
                        try await letters.catalog.resolve(filled.map { $0.fieldID }, api: letters.api)
                        let named = filled.compactMap { v in letters.catalog.field(v.fieldID).map { (name: $0.name, value: v.value) } }
                        add(FormVariables.vision(note: named, names: settings.visionFields))
                        if !complete {
                            let text = named.map { $0.name + ": " + $0.value }.joined(separator: "\n")
                            add(FormVariables.vision(text: text, names: settings.visionFields))
                        }
                    } catch { failures.append(session.describe(error)) }
                }
                if !complete, let url = notePDF, let text = await Self.noteText(url) {
                    add(FormVariables.vision(text: text, names: settings.visionFields))
                }
                let missing = FormVariables.vision.filter { found[$0] == nil }
                if !missing.isEmpty {
                    problem = "Not found in this visit's note: \(missing.joined(separator: ", ")). Those boxes are left empty."
                    if let first = failures.first { problem += " " + first }
                }
            }
            let visit = try? await letters.api.visit(wanted.appointment)
            let doctor = await letters.doctorName(visit?.doctorID)
            guard target == wanted else { return }
            patient = p
            vision = found
            doctorName = doctor
            notice = problem
        } catch {
            if target == wanted { loadError = session.describe(error) }
        }
    }

    // MARK: - Building the PDF

    private var practiceLines: [String] {
        letters.cfg.letter.practiceLines.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func render(_ letter: PlainLetter) -> Data {
        DocPDF.letter(letter, letterhead: settings.letterheadURL, signature: settings.signatureURL)
    }

    private func finish(_ pdf: Data, faxTo: Contact? = nil, faxPDF: Data? = nil, sendTo: FormChoice? = nil) {
        guard let t = target, let p = patient else { return }
        resetOutput()
        guard pdf.count > 200 else {
            notes = [OutputNote(text: "The PDF could not be made.", failed: true)]
            return
        }
        job = OutputJob(type: t.type, patientID: p.id, day: t.day, pdf: pdf, emailTo: p.email, faxTo: faxTo, faxPDF: faxPDF, sendTo: sendTo)
    }

    func makeWorkExcuse() {
        guard let t = target, let p = patient else { return }
        finish(render(ShortLetters.workExcuse(patientName: p.fullName, visitDay: t.day, letter: letters.cfg.letter,
                                             docs: settings, today: Date())))
    }

    /// Two other doctors of the primary's specialty, near the patient where possible, from the same filtered list.
    func alternates(for primary: DirectoryDoctor, among list: [DirectoryDoctor]) -> [DirectoryDoctor] {
        var rng = SystemRandomNumberGenerator()
        return ReferralDirectory.alternates(primary: primary, pool: list, patientCity: patient?.city ?? "",
                                            patientZip: patient?.zip ?? "", using: &rng)
    }

    func makeReferral(primary: DirectoryDoctor, alternates: [DirectoryDoctor], reason: String) {
        guard let p = patient else { return }
        let forPatient = ShortLetters.referralForPatient(patient: p, primary: primary, alternates: alternates,
                                                        letter: letters.cfg.letter, docs: settings, today: Date())
        let fax = ShortLetters.referralFax(patient: p, primary: primary, reason: reason,
                                           letter: letters.cfg.letter, docs: settings, today: Date())
        finish(render(forPatient), faxTo: primary.contact, faxPDF: render(fax))
    }

    func makeForm(choice: FormChoice?) {
        guard let t = target, let p = patient else { return }
        let forms = settings.forms(for: t.type.id, choice: choice)
        let variables = FormVariables.values(patient: p, visitDay: t.day, today: Date(), doctorName: doctorName,
                                             practiceName: letters.cfg.letter.practiceName, practiceLines: practiceLines,
                                             vision: vision, choice: choice)
        // A picked surgery center or insurer is where the form goes; otherwise the one place set for this kind.
        let place = [choice, settings.destinations[t.type.id]].compactMap { $0 }.first { $0.canSend }
        // Every form of the packet is filled and they are put one after another.
        let filled = forms.compactMap { form in data(form.file).flatMap { DocPDF.fill($0, values: form.fieldValues(variables)) } }
        guard !filled.isEmpty else {
            resetOutput()
            let whose = choice.map { $0.name.isEmpty ? "" : " for \($0.name)" } ?? ""
            notes = [OutputNote(text: "No form has been added\(whose) yet. Add the PDF in Settings > Documents, under \(t.type.title).", failed: true)]
            return
        }
        finish(filled.count == 1 ? filled[0] : DocPDF.joinEditable(filled), sendTo: place)
        if job != nil && forms.allSatisfy({ $0.mapping.isEmpty }) {
            notes = [OutputNote(text: "This PDF has no fillable fields matched to the patient's details, so it is shown as it is. Match its fields in Settings > Documents.")]
        }
    }

    func makeHandouts(_ ids: Set<UUID>) {
        let chosen = settings.handouts.filter { ids.contains($0.id) }
        finish(DocPDF.join(chosen.compactMap { data($0.file) }))
    }

    /// A PDF made elsewhere in the app (the referrer letter), to print, save, email or file.
    func present(_ pdf: Data, type: DocumentType, patientID: Int, day: String, emailTo: String) {
        resetOutput()
        job = OutputJob(type: type, patientID: patientID, day: day, pdf: pdf, emailTo: emailTo)
    }

    // MARK: - What can be done with it

    private func say(_ text: String, failed: Bool = false) { notes.append(OutputNote(text: text, failed: failed)) }

    /// The PDF as it stands, with anything typed into its boxes on screen made part of the pages, so
    /// that what is printed, saved, sent and filed is one plain PDF that any program can open.
    private func current(_ j: OutputJob) -> Data {
        if let edited = livePDF?(), edited.count > 200 { return edited }
        return DocPDF.finished(j.pdf)
    }

    /// Once a document has gone out (printed, emailed or faxed), a copy goes in the chart, for the kinds
    /// that are kept there.
    private func chartAfterSending() async {
        guard let j = job, j.type.offersChart, !savedToChart else { return }
        await saveToChart()
    }

    func printOut() async {
        guard let j = job else { return }
        guard DocPDF.printPDF(current(j)) else { return }
        say("Sent to the printer.")
        await chartAfterSending()
    }

    func savePDF() {
        guard let j = job else { return }
        if let url = DocPDF.save(current(j), suggestedName: j.type.fileName) { say("Saved as \(url.lastPathComponent).") }
    }

    /// Files the PDF in the patient's chart (Documents). Done once for each PDF.
    func saveToChart() async {
        guard let j = job, j.type.offersChart, !savedToChart, !busy else { return }
        if testMode {
            say("TEST MODE: would save to the chart as \"\(j.type.title)\". Nothing was uploaded.")
            return
        }
        busy = true
        defer { busy = false }
        do {
            _ = try await letters.api.uploadDocument(patient: j.patientID, doctor: Int(letters.cfg.doctorID),
                                                    date: Days.iso(Date()), description: j.type.title,
                                                    filename: j.type.fileName, pdf: current(j))
            savedToChart = true
            say("Saved to the chart as \"\(j.type.title)\".")
        } catch {
            say("Not saved to the chart: " + session.describe(error), failed: true)
        }
    }

    /// The Google account must be the one mail is sent from. nil when it is; otherwise what is wrong.
    private func senderProblem() async -> String? {
        let cfg = letters.cfg
        let sender = cfg.faxFrom.trimmingCharacters(in: .whitespaces).lowercased()
        guard let signedInAs = await session.mail.signedInEmail()?.lowercased() else {
            return "This Mac is not signed in to Google (Settings > Sign-In)."
        }
        guard signedInAs == sender || cfg.faxFromIsAlias else {
            return "Google is signed in as a different address than the sender in Settings."
        }
        return nil
    }

    /// Emails a PDF as an attachment. true when Gmail took it.
    private func sendEmail(_ pdf: Data, name: String, to: String, what: String) async -> Bool {
        if testMode {
            say("TEST MODE: would email \(what) to \(to). Nothing was sent.")
            return false
        }
        busy = true
        defer { busy = false }
        if let problem = await senderProblem() {
            say("Not emailed: " + problem, failed: true)
            return false
        }
        let mime = Outbound.mime(from: letters.cfg.faxFrom, to: to,
                                 subject: settings.emailSubject.isEmpty ? "Document" : settings.emailSubject,
                                 body: settings.emailBody, attachments: [(name: name, pdf: pdf)],
                                 boundary: "FDA-\(UUID().uuidString)")
        do {
            _ = try await session.mail.send(mime: mime)
            say("Emailed to \(to).")
            return true
        } catch {
            say("Not emailed: " + session.describe(error), failed: true)
            return false
        }
    }

    enum FaxResult { case sent, test, notSent, unknown }

    /// Faxes a PDF through Nextiva. In test mode it goes to the test number, or nowhere when none is set.
    private func sendFax(_ pdf: Data, toName: String, number: String, what: String) async -> FaxResult {
        let cfg = letters.cfg
        let name = toName.isEmpty ? "the recipient" : toName
        guard let realTo = FaxRouter.address(fax: number, domain: cfg.faxDomain) else {
            say("Not faxed: \(name) has no ten-digit fax number on record.", failed: true)
            return .notSent
        }
        let testTo = FaxRouter.address(fax: cfg.faxTestNumber, domain: cfg.faxDomain)
        if cfg.testMode && testTo == nil {
            say("TEST MODE: would fax \(what) to \(name) at \(FaxNumber.pretty(number)). Nothing was sent.")
            return .notSent
        }
        busy = true
        defer { busy = false }
        if let problem = await senderProblem() {
            say("Not faxed: " + problem, failed: true)
            return .notSent
        }
        let subject = cfg.faxSubject.trimmingCharacters(in: .whitespaces)
        let mime = FaxRouter.mime(from: cfg.faxFrom, to: cfg.testMode ? (testTo ?? realTo) : realTo,
                                  subject: subject.isEmpty ? "Letter" : subject, pdf: pdf,
                                  boundary: "FDA-\(UUID().uuidString)")
        do {
            _ = try await session.mail.send(mime: mime)
            say(cfg.testMode ? "TEST MODE: \(what) for \(name) went to the test fax number instead."
                             : "Handed to Nextiva for faxing to \(name).")
            return cfg.testMode ? .test : .sent
        } catch let e as MailError {
            say("Not faxed: " + e.description, failed: true)
            // With no answer from Gmail it may have gone out; do not offer to send it again from here.
            if case .unknownOutcome = e { return .unknown }
            return .notSent
        } catch {
            say("Not faxed: " + session.describe(error), failed: true)
            return .notSent
        }
    }

    /// Emails the document to the address typed (the patient's, to start with).
    func email(to typed: String) async {
        guard let j = job, !busy else { return }
        guard let to = Outbound.emailAddress(typed) else {
            say("Not emailed: that is not a valid email address.", failed: true)
            return
        }
        if await sendEmail(current(j), name: j.type.fileName, to: to, what: j.type.title) { await chartAfterSending() }
    }

    /// Faxes the referral request to the doctor the patient is referred to. Once for each PDF.
    func fax() async {
        guard let j = job, let who = j.faxTo, let pdf = j.faxPDF, !faxed, !busy else { return }
        let result = await sendFax(pdf, toName: who.name, number: who.fax, what: "the referral request")
        if result == .sent || result == .test || result == .unknown { faxed = true }
        if result == .sent { await chartAfterSending() }
    }

    /// Sends the form to the place set for it in Settings, by fax or by email as chosen there. Once for each PDF.
    func sendToPlace() async {
        guard let j = job, let place = j.sendTo, !sentToPlace, !busy else { return }
        if place.delivery == .email {
            guard let to = Outbound.emailAddress(place.email) else {
                say("Not emailed: the address saved for \(place.name) is not a valid email address.", failed: true)
                return
            }
            if await sendEmail(current(j), name: j.type.fileName, to: to, what: j.type.title) {
                sentToPlace = true
                await chartAfterSending()
            }
        } else {
            let result = await sendFax(current(j), toName: place.name, number: place.fax, what: j.type.title)
            if result == .sent || result == .test || result == .unknown { sentToPlace = true }
            if result == .sent { await chartAfterSending() }
        }
    }
}
