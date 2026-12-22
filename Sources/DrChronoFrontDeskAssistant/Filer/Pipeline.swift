import ChartFilerCore
import CryptoKit
import Foundation

enum LogKind: String {
    case info, ok, review, error, simulated
}

/// Where a PDF goes when the app has finished with it.
struct Folders {
    /// The folder the PDF was saved into (this Mac's watched folder or fax folder).
    let root: URL
    /// The folder both Macs share, when one is set and can be reached.
    let shared: URL?

    init(root: URL, sharedPath: String = "") {
        self.root = root
        var isDir: ObjCBool = false
        if !sharedPath.isEmpty, FileManager.default.fileExists(atPath: sharedPath, isDirectory: &isDir), isDir.boolValue {
            shared = URL(fileURLWithPath: sharedPath)
        } else {
            shared = nil
        }
    }

    /// PDFs being worked on are kept on this Mac, outside every watched and shared folder.
    var processing: URL { AppPaths.processing }
    var filed: URL { (shared ?? root).appendingPathComponent("Filed Successfully", isDirectory: true) }
    var originals: URL { filed.appendingPathComponent("Originals", isDirectory: true) }
    var duplicates: URL { filed.appendingPathComponent("Duplicates", isDirectory: true) }
    /// With a shared folder, PDFs that could not be filed are collected in it. Without one they stay where they were saved.
    var notFiled: URL? { shared?.appendingPathComponent("Not Filed", isDirectory: true) }
    var simulated: URL { root.appendingPathComponent("Simulated (test mode)", isDirectory: true) }

    func ensure() {
        for u in [filed, simulated] + (notFiled.map { [$0] } ?? []) {
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        }
    }

    /// A name nobody is using in `dir`: "name.pdf", then "name (2).pdf", "name (3).pdf"...
    static func free(_ dir: URL, _ name: String) -> URL {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var candidate = dir.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }

    /// Moves without ever overwriting. Returns where the file ended up.
    @discardableResult
    static func move(_ src: URL, to dir: URL, as name: String) -> URL? {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = free(dir, name)
        do {
            try FileManager.default.moveItem(at: src, to: dest)
            return dest
        } catch {
            return nil
        }
    }
}

/// What the app tells the person at the Mac after a file.
struct FileOutcome {
    /// Parts for which nothing was uploaded; the file is back in the watched folder.
    var unfiled = 0
    /// Filed, but something still needs a look (the DrChrono task could not be created).
    var attention = 0
    /// Saved in the fax folder but not faxed.
    var unfaxed = 0
    /// Insurance cards now waiting for a person to confirm them.
    var cards = 0
}

/// One filed EOB or prior authorization, waiting for its Front Office task.
private final class FollowUp {
    let index: Int
    let patient: PatientRecord
    let kind: DocKind
    let piece: URL
    var documentID: Int?
    var title = ""
    var details: [String] = []
    /// What the app already did in DrChrono for this document.
    var actions: [String] = []
    /// What a person should check or do by hand.
    var problems: [String] = []
    /// A person asked for this task when filing the document by hand: it is made even when the tasks
    /// for EOBs and prior authorizations are switched off.
    var asked = false

    init(index: Int, patient: PatientRecord, kind: DocKind, piece: URL, documentID: Int?) {
        self.index = index; self.patient = patient; self.kind = kind; self.piece = piece; self.documentID = documentID
    }

    func note(groupMissing: String?) -> String {
        var lines: [String] = []
        let doc = documentID.map { " (document \($0))" } ?? ""
        switch kind {
        case .eob:
            lines.append("ChartFiler filed this EOB in the chart\(doc). Please post it to the visit's billing.")
        case .priorAuth:
            lines.append("ChartFiler filed this prior authorization in the chart\(doc). Please enter it in the patient's Authorizations section.")
        case .general, .insuranceCard:
            lines.append(asked
                ? "ChartFiler could not match this document to a chart by itself; a person filed it in this chart by hand\(doc). Please file, process and notate it."
                : "ChartFiler filed this document in the chart\(doc).")
        }
        if !details.isEmpty { lines.append("Read from the document: " + details.joined(separator: " | ")) }
        if !actions.isEmpty { lines.append("Already done by ChartFiler: " + actions.joined(separator: "; ") + ".") }
        if !problems.isEmpty { lines.append("Please check: " + problems.joined(separator: "; ") + ".") }
        if let g = groupMissing {
            lines.append("The user group \"\(g)\" was not found in DrChrono, so this task was assigned to the user ChartFiler signs in as.")
        }
        lines.append("DrChrono patient ID \(patient.id).")
        return lines.joined(separator: "\n")
    }
}

/// Everything known about the one file being worked on.
private final class Job {
    let staged: URL
    let originalName: String
    let cfg: Config
    let folders: Folders
    /// true when the PDF was saved in the fax folder
    let isFax: Bool
    let data: Data
    let sha: String
    /// Short stand-in for the file in the log (file names can contain patient names).
    let ref: String
    let saveDate: SimpleDate

    var simulated = false
    var visits: [Visit] = []
    var confidentPatients: [Int] = []
    var followUps: [FollowUp] = []
    /// Parts for which nothing was uploaded. Any entry here keeps the file in the watched folder.
    var failures: [(kind: String, reason: String, patient: Int?)] = []
    /// For a failure a person can settle by choosing the chart (by its place in `failures`): which patient
    /// on the document it is, how the document names them, and whether a new chart could be made.
    var choosable: [Int: (block: Int, who: String, canCreate: Bool)] = [:]
    /// Filed, but a person still has to look.
    var attention: [(src: URL, kind: String, reason: String, patient: Int?)] = []
    /// Local filing is done last, after every DrChrono call has succeeded.
    var moves: [(src: URL, dir: URL, name: String, key: String?)] = []
    /// Why the PDF was not faxed (fax folder only).
    var notFaxed: [String] = []
    var auths: [(src: URL, key: String, patient: PatientRecord, auth: PriorAuth, document: Int?, known: Bool)] = []

    init(staged: URL, originalName: String, cfg: Config, root: URL, isFax: Bool) throws {
        let bytes = try Data(contentsOf: staged)
        let digest = Pipeline.sha(bytes)
        self.staged = staged
        self.originalName = originalName
        self.cfg = cfg
        self.folders = Folders(root: root, sharedPath: cfg.sharedFolder)
        self.isFax = isFax
        self.data = bytes
        self.sha = digest
        self.ref = String(digest.prefix(8))
        let attrs = try? FileManager.default.attributesOfItem(atPath: staged.path)
        self.saveDate = SimpleDate((attrs?[.modificationDate] as? Date) ?? Date())
    }

    /// In test mode the app writes to DrChrono only for the test patient.
    func allowed(_ patient: Int?) -> Bool {
        if !cfg.testMode { return true }
        guard let p = patient, let test = cfg.testPatientID else { return false }
        return p == test
    }
}

final class Pipeline {
    private let api: DrChrono
    private let mail: GoogleMail
    private let resolver: Resolver
    private let store: LocalStore
    private let log: (LogKind, String) -> Void
    private var taskStatusID: Int?
    private var userID: Int?
    private var groupName: String?
    private var groupID: Int?

    init(api: DrChrono, mail: GoogleMail, store: LocalStore, log: @escaping (LogKind, String) -> Void) {
        self.api = api
        self.mail = mail
        self.resolver = Resolver(api: api)
        self.store = store
        self.log = log
    }

    /// The fingerprint that identifies a file whatever it is called.
    static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isTransient(_ e: Error) -> Bool {
        guard let d = e as? DCError else { return false }
        switch d {
        case .authRequired, .rateLimited, .network: return true
        default: return false
        }
    }

    /// What may be said about an error in the log: DrChrono errors by status, anything else by kind only
    /// (a local file error would otherwise carry a file name, and file names can contain patient names).
    private static func say(_ e: Error) -> String {
        (e as? DCError)?.description ?? "local problem (\(type(of: e)))"
    }

    private static func fileSafe(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = s.components(separatedBy: bad).joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return cleaned.isEmpty ? "Unknown" : String(cleaned.prefix(60))
    }

    /// Nothing was uploaded for this file (or this patient's part of it).
    /// `detail` is DrChrono's own explanation: shown in the app, kept out of the log.
    private func fail(_ job: Job, kind: DocKind, _ reason: String, patient: Int? = nil, detail: String = "") {
        log(.review, "File \(job.ref): NOT filed - \(reason)")
        job.failures.append((kind.label, detail.isEmpty ? reason : "\(reason) (\(detail))", patient))
    }

    // MARK: fax

    private func notFaxed(_ job: Job, _ reason: String) {
        log(.review, "File \(job.ref): NOT sent - \(reason)")
        job.notFaxed.append(reason)
    }

    /// Sends the whole PDF to the one surgery center named in it, the way Settings says for that center:
    /// by fax (an email to Nextiva's fax address) or as an email attachment to the center's own address.
    private func sendFax(_ job: Job, text: String) async {
        let cfg = job.cfg
        // The file name decides when it names a center; the PDF's text is used only when it does not.
        let choice = FaxRouter.choose(fileName: job.originalName, text: text, recipients: cfg.faxRecipients)
        guard let center = choice.center else {
            notFaxed(job, choice.problem)
            return
        }
        let byEmail = center.delivery == .email
        guard var to = FaxRouter.destination(for: center, domain: cfg.faxDomain) else {
            notFaxed(job, byEmail
                ? "the email address saved for \(center.name) is not a valid address"
                : "the fax number saved for \(center.name) is not a ten-digit number")
            return
        }
        var testNote = ""
        var asFax = !byEmail
        if cfg.testMode {
            // In test mode nothing reaches a surgery center, whichever way it is normally sent.
            guard let test = FaxRouter.address(fax: cfg.faxTestNumber, domain: cfg.faxDomain) else {
                log(.simulated, "TEST MODE - File \(job.ref): would \(byEmail ? "email" : "fax") to \(center.name)")
                return
            }
            to = test
            asFax = true
            testNote = " (TEST MODE: sent to the test fax number instead)"
        }
        let key = "\(job.sha)|\(asFax ? "fax" : "email")|\(to.lowercased())"
        if store.done(key) != nil { return }

        // Nextiva accepts faxes only from the fax user's own address, and Gmail keeps a From address only
        // when it is the account itself or one of its aliases, so the sender must be that account.
        let sender = cfg.faxFrom.trimmingCharacters(in: .whitespaces).lowercased()
        let signedIn = (await mail.signedInEmail() ?? "").lowercased()
        guard !signedIn.isEmpty else {
            notFaxed(job, "this Mac is not signed in to Google (Settings)")
            return
        }
        // Anything else Gmail silently replaces, and Nextiva would then refuse the fax.
        guard signedIn == sender || cfg.faxFromIsAlias else {
            notFaxed(job, "Google is signed in as a different address than the sender in Settings (if that address is an alias of this account, say so in Settings)")
            return
        }
        let subject = cfg.faxSubject.trimmingCharacters(in: .whitespaces)
        let mime = FaxRouter.mime(from: cfg.faxFrom, to: to, subject: subject.isEmpty ? "Surgical Forms" : subject,
                                  pdf: job.data, body: asFax ? "" : cfg.emailBody.trimmingCharacters(in: .whitespacesAndNewlines),
                                  boundary: "ChartFiler-\(UUID().uuidString)")
        do {
            let id = try await mail.send(mime: mime)
            store.markDone(key, id)
            log(.ok, asFax
                ? "File \(job.ref): emailed to Nextiva for faxing to \(center.name)\(testNote) (Gmail message \(id))"
                : "File \(job.ref): emailed to \(center.name) (Gmail message \(id))")
        } catch {
            notFaxed(job, "the email \(asFax ? "to Nextiva " : "")was not sent - " + ((error as? MailError)?.description ?? "unexpected problem"))
        }
    }

    // MARK: one file

    func process(staged: URL, originalName: String, cfg: Config, root: URL, isFax: Bool) async throws -> FileOutcome {
        let job = try Job(staged: staged, originalName: originalName, cfg: cfg, root: root, isFax: isFax)
        job.folders.ensure()

        if store.done("\(job.sha)|finished") != nil {
            // Already in the chart. A form saved in the surgical forms folder again (under a name that says
            // which center, after it was not sent the first time) is still sent: once to each place at most.
            if isFax { await sendFax(job, text: "") }
            let place = Folders.move(staged, to: job.folders.duplicates, as: originalName) ?? staged
            log(.info, "File \(job.ref): this exact file was already filed; set aside as a duplicate")
            for reason in job.notFaxed {
                store.add(ReviewItem(filePath: place.path, originalName: originalName, kind: "Fax", reason: reason,
                                     patientID: nil, taskID: nil, sha: job.sha, unfiled: false, fromFax: true))
            }
            return FileOutcome(unfiled: 0, attention: 0, unfaxed: job.notFaxed.count)
        }

        let pdf: LoadedPDF
        do {
            pdf = try PDFWork.load(staged)
        } catch {
            fail(job, kind: .general, Self.say(error))
            if isFax { notFaxed(job, "the PDF could not be opened, so it was not sent") }
            return finish(job)
        }
        let text = pdf.lines.map { $0.text }.joined(separator: "\n")
        // A PDF nothing can be read from is still filed when a person has said whose it is.
        guard !pdf.lines.isEmpty || manual[job.sha]?.patients[0] != nil else {
            fail(job, kind: .general, "no text could be read from the PDF, even with OCR")
            job.choosable[job.failures.count - 1] = (0, "", false)
            if isFax { await sendFax(job, text: "") }
            return finish(job)
        }

        // The fax goes out first and does not depend on the chart: a form is faxed even when the patient
        // cannot be identified, and filed even when it cannot be faxed.
        if isFax { await sendFax(job, text: text) }

        let kind = Classifier.classify(text)
        if kind == .insuranceCard { return try await holdCard(job, pdf: pdf, text: text) }
        var blocks = PatientFinder.blocks(in: pdf.lines)
        var resolutions: [Resolution] = []
        var eob: ParsedEOB?

        // What a person chose for this file in the Not Filed list, when they did.
        let chosen = manual[job.sha]
        /// Charts made from details a person typed, by which patient on the document they are for.
        var typedCharts: [Int: NewChart] = [:]
        if blocks.isEmpty {
            // Nothing labelled "Patient:" - look for a date of birth and a matching name anywhere in the text.
            let r: Resolution
            if let picked = chosen?.patients[0] {
                r = .confident(picked, "chosen by a person")
            } else if let d = chosen?.typed[0], let made = try await typedChart(job, d) {
                typedCharts[0] = made
                r = .confident(made.patient, "a new chart a person asked for")
            } else {
                r = try await resolver.resolveByScan(text: text)
            }
            guard case .confident(let p, _) = r else {
                var why = "the patient could not be identified"
                if case .doubtful(let w, _) = r { why = w }
                fail(job, kind: kind, why)
                job.choosable[job.failures.count - 1] = (0, "", false)
                return finish(job)
            }
            blocks = [PatientBlock(candidate: PatientCandidate(last: p.last, first: p.first), ranges: [0..<pdf.lines.count])]
            resolutions = [r]
            if kind == .eob { eob = EOBParser.parse(lines: pdf.lines, blocks: blocks) }
        } else {
            if kind == .eob { eob = EOBParser.parse(lines: pdf.lines, blocks: blocks) }
            for (i, b) in blocks.enumerated() {
                if let picked = chosen?.patients[i] {
                    resolutions.append(.confident(picked, "chosen by a person"))
                    continue
                }
                if let d = chosen?.typed[i], let made = try await typedChart(job, d) {
                    typedCharts[i] = made
                    resolutions.append(.confident(made.patient, "a new chart a person asked for"))
                    continue
                }
                let claim = eob?.claims.first { $0.blockIndex == i }
                resolutions.append(try await resolver.resolve(b.candidate,
                                                              serviceDates: claim?.serviceDates ?? [],
                                                              codes: claim?.codes ?? []))
            }
        }

        let multi = blocks.count > 1
        var summary = "File \(job.ref): \(kind.label), \(pdf.doc.pageCount) page(s), \(blocks.count) patient(s)"
        if pdf.ocrPages > 0 { summary += ", \(pdf.ocrPages) page(s) read by OCR" }
        log(.info, summary)

        // Amounts read from an EOB are written to DrChrono only when nothing about them is in doubt.
        // Either way the EOB is filed in the chart and the Front Office task says what to check.
        let trusted = eob.map { $0.doubts.isEmpty } ?? false

        for (i, b) in blocks.enumerated() {
            let who = multi ? "patient \(i + 1) of \(blocks.count): " : ""

            // 1. Who is it? Without a confirmed patient nothing is uploaded. A referral for someone with
            //    no chart at all gets a new chart, when it gives enough to make one.
            var known: (patient: PatientRecord, basis: String)?
            var fresh: NewChart?
            var duplicateOf: [PatientRecord] = []
            // Enough on the document to make a chart, if a person says to (never by itself).
            var offer: NewPatientDetails?
            if case .confident(let p, let how) = resolutions[i] {
                known = (p, how)
                if let made = typedCharts[i] { fresh = made }
                // A chart this app made for this very file, whose filing was cut short before the task:
                // pick up where it stopped.
                if fresh == nil, store.done("\(job.sha)|newpatient") == String(p.id), store.done("\(job.sha)|newpatient-task") == nil,
                   let d = NewPatientFinder.details(candidate: b.candidate, text: text) {
                    fresh = NewChart(patient: p, details: d, lookalikes: [])
                }
            } else if kind == .general && !multi && job.cfg.createNewPatients {
                do {
                    let answer = try await newChart(job, candidate: b.candidate, text: text,
                                                    approved: chosen?.create.contains(i) == true)
                    fresh = answer.chart
                    duplicateOf = answer.duplicateOf
                    offer = answer.offer
                } catch {
                    if Self.isTransient(error) { throw error }
                    log(.error, "File \(job.ref): a new chart could not be created - \(Self.say(error))")
                }
                if let made = fresh { known = (made.patient, "a new chart made from the document") }
            }
            guard let hit = known else {
                var why = "the patient could not be identified"
                var likely: PatientRecord?
                if case .doubtful(let w, let l) = resolutions[i] { why = w; likely = l }
                if !duplicateOf.isEmpty {
                    why = "this may be patient \(duplicateOf.map { String($0.id) }.joined(separator: " or ")) under another spelling or with a mistyped date of birth, so no new chart was made"
                    likely = duplicateOf.count == 1 ? duplicateOf[0] : nil
                }
                if let d = offer {
                    why = "this may be a new patient (\(d.first) \(d.last), born \(d.dob.iso), \(d.sex)). Create a chart, or choose the existing chart it belongs to"
                        + (duplicateOf.isEmpty ? "" : ". It may be patient \(duplicateOf.map { String($0.id) }.joined(separator: " or ")) under another spelling or with a mistyped date of birth")
                }
                fail(job, kind: kind, who + why, patient: likely?.id)
                let printed = [b.candidate.first, b.candidate.last].filter { !$0.isEmpty }.joined(separator: " ")
                    + (b.candidate.dob.map { ", born \($0.iso)" } ?? "")
                job.choosable[job.failures.count - 1] = (i, printed, offer != nil)
                continue
            }
            let patient = hit.patient
            let basis = hit.basis

            // 2. The file for this patient: the whole PDF, or a copy with everyone else blacked out.
            var piece = staged
            if multi {
                let plan = RedactionPlanner.plan(lines: pdf.lines, blocks: blocks, for: i)
                let others = blocks.enumerated()
                    .filter { $0.offset != i && $0.element.candidate.key != b.candidate.key }
                    .map { $0.element.candidate }
                let part = job.folders.processing.appendingPathComponent("\(job.ref)-part\(i + 1).pdf")
                try? FileManager.default.removeItem(at: part)
                do {
                    try PDFWork.writeCopy(of: pdf, plan: plan, others: others, to: part)
                } catch {
                    fail(job, kind: kind, who + "no safe copy could be made - \(Self.say(error))", patient: patient.id)
                    continue
                }
                piece = part
            }
            job.confidentPatients.append(patient.id)

            // 3. Upload it, then do what its kind calls for.
            do {
                try await file(job, pdf: pdf, kind: kind, eob: eob, trusted: trusted, block: b, index: i,
                               multi: multi, piece: piece, patient: patient, basis: basis, fullText: text)
                if let made = fresh { await welcome(job, made) }
            } catch {
                if Self.isTransient(error) { throw error }
                fail(job, kind: kind, who + "DrChrono did not accept the upload - \(Self.say(error))",
                     patient: patient.id, detail: (error as? DCError)?.detail ?? "")
                if multi { try? FileManager.default.removeItem(at: piece) }
            }
        }

        if let e = eob {
            if trusted {
                try await eobRecord(job, eob: e)
            } else {
                let why = "the amounts were not written to DrChrono because " + e.doubts.joined(separator: "; ")
                for f in job.followUps where f.kind == .eob { f.problems.append(why) }
            }
        }
        try await createTasks(job)
        return finish(job)
    }

    // MARK: what a person chose

    /// A person's decisions for one file, by which patient on the document they are about (0 = the first,
    /// or the whole document when it names nobody).
    struct Manual {
        var patients: [Int: PatientRecord] = [:]
        var create: Set<Int> = []
        /// A new patient's details typed by a person, for a chart to make and file this part in.
        var typed: [Int: NewPatientDetails] = [:]
        /// The parts a person wants a Front Office task for once they are in the chart.
        var task: Set<Int> = []
    }

    /// By the file's fingerprint. Kept while the app runs; the file is then processed again with these.
    private var manual: [String: Manual] = [:]

    /// File this patient's part of the document in the chart a person picked.
    /// `task`: also make the "File, Process and Notate" task once the document is in the chart.
    func choose(sha: String, block: Int, patient: PatientRecord, task: Bool) {
        manual[sha, default: Manual()].patients[block] = patient
        manual[sha]?.create.remove(block)
        manual[sha]?.typed[block] = nil
        if task { manual[sha]?.task.insert(block) } else { manual[sha]?.task.remove(block) }
    }

    /// Make a new chart for this patient on the document: a person has said to.
    func approveNewChart(sha: String, block: Int) {
        manual[sha, default: Manual()].create.insert(block)
        manual[sha]?.patients[block] = nil
        manual[sha]?.typed[block] = nil
    }

    /// Make a new chart from details a person typed, and file this part of the document in it.
    func approveNewChart(sha: String, block: Int, details: NewPatientDetails) {
        manual[sha, default: Manual()].typed[block] = details
        manual[sha]?.patients[block] = nil
        manual[sha]?.create.remove(block)
    }

    // MARK: new patients

    /// A chart the app has just made, and what is known about the person.
    private struct NewChart {
        let patient: PatientRecord
        let details: NewPatientDetails
        /// Existing patients born the same day with a similar name.
        let lookalikes: [PatientRecord]
        /// true when a person typed the details, so they are not "on the document".
        var typed = false
    }

    /// Makes the chart a person asked for with details they typed. They have already been shown anyone in
    /// DrChrono who might be this person. nil in test mode, or when no doctor is set for new charts.
    private func typedChart(_ job: Job, _ d: NewPatientDetails) async throws -> NewChart? {
        // Looked up first, so a chart whose creation was cut short is used and not made twice.
        let c = PatientCandidate(last: d.last, first: d.first, dob: d.dob)
        if let there = try await api.patients(dob: d.dob.iso).first(where: { Resolver.nameMatches($0, c) }) {
            return NewChart(patient: there, details: d, lookalikes: [], typed: true)
        }
        if job.cfg.testMode {
            job.simulated = true
            log(.simulated, "TEST MODE - File \(job.ref): would create a new patient chart from details a person typed")
            return nil
        }
        var doctor = job.cfg.doctorID
        if doctor == nil { doctor = try await api.firstDoctorID() }
        guard let owner = doctor else {
            log(.error, "File \(job.ref): no doctor is set for new charts (Settings > Sign-In), so none was created")
            return nil
        }
        let made = try await api.createPatient(d, doctor: owner)
        store.markDone("\(job.sha)|newpatient", String(made.id))
        log(.ok, "File \(job.ref): new chart created from details a person typed, patient \(made.id)")
        return NewChart(patient: made, details: d, lookalikes: [], typed: true)
    }

    /// Makes a chart for the patient named on a document that gives a name, a date of birth and the sex,
    /// when nobody in DrChrono could be that person. When somebody could, no chart is made and they are
    /// returned as `duplicateOf`, so the document goes to Not Filed for a person to decide.
    private func newChart(_ job: Job, candidate: PatientCandidate, text: String, approved: Bool) async throws
        -> (chart: NewChart?, duplicateOf: [PatientRecord], offer: NewPatientDetails?) {
        guard let d = NewPatientFinder.details(candidate: candidate, text: text) else { return (nil, [], nil) }
        // Looked up again here. A patient with this very name born within five years of the date on the
        // document may be the same person with a mistyped date; one born further away is someone else.
        let named = try await api.patients(last: candidate.last, first: candidate.first)
            .filter { Resolver.nameMatches($0, candidate) }
        let sameDay = try await api.patients(dob: d.dob.iso)
        // Already in DrChrono under this name and date: nothing to make.
        guard !sameDay.contains(where: { Resolver.nameMatches($0, candidate) }) else { return (nil, [], nil) }
        var doubts = DuplicateCheck.sameNameTooClose(d, named: named)
        for r in DuplicateCheck.possible(d, sameDOB: sameDay) where !doubts.contains(r) { doubts.append(r) }
        // A chart is never made by itself. The document waits in Not Filed, where a person either says to
        // create the chart or picks the existing one; possible duplicates are named there.
        guard approved else {
            log(.review, "File \(job.ref): may be a new patient - waiting for a person to create the chart or choose one"
                + (doubts.isEmpty ? "" : " (possible duplicate of patient \(doubts.map { String($0.id) }.joined(separator: ", ")))"))
            return (nil, doubts, d)
        }
        let lookalikes: [PatientRecord] = []

        if job.cfg.testMode {
            job.simulated = true
            log(.simulated, "TEST MODE - File \(job.ref): would create a new patient chart")
            return (nil, [], nil)
        }
        var doctor = job.cfg.doctorID
        if doctor == nil { doctor = try await api.firstDoctorID() }
        guard let owner = doctor else {
            log(.error, "File \(job.ref): no doctor is set for new charts (Settings > Sign-In), so none was created")
            return (nil, [], nil)
        }
        let made = try await api.createPatient(d, doctor: owner)
        store.markDone("\(job.sha)|newpatient", String(made.id))
        log(.ok, "File \(job.ref): new chart created, patient \(made.id)"
            + (lookalikes.isEmpty ? "" : " - POSSIBLE DUPLICATE of patient \(lookalikes.map { String($0.id) }.joined(separator: ", "))"))
        return (NewChart(patient: made, details: d, lookalikes: lookalikes), [], nil)
    }

    /// After the document is in the new chart: the email to the patient (when it is safe to send one),
    /// then a task for staff to call them.
    private func welcome(_ job: Job, _ chart: NewChart) async {
        let cfg = job.cfg
        let id = chart.patient.id
        var emailLine = chart.typed ? "No email was sent: no email address was entered for the patient."
                                    : "No email was sent: the document gives no email address that is clearly the patient's."
        if !chart.lookalikes.isEmpty {
            emailLine = "No email was sent, because this may be a duplicate chart."
        } else if !cfg.emailNewPatients {
            emailLine = "No email was sent (turned off in Settings)."
        } else if let to = chart.details.email {
            let key = "\(job.sha)|newpatient-email"
            let sender = cfg.faxFrom.trimmingCharacters(in: .whitespaces).lowercased()
            let signedIn = (await mail.signedInEmail() ?? "").lowercased()
            if store.done(key) != nil {
                emailLine = "The patient was emailed how to book."
            } else if signedIn.isEmpty || !(signedIn == sender || cfg.faxFromIsAlias) {
                emailLine = "No email was sent: this Mac is not signed in to Google as the sender in Settings."
            } else {
                do {
                    let subject = cfg.newPatientSubject.trimmingCharacters(in: .whitespaces)
                    let sent = try await mail.send(mime: WelcomeEmail.mime(from: cfg.faxFrom, to: to,
                        subject: subject.isEmpty ? "Your referral" : subject, body: cfg.newPatientBody))
                    store.markDone(key, sent)
                    emailLine = "The patient was emailed how to book."
                    log(.ok, "File \(job.ref): booking email sent to new patient \(id) (Gmail message \(sent))")
                } catch {
                    emailLine = "The booking email could not be sent."
                    log(.error, "File \(job.ref): the booking email to new patient \(id) was not sent - "
                        + ((error as? MailError)?.description ?? "unexpected problem"))
                }
            }
        }

        let taskKey = "\(job.sha)|newpatient-task"
        if store.done(taskKey) != nil { return }
        var note = ["A new chart was made from a document saved in the watched folder (file \(job.ref)). The document is in the chart.",
                    "Please contact the patient to schedule an appointment."]
        let source = chart.typed ? "entered by staff" : "on the document"
        if let phone = chart.details.phone { note.append("Phone \(source): \(phone)") }
        if let email = chart.details.email { note.append("Email \(source): \(email)") }
        note.append(emailLine)
        if !chart.lookalikes.isEmpty {
            note.append("POSSIBLE DUPLICATE: same date of birth and a similar name as patient "
                + chart.lookalikes.map { String($0.id) }.joined(separator: ", ")
                + ". Check before contacting, and merge the charts if they are the same person.")
        }
        do {
            if taskStatusID == nil { taskStatusID = try await api.openTaskStatusID() }
            if groupName != cfg.taskGroupName {
                groupID = try await api.userGroupID(named: cfg.taskGroupName)
                groupName = cfg.taskGroupName
            }
            // The signed-in user is only needed when there is no group to give the task to.
            if groupID == nil, userID == nil { userID = try await api.currentUserID() }
            guard let status = taskStatusID else { throw DCError.unexpected("DrChrono has no task status to use") }
            let task = try await api.createTask(title: chart.typed ? "New patient: contact the patient to schedule"
                                                    : chart.lookalikes.isEmpty ? "New referral: contact the patient to schedule"
                                                    : "New referral (possible duplicate chart): check, then contact the patient",
                                                statusID: status, assigneeUser: userID, assigneeGroup: groupID,
                                                note: note.joined(separator: "\n"), patient: id, document: nil)
            store.markDone(taskKey, String(task))
            log(.ok, "File \(job.ref): DrChrono task \(task) created to contact new patient \(id)")
        } catch {
            log(.error, "File \(job.ref): the task to contact new patient \(id) could not be created - \(Self.say(error))")
            job.attention.append((job.staged, DocKind.general.label,
                                  "a new chart was made and the document filed, but the task to contact the patient could not be created - \(Self.say(error))", id))
        }
    }

    // MARK: insurance cards

    /// An insurance card is never written by the app on its own. It is read, the likely patient is looked
    /// up, and it waits on the Insurance Cards tab for a person to confirm the patient, the fields and
    /// which insurance (primary, secondary, tertiary) it is.
    private func holdCard(_ job: Job, pdf: LoadedPDF, text: String) async throws -> FileOutcome {
        let card = CardParser.parse(text)
        var candidate = PatientFinder.blocks(in: pdf.lines).first?.candidate
        if candidate == nil, let n = Names.parse(card.memberName) {
            candidate = PatientCandidate(last: n.last, first: n.first)
        }
        var patient: PatientRecord?
        var note = "No name could be read from the card: enter the patient's DrChrono ID."
        if var c = candidate {
            if c.memberID == nil && !card.memberID.isEmpty { c.memberID = card.memberID }
            switch try await resolver.resolve(c) {
            case .confident(let p, let basis):
                patient = p
                note = "Patient matched by \(basis)."
            case .doubtful(let why, let likely):
                patient = likely
                note = "Check the patient: \(why)."
            }
        }
        let waiting = job.folders.root.appendingPathComponent("Insurance Cards - Waiting", isDirectory: true)
        let place = Folders.move(job.staged, to: waiting, as: job.originalName) ?? job.staged
        store.add(CardItem(filePath: place.path, originalName: job.originalName, sha: job.sha, card: card,
                           patientID: patient?.id, patientName: patient.map { "\($0.last), \($0.first)" } ?? "",
                           matchNote: note))
        for reason in job.notFaxed {
            store.add(ReviewItem(filePath: place.path, originalName: job.originalName, kind: "Fax", reason: reason,
                                 patientID: nil, taskID: nil, sha: job.sha, unfiled: false, fromFax: true))
        }
        log(.review, "File \(job.ref): insurance card read; it is waiting on the Insurance Cards tab to be confirmed")
        return FileOutcome(unfiled: 0, attention: 0, unfaxed: job.notFaxed.count, cards: 1)
    }

    /// Called when a person presses "Save to DrChrono" on a card: files the scan in the chart, then
    /// writes the chosen insurance and reads it back. Returns the updated card and a note for the person.
    func saveCard(_ item: CardItem, card: InsuranceCard, patientID: Int, slot: InsuranceSlot,
                  attachImages: Bool, cfg: Config) async throws -> (item: CardItem, note: String) {
        if cfg.testMode && patientID != cfg.testPatientID {
            throw DCError.unexpected("Test mode is on: insurance can be written only for the test patient.")
        }
        guard !card.memberID.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw DCError.unexpected("The member ID is empty.")
        }
        let file = URL(fileURLWithPath: item.filePath)
        guard let bytes = try? Data(contentsOf: file) else {
            throw DCError.unexpected("The card's PDF is no longer where the app left it.")
        }
        let found = try await api.insurance(patient: patientID, slot: slot)
        let last = J.str(found.patient["last_name"])
        let ref = String(item.sha.prefix(8))
        let localName = "Insurance Card - \(Self.fileSafe(last)).pdf"

        // 1. The scan goes into the chart's documents (once).
        let docKey = "\(item.sha)|carddoc|\(patientID)"
        var documentID = store.done(docKey).flatMap { Int($0) }
        if documentID == nil {
            let fingerprint = "cf\(item.sha.prefix(12))p0"
            let recent = SimpleDate(Date().addingTimeInterval(-3 * 86_400)).iso
            if let existing = try await api.documentID(patient: patientID, tag: fingerprint, since: recent) {
                documentID = existing
            } else {
                let description = "Insurance card" + (card.company.isEmpty ? "" : " " + card.company) + " (\(slot.rawValue))"
                documentID = try await api.uploadDocument(patient: patientID, doctor: J.int(found.patient["doctor"]),
                                                          date: SimpleDate(Date()).iso, description: description,
                                                          tags: ["insurance card", fingerprint], filename: localName, data: bytes)
            }
            if let d = documentID { store.markDone(docKey, String(d)) }
        }

        // 2. The insurance itself, with the card pictures when DrChrono takes them.
        let object = CardParser.merged(existing: found.current, card: card)
        var note = ""
        let images = attachImages ? PDFWork.cardImages(file) : []
        if images.isEmpty {
            try await api.saveInsurance(patient: patientID, slot: slot, object: object)
        } else {
            var withImages = object
            withImages["photo_front"] = images[0]
            if images.count > 1 { withImages["photo_back"] = images[1] }
            do {
                try await api.saveInsurance(patient: patientID, slot: slot, object: withImages)
            } catch DCError.http(400, _, _) {
                // A 400 means nothing was changed, so the insurance is sent again without the pictures.
                try await api.saveInsurance(patient: patientID, slot: slot, object: object)
                note = "DrChrono did not accept the card pictures, so the insurance was saved without them. The scan is in the chart's documents."
            }
        }

        // 3. The PDF moves to Filed Successfully.
        var out = item
        let root = file.deletingLastPathComponent().deletingLastPathComponent()
        let folders = Folders(root: root, sharedPath: cfg.sharedFolder)
        if let dest = Folders.move(file, to: folders.filed, as: localName) { out.filePath = dest.path }
        out.card = card
        out.patientID = patientID
        out.done = true
        store.update(out)
        log(.ok, "File \(ref): insurance card saved as the \(slot.rawValue) insurance of patient \(patientID)"
            + (documentID.map { " (document \($0))" } ?? ""))
        return (out, note)
    }

    // MARK: one patient's part

    /// Throws only when the upload itself fails. Once the document is in the chart, anything else that
    /// goes wrong is written into the Front Office task instead.
    private func file(_ job: Job, pdf: LoadedPDF, kind: DocKind, eob: ParsedEOB?, trusted: Bool,
                      block: PatientBlock, index: Int, multi: Bool, piece: URL,
                      patient: PatientRecord, basis: String, fullText: String) async throws {
        var description = "Scanned document"
        var tags = job.cfg.generalTags
        var date = job.saveDate.iso
        var auth: PriorAuth?

        switch kind {
        case .general, .insuranceCard:
            break
        case .priorAuth:
            let own = multi ? block.lineIndexes.map { pdf.lines[$0].text }.joined(separator: "\n") : fullText
            let a = PriorAuthParser.parse(own)
            auth = a
            description = a.summary
            tags = ["prior auth"]
        case .eob:
            description = "EOB"
            tags = ["EOB"]
            if let h = eob?.header {
                if let p = h.payer { description += " " + p }
                if let d = h.checkDate { description += " " + d.us; date = d.iso }
                if let t = h.trace { description += " #" + t }
            }
        }

        var label = kind.label
        if job.isFax && kind == .general {
            // A form from the fax folder is filed under the fax subject ("Surgical Forms").
            // A place with its own name for its forms (a low vision clinic) is filed under that instead.
            let places = FaxRouter.matches(text: fullText, recipients: job.cfg.faxRecipients)
            let own = places.count == 1 ? places[0].fileAs.trimmingCharacters(in: .whitespaces) : ""
            let subject = own.isEmpty ? job.cfg.faxSubject.trimmingCharacters(in: .whitespaces) : own
            if !subject.isEmpty { label = Self.fileSafe(subject); description = subject }
            tags = job.cfg.faxTags
        }
        let fileName = "\(label) - \(Self.fileSafe(patient.last)).pdf"
        let docKey = "\(job.sha)|doc|\(index)|\(patient.id)"
        var documentID = store.done(docKey).flatMap { Int($0) }

        // Every upload carries a fingerprint tag. If the chart already has a document with this PDF's
        // fingerprint (the same PDF was saved on the other Mac), it is not uploaded again.
        let fingerprint = "cf\(job.sha.prefix(12))p\(index)"
        if documentID == nil && job.allowed(patient.id) {
            let recent = SimpleDate(Date().addingTimeInterval(-3 * 86_400)).iso
            if let existing = try await api.documentID(patient: patient.id, tag: fingerprint, since: recent) {
                store.markDone(docKey, String(existing))
                log(.info, "File \(job.ref): already in the chart of patient \(patient.id) as document \(existing); not uploaded again")
                if multi {
                    try? FileManager.default.removeItem(at: piece)
                } else {
                    job.moves.append((piece, job.folders.duplicates, job.originalName, nil))
                }
                return
            }
        }

        var wrote = documentID != nil
        if documentID == nil {
            if job.allowed(patient.id) {
                let bytes = try Data(contentsOf: piece)
                let id = try await api.uploadDocument(patient: patient.id, doctor: patient.doctor, date: date,
                                                      description: description, tags: tags + [fingerprint], filename: fileName, data: bytes)
                store.markDone(docKey, String(id))
                documentID = id
                wrote = true
                log(.ok, "File \(job.ref): \(kind.label) filed on patient \(patient.id) as document \(id) (confirmed by \(basis))")
            } else {
                job.simulated = true
                log(.simulated, "TEST MODE - File \(job.ref): would file a \(kind.label) on patient \(patient.id) (confirmed by \(basis))")
            }
        }

        // The local copy goes to "Filed Successfully" once, even if the file is worked on again later.
        let localKey = "\(job.sha)|local|\(index)|\(patient.id)"
        if multi && store.done(localKey) != nil {
            try? FileManager.default.removeItem(at: piece)
        } else {
            job.moves.append((piece, wrote ? job.folders.filed : job.folders.simulated, fileName, wrote ? localKey : nil))
        }

        if kind == .general {
            // Filed by hand from Not Filed, with the task asked for: Front Office is told to finish the job.
            if manual[job.sha]?.patients[index] != nil, manual[job.sha]?.task.contains(index) == true {
                let asked = FollowUp(index: index, patient: patient, kind: kind, piece: piece, documentID: documentID)
                let title = job.cfg.manualTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                asked.title = title.isEmpty ? "File, Process and Notate" : title
                asked.asked = true
                job.followUps.append(asked)
            }
            return
        }
        let follow = FollowUp(index: index, patient: patient, kind: kind, piece: piece, documentID: documentID)
        job.followUps.append(follow)

        if let a = auth {
            follow.title = "Enter prior authorization " + (a.authNumber ?? "(number not read)")
            var d: [String] = ["Authorization # " + (a.authNumber ?? "not read")]
            if let r = a.referenceNumber { d.append("Reference # " + r) }
            d.append("Dates " + (a.startDate?.us ?? "not read") + " to " + (a.endDate?.us ?? "not read"))
            if let v = a.visits { d.append("Visits \(v)") }
            if let u = a.units { d.append("Units \(u)") }
            if !a.codes.isEmpty { d.append("Codes " + a.codes.joined(separator: ", ")) }
            if let s = a.status { d.append("Status " + s) }
            if let p = a.payer { d.append("Payer " + p) }
            follow.details = d
            follow.problems += PriorAuthParser.doubts(a)

            // Reading the patient's existing authorizations changes nothing, so it is done in test mode too.
            var known = false
            if let number = a.authNumber {
                do {
                    known = try await api.authorizationNumbers(patient: patient.id).contains { alnumKey($0) == alnumKey(number) }
                } catch {
                    if Self.isTransient(error) { throw error }
                    log(.error, "File \(job.ref): the patient's existing authorizations could not be read - \(Self.say(error))")
                }
            }
            if known { follow.actions.append("found that this authorization number is already on the patient's authorizations") }
            job.auths.append((piece, "\(job.sha)|authitem|\(index)|\(patient.id)", patient, a, documentID, known))
        }

        if kind == .eob {
            let claim = eob?.claims.first { $0.blockIndex == index }
            var title = "Post EOB"
            if let p = eob?.header.payer { title += " " + p }
            if let t = eob?.header.trace { title += " check/EFT " + t }
            follow.title = title
            if let e = eob, let c = claim, !c.lines.isEmpty {
                follow.details = [EOBParser.noteText(header: e.header, claim: c, lines: c.lines)]
                if trusted { try await billingNotes(job, eob: e, claim: c, patient: patient, follow: follow) }
            } else {
                follow.problems.append("no service lines could be read for this patient")
            }
        }
    }

    // MARK: EOB

    private func billingNotes(_ job: Job, eob: ParsedEOB, claim: EOBClaim, patient: PatientRecord, follow: FollowUp) async throws {
        if claim.lines.contains(where: { $0.dos == nil }) {
            follow.problems.append("a service line has no readable date of service, so no billing note was added")
            return
        }
        for dos in claim.serviceDates {
            let lines = claim.lines.filter { $0.dos == dos }
            do {
                guard let visit = try await resolver.visit(patient: patient.id, on: dos, codes: Set(lines.map { $0.code })) else {
                    follow.problems.append("no single visit on \(dos.us) billed the procedure codes on the EOB, so no billing note was added for that date")
                    continue
                }
                job.visits.append(visit)
                let key = "\(job.sha)|note|\(visit.appointment)"
                if store.done(key) != nil {
                    follow.actions.append("billing note added to appointment \(visit.appointment)")
                    continue
                }
                guard job.allowed(patient.id) else {
                    job.simulated = true
                    log(.simulated, "TEST MODE - File \(job.ref): would add a billing note to appointment \(visit.appointment)")
                    continue
                }
                let text = EOBParser.noteText(header: eob.header, claim: claim, lines: lines)
                if try await api.addBillingNote(appointment: visit.appointment, text: text) {
                    store.markDone(key, "1")
                    follow.actions.append("billing note added to appointment \(visit.appointment)")
                    let paid = Money.format(lines.compactMap { $0.paid }.reduce(0, +))
                    log(.ok, "File \(job.ref): billing note added to appointment \(visit.appointment) (\(lines.count) line(s), paid \(paid))")
                } else {
                    follow.problems.append("the billing note for appointment \(visit.appointment) was sent but could not be read back")
                }
            } catch {
                if Self.isTransient(error) { throw error }
                follow.problems.append("the billing note for \(dos.us) was not added - \(Self.say(error))")
                log(.error, "File \(job.ref): billing note not added - \(Self.say(error))")
            }
        }
    }

    /// One EOB record for the whole remittance (payer, check number, date, total, the scanned EOB).
    private func eobRecord(_ job: Job, eob: ParsedEOB) async throws {
        let follows = job.followUps.filter { $0.kind == .eob }
        func problem(_ text: String) { for f in follows { f.problems.append(text) } }
        func action(_ text: String) { for f in follows { f.actions.append(text) } }

        let key = "\(job.sha)|eob"
        if let done = store.done(key) {
            action("EOB record \(done) created")
            return
        }
        guard let trace = eob.header.trace, let visit = job.visits.first, let doctor = visit.doctor else {
            problem("no EOB record was created because no visit could be matched to the EOB")
            return
        }
        // The visit's primary insurer, unless the EOB plainly names the secondary one.
        let printed = Names.norm(eob.header.payer ?? "")
        let secondary = !printed.isEmpty && Names.norm(visit.secondaryPayerName).contains(printed)
            && !Names.norm(visit.payerName).contains(printed)
        let payerID = secondary ? visit.secondaryPayerID : visit.payerID
        var payerName = secondary ? visit.secondaryPayerName : visit.payerName
        if payerName.isEmpty { payerName = eob.header.payer ?? "" }
        guard !payerID.isEmpty, !payerName.isEmpty else {
            problem("no EOB record was created because the matched visit has no payer ID")
            return
        }
        let everyoneAllowed = !job.cfg.testMode
            || (!job.confidentPatients.isEmpty && job.confidentPatients.allSatisfy { job.allowed($0) })
        guard everyoneAllowed else {
            job.simulated = true
            log(.simulated, "TEST MODE - File \(job.ref): would create the EOB record (check/EFT \(trace))")
            return
        }
        do {
            if let existing = try await api.findEOB(trace: trace, doctor: doctor) {
                store.markDone(key, String(existing))
                action("found EOB record \(existing) already in DrChrono for this check/EFT number")
                log(.info, "File \(job.ref): EOB record \(existing) already exists for this check/EFT number")
                return
            }
            let total = eob.header.total ?? eob.sumOfPayments
            let id = try await api.createEOB(doctor: doctor, payerID: payerID, payerName: payerName, trace: trace,
                                             checkDate: eob.header.checkDate?.iso, method: eob.header.method,
                                             total: total, filename: "EOB \(trace).pdf", data: job.data)
            store.markDone(key, String(id))
            action("EOB record \(id) created")
            log(.ok, "File \(job.ref): EOB record \(id) created (check/EFT \(trace), total \(Money.format(total)))")
        } catch {
            if Self.isTransient(error) { throw error }
            problem("the EOB record was not created - \(Self.say(error))")
            log(.error, "File \(job.ref): EOB record not created - \(Self.say(error))")
        }
    }

    // MARK: the Front Office task for every EOB and prior authorization

    private func createTasks(_ job: Job) async throws {
        for f in job.followUps where job.cfg.createTasks || f.asked {
            let key = "\(job.sha)|task|\(f.index)|\(f.patient.id)"
            if store.done(key) != nil { continue }
            guard job.allowed(f.patient.id) else {
                job.simulated = true
                log(.simulated, "TEST MODE - File \(job.ref): would create a DrChrono task for \"\(job.cfg.taskGroupName)\" (patient \(f.patient.id))")
                continue
            }
            do {
                if taskStatusID == nil { taskStatusID = try await api.openTaskStatusID() }
                if groupName != job.cfg.taskGroupName {
                    groupID = try await api.userGroupID(named: job.cfg.taskGroupName)
                    groupName = job.cfg.taskGroupName
                    if groupID == nil {
                        log(.error, "DrChrono has no user group named \"\(job.cfg.taskGroupName)\"; tasks go to the signed-in user instead")
                    }
                }
                // The signed-in user is only needed when there is no group to give the task to.
                if groupID == nil, userID == nil { userID = try await api.currentUserID() }
                guard let status = taskStatusID else { throw DCError.unexpected("DrChrono has no task status to use") }
                let id = try await api.createTask(title: f.title, statusID: status, assigneeUser: userID, assigneeGroup: groupID,
                                                  note: f.note(groupMissing: groupID == nil ? job.cfg.taskGroupName : nil),
                                                  patient: f.patient.id, document: f.documentID)
                store.markDone(key, String(id))
                log(.ok, "File \(job.ref): DrChrono task \(id) created for \(groupID == nil ? "the signed-in user" : "the user group") (patient \(f.patient.id))")
            } catch {
                if Self.isTransient(error) { throw error }
                log(.error, "File \(job.ref): the DrChrono task could not be created - \(Self.say(error))")
                job.attention.append((f.piece, f.kind.label,
                                      "filed in the chart, but the DrChrono task could not be created - \(Self.say(error))",
                                      f.patient.id))
            }
        }
    }

    // MARK: local filing, last

    private func finish(_ job: Job) -> FileOutcome {
        let fm = FileManager.default
        var finalPlace: [URL: URL] = [:]
        for m in job.moves where fm.fileExists(atPath: m.src.path) {
            if let dest = Folders.move(m.src, to: m.dir, as: m.name) {
                finalPlace[m.src] = dest
                if let k = m.key { store.markDone(k, "1") }
            }
        }
        // The file itself is still here when it was not filed whole: a failure, or a multi-patient file.
        if fm.fileExists(atPath: job.staged.path) {
            let dest: URL?
            if !job.failures.isEmpty {
                // Not filed (or not completely): it goes to the shared "Not Filed" folder, or, when there
                // is no shared folder, back where it was saved. Either way it is left alone until someone
                // deals with it or presses "Try again".
                dest = Folders.move(job.staged, to: job.folders.notFiled ?? job.folders.root, as: job.originalName)
                store.markDone("\(job.sha)|unsuccessful", job.saveDate.iso)
            } else {
                dest = Folders.move(job.staged, to: job.simulated ? job.folders.simulated : job.folders.originals, as: job.originalName)
            }
            if let d = dest { finalPlace[job.staged] = d }
        }
        let filePlace = finalPlace[job.staged] ?? job.staged
        for (n, f) in job.failures.enumerated() {
            let choice = job.choosable[n]
            store.add(ReviewItem(filePath: filePlace.path, originalName: job.originalName, kind: f.kind, reason: f.reason,
                                 patientID: f.patient, taskID: nil, sha: job.sha, unfiled: true, fromFax: job.isFax,
                                 block: choice?.block, canCreate: choice?.canCreate ?? false,
                                 who: (choice?.who.isEmpty ?? true) ? nil : choice?.who))
        }
        for a in job.attention {
            store.add(ReviewItem(filePath: (finalPlace[a.src] ?? a.src).path, originalName: job.originalName, kind: a.kind,
                                 reason: a.reason, patientID: a.patient, taskID: nil, sha: job.sha, unfiled: false))
        }
        // Not faxed: listed with the PDF wherever it ended up, so it can be faxed by hand.
        let anyPlace = finalPlace[job.staged] ?? job.moves.compactMap { finalPlace[$0.src] }.first ?? job.staged
        for reason in job.notFaxed {
            store.add(ReviewItem(filePath: anyPlace.path, originalName: job.originalName, kind: "Fax", reason: reason,
                                 patientID: nil, taskID: nil, sha: job.sha, unfiled: false, fromFax: true))
        }
        for a in job.auths where store.done(a.key) == nil {
            store.add(AuthItem(patientID: a.patient.id, patientName: "\(a.patient.last), \(a.patient.first)", auth: a.auth,
                               documentID: a.document, filePath: (finalPlace[a.src] ?? a.src).path, alreadyInDrChrono: a.known))
            store.markDone(a.key, "1")
        }
        if job.failures.isEmpty && !job.simulated { store.markDone("\(job.sha)|finished", job.saveDate.iso) }

        var end = "File \(job.ref): done"
        if !job.failures.isEmpty {
            end = "File \(job.ref): " + (job.folders.notFiled == nil ? "left in the watched folder" : "moved to Not Filed")
                + " for manual filing (\(job.failures.count) part(s) not filed)"
        }
        if job.simulated { end += " (test mode: nothing was written for patients other than the test patient)" }
        log(job.failures.isEmpty ? .info : .review, end)
        return FileOutcome(unfiled: job.failures.count, attention: job.attention.count, unfaxed: job.notFaxed.count)
    }
}
