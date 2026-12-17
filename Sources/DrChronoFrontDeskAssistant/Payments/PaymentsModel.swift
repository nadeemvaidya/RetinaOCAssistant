import CopayCore
import DrChronoKit
import Foundation
import SwiftUI

/// The payments part's settings. The Square access token is in the Keychain, not here.
struct PaymentsConfig: Codable, Equatable {
    /// Off until someone turns it on. Turn it on on ONE Mac only, or two Macs may post the same payment.
    var enabled = false
    /// Post without asking when the rules are sure. Off = every payment waits for a person.
    var autoPost = true
    var minutes = 5
    /// Payments taken before this moment are never touched (they were handled by hand before the app was).
    var startedAt: Date?
    var lastSync: Date?

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        autoPost = try c.decodeIfPresent(Bool.self, forKey: .autoPost) ?? true
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 5
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        lastSync = try c.decodeIfPresent(Date.self, forKey: .lastSync)
    }
}

/// What the app knows about one Square payment and what became of it.
struct PaymentEntry: Codable, Identifiable, Equatable {
    /// `waiting`: whose it is and which visit it pays are settled, but the visit has no billing lines yet;
    /// it is posted, on the exam line, once the codes are in.
    enum State: String, Codable { case verify, posted, dismissed, unknown, waiting }

    /// Square's payment ID. It is written into DrChrono as the payment's trace number.
    var id: String
    var createdAt: String
    var day: String
    var cents: Int
    var paidWith: String
    var method: String
    var receipt: String
    var note: String
    /// What Square says about who paid, for a person to read.
    var payer: String
    var state: State
    var reason: String
    var suggested: Int?
    var suggestedName: String
    var patient: Int?
    var patientName: String
    var appointment: Int?
    var drchronoID: Int?
    var postedAt: Date?
    var auto: Bool
    /// When a waiting payment's visit was last looked at for billing lines, and when the wait began.
    var checkedAt: Date?
    var waitingSince: Date?
    /// The code of the billing line the payment was put on.
    var lineCode: String?

    var dollars: String { String(format: "$%d.%02d", cents / 100, abs(cents) % 100) }
}

/// Square payments brought into DrChrono. A payment is posted by itself only when the rules in
/// `PaymentMatcher` are sure whose it is; otherwise it waits in the list for a person. Each Square
/// payment is posted at most once, with Square's ID as the trace number.
@MainActor
final class PaymentsModel: ObservableObject {
    @Published var config: PaymentsConfig
    @Published var entries: [PaymentEntry] = []
    @Published var syncing = false
    @Published var status = ""
    @Published var hasToken: Bool
    /// The payment most recently set aside, so that one click brings it back.
    @Published var lastSetAside: PaymentEntry?

    let session: Session
    private let api: DrchronoAPI
    private var loop: Task<Void, Never>?
    private var patientCache: [Int: PaymentPatient] = [:]
    private var scheduleCache: [String: [PaymentPatient]] = [:]
    private static let folder = FrontDeskPaths.support.appendingPathComponent("Payments", isDirectory: true)
    private static var configFile: URL { folder.appendingPathComponent("config.json") }
    private static var ledgerFile: URL { folder.appendingPathComponent("payments.json") }

    init(session: Session) {
        self.session = session
        self.api = DrchronoAPI(tokens: session.tokens)
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.config = (try? Data(contentsOf: Self.configFile)).flatMap { try? dec.decode(PaymentsConfig.self, from: $0) } ?? PaymentsConfig()
        self.entries = (try? Data(contentsOf: Self.ledgerFile)).flatMap { try? dec.decode([PaymentEntry].self, from: $0) } ?? []
        self.hasToken = !(session.secrets.get("square_token") ?? "").isEmpty
        session.onSignedIn.append { [weak self] in self?.restart() }
        session.onSignedOut.append { [weak self] in self?.loop?.cancel() }
    }

    var toVerify: [PaymentEntry] { entries.filter { $0.state == .verify || $0.state == .unknown || $0.state == .waiting } }
    var done: [PaymentEntry] { entries.filter { $0.state == .posted || $0.state == .dismissed } }

    // MARK: - Saving

    private func write(_ data: Data?, to url: URL) {
        guard let data = data else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func encoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }

    func saveConfig() {
        if config.enabled && config.startedAt == nil { config.startedAt = Date() }
        config.minutes = min(max(config.minutes, 2), 120)
        write(try? encoder().encode(config), to: Self.configFile)
        restart()
    }

    private func saveLedger() {
        // Settled payments older than 90 days are dropped; ones still waiting are kept.
        let cutoff = Date().addingTimeInterval(-90 * 86400)
        entries.removeAll { e in
            (e.state == .posted || e.state == .dismissed) && (ISO8601DateFormatter().date(from: e.createdAt) ?? Date()) < cutoff
        }
        write(try? encoder().encode(entries), to: Self.ledgerFile)
    }

    func setToken(_ token: String) {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        session.secrets.set("square_token", t.isEmpty ? nil : t)
        hasToken = !t.isEmpty
        restart()
    }

    /// Checks the token by asking Square for the account's locations.
    func testToken() async -> String {
        guard let token = session.secrets.get("square_token"), !token.isEmpty else { return "No Square access token is saved." }
        do {
            let names = try await SquareAPI(token: token).locations()
            return names.isEmpty ? "Square answered, but the account has no locations." : "Connected to Square: " + names.joined(separator: ", ")
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Checking Square

    private func restart() {
        loop?.cancel()
        guard config.enabled, hasToken else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                // Skipped while DrChrono calls are short this hour; the payments are picked up next time.
                if await self?.session.tokens.roomForUnattended() ?? true { await self?.sync() }
                let minutes = self?.config.minutes ?? 5
                try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            }
        }
    }

    func sync() async {
        guard config.enabled, !syncing, session.signedIn, let started = config.startedAt,
              let token = session.secrets.get("square_token"), !token.isEmpty else { return }
        syncing = true
        defer { syncing = false }
        let now = Date()
        // Square can deliver a payment taken offline up to 72 hours late, so each check looks back that far,
        // but never before the moment this was switched on.
        let from = max(started, (config.lastSync ?? started).addingTimeInterval(-72 * 3600))
        do {
            let square = SquareAPI(token: token)
            let known = Set(entries.map { $0.id })
            let fresh = try await square.payments(from: from, to: now).filter { $0.status == "COMPLETED" && !known.contains($0.id) }
            for payment in fresh {
                await take(payment, square: square)
                saveLedger()
            }
            await retryWaiting()
            config.lastSync = now
            write(try? encoder().encode(config), to: Self.configFile)
            let waiting = toVerify.count
            status = "Checked Square at \(Self.clock(now))." + (waiting > 0 ? " \(waiting) to verify." : "")
        } catch {
            status = "Square was not checked: " + ((error as? AppError)?.message ?? session.describe(error))
        }
    }

    private static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f.string(from: date)
    }

    /// Works out whose a new payment is, and posts it or leaves it for a person.
    private func take(_ p: SquarePayment, square: SquareAPI) async {
        let day = p.day(in: .current)
        var customer: SquareCustomer?
        if !p.customerID.isEmpty { customer = try? await square.customer(p.customerID) }
        let who = PayerIdentity(payment: p, customer: customer)
        var entry = PaymentEntry(id: p.id, createdAt: p.createdAt, day: day, cents: p.cents, paidWith: p.paidWith,
                                 method: p.drchronoMethod, receipt: p.receiptNumber, note: p.note,
                                 payer: (who.names + who.emails).joined(separator: ", "),
                                 state: .verify, reason: "", suggested: nil, suggestedName: "", patient: nil,
                                 patientName: "", appointment: nil, drchronoID: nil, postedAt: nil, auto: false)
        do {
            var candidates: [PaymentPatient] = []
            for name in who.searches {
                for found in try await patients(first: name.first, last: name.last) where !candidates.contains(where: { $0.id == found.id }) {
                    var c = found
                    c.visit = try await visit(patient: c.id, day: day)
                    candidates.append(c)
                }
            }
            let narrowed = PaymentMatcher.narrow(who, candidates: candidates)
            guard var patient = narrowed.patient else {
                entry.reason = narrowed.reason
                entries.insert(entry, at: 0)
                return
            }
            if patient.visit == nil && PaymentMatcher.contactMatches(who, patient) {
                patient.balances = try await balances(patient: patient.id)
            }
            switch PaymentMatcher.decide(cents: p.cents, who: who, patient: patient) {
            case .verify(let reason, _):
                entry.reason = reason
                entry.suggested = patient.id
                entry.suggestedName = patient.name
                entries.insert(entry, at: 0)
            case .post(_, let appointment, let why):
                entry.suggested = patient.id
                entry.suggestedName = patient.name
                entry.reason = config.autoPost ? why : "ready to post (\(why)); posting without asking is turned off"
                entries.insert(entry, at: 0)
                if config.autoPost { await post(p.id, patient: patient, appointment: appointment, auto: true) }
            }
        } catch {
            entry.reason = "DrChrono could not be searched: " + session.describe(error)
            entries.insert(entry, at: 0)
        }
    }

    // MARK: - DrChrono lookups

    private static func number(_ v: Any?) -> Double {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) ?? 0 }
        return 0
    }

    private func patient(from row: [String: Any]) -> PaymentPatient? {
        guard let id = J.int(row["id"]) else { return nil }
        let p = PaymentPatient(id: id, first: J.str(row["first_name"]), last: J.str(row["last_name"]),
                               email: J.str(row["email"]),
                               phones: [J.str(row["cell_phone"]), J.str(row["home_phone"])].filter { !$0.isEmpty },
                               doctor: J.int(row["doctor"]))
        patientCache[id] = p
        return p
    }

    /// Patients with this first and last name.
    func patients(first: String, last: String) async throws -> [PaymentPatient] {
        let rows = try await api.getAll("/api/patients", query: ["first_name": first, "last_name": last])
        return rows.compactMap { patient(from: $0) }
            .filter { PaymentMatcher.nameMatches("\(first) \(last)", first: $0.first, last: $0.last) }
    }

    private func liveAppointments(_ rows: [[String: Any]]) -> [[String: Any]] {
        rows.filter { row in
            let status = J.str(row["status"]).lowercased()
            return !J.bool(row["deleted_flag"]) && !["cancelled", "rescheduled", "no show"].contains(status)
        }
    }

    /// The patient's appointment on a day (the earliest, when there are several); nil when there is none.
    func visit(patient: Int, day: String) async throws -> Int? {
        guard !day.isEmpty else { return nil }
        let rows = try await api.getAll("/api/appointments", query: ["patient": String(patient), "date": day])
        return liveAppointments(rows).sorted { J.str($0["scheduled_time"]) < J.str($1["scheduled_time"]) }
            .first.flatMap { J.int($0["id"]) }
    }

    /// The patient's visits that still have a patient balance, newest first.
    func balances(patient: Int) async throws -> [AppointmentBalance] {
        let rows = try await api.getAll("/api/line_items", query: ["patient": String(patient)])
        return PaymentMatcher.balances(lines: rows.compactMap { row in
            guard let appointment = J.int(row["appointment"]) else { return nil }
            return (appointment, J.str(row["service_date"]), Self.number(row["balance_pt"]))
        })
    }

    /// Everyone with an appointment on a day, for a person to pick from. Each carries that day's visit.
    func schedule(day: String) async -> [PaymentPatient] {
        if let hit = scheduleCache[day] { return hit }
        guard !day.isEmpty, let rows = try? await api.getAll("/api/appointments", query: ["date": day]) else { return [] }
        var out: [PaymentPatient] = []
        for row in liveAppointments(rows) {
            guard let pid = J.int(row["patient"]), let appointment = J.int(row["id"]),
                  !out.contains(where: { $0.id == pid }) else { continue }
            var p = patientCache[pid]
            if p == nil, let fetched = try? await api.get("/api/patients/\(pid)") as? [String: Any] { p = patient(from: fetched) }
            guard var found = p else { continue }
            found.visit = appointment
            out.append(found)
        }
        out.sort { ($0.last + $0.first).lowercased() < ($1.last + $1.first).lowercased() }
        scheduleCache[day] = out
        return out
    }

    /// A patient by DrChrono ID, from what was already read when possible.
    func patientByID(_ id: Int) async -> PaymentPatient? {
        if let hit = patientCache[id] { return hit }
        guard let row = try? await api.get("/api/patients/\(id)") as? [String: Any] else { return nil }
        return patient(from: row)
    }

    /// A typed name, as "first last" or "last, first".
    func search(_ text: String) async -> [PaymentPatient] {
        guard let name = PaymentMatcher.split(text) else { return [] }
        return (try? await patients(first: name.first, last: name.last)) ?? []
    }

    // MARK: - Posting

    private func update(_ id: String, _ change: (inout PaymentEntry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[i])
        saveLedger()
    }

    /// The billing lines of a visit.
    private func lines(appointment: Int) async throws -> [VisitLine] {
        try await api.getAll("/api/line_items", query: ["appointment": String(appointment)]).compactMap { row in
            guard let id = J.int(row["id"]) else { return nil }
            return VisitLine(id: id, code: J.str(row["code"]), balanceCents: Int((Self.number(row["balance_pt"]) * 100).rounded()))
        }
    }

    /// Payments waiting for their visit's codes are looked at again, each at most every half hour so the
    /// checks stay well inside DrChrono's call allowance. After a week without codes a person is asked.
    private func retryWaiting() async {
        let now = Date()
        for e in entries where e.state == .waiting {
            guard let pid = e.patient, let visit = e.appointment else {
                update(e.id) { $0.state = .verify; $0.reason = "choose the patient and the visit again" }
                continue
            }
            if now.timeIntervalSince(e.waitingSince ?? now) > 7 * 86_400 {
                update(e.id) {
                    $0.state = .verify; $0.suggested = pid; $0.suggestedName = $0.patientName
                    $0.reason = "The visit still has no billing codes after a week. Post it by hand."
                }
                continue
            }
            if let last = e.checkedAt, now.timeIntervalSince(last) < 1800 { continue }
            var p = patientCache[pid]
            if p == nil, let row = try? await api.get("/api/patients/\(pid)") as? [String: Any] { p = patient(from: row) }
            guard let found = p else { continue }
            await post(e.id, patient: found, appointment: visit, auto: e.auto)
        }
    }

    /// Records a Square payment in DrChrono, on an appointment or (appointment nil) on the patient's account.
    /// Looks first for a payment already carrying this Square ID, so the same payment is never entered twice.
    /// On an appointment the whole amount goes on one billing line (the exam: see `PaymentLine.choose`), so
    /// DrChrono does not show it as unallocated. A visit with no lines yet makes the payment wait for them,
    /// unless `withoutLine` says to post it on the visit as it is.
    func post(_ id: String, patient: PaymentPatient, appointment: Int?, auto: Bool, withoutLine: Bool = false) async {
        guard let entry = entries.first(where: { $0.id == id }), entry.state != .posted, entry.cents > 0 else { return }
        do {
            var line: VisitLine?
            if let visit = appointment, !withoutLine {
                line = PaymentLine.choose(try await lines(appointment: visit))
                if line == nil {
                    update(id) {
                        if $0.state != .waiting { $0.waitingSince = Date() }
                        $0.state = .waiting; $0.checkedAt = Date(); $0.auto = auto
                        $0.patient = patient.id; $0.patientName = patient.name; $0.appointment = visit
                        $0.suggested = patient.id; $0.suggestedName = patient.name
                        $0.reason = "Waiting for the visit's billing codes. It will be posted on the exam line for \(patient.name) once they are entered."
                    }
                    return
                }
            }
            let existing = try await api.getAll("/api/patient_payments", query: ["patient": String(patient.id), "since": entry.day])
            if let same = existing.first(where: { J.str($0["trace_number"]) == id }) {
                update(id) {
                    $0.state = .posted; $0.patient = patient.id; $0.patientName = patient.name
                    $0.drchronoID = J.int(same["id"]); $0.postedAt = Date(); $0.auto = auto
                    $0.appointment = J.int(same["appointment"])
                    $0.reason = "already in DrChrono with this Square ID"
                }
                return
            }
            // A payment of the same amount entered by hand that day may be this very one: never guess.
            let lookalike = existing.first { row in
                J.str(row["trace_number"]).isEmpty && Int((Self.number(row["amount"]) * 100).rounded()) == entry.cents
                    && (J.str(row["received_date"]).hasPrefix(entry.day) || J.str(row["posted_date"]).hasPrefix(entry.day))
            }
            if auto, lookalike != nil {
                update(id) {
                    $0.state = .verify
                    $0.reason = "\(patient.name) already has a payment of \(entry.dollars) recorded that day. If that is this payment, choose Not a Patient Payment; otherwise post it."
                }
                return
            }
            var body: [String: Any] = ["patient": patient.id, "amount": String(format: "%d.%02d", entry.cents / 100, entry.cents % 100),
                                       "payment_method": entry.method, "trace_number": id, "received_date": entry.day,
                                       "notes": "Square payment \(entry.receipt.isEmpty ? id : entry.receipt), \(entry.paidWith). Entered by RetinaOC Assistant."]
            if let a = appointment { body["appointment"] = a }
            if let l = line { body["line_item"] = l.id }
            if let d = patient.doctor { body["doctor"] = d }
            let made = try await api.post("/api/patient_payments", json: body)
            update(id) {
                $0.state = .posted; $0.patient = patient.id; $0.patientName = patient.name; $0.appointment = appointment
                $0.drchronoID = J.int(made["id"]); $0.postedAt = Date(); $0.auto = auto
                $0.lineCode = line?.code
                if !auto { $0.reason = "posted by hand" }
            }
        } catch is DrchronoAPI.NoAnswer {
            update(id) {
                $0.state = .unknown; $0.suggested = patient.id; $0.suggestedName = patient.name
                $0.reason = "DrChrono did not answer when this was posted for \(patient.name). It may or may not be there. Post it again: the app looks for it first and will not enter it twice."
            }
        } catch {
            // A payment that was only waiting for codes keeps waiting when DrChrono asks the app to slow
            // down; any other failure is shown to a person.
            var slowDown = false
            if let e = error as? DCError, case .rateLimited = e { slowDown = true }
            update(id) {
                if $0.state == .waiting && slowDown {
                    $0.checkedAt = Date()
                } else {
                    $0.state = .verify; $0.suggested = patient.id; $0.suggestedName = patient.name
                    $0.reason = "Not posted: " + session.describe(error)
                }
            }
        }
    }

    /// Sets a payment aside: it is not a patient payment, or it was already entered by hand.
    func dismiss(_ id: String) {
        guard let before = entries.first(where: { $0.id == id }) else { return }
        update(id) { $0.state = .dismissed; $0.reason = "set aside by hand" }
        lastSetAside = before
    }

    /// Puts the payment just set aside back exactly as it was. Nothing was sent to DrChrono in between.
    func undoSetAside() {
        guard let before = lastSetAside else { return }
        update(before.id) { if $0.state == .dismissed { $0 = before } }
        lastSetAside = nil
    }

    /// Brings a payment that was set aside back to the list.
    func restore(_ id: String) {
        update(id) { if $0.state == .dismissed { $0.state = .verify; $0.reason = "brought back" } }
        if lastSetAside?.id == id { lastSetAside = nil }
    }
}
