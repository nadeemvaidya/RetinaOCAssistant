import AppKit
import ChartFilerCore
import Foundation
#if canImport(Combine)
import Combine
#endif
import ServiceManagement

/// One result of a payer search, to pick a payer ID from.
struct PayerChoice: Identifiable {
    let id = UUID()
    let name: String
    let payerID: String
}

struct LogLine: Identifiable {
    let id = UUID()
    let time: Date
    let kind: LogKind
    let text: String
}

/// Chart filing: every PDF saved into the watched folder is read and filed in the patient's chart.
/// This part works in the background and shows itself only when a PDF arrives.
@MainActor
final class FilerModel: ObservableObject {
    @Published var cfg: Config
    @Published var logLines: [LogLine] = []
    @Published var reviews: [ReviewItem] = []
    @Published var auths: [AuthItem] = []
    @Published var cards: [CardItem] = []
    @Published var status = "Not watching"
    @Published var watching = false
    /// true once a PDF has been picked up since the app was opened.
    @Published var active = false
    @Published var checkResults: [String] = []
    @Published var launchAtLogin: Bool

    let session: Session
    private let api: DrChrono
    private let mail: GoogleMail
    private let store: LocalStore
    private var pipeline: Pipeline!
    private var loop: Task<Void, Never>?
    private var pending: [(staged: URL, name: String, fax: Bool)] = []
    /// A big upload, kept back until after hours (or until someone presses File Now) and then filed slowly.
    private var held: [(staged: URL, name: String, fax: Bool)] = []
    /// How many files are being kept back, for the window.
    @Published var heldCount = 0
    /// Someone pressed File Now: the held files go ahead whatever the hour, still with a rest between them.
    @Published var releasedNow = false
    private var policy: BatchPolicy { BatchPolicy(cfg) }
    private var sizes: [String: Int] = [:]
    /// Files left in the watched folder for manual filing (path -> size and save time), so they are not picked up again.
    private var skipped: [String: String] = [:]
    private var seenThisLook = Set<String>()

    init(session: Session) {
        self.session = session
        let store = LocalStore(url: AppPaths.store)
        self.api = DrChrono(tokens: session.tokens)
        self.mail = session.mail
        self.store = store
        var cfg = Config.load(from: AppPaths.config)
        FilerModel.apply(session.shared, to: &cfg)
        self.cfg = cfg
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
        self.reviews = store.reviews
        self.auths = store.auths
        self.cards = store.cards
        self.pipeline = Pipeline(api: api, mail: mail, store: store) { [weak self] kind, text in
            Task { @MainActor in self?.append(kind, text) }
        }
        session.onSharedChange.append { [weak self] shared in
            guard let self = self else { return }
            var cfg = self.cfg
            FilerModel.apply(shared, to: &cfg)
            if cfg != self.cfg {
                self.cfg = cfg
                self.saveConfig()
            }
        }
        // Signed in (at launch or just now): start watching straight away when a folder is chosen.
        session.onSignedIn.append { [weak self] in
            guard let self = self else { return }
            if !self.cfg.watchFolder.isEmpty { self.start() }
        }
    }

    /// The sign-in ports and the fax sender are entered once for the whole app.
    private static func apply(_ shared: SharedSettings, to cfg: inout Config) {
        cfg.redirectPort = shared.redirectPort
        cfg.googlePort = shared.googlePort
        cfg.faxFrom = shared.faxFrom
        cfg.faxFromIsAlias = shared.faxFromIsAlias
        cfg.faxDomain = shared.faxDomain
        cfg.faxTestNumber = shared.faxTestNumber
        cfg.doctorID = Int(shared.doctorID.trimmingCharacters(in: .whitespaces))
    }

    private var signedIn: Bool { session.signedIn }

    /// How many things are waiting for a person: PDFs not filed, prior authorizations to type in, and
    /// insurance cards to confirm.
    var waiting: Int {
        reviews.filter { !$0.resolved }.count + auths.filter { !$0.entered }.count + cards.filter { !$0.done }.count
    }

    /// A PDF arrived: bring the Chart Filer window up.
    private func activate() {
        active = true
        session.openWindow?("filer")
        NSApp.requestUserAttention(.informationalRequest)
    }

    // MARK: log

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// The log holds file references, DrChrono IDs, codes, amounts and statuses - never names,
    /// dates of birth, insurance IDs, file names or anything DrChrono sent back.
    func append(_ kind: LogKind, _ text: String) {
        logLines.append(LogLine(time: Date(), kind: kind, text: text))
        if logLines.count > 2000 { logLines.removeFirst(logLines.count - 2000) }
        let line = "\(ISO8601DateFormatter().string(from: Date())) [\(kind.rawValue)] \(text)\n"
        let url = AppPaths.log
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 5_000_000 {
            let old = url.deletingLastPathComponent().appendingPathComponent("activity.old.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
            try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
        if kind == .review { NSApp.requestUserAttention(.informationalRequest) }
    }

    func refreshLists() {
        reviews = store.reviews
        auths = store.auths
        cards = store.cards
    }

    func saveConfig() { cfg.save(to: AppPaths.config) }

    // MARK: watching

    func start() {
        guard !watching else { return }
        guard Self.isFolder(cfg.watchFolder) else {
            status = "Choose the folder to watch in Settings"
            return
        }
        saveConfig()
        watching = true
        append(.info, "Watching started" + (cfg.testMode ? " in TEST MODE" : ""))
        if !cfg.faxFolder.isEmpty && faxFolderInUse == nil {
            append(.error, "The fax folder is not being watched: it is missing, or it is the same folder as the main one")
        }
        if !cfg.sharedFolder.isEmpty && !Self.isFolder(cfg.sharedFolder) {
            append(.error, "The shared folder cannot be reached; filed PDFs stay with this Mac's folders until it can")
        }
        loop = Task { [weak self] in await self?.runLoop() }
    }

    func stop() {
        guard watching else { return }
        watching = false
        loop?.cancel()
        loop = nil
        status = "Stopped"
        append(.info, "Watching stopped")
    }

    /// One look at the watched folders; anything new brings the Chart Filer window up.
    private func look() {
        let fresh = stageAll()
        guard !fresh.isEmpty else { return }
        queue(fresh)
        activate()
    }

    /// One or two new files join the ordinary queue and are filed straight away. More than that at once
    /// is a batch: all of it (and whatever was still waiting its turn) is held for after hours.
    ///
    /// Files from the surgery-forms folder are never held: saving a form there is a request to send it
    /// now, however many are saved together. They go ahead of everything else that is waiting.
    private func queue(_ all: [(staged: URL, name: String, fax: Bool)]) {
        let forms = all.filter { $0.fax }
        let fresh = all.filter { !$0.fax }
        if !forms.isEmpty {
            let keep = working ? 1 : 0
            pending.insert(contentsOf: forms, at: min(keep, pending.count))
            if forms.count > policy.over {
                append(.info, "\(forms.count) surgical form file(s) are sent now, one at a time; they are not held as a batch")
            }
        }
        guard !fresh.isEmpty else { return }
        if policy.isBatch(waiting: pending.filter { !$0.fax }.count, fresh: fresh.count) {
            // The first of `pending` may be in the middle of being filed; it stays where it is.
            let keep = working ? 1 : 0
            let rest = Array(pending.dropFirst(keep))
            let moved = rest.filter { !$0.fax } + fresh
            pending = Array(pending.prefix(keep)) + rest.filter { $0.fax }
            held += moved
            heldCount = held.count
            append(.info, "\(moved.count) file(s) held as a batch" + (policy.open(hour: Self.hourNow()) || releasedNow
                          ? "; filing them one at a time" : " until \(policy.startText)"))
        } else {
            pending += fresh
        }
    }

    private var working = false
    /// How many times in a row DrChrono refused a request (401) while a file was being filed, by file name.
    private var refused: [String: Int] = [:]

    /// How many files are waiting in all (the ordinary queue and the held batch), for the window.
    @Published var queued = 0
    /// "DrChrono calls this hour: 212 of 450", for the window.
    @Published var callsText = ""

    /// Takes every waiting file out of the queue without calling DrChrono, for when the queue itself is
    /// what keeps tripping DrChrono's call limit. The files go to the Not Filed folder and are listed on
    /// the Not Filed tab, where each can be filed later with Try again or Save to a Chart. A file that is
    /// in the middle of being filed is left to finish.
    func clearQueue() {
        let keep = working ? 1 : 0
        let out = Array(pending.dropFirst(keep)) + held
        guard !out.isEmpty else { return }
        pending = Array(pending.prefix(keep))
        held = []
        heldCount = 0
        releasedNow = false
        for f in out {
            let folders = Folders(root: root(fax: f.fax), sharedPath: cfg.sharedFolder)
            let sha = (try? Data(contentsOf: f.staged)).map { Pipeline.sha($0) }
            let dest = Folders.move(f.staged, to: folders.notFiled ?? folders.root, as: f.name) ?? f.staged
            if let s = sha { store.markDone("\(s)|unsuccessful", "1") }
            store.add(ReviewItem(filePath: dest.path, originalName: f.name, kind: "Document",
                                 reason: "taken out of the queue by hand before it was read; file it with Try again when DrChrono is answering",
                                 patientID: nil, taskID: nil, sha: sha, unfiled: true, fromFax: f.fax))
        }
        queued = pending.count
        append(.info, "\(out.count) waiting file(s) taken out of the queue by hand and moved to Not Filed")
        refreshLists()
    }

    private static func hourNow() -> Int { Calendar.current.component(.hour, from: Date()) }

    /// File the held batch now instead of waiting for the evening.
    func fileHeldNow() {
        guard !held.isEmpty else { return }
        releasedNow = true
        append(.info, "Held files released by hand")
    }

    /// Put the batch back on hold until the evening.
    func holdAgain() {
        releasedNow = false
        if !held.isEmpty { append(.info, "Held files put back on hold until \(policy.startText)") }
    }

    private static func isFolder(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return !path.isEmpty && FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// The fax folder is used only when it is a real folder and not the same as the main one.
    private var faxFolderInUse: String? {
        let f = cfg.faxFolder
        guard Self.isFolder(f), URL(fileURLWithPath: f).standardizedFileURL != URL(fileURLWithPath: cfg.watchFolder).standardizedFileURL else { return nil }
        return f
    }

    private func root(fax: Bool) -> URL {
        URL(fileURLWithPath: fax ? (faxFolderInUse ?? cfg.watchFolder) : cfg.watchFolder)
    }

    /// Files left in Processing by an earlier run (closed mid-upload, or waiting on a sign-in).
    private func leftovers() -> [(staged: URL, name: String, fax: Bool)] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: AppPaths.processing, includingPropertiesForKeys: nil)) ?? []
        var out: [(staged: URL, name: String, fax: Bool)] = []
        for u in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = u.lastPathComponent
            if let r = name.range(of: "__") {
                out.append((u, String(name[r.upperBound...]), name[..<r.lowerBound].hasSuffix("-fax")))
            } else if name.hasSuffix(".pdf") {
                try? fm.removeItem(at: u)       // a half-made redacted copy; it is made again
            }
        }
        return out
    }

    /// A PDF is picked up once its size has stopped changing between two looks (3 s apart), and is
    /// moved at once into this Mac's Processing folder under a unique name, so a later save cannot overwrite it.
    private func stageNew(in folder: URL, fax: Bool) -> [(staged: URL, name: String, fax: Bool)] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles]) else { return [] }
        var staged: [(staged: URL, name: String, fax: Bool)] = []
        for u in items where u.pathExtension.lowercased() == "pdf" {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  let size = v.fileSize, size > 0 else { continue }
            seenThisLook.insert(u.path)
            if sizes[u.path] == size {
                // A file that could not be filed and stayed in this folder is recognised by its contents
                // and left alone until someone presses "Try again" or takes it away.
                let signature = "\(size)|\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)"
                if skipped[u.path] == signature { continue }
                if let data = try? Data(contentsOf: u), store.done("\(Pipeline.sha(data))|unsuccessful") != nil {
                    skipped[u.path] = signature
                    continue
                }
                let unique = "\(Self.stamp.string(from: Date()))-\(UUID().uuidString.prefix(6))\(fax ? "-fax" : "")"
                let dest = AppPaths.processing.appendingPathComponent("\(unique)__\(u.lastPathComponent)")
                if (try? fm.moveItem(at: u, to: dest)) != nil {
                    staged.append((dest, u.lastPathComponent, fax))
                    sizes[u.path] = nil
                }
            } else {
                sizes[u.path] = size
            }
        }
        return staged
    }

    /// One look at both folders.
    private func stageAll() -> [(staged: URL, name: String, fax: Bool)] {
        seenThisLook = []
        var out = stageNew(in: root(fax: false), fax: false)
        if let f = faxFolderInUse { out += stageNew(in: URL(fileURLWithPath: f), fax: true) }
        sizes = sizes.filter { seenThisLook.contains($0.key) }
        skipped = skipped.filter { seenThisLook.contains($0.key) }
        return out
    }

    private func runLoop() async {
        pending = []
        held = []
        heldCount = 0
        releasedNow = false
        let left = leftovers()
        if !left.isEmpty {
            // A few leftovers are finished first; a pile of them is a batch and waits for the evening,
            // so opening the app never sets off a burst of calls to DrChrono.
            queue(left)
            if !pending.isEmpty { append(.info, "\(pending.count) file(s) left from last time will be finished first") }
            activate()
        }
        while watching && !Task.isCancelled {
            look()
            // Held files take a turn only when nothing ordinary is waiting, and only after hours or by hand.
            var fromHeld = false
            // A held batch never takes more than about half of the hour's calls, so the schedule,
            // letters and single PDFs always have room.
            var roomForBatch = true
            if pending.isEmpty, !held.isEmpty { roomForBatch = await session.tokens.roomForUnattended() }
            let calls = await session.tokens.callsThisHour()
            callsText = "DrChrono calls this hour: \(calls.used) of \(calls.allowed)"
            if pending.isEmpty, roomForBatch, let next = held.first, policy.open(hour: Self.hourNow()) || releasedNow {
                held.removeFirst()
                heldCount = held.count
                pending.append(next)
                fromHeld = true
            }
            if held.isEmpty { releasedNow = false }
            queued = pending.count + held.count
            if let next = pending.first {
                status = "Working - \(pending.count + held.count) file(s) waiting"
                working = true
                let wait = await runOne(next.staged, next.name, fax: next.fax)
                working = false
                if wait == 0 {
                    if !pending.isEmpty { pending.removeFirst() }
                    if fromHeld && !held.isEmpty {
                        // A rest between the files of a batch, still picking up anything new.
                        status = "Resting between held files - \(held.count) left"
                        var rest = policy.gap
                        while rest > 0 && watching && !Task.isCancelled && pending.isEmpty {
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                            rest -= 3
                            look()
                        }
                    }
                } else {
                    // Keep picking up new files while waiting, so nothing sits in the watched folders.
                    var left = wait
                    while left > 0 && watching && !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        left -= 3
                        look()
                    }
                }
            } else {
                status = (cfg.testMode ? "Watching (TEST MODE)" : "Watching")
                    + (held.isEmpty ? "" : !roomForBatch
                        ? " - \(held.count) file(s) held until the next hour, to leave DrChrono calls for the front desk"
                        : " - \(held.count) file(s) held until \(policy.startText)")
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    /// Returns 0 when the file is finished with, otherwise the number of seconds to wait before trying it again.
    private func runOne(_ staged: URL, _ name: String, fax: Bool) async -> Int {
        let folders = Folders(root: root(fax: fax), sharedPath: cfg.sharedFolder)
        guard FileManager.default.fileExists(atPath: staged.path) else { return 0 }
        guard signedIn else {
            status = "Paused - sign in to DrChrono in Settings"
            return 6
        }
        do {
            let outcome = try await pipeline.process(staged: staged, originalName: name, cfg: cfg,
                                                     root: folders.root, isFax: fax)
            refreshLists()
            if outcome.cards > 0 {
                Notifier.post(title: "An insurance card is waiting",
                              body: "Open Chart Filer to confirm it before it is saved to the chart.")
            }
            if outcome.unfaxed > 0 {
                Notifier.post(title: "A PDF was not sent to the surgery center",
                              body: "Open Chart Filer to see why, then fax or email it by hand.")
            }
            if outcome.unfiled > 0 {
                Notifier.post(title: "A PDF could not be filed",
                              body: folders.notFiled == nil
                                ? "It is still in the watched folder. Open Chart Filer to see why, then upload and process it by hand."
                                : "It was moved to the Not Filed folder. Open Chart Filer to see why, then upload and process it by hand.")
            } else if outcome.attention > 0 {
                Notifier.post(title: "A filed PDF needs attention",
                              body: "It is in the chart, but its DrChrono task could not be created. Open Chart Filer for details.")
            }
            return 0
        } catch let e as DCError {
            switch e {
            case .authRequired(let m):
                // Waiting does not fix a lost sign-in: stop calling DrChrono until a person signs in again.
                session.authLost(m)
                append(.error, "Paused: \(m)")
                NSApp.requestUserAttention(.criticalRequest)
                return 6
            case .rateLimited(let seconds):
                // The length of the wait says which limit it was: seconds for "too fast", up to an hour
                // for the hour's 500 calls (which start again at the top of the hour).
                append(.info, seconds > 90
                       ? "DrChrono's hourly call limit is used up; waiting \(seconds) s for the hour to turn"
                       : "DrChrono said calls were coming too fast; waiting \(max(60, seconds)) s")
                status = seconds > 90 ? "Waiting for DrChrono's hourly call limit to start again" : "Waiting: DrChrono asked the app to slow down"
                return max(60, seconds)
            case .network:
                append(.info, "\(e) - trying again in a minute")
                status = "Waiting for the network"
                return 60
            case .http(401, _, _):
                // One request refused although the sign-in is good. The app stays signed in. The file is
                // tried once more after two minutes; refused again, it goes to Not Filed and the queue moves on.
                refused[name, default: 0] += 1
                if refused[name, default: 0] < 2 {
                    append(.info, "\(e) - trying this file once more in two minutes")
                    status = "Waiting: DrChrono refused a request"
                    return 120
                }
                refused[name] = nil
                return setAside(staged, name, folders, fax, "\(e)")
            default:
                return setAside(staged, name, folders, fax, "\(e)")
            }
        } catch {
            return setAside(staged, name, folders, fax, "unexpected problem (\(type(of: error)))")
        }
    }

    private func setAside(_ staged: URL, _ name: String, _ folders: Folders, _ fax: Bool, _ reason: String) -> Int {
        // To the shared Not Filed folder (or back where it was saved), marked so it is not picked up again by itself.
        let sha = (try? Data(contentsOf: staged)).map { Pipeline.sha($0) }
        let dest = Folders.move(staged, to: folders.notFiled ?? folders.root, as: name) ?? staged
        if let s = sha { store.markDone("\(s)|unsuccessful", "1") }
        store.add(ReviewItem(filePath: dest.path, originalName: name, kind: "Document", reason: reason,
                             patientID: nil, taskID: nil, sha: sha, unfiled: true, fromFax: fax))
        append(.review, "A file was NOT filed - \(reason)")
        refreshLists()
        Notifier.post(title: "A PDF could not be filed",
                      body: "Open Chart Filer to see why, then upload and process it by hand.")
        return 0
    }

    // MARK: insurance cards

    /// What DrChrono has in one insurance slot, in words for the person deciding where to save a card.
    /// What was typed for the patient on an insurance card: DrChrono's own number for the patient, or the
    /// chart ID shown on the chart ("LIJU07CC4758"). Returns the patient's number, or why there is none.
    func patientNumber(from typed: String) async -> (id: Int?, problem: String) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Int(text) { return (id, "") }
        guard !text.isEmpty else { return (nil, "Enter the patient's chart ID or DrChrono ID first.") }
        do {
            if let id = try await api.patientID(chartID: text) { return (id, "") }
            return (nil, "No single chart in DrChrono has the chart ID \(text.uppercased()). Check it against the chart.")
        } catch let e as DCError {
            if case .authRequired(let m) = e { session.authLost(m) }
            return (nil, "The chart could not be looked up: \(e)")
        } catch {
            return (nil, "The chart could not be looked up.")
        }
    }

    func onFile(patientID: Int, slot: InsuranceSlot, card: InsuranceCard) async -> String {
        do {
            let found = try await api.insurance(patient: patientID, slot: slot)
            let who = "\(J.str(found.patient["last_name"])), \(J.str(found.patient["first_name"]))"
            let id = J.str(found.current["insurance_id_number"])
            if id.isEmpty { return "\(who): nothing is on file as \(slot.rawValue) insurance." }
            let company = J.str(found.current["insurance_company"])
            let tail = String(id.suffix(4))
            return "\(who): \(slot.rawValue) insurance on file is \(company.isEmpty ? "(no company name)" : company), ID ending \(tail). "
                + (CardParser.replaces(existing: found.current, card: card)
                    ? "Saving will REPLACE it with this card."
                    : "Same ID number: saving updates it.")
        } catch {
            return "\(error)"
        }
    }

    func lookupPayers(_ term: String) async -> [PayerChoice] {
        let t = term.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return [] }
        let found = (try? await api.payers(term: t)) ?? []
        return found.prefix(12).map { PayerChoice(name: $0.name, payerID: $0.id) }
    }

    /// Returns what to tell the person: empty when it simply worked.
    func saveCard(_ item: CardItem, card: InsuranceCard, patientID: Int, slot: InsuranceSlot, attachImages: Bool) async -> String {
        do {
            let result = try await pipeline.saveCard(item, card: card, patientID: patientID, slot: slot,
                                                     attachImages: attachImages, cfg: cfg)
            refreshLists()
            return result.note
        } catch let e as DCError {
            if case .authRequired(let m) = e { session.authLost(m) }
            let detail = e.detail
            return "Not saved: \(e)" + (detail.isEmpty ? "" : " (\(detail))")
        } catch {
            return "Not saved: unexpected problem."
        }
    }

    /// Takes a card off the list without writing anything. The PDF stays where it is.
    func discardCard(_ item: CardItem) {
        var out = item
        out.done = true
        store.update(out)
        refreshLists()
    }

    // MARK: checks before relying on a call

    /// Read-only calls, one per kind of thing the app uses. Only the status of each answer is shown.
    func runAPICheck() async {
        checkResults = ["Checking..."]
        let today = SimpleDate(Date()).iso
        var checks: [(String, String, [(String, String)])] = [
            ("Signed-in user", "/api/users/current", []),
            ("Patients", "/api/patients", [("page_size", "1")]),
            ("Appointments", "/api/appointments", [("date", today), ("verbose", "true"), ("page_size", "1")]),
            ("Visit types", "/api/appointment_profiles", [("page_size", "1")]),
            ("Billing lines", "/api/line_items", [("since", today), ("page_size", "1")]),
            ("Note fields", "/api/clinical_note_field_types", [("page_size", "1")]),
            ("Note values", "/api/clinical_note_field_values", [("since", today), ("page_size", "1")]),
            ("Doctors", "/api/doctors", [("page_size", "1")]),
            ("Offices", "/api/offices", [("page_size", "1")]),
            ("EOB records", "/api/eobs", [("page_size", "1")]),
            ("Task statuses", "/api/task_statuses", [("page_size", "1")]),
        ]
        var notes: [String] = []
        if let t = cfg.testPatientID {
            checks.append(("Documents (test patient)", "/api/documents", [("patient", String(t)), ("since", "1900-01-01"), ("page_size", "1")]))
            checks.append(("Authorizations (test patient)", "/api/patient_authorizations", [("patient", String(t)), ("page_size", "1")]))
            let visits = (try? await api.getAll("/api/appointments", query: [("patient", String(t)), ("since", "1900-01-01"), ("page_size", "5")], maxPages: 1)) ?? []
            if let appt = visits.compactMap({ J.int($0["id"]) }).first {
                checks.append(("Billing notes (test patient's visit)", "/api/claim_billing_notes", [("appointment", String(appt)), ("page_size", "1")]))
            } else {
                notes.append("Billing notes: not checked - the test patient has no appointment.")
            }
        } else {
            notes.append("Set a test patient ID to also check documents, authorizations and billing notes.")
        }
        var out: [String] = []
        for c in checks {
            let answer = await api.probe(c.1, query: c.2)
            out.append("\(c.0)  (GET \(c.1)):  \(answer)")
        }
        if let email = await mail.signedInEmail() {
            out.append("Google: signed in as \(email)")
        } else {
            out.append("Google: not signed in (needed only for faxing)")
        }
        checkResults = out + notes
    }

    // MARK: small actions for the views

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch this folder"
        if panel.runModal() == .OK, let url = panel.url {
            cfg.watchFolder = url.path
            saveConfig()
            if signedIn { start() }
        }
    }

    private func pickFolder(_ prompt: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    func chooseFaxFolder() {
        if let p = pickFolder("Fax from this folder") { cfg.faxFolder = p; saveConfig() }
    }

    func chooseSharedFolder() {
        if let p = pickFolder("Use this shared folder") { cfg.sharedFolder = p; saveConfig() }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            append(.error, "'Open at login' could not be changed: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func open(_ path: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }

    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

    func openFiledFolder() {
        guard !cfg.watchFolder.isEmpty else { return }
        let folders = Folders(root: URL(fileURLWithPath: cfg.watchFolder), sharedPath: cfg.sharedFolder)
        folders.ensure()
        NSWorkspace.shared.open(folders.filed)
    }

    /// Lets a file that was left for manual filing be processed once more (it is picked up within seconds
    /// if it is still in the watched folder). Steps that already succeeded are not repeated.
    func tryAgain(_ item: ReviewItem) {
        if let sha = item.sha { store.clear("\(sha)|unsuccessful") }
        skipped.removeAll()
        // A PDF waiting in the shared Not Filed folder is put back into the folder it was saved in.
        let home = root(fax: item.fromFax == true)
        let file = URL(fileURLWithPath: item.filePath)
        if file.deletingLastPathComponent().standardizedFileURL != home.standardizedFileURL,
           FileManager.default.fileExists(atPath: file.path) {
            Folders.move(file, to: home, as: item.originalName)
        }
        store.setResolved(item.id, true)
        refreshLists()
    }

    /// Charts for a person to pick from: a name ("last, first" or "first last") or a date of birth.
    func searchPatients(_ text: String) async -> (found: [PatientRecord], message: String) {
        do {
            let found = try await api.patients(search: text)
            return (found, found.isEmpty ? "No patient matches. Try the last name alone, or the date of birth." : "")
        } catch {
            return ([], session.describe(error))
        }
    }

    /// Files a document left in Not Filed in the chart a person picked, by running it through the usual
    /// steps again with that choice. For a document naming several patients this settles one of them; the
    /// others' parts are redacted in this patient's copy as usual.
    /// `task`: once it is in the chart, make the task for the Front Office group to file, process and notate it.
    func file(_ item: ReviewItem, to patient: PatientRecord, task: Bool) {
        guard let sha = item.sha else { return }
        pipeline.choose(sha: sha, block: item.block ?? 0, patient: patient, task: task)
        append(.info, "A person chose patient \(patient.id) for a document in Not Filed; filing it now"
                      + (task ? " and asking for a task" : ""))
        tryAgain(item)
    }

    /// Makes a new chart from a document left in Not Filed, because a person said to, and files it there.
    func createChart(for item: ReviewItem) {
        guard let sha = item.sha else { return }
        pipeline.approveNewChart(sha: sha, block: item.block ?? 0)
        append(.info, "A person asked for a new chart for a document in Not Filed; making it now")
        tryAgain(item)
    }

    /// Anyone already in DrChrono who is, or might be, the new patient a person is about to make a chart for.
    func existing(like d: NewPatientDetails) async -> (same: [PatientRecord], close: [PatientRecord], problem: String) {
        do {
            let named = try await api.patients(last: d.last, first: d.first)
            let sameDay = try await api.patients(dob: d.dob.iso)
            let found = DuplicateCheck.sort(d, named: named, sameDOB: sameDay)
            return (found.same, found.close, "")
        } catch {
            return ([], [], session.describe(error))
        }
    }

    /// Makes a new chart from details a person typed for a document left in Not Filed, files it there,
    /// emails the patient how to book when an address was given, and creates the task to call them.
    func createChart(for item: ReviewItem, details: NewPatientDetails) {
        guard let sha = item.sha else { return }
        pipeline.approveNewChart(sha: sha, block: item.block ?? 0, details: details)
        append(.info, "A person entered a new patient for a document in Not Filed; making the chart now")
        tryAgain(item)
    }

    /// Not something for a chart (an advertisement, a cover sheet): it goes to the Not Filed folder and
    /// off the list, and is not looked at again.
    func notClinical(_ item: ReviewItem) {
        let folders = Folders(root: root(fax: item.fromFax == true), sharedPath: cfg.sharedFolder)
        let file = URL(fileURLWithPath: item.filePath)
        if let place = folders.notFiled, file.deletingLastPathComponent().standardizedFileURL != place.standardizedFileURL,
           FileManager.default.fileExists(atPath: file.path) {
            Folders.move(file, to: place, as: item.originalName)
        }
        append(.info, "A document was marked as not a clinical document and left in Not Filed")
        // Every entry for the same file goes with it.
        for other in reviews where other.sha != nil && other.sha == item.sha && !other.resolved { store.setResolved(other.id, true) }
        store.setResolved(item.id, true)
        refreshLists()
    }

    func copy(_ text: String) { session.copy(text) }

    func resolve(_ item: ReviewItem) {
        store.setResolved(item.id, true)
        refreshLists()
    }

    func setEntered(_ item: AuthItem, _ value: Bool) {
        store.setEntered(item.id, value)
        refreshLists()
    }
}
