import AppKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Combine)
import Combine
#endif
import LetterCore

/// The letter being reviewed.
struct Draft {
    let visit: VisitSummary
    var patient: PatientInfo
    var doctorName: String
    var diagnoses: [Diagnosis]
    /// What was found for the visit by name: vision and eye pressures, and what is planned next
    /// (nextVisit, nextDil, nextProcOD, nextProcOS).
    var measured: [String: String] = [:]
    /// Every filled-in field of the note, each marked in or out of the letter.
    var items: [NoteItem]
    /// Opening sentence, diagnoses, plan and closing sentence. The same for every recipient; editable.
    var body = ""
    /// true once a person has typed in the letter, so the app stops rewriting it.
    var edited = false
    /// What happened for each recipient the last time Fax was clicked.
    var results: [UUID: String] = [:]
    var sending = false
    var message = ""
    var failed = false
    var warning = ""
}

/// The visit whose letter is open.
struct LetterTarget: Identifiable, Equatable {
    /// The appointment's DrChrono ID.
    let id: Int
    let patientID: Int
    /// As shown on the schedule; kept in memory only.
    let patientName: String
}

/// Referral letters: each patient's referrers, and the letter that is faxed to them once the visit's
/// note is locked. Nothing is faxed without a click on Fax and a confirmation that lists the recipients.
@MainActor
final class LettersModel: ObservableObject {
    @Published var cfg: Config

    /// Each patient's referrers, by DrChrono patient ID: the people the letters go to (ticked) and the
    /// ones DrChrono suggests (the chart's referring doctor and primary care physician).
    @Published var referrers: [Int: [Candidate]] = [:]
    @Published var referrerErrors: [Int: String] = [:]
    @Published var loadingReferrers: Set<Int> = []

    // The open letter
    @Published var target: LetterTarget?
    @Published var draft: Draft?
    @Published var draftLoading = false
    @Published var draftError: String?

    /// Contacts that still have to be typed into DrChrono.
    @Published var toEnter: [Contact] = []
    /// Goes up whenever the sent log changes, so the schedule redraws its Fax Letter buttons.
    @Published private(set) var logVersion = 0

    let session: Session
    let api: DrChrono
    let catalog: FieldCatalog
    private let icd: ICDLookup
    let book: RecipientBook
    private let log: SentLog

    private var doctorNames: [Int: String] = [:]

    init(session: Session) {
        self.session = session
        self.api = DrChrono(tokens: session.tokens)
        self.catalog = FieldCatalog(file: AppPaths.fields)
        self.icd = ICDLookup(file: AppPaths.icd)
        let book = RecipientBook(file: AppPaths.recipients)
        self.book = book
        self.log = SentLog(file: AppPaths.sent)
        var cfg = Config.load(from: AppPaths.config)
        LettersModel.apply(session.shared, to: &cfg)
        self.cfg = cfg
        self.toEnter = book.toEnter
        session.onSharedChange.append { [weak self] shared in
            guard let self = self else { return }
            var cfg = self.cfg
            LettersModel.apply(shared, to: &cfg)
            self.cfg = cfg
            self.saveConfig()
        }
        session.onSignedOut.append { [weak self] in
            self?.referrers = [:]
            self?.referrerErrors = [:]
            self?.close()
        }
    }

    /// The sign-in ports and the fax sender are entered once for the whole app.
    private static func apply(_ shared: SharedSettings, to cfg: inout Config) {
        cfg.redirectPort = shared.redirectPort
        cfg.googlePort = shared.googlePort
        cfg.doctorID = shared.doctorID
        cfg.faxFrom = shared.faxFrom
        cfg.faxFromIsAlias = shared.faxFromIsAlias
        cfg.faxDomain = shared.faxDomain
        cfg.faxTestNumber = shared.faxTestNumber
    }

    func saveConfig() {
        cfg.save(to: AppPaths.config)
    }

    private func describe(_ error: Error) -> String { session.describe(error) }

    /// Ready, faxed, or "check the Sent folder", for the button on the schedule.
    func state(appointment: Int) -> LetterState {
        log.state(appointment: appointment)
    }

    // MARK: - A patient's referrers

    /// Adds what DrChrono suggests for this patient to the list, without disturbing what is already on it.
    private func merge(patient: PatientInfo) {
        let fresh = Recipients.candidates(previous: book.previous(patient: patient.id), patient: patient,
                                          book: book.contacts)
        guard var have = referrers[patient.id] else {
            referrers[patient.id] = fresh
            return
        }
        for c in fresh where !have.contains(where: { $0.id == c.id || nameKey($0.contact.name) == nameKey(c.contact.name) }) {
            have.append(c)
        }
        referrers[patient.id] = have
    }

    /// Reads the chart's referring doctor and primary care physician, and what this patient's letters
    /// went to before. Once per patient while the app is open; the letter reads the chart again.
    func loadReferrers(patient id: Int) async {
        guard session.signedIn, referrers[id] == nil, !loadingReferrers.contains(id) else { return }
        loadingReferrers.insert(id)
        defer { loadingReferrers.remove(id) }
        do {
            let patient = try await api.patient(id)
            merge(patient: patient)
            referrerErrors[id] = nil
        } catch {
            referrerErrors[id] = describe(error)
        }
    }

    /// Tries again after a failed read.
    func reloadReferrers(patient id: Int) async {
        referrerErrors[id] = nil
        await loadReferrers(patient: id)
    }

    /// The ticked referrers are this patient's letter recipients from now on. Kept in recipients.json
    /// (doctors' names and fax numbers by DrChrono patient ID; no patient names).
    private func remember(patient id: Int) {
        let chosen = (referrers[id] ?? []).filter { $0.selected }.map { $0.contact }
        book.remember(patient: id, recipients: chosen)
        toEnter = book.toEnter
    }

    func setSelected(patient: Int, _ id: UUID, _ on: Bool) {
        guard let i = referrers[patient]?.firstIndex(where: { $0.id == id }) else { return }
        referrers[patient]?[i].selected = on
        remember(patient: patient)
    }

    func setFax(patient: Int, _ id: UUID, _ fax: String) {
        guard let i = referrers[patient]?.firstIndex(where: { $0.id == id }),
              referrers[patient]?[i].contact.fax != fax else { return }
        referrers[patient]?[i].contact.fax = fax
        // Only complete ten-digit numbers are kept, so a half-typed number is never saved for the patient.
        if referrers[patient]?[i].selected == true { remember(patient: patient) }
    }

    /// Adds a referrer for this patient (ticked when it has a usable fax number) and to the address book.
    func addReferrer(patient: Int, _ contact: Contact) {
        let stored = book.upsert(contact)
        var list = referrers[patient] ?? []
        if let i = list.firstIndex(where: { $0.contact.isSame(as: stored) || $0.id == stored.id }) {
            list[i].contact = stored
            list[i].selected = stored.faxIsUsable
        } else {
            list.append(Candidate(contact: stored, origin: .added, selected: stored.faxIsUsable))
        }
        referrers[patient] = list
        remember(patient: patient)
    }

    /// Takes a referrer off this patient's list. The contact stays in the address book.
    func removeReferrer(patient: Int, _ id: UUID) {
        referrers[patient]?.removeAll { $0.id == id }
        remember(patient: patient)
    }

    func markEntered(_ id: UUID, _ entered: Bool) {
        book.setNeedsEntry(id, !entered)
        toEnter = book.toEnter
    }

    // MARK: - One letter

    func doctorName(_ id: Int?) async -> String {
        guard let id = id else { return "" }
        if let hit = doctorNames[id] { return hit }
        let name = (try? await api.doctorName(id)) ?? ""
        if !name.isEmpty { doctorNames[id] = name }
        return name
    }

    private func makeBody(_ d: Draft) -> String {
        LetterWriter.body(patientName: d.patient.fullName, visitDay: d.visit.day, diagnoses: d.diagnoses,
                          plan: d.items.filter { $0.included }.map { $0.text }, settings: cfg.letter,
                          measured: d.measured)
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

    /// The vision, pinhole and eye pressure values for a visit. Looked for in turn: the Vital Flowsheet,
    /// note fields with those names, the wording of the note's fields, and last the locked note's own PDF.
    /// `failures` says what could not be read, in words a person can act on.
    func measurements(appointment: Int) async -> (found: [String: String], failures: [String]) {
        let names = DocSettings.load(from: AppPaths.documents).visionFields
        var found: [String: String] = [:]
        var failures: [String] = []
        func add(_ more: [String: String]) { for (k, v) in more where found[k] == nil { found[k] = v } }
        var complete: Bool { FormVariables.measured.allSatisfy { found[$0] != nil } }
        var everything: Bool { FormVariables.named.allSatisfy { found[$0] != nil } }
        var notePDF: URL?
        do {
            let sheet = try await api.flowsheet(appointment: appointment)
            notePDF = sheet.notePDF
            add(FormVariables.vision(note: sheet.vitals, names: names))
            if sheet.unnamed {
                failures.append("The Vital Flowsheet could not be read: sign out and sign in again in Settings > Sign-In so DrChrono grants the settings permission.")
            }
        } catch { failures.append(describe(error)) }
        if !everything {
            do {
                let values = try await api.noteValues(appointment: appointment)
                let filled = values.filter { !$0.value.isEmpty }
                try await catalog.resolve(filled.map { $0.fieldID }, api: api)
                let named = filled.compactMap { v in catalog.field(v.fieldID).map { (name: $0.name, value: v.value) } }
                add(FormVariables.vision(note: named, names: names))
                if !complete {
                    add(FormVariables.vision(text: named.map { $0.name + ": " + $0.value }.joined(separator: "\n"), names: names))
                }
            } catch { failures.append(describe(error)) }
        }
        if !complete, let url = notePDF, let text = await Self.noteText(url) {
            add(FormVariables.vision(text: text, names: names))
        }
        return (found, failures)
    }

    /// What the After Visit Summary says: the same fields, in the same order, as the referrer letter,
    /// without the sentences written to a doctor. `locked` is false while the note can still change.
    func summaryBody(appointment: Int, patientName: String) async throws -> (body: String, locked: Bool, empty: Bool) {
        guard let visit = try await api.visit(appointment) else {
            throw DCError.unexpected("DrChrono did not return this visit.")
        }
        let values = try await api.noteValues(appointment: visit.id)
        try await catalog.resolve(values.filter { !$0.value.isEmpty }.map { $0.fieldID }, api: api)
        let items = NoteText.items(values: values, catalog: catalog, rules: cfg.fields)
        let names = await icd.names(for: visit.icd10)
        let measured = await measurements(appointment: visit.id).found
        let plan = items.filter { $0.included }.map { $0.text }
        let body = LetterWriter.body(patientName: patientName, visitDay: visit.day,
                                     diagnoses: visit.icd10.map { Diagnosis(code: $0, name: names[ICD.key($0)] ?? "") },
                                     plan: plan, settings: cfg.letter, measured: measured, wording: false)
        return (body, visit.locked, plan.isEmpty)
    }

    /// Opens the letter for a visit (from the Fax Letter button on the schedule).
    /// A patient's recent visits, latest first, for the patient search on the main window. Looks back a year
    /// at a time, up to three years, and stops at the first year that has a visit.
    func recentVisits(patient: Int) async -> (visits: [VisitSummary], problem: String) {
        let today = Date()
        do {
            for w in LastVisit.windows(today: today) {
                let found = LastVisit.recent(try await api.visits(patient: patient, from: w.from, to: w.to), today: Days.iso(today))
                if !found.isEmpty { return (found, "") }
            }
            return ([], "No visit in the last three years.")
        } catch {
            return ([], session.describe(error))
        }
    }

    func open(appointment: Int, patientID: Int, patientName: String) {
        target = LetterTarget(id: appointment, patientID: patientID, patientName: patientName)
        Task { await loadDraft() }
    }

    func close() {
        target = nil
        draft = nil
        draftError = nil
        draftLoading = false
    }

    /// Reads the visit, the chart and the note, and writes the letter.
    func loadDraft() async {
        guard let wanted = target else { return }
        draft = nil
        draftError = nil
        draftLoading = true
        defer { if target == wanted { draftLoading = false } }
        do {
            // Read fresh: the schedule may be a few minutes old.
            guard let visit = try await api.visit(wanted.id) else {
                throw DCError.unexpected("DrChrono did not return this visit.")
            }
            guard visit.locked else {
                if target == wanted {
                    draftError = "The note for this visit is not locked in DrChrono. The letter is written once it is locked."
                }
                return
            }
            // The referring doctor on the chart may have changed since the schedule was loaded.
            let patient = try await api.patient(visit.patientID)
            let values = try await api.noteValues(appointment: visit.id)
            try await catalog.resolve(values.filter { !$0.value.isEmpty }.map { $0.fieldID }, api: api)
            let items = NoteText.items(values: values, catalog: catalog, rules: cfg.fields)
            let names = await icd.names(for: visit.icd10)
            let doctor = await doctorName(visit.doctorID)
            let eyes = await measurements(appointment: visit.id)
            let measured = eyes.found
            guard target == wanted else { return }        // the person closed it or opened another

            merge(patient: patient)
            referrerErrors[patient.id] = nil
            var d = Draft(visit: visit, patient: patient, doctorName: doctor,
                          diagnoses: visit.icd10.map { Diagnosis(code: $0, name: names[ICD.key($0)] ?? "") },
                          items: items)
            d.measured = measured
            d.body = makeBody(d)
            var warnings: [String] = []
            if values.isEmpty {
                warnings.append("DrChrono returned no note fields for this visit, so the plan is empty. Type it in, or check the API application's permissions.")
            } else if !items.contains(where: { $0.included }) {
                warnings.append("No note field is chosen for the letter yet. Tick the ones to include under \"Fields from the note\".")
            }
            if LetterWriter.examSentence(measured).isEmpty {
                warnings.append("The vision and eye pressures were not found for this visit, so that sentence is left out."
                                + (eyes.failures.first.map { " " + $0 } ?? ""))
            }
            if visit.icd10.isEmpty { warnings.append("The visit has no diagnosis codes.") }
            else if d.diagnoses.contains(where: { $0.name.isEmpty }) { warnings.append("Some diagnosis names could not be looked up; the codes are shown instead.") }
            d.warning = warnings.joined(separator: " ")
            draft = d
        } catch {
            if target == wanted { draftError = describe(error) }
        }
    }

    /// Ticks or unticks a note field. The choice is remembered for every later letter.
    func setField(_ fieldID: Int, included: Bool) {
        let known = draft?.items.first { $0.id == fieldID }
        cfg.fields.set(fieldID, included: included, template: known?.template ?? "", name: known?.name ?? "")
        saveConfig()
        guard var d = draft, let i = d.items.firstIndex(where: { $0.id == fieldID }) else { return }
        d.items[i].included = included
        if !d.edited { d.body = makeBody(d) }
        draft = d
    }

    /// Puts a field just before another (it was dragged there). The order is remembered for every patient.
    func moveField(_ fieldID: Int, before target: Int) {
        guard var d = draft else { return }
        d.items = cfg.fields.move(fieldID, before: target, in: d.items)
        saveConfig()
        if !d.edited { d.body = makeBody(d) }
        draft = d
    }

    /// Moves a field up or down in the letter. The order is remembered for every patient.
    func moveField(_ fieldID: Int, up: Bool) {
        guard var d = draft else { return }
        d.items = cfg.fields.move(fieldID, up: up, in: d.items)
        saveConfig()
        if !d.edited { d.body = makeBody(d) }
        draft = d
    }

    /// Throws away any typing and writes the letter again from the note.
    func rebuildBody() {
        guard var d = draft else { return }
        d.body = makeBody(d)
        d.edited = false
        draft = d
    }

    func setBody(_ text: String) {
        guard draft != nil, draft?.body != text else { return }
        draft?.body = text
        draft?.edited = true
    }

    func content(for c: Candidate) -> LetterContent? {
        guard let d = draft else { return nil }
        return LetterWriter.content(recipientName: c.contact.name, recipientFax: c.contact.fax, patient: d.patient,
                                    visitDay: d.visit.day, body: d.body, doctorName: d.doctorName,
                                    settings: cfg.letter, today: Date())
    }

    /// The letter as it would be faxed to the first ticked recipient (or, with none ticked, to nobody in particular).
    func previewPDF() -> Data {
        guard let d = draft else { return Data() }
        let who = (referrers[d.patient.id] ?? []).first { $0.selected }
            ?? Candidate(contact: Contact(name: "", fax: ""), origin: .added, selected: false)
        guard let c = content(for: who) else { return Data() }
        let images = DocSettings.load(from: AppPaths.documents)
        return LetterPDF.render(c, letterhead: images.letterheadURL, signature: images.signatureURL)
    }

    /// After looking at Gmail's Sent folder and finding the fax did NOT go out: allow it to be sent again.
    func clearUnknown() {
        guard let d = draft else { return }
        log.clearUnknown(appointment: d.visit.id)
        draft?.results = [:]
        logVersion += 1
    }

    func sentFaxes() -> [SentFax] {
        guard let d = draft else { return [] }
        return log.faxes(appointment: d.visit.id)
    }

    /// Faxes the letter to every ticked recipient: one email to Nextiva per recipient, each with its own letter.
    func send() async {
        guard let d = draft, !d.sending else { return }
        let chosen = (referrers[d.patient.id] ?? []).filter { $0.selected }
        guard !chosen.isEmpty else {
            draft?.message = "Tick at least one recipient."
            draft?.failed = true
            return
        }
        draft?.sending = true
        draft?.message = ""
        draft?.failed = false
        draft?.results = [:]
        defer {
            draft?.sending = false
            logVersion += 1
        }

        func stop(_ text: String) {
            draft?.message = text
            draft?.failed = true
        }

        if d.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return stop("The letter is empty. Nothing was faxed.")
        }
        // The note must still be locked: an unlocked note is being changed.
        do {
            guard let fresh = try await api.visit(d.visit.id), fresh.locked else {
                return stop("The note is no longer locked in DrChrono. Nothing was faxed; close this letter and open it again once it is locked.")
            }
            if fresh.icd10 != d.visit.icd10 {
                return stop("The diagnoses changed in DrChrono since this letter was written. Nothing was faxed; close this letter and open it again.")
            }
        } catch {
            return stop("DrChrono could not be reached to confirm the note is still locked. Nothing was faxed. " + describe(error))
        }

        let mail = session.mail
        let testNumber = FaxRouter.address(fax: cfg.faxTestNumber, domain: cfg.faxDomain)
        let simulate = cfg.testMode && testNumber == nil
        if !simulate {
            // Nextiva accepts faxes only from the fax user's own address, so the sender must be that account.
            let sender = cfg.faxFrom.trimmingCharacters(in: .whitespaces).lowercased()
            guard let signedInAs = await mail.signedInEmail()?.lowercased() else {
                return stop("This Mac is not signed in to Google (Settings). Nothing was faxed.")
            }
            // Gmail keeps a From address only when it is the account itself or one of its verified aliases.
            guard signedInAs == sender || cfg.faxFromIsAlias else {
                return stop("Google is signed in as a different address than the fax sender in Settings. Nothing was faxed.")
            }
        }

        var problems = 0
        // What really went out in this run (never test faxes): kept for the copy saved to the chart.
        var faxed: [(name: String, fax: String)] = []
        var firstCopy: Data?
        let subject = cfg.faxSubject.trimmingCharacters(in: .whitespaces)
        for c in chosen {
            let name = c.contact.name.isEmpty ? "this recipient" : c.contact.name
            guard let realTo = FaxRouter.address(fax: c.contact.fax, domain: cfg.faxDomain) else {
                draft?.results[c.id] = "Not faxed: the fax number is not a ten-digit number"
                problems += 1
                continue
            }
            if log.outcomeUnknown(appointment: d.visit.id, fax: c.contact.fax) {
                draft?.results[c.id] = "Not sent again: an earlier try got no answer from Gmail. Look in Gmail's Sent folder first."
                problems += 1
                continue
            }
            if !cfg.testMode && log.alreadySent(appointment: d.visit.id, fax: c.contact.fax) {
                draft?.results[c.id] = "Already faxed for this visit; not sent again"
                continue
            }
            if simulate {
                draft?.results[c.id] = "TEST MODE: would fax to \(FaxNumber.pretty(c.contact.fax)). Nothing was sent."
                continue
            }
            guard let letter = content(for: c) else { continue }
            let images = DocSettings.load(from: AppPaths.documents)
            let pdf = LetterPDF.render(letter, letterhead: images.letterheadURL, signature: images.signatureURL)
            guard pdf.count > 200 else {
                draft?.results[c.id] = "Not faxed: the letter could not be made into a PDF"
                problems += 1
                continue
            }
            let to = cfg.testMode ? (testNumber ?? realTo) : realTo
            let mime = FaxRouter.mime(from: cfg.faxFrom, to: to, subject: subject.isEmpty ? "Letter" : subject,
                                      pdf: pdf, boundary: "RL-\(UUID().uuidString)")
            do {
                let gmailID = try await mail.send(mime: mime)
                log.record(SentFax(appointment: d.visit.id, patient: d.patient.id, recipient: c.contact.name,
                                   fax: c.contact.fax, at: Date(), gmailID: gmailID, test: cfg.testMode))
                draft?.results[c.id] = cfg.testMode
                    ? "TEST MODE: the letter for \(name) went to the test fax number instead"
                    : "Handed to Nextiva for faxing"
                if !cfg.testMode {
                    faxed.append((c.contact.name, c.contact.fax))
                    if firstCopy == nil { firstCopy = pdf }
                }
            } catch let e as MailError {
                if case .unknownOutcome = e { log.recordUnknown(appointment: d.visit.id, fax: c.contact.fax) }
                draft?.results[c.id] = "Not faxed: " + e.description
                problems += 1
            } catch {
                draft?.results[c.id] = "Not faxed: " + error.localizedDescription
                problems += 1
            }
        }

        // The faxed letter goes in the chart, with a page saying when and to whom it was sent.
        var chartLine = ""
        if let copy = firstCopy, !faxed.isEmpty {
            let record = DocPDF.letter(ShortLetters.faxRecord(recipients: faxed, at: Date()), letterhead: nil, signature: nil)
            let whole = DocPDF.join([copy, record])
            do {
                _ = try await api.uploadDocument(patient: d.patient.id, doctor: Int(cfg.doctorID), date: Days.iso(Date()),
                                                 description: "Referrer Letter (faxed)", filename: "ReferrerLetter.pdf",
                                                 pdf: whole.count > 200 ? whole : copy)
                chartLine = " A copy was saved to the chart with a record of when and to whom it was faxed."
            } catch {
                chartLine = " THE COPY WAS NOT SAVED TO THE CHART: " + describe(error)
                    + " Use \"Print, Save, Email…\" and Save to Chart to file it by hand."
            }
        }

        if problems > 0 {
            stop("\(problems) of \(chosen.count) could not be faxed. See each recipient." + chartLine)
        } else if simulate {
            draft?.message = "Test mode: nothing was sent. Enter a test fax number in Settings to send real test faxes."
        } else {
            draft?.message = "Sent means the email was handed to Gmail. Nextiva emails \(cfg.faxFrom) when each fax goes through or fails." + chartLine
        }
    }

    /// Optional, and only when switched on in Settings: fill in the chart's empty Referring Doctor section.
    func saveToChart(_ contact: Contact, patient: Int) async -> String {
        guard cfg.writeReferringDoctor else { return "Writing to DrChrono is switched off in Settings." }
        do {
            try await api.setReferringDoctor(patient: patient, contact: contact)
            return "Saved as the referring doctor on this patient's chart."
        } catch {
            return "Not saved: " + describe(error)
        }
    }

    // MARK: - NPI registry

    func lookup(text: String, state: String, organization: Bool) async -> (results: [Contact], message: String) {
        do {
            let found = try await NPIRegistry.search(text: text, state: state, organization: organization)
            return (found, found.isEmpty ? "Nobody matched. Try just the name, fewer words, or clear the state." : "")
        } catch {
            return ([], describe(error))
        }
    }

    /// Fills in the letterhead from the first office in DrChrono. It is only a starting point to edit.
    func fillLetterhead() async -> String {
        do {
            guard let office = try await api.offices().first else { return "DrChrono returned no offices." }
            if !office.name.isEmpty { cfg.letter.practiceName = office.name }
            cfg.letter.practiceLines = office.lines.joined(separator: "\n")
            saveConfig()
            return "Filled in from DrChrono. Check it and edit as needed."
        } catch {
            return describe(error)
        }
    }

    func copy(_ text: String) { session.copy(text) }
}
