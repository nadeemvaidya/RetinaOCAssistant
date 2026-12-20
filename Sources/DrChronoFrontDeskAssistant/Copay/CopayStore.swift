import CopayCore
import DrChronoKit
import Foundation
#if canImport(Combine)
import Combine
#endif

/// One code on a visit with its estimate.
struct CodeLine: Identifiable, Sendable {
    let id: String
    let code: String
    let modifiers: [String]
    let quantity: Double
    let source: CodeSource
    let estimate: Estimate
    var excluded: Bool
    /// Paid by the patient's copay assistance (a J or Q code or 67028 on a flagged patient): shown, greyed,
    /// and left out of what the patient is asked for.
    var assisted = false

    /// Whether the line adds to the visit's estimate.
    var counts: Bool { !excluded && !assisted }

    var label: String {
        let mods = modifiers.isEmpty ? "" : "-" + modifiers.joined(separator: ",")
        let qty = quantity == 1 ? "" : " x" + formatQuantity(quantity)
        return code + mods + qty
    }
}

/// One billed code from an earlier visit that the patient still owes on (or has a credit on).
struct PriorLine: Identifiable, Sendable {
    let id: String
    let serviceDate: String              // YYYY-MM-DD
    let code: String
    let amount: Double
    /// Paid by copay assistance, so left out of the prior balance.
    let assisted: Bool
}

struct CopayVisit: Identifiable, Sendable {
    enum Kind: String, Sendable { case locked, unlocked, billed }

    let id: Int                          // appointment id
    let patientID: Int
    var patient: String
    var time: String
    var insurer: String
    var visitType: String
    var kind: Kind
    var billingStatus: String
    var lines: [CodeLine]
    var priorBalance: Double?            // nil = could not be loaded
    /// The patient carries DrChrono's "Copay Assistance" flag.
    var copayAssistance = false
    /// Owed on earlier visits for the drug and injection, which copay assistance pays: already left
    /// out of `priorBalance`. Zero for a patient without the flag.
    var assistedPrior: Double = 0
    /// What the prior balance is made of, latest visit first.
    var priorLines: [PriorLine] = []

    /// Estimated patient share for today's codes, leaving out excluded ones and those paid by
    /// copay assistance.
    var today: Double {
        roundCents(lines.filter { $0.counts }.reduce(0) { $0 + $1.estimate.total })
    }

    /// What copay assistance is expected to pay today.
    var assistedAmount: Double {
        roundCents(lines.filter { $0.assisted && !$0.excluded }.reduce(0) { $0 + $1.estimate.total })
    }

    var total: Double { roundCents((priorBalance ?? 0) + today) }

    /// Codes that count toward today but have no history to estimate from.
    var unestimated: [String] {
        lines.filter { $0.counts && $0.estimate.basis == .none }.map { $0.code }
    }
}

func formatQuantity(_ q: Double) -> String {
    q == q.rounded() ? String(Int(q)) : String(q)
}

func money(_ value: Double) -> String {
    let text = String(format: "%.2f", abs(value))
    return (value < -0.004 ? "-$" : "$") + text
}

private func intValue(_ any: Any?) -> Int? {
    if let n = any as? NSNumber { return n.intValue }
    if let s = any as? String { return Int(s) }
    return nil
}

private func doubleValue(_ any: Any?) -> Double? {
    if let n = any as? NSNumber { return n.doubleValue }
    if let s = any as? String { return Double(s) }
    return nil
}

private func stringValue(_ any: Any?) -> String? {
    if let s = any as? String { return s }
    if let n = any as? NSNumber { return n.stringValue }
    return nil
}

private struct TodayLine {
    var code: String
    var modifiers: [String]
    var quantity: Double
}

/// A visit as loaded from drchrono, before estimating.
private struct RawVisit {
    var id: Int
    var patientID: Int
    var time: String
    var insurer: String
    var payerKey: String
    var visitType: String
    var profileKey: String
    var kind: CopayVisit.Kind
    var billingStatus: String
    var lines: [TodayLine]
}

private struct CopayPatient {
    var name: String
    var keys: Set<String>
    var named = false
    var historyAt: Date?                 // when this patient's billed codes were last loaded
    var assistance = false               // carries the "Copay Assistance" flag
    var flagsAt: Date?                   // when the patient's flags were last read
}

/// The copay estimates: the day's schedule with what each patient is likely to owe.
/// This part only reads from DrChrono.
@MainActor
final class CopayStore: ObservableObject {
    @Published var config = CopayConfig.load()
    @Published var date = Date()
    @Published var visits: [CopayVisit] = []
    @Published var loading = false
    @Published var status = ""
    @Published var busyText: String?
    @Published var errorText: String?
    @Published var notice: String?
    @Published var historyCount = 0
    @Published var canResumeDownload = false
    @Published var autoRefresh = (UserDefaults.standard.object(forKey: "autoRefresh") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(autoRefresh, forKey: "autoRefresh")
            scheduleAutoRefresh()
        }
    }

    let session: Session
    private let api: DrchronoAPI
    private let history = HistoryStore()
    private var patients: [Int: CopayPatient] = [:]          // names stay in memory only
    private var flagTypes: [Int: String]?                    // DrChrono's patient flag names, by id
    private var profileNames: [Int: String] = [:]
    private var raw: [RawVisit] = []
    private var rawDay = ""
    private var excluded: [String: [String]] = [:]          // appointment id -> excluded line ids
    private var todayLines: [Int: [[String: Any]]] = [:]
    private var serviceDateFilterWorks = true
    private var unlabelled: Set<Int> = []                   // appointments whose labels could not be loaded
    private var lastIncremental: Date?
    private var timer: Timer?
    /// The visits whose notes were locked at the last look, per day, to tell when one is locked.
    private var knownLocked: (day: String, ids: Set<Int>)?
    private var lastDoctorID = ""
    private let skipStatuses: Set<String> = ["Cancelled", "No Show", "Rescheduled"]
    // Visits with these billing statuses count as billed (compared in lower case).
    private let billedStatuses: Set<String> = ["bill insurance", "paid in full", "settled"]
    static let autoInterval: TimeInterval = 300
    static let labelBudget = 40                             // remittance lookups per refresh

    init(session: Session) {
        self.session = session
        api = DrchronoAPI(tokens: session.tokens)
        if let data = try? Data(contentsOf: AppFiles.url("excluded.json")),
           let saved = try? JSONDecoder().decode([String: [String]].self, from: data) {
            excluded = saved
        }
        historyCount = history.count
        canResumeDownload = history.resumeURL != nil
        scheduleAutoRefresh()
        session.onSignedIn.append { [weak self] in
            Task { @MainActor in
                self?.errorText = nil
                await self?.reload()
            }
        }
        session.onSignedOut.append { [weak self] in self?.signedOut() }
        lastDoctorID = session.shared.doctorID
        session.onSharedChange.append { [weak self] shared in
            // Only the doctor ID changes what this part loads.
            guard let self = self, shared.doctorID != self.lastDoctorID else { return }
            self.lastDoctorID = shared.doctorID
            self.profileNames = [:]
            Task { @MainActor in await self.reload() }
        }
    }

    private var signedIn: Bool { session.signedIn }

    // MARK: Settings and sign-in

    func saveConfig() {
        config.save()
    }

    private func signedOut() {
        visits = []
        raw = []
        status = ""
        knownLocked = nil
    }

    // MARK: Dates

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func dayString(_ date: Date) -> String { Self.dayFormatter.string(from: date) }

    /// "2026-02" -> "2026-02-28"
    private func lastDay(ofMonth month: String) -> String {
        let calendar = Calendar(identifier: .gregorian)
        guard let first = Self.dayFormatter.date(from: month + "-01"),
              let days = calendar.range(of: .day, in: .month, for: first) else { return month + "-28" }
        return month + String(format: "-%02d", days.count)
    }

    /// "2026-12" -> "2027-01"
    private func monthAfter(_ month: String) -> String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return "9999-12" }
        return parts[1] == 12 ? String(format: "%04d-01", parts[0] + 1)
            : String(format: "%04d-%02d", parts[0], parts[1] + 1)
    }

    // MARK: Reading drchrono rows

    private var doctorQuery: [String: String] {
        let doctor = session.shared.doctorID.trimmingCharacters(in: .whitespaces)
        return doctor.isEmpty ? [:] : ["doctor": doctor]
    }

    private var ignoredCodes: CodeFilter { CodeFilter(config.ignoredCodes, keep: config.keptCodes) }

    private func isLocked(_ appointment: [String: Any]) -> Bool {
        ((appointment["clinical_note"] as? [String: Any])?["locked"] as? Bool) == true
    }

    private func kind(of appointment: [String: Any]) -> CopayVisit.Kind {
        let billing = ((appointment["billing_status"] as? String) ?? "").lowercased()
        if billedStatuses.contains(billing) { return .billed }
        return isLocked(appointment) ? .locked : .unlocked
    }

    private func timeText(_ appointment: [String: Any]) -> String {
        let scheduled = (appointment["scheduled_time"] as? String) ?? ""
        return scheduled.count >= 16 ? String(scheduled.dropFirst(11).prefix(5)) : ""
    }

    /// The visit type: the appointment profile's name, or the reason when there is no profile.
    private func visitType(_ appointment: [String: Any]) -> String {
        if let id = intValue(appointment["profile"]), let name = profileNames[id], !name.isEmpty {
            return name
        }
        return ((appointment["reason"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func rememberAppointment(_ appointment: [String: Any]) {
        guard let id = intValue(appointment["id"]) else { return }
        let insurer = (appointment["primary_insurer_name"] as? String) ?? ""
        history.setAppt(id, ApptInfo(payer: normalizeKey(insurer), profile: normalizeKey(visitType(appointment))))
    }

    private func modifiers(_ item: [String: Any]) -> [String] {
        ((item["modifiers"] as? [Any]) ?? []).compactMap { $0 as? String }
            .map { $0.uppercased() }.filter { !$0.isEmpty }
    }

    /// A drchrono line item as a history record. nil for rows that cannot be used.
    private func record(from item: [String: Any]) -> HistoryRecord? {
        guard let id = intValue(item["id"]), let patient = intValue(item["patient"]),
              let code = stringValue(item["code"])?.uppercased(), !code.isEmpty,
              !ignoredCodes.contains(code) else { return nil }
        let day = String(((item["service_date"] as? String) ?? "").prefix(10))
        guard day.count == 10 else { return nil }
        let allowed = abs(doubleValue(item["allowed"]) ?? 0)
        let insurancePaid = abs(doubleValue(item["ins_total"]) ?? 0)
        let patientPaid = abs(doubleValue(item["pt_paid"]) ?? 0)
        let patientBalance = doubleValue(item["balance_pt"]) ?? 0
        let insuranceBalance = doubleValue(item["balance_ins"]) ?? 0
        let adjustment = doubleValue(item["adjustment"]) ?? 0
        // Insurance has processed the claim once it allowed or paid something, or
        // adjusted the charge and left nothing owed by the insurer.
        let processed = allowed > 0 || insurancePaid > 0 || (adjustment != 0 && insuranceBalance <= 0)
        return HistoryRecord(id: "li:\(id)", patient: "id:\(patient)",
                             appointment: intValue(item["appointment"]), code: code,
                             modifiers: modifiers(item),
                             quantity: doubleValue(item["quantity"]) ?? 1, serviceDate: day,
                             allowed: allowed,
                             patientTotal: roundCents(max(0, patientPaid + patientBalance)),
                             patientBalance: roundCents(patientBalance),
                             adjudicated: processed)
    }

    private func loadProfiles() async {
        guard profileNames.isEmpty,
              let rows = try? await api.getAll("/api/appointment_profiles", query: doctorQuery) else { return }
        for row in rows {
            if let id = intValue(row["id"]), let name = row["name"] as? String { profileNames[id] = name }
        }
    }

    // MARK: The day's schedule

    func reload() async {
        guard signedIn, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let day = dayString(date)
            // clinical_note (with its locked flag) is only returned with verbose=true
            var query = ["date": day, "verbose": "true"]
            for (key, value) in doctorQuery { query[key] = value }
            let all = try await api.getAll("/api/appointments", query: query)
            let live = all.filter {
                intValue($0["patient"]) != nil && intValue($0["id"]) != nil
                    && !skipStatuses.contains(($0["status"] as? String) ?? "")
            }
            await loadProfiles()
            for appointment in live { rememberAppointment(appointment) }

            await loadTodayLines(day: day, appointments: live.compactMap { intValue($0["id"]) })
            history.merge(todayLines.values.flatMap { $0 }.compactMap { record(from: $0) })

            // Each patient's name and billed codes, side by side.
            let patientIDs = Set(live.compactMap { intValue($0["patient"]) })
            await withTaskGroup(of: Void.self) { group in
                for id in patientIDs {
                    group.addTask { await self.loadPatient(id) }
                }
            }
            await updateHistory()
            history.fillApptInfo()

            raw = live.compactMap { appointment in
                guard let id = intValue(appointment["id"]),
                      let patient = intValue(appointment["patient"]) else { return nil }
                let insurer = (appointment["primary_insurer_name"] as? String) ?? ""
                let type = visitType(appointment)
                let lines = (todayLines[id] ?? []).compactMap { item -> TodayLine? in
                    guard let code = stringValue(item["code"])?.uppercased(), !code.isEmpty,
                          !ignoredCodes.contains(code) else { return nil }
                    return TodayLine(code: code, modifiers: modifiers(item),
                                     quantity: doubleValue(item["quantity"]) ?? 1)
                }
                return RawVisit(id: id, patientID: patient, time: timeText(appointment),
                                insurer: insurer, payerKey: normalizeKey(insurer),
                                visitType: type, profileKey: normalizeKey(type),
                                kind: kind(of: appointment),
                                billingStatus: (appointment["billing_status"] as? String) ?? "",
                                lines: lines)
            }
            rawDay = day
            recompute()
            await noticeNewlyLocked(day: day)
            await labelBasisClaims()
            history.save()
            historyCount = history.count
            errorText = nil
        } catch {
            errorText = session.describe(error)
        }
    }

    /// Tell the staff when a note was locked since the last look at the same day: its letter can now be
    /// faxed. No names: a notification may show on a locked screen.
    /// A locked note is also when the visit's codes are final, so that patient's billed codes are read again.
    private func noticeNewlyLocked(day: String) async {
        let locked = Set(raw.filter { $0.kind != .unlocked }.map { $0.id })
        if let known = knownLocked, known.day == day {
            let newly = locked.subtracting(known.ids)
            let fresh = newly.count
            if fresh > 0 {
                let again = Set(raw.filter { newly.contains($0.id) }.map { $0.patientID })
                for id in again {
                    patients[id]?.historyAt = nil
                    await loadPatient(id)
                }
                recompute()
                Notifier.post(title: "RetinaOC Assistant",
                              body: fresh == 1 ? "A note was locked. Its letter is ready to fax."
                                               : "\(fresh) notes were locked. Their letters are ready to fax.")
            }
        }
        knownLocked = (day, locked)
    }

    /// Today's billed codes for every visit, in one request when drchrono allows it.
    private func loadTodayLines(day: String, appointments: [Int]) async {
        todayLines = [:]
        if serviceDateFilterWorks {
            var found: [Int: [[String: Any]]] = [:]
            var valid = true
            var query = ["service_date": day, "page_size": "250"]
            for (key, value) in doctorQuery { query[key] = value }
            do {
                try await api.forEachPage("/api/line_items", query: query) { rows, _ in
                    for item in rows {
                        // If the date filter were ignored this would be every line item ever billed: stop.
                        if String(((item["service_date"] as? String) ?? "").prefix(10)) != day {
                            valid = false
                            return false
                        }
                        if let appointment = intValue(item["appointment"]) {
                            found[appointment, default: []].append(item)
                        }
                    }
                    return true
                }
            } catch {
                valid = false
            }
            if valid {
                todayLines = found
                return
            }
            serviceDateFilterWorks = false
        }
        // Slower way: ask for each visit's codes.
        await withTaskGroup(of: Void.self) { group in
            for id in appointments {
                group.addTask { await self.loadLines(appointment: id) }
            }
        }
    }

    private func loadLines(appointment id: Int) async {
        if let rows = try? await api.getAll("/api/line_items", query: ["appointment": String(id)]) {
            todayLines[id] = rows
        }
    }

    /// A patient's name (memory only) and their billed codes, which give both the
    /// prior balance and their own history. Reloaded at most once an hour.
    private func loadPatient(_ id: Int) async {
        var info = patients[id] ?? CopayPatient(name: "Patient \(id)", keys: ["id:\(id)"])
        // The name comes with the chart read just below (which is needed for the flags anyway); the short
        // summary is asked for only if that read did not give one. One call a patient instead of two.
        let flagsDue = info.flagsAt.map { !Calendar.current.isDateInToday($0) } ?? true
        if !info.named, !flagsDue,
           let p = try? await api.get("/api/patients_summary/\(id)") as? [String: Any] {
            let last = (p["last_name"] as? String) ?? ""
            let first = (p["first_name"] as? String) ?? ""
            let joined = [last, first].filter { !$0.isEmpty }.joined(separator: ", ")
            if !joined.isEmpty { info.name = joined }
            if let chart = stringValue(p["chart_id"]), !normalizeKey(chart).isEmpty {
                info.keys.insert("chart:" + normalizeKey(chart))
            }
            if let key = patientNameKey(first: first, last: last) { info.keys.insert(key) }
            info.named = true
        }
        // Flags are read once a day for each patient: one call per patient soon adds up against
        // DrChrono's 500 calls an hour.
        if flagsDue,
           let p = try? await api.get("/api/patients/\(id)", query: ["verbose": "true"]) as? [String: Any] {
            if !info.named {
                let last = (p["last_name"] as? String) ?? ""
                let first = (p["first_name"] as? String) ?? ""
                let joined = [last, first].filter { !$0.isEmpty }.joined(separator: ", ")
                if !joined.isEmpty { info.name = joined }
                if let chart = stringValue(p["chart_id"]), !normalizeKey(chart).isEmpty {
                    info.keys.insert("chart:" + normalizeKey(chart))
                }
                if let key = patientNameKey(first: first, last: last) { info.keys.insert(key) }
                info.named = !joined.isEmpty
            }
            let attached = (p["patient_flags_attached"] as? [[String: Any]]) ?? []
            if !attached.isEmpty && flagTypes == nil {
                // Names for flags that come back as an id only. Needs the settings permission; without
                // it the list stays empty and only flags that carry their own name are recognised.
                let types = (try? await api.getAll("/api/patient_flag_types")) ?? []
                var names: [Int: String] = [:]
                for t in types { if let tid = intValue(t["id"]) { names[tid] = (t["name"] as? String) ?? "" } }
                flagTypes = names
            }
            info.assistance = CopayAssistance.flagged(patient: p, typeNames: flagTypes ?? [:])
            info.flagsAt = Date()
        }
        // Each patient's billed codes are read once a day, and again when one of their notes is locked
        // (see noticeNewlyLocked) or Refresh is pressed. In between, changes arrive through the
        // half-hourly "what changed" check, which is two calls for everyone.
        let stale = info.historyAt.map { !Calendar.current.isDateInToday($0) } ?? true
        if stale, let rows = try? await api.getAll("/api/line_items",
                                                   query: ["patient": String(id), "page_size": "250"]) {
            history.merge(rows.compactMap { record(from: $0) })
            info.historyAt = Date()
        }
        patients[id] = info
    }

    /// Estimate every visit from what is loaded. No network.
    private func recompute() {
        let day = rawDay
        let index = HistoryIndex(Array(history.records.values))
        let ignored = ignoredCodes
        // What each patient owes on earlier visits, code by code. The same list gives the total, the part
        // copay assistance pays (J/Q codes and 67028), and the breakdown shown under the visit.
        var owed: [String: [HistoryRecord]] = [:]
        for r in history.records.values where r.id.hasPrefix("li:") && r.serviceDate < day && abs(r.patientBalance) > 0.004 {
            owed[r.patient, default: []].append(r)
        }
        var built: [CopayVisit] = []
        for visit in raw {
            let info = patients[visit.patientID]
            let keys = info?.keys ?? ["id:\(visit.patientID)"]
            var codes = visit.lines.map {
                ExpectedCode(code: $0.code, modifiers: $0.modifiers, quantity: $0.quantity,
                             source: visit.kind == .unlocked ? .entered : .billed)
            }
            if visit.kind == .unlocked {
                // Not locked yet: add the codes this kind of visit usually carries.
                let have = Set(codes.map { $0.code })
                codes += expectedCodes(patientKeys: keys, payer: visit.payerKey, profile: visit.profileKey,
                                       visitDate: day, index: index, ignored: ignored)
                    .filter { !have.contains($0.code) }
            }
            let off = Set(excluded[String(visit.id)] ?? [])
            var seen: [String: Int] = [:]
            var lines: [CodeLine] = []
            for code in codes {
                let base = code.code + (code.modifiers.isEmpty ? "" : "-" + code.modifiers.joined(separator: ","))
                let n = seen[base, default: 0]
                seen[base] = n + 1
                let lineID = n == 0 ? base : base + "#\(n)"
                let result = estimate(code: code.code, modifiers: code.modifiers, quantity: code.quantity,
                                      patientKeys: keys, payer: visit.payerKey, visitDate: day, index: index)
                lines.append(CodeLine(id: lineID, code: code.code, modifiers: code.modifiers,
                                      quantity: code.quantity, source: code.source, estimate: result,
                                      excluded: off.contains(lineID),
                                      assisted: (info?.assistance ?? false) && CopayAssistance.covers(code: code.code)))
            }
            // A flagged patient is not asked for what is owed on the drug and injection of earlier visits either.
            let flagged = info?.assistance ?? false
            let prior = (owed["id:\(visit.patientID)"] ?? [])
                .sorted { ($0.serviceDate, $0.code, $0.id) > ($1.serviceDate, $1.code, $1.id) }
                .map { PriorLine(id: $0.id, serviceDate: $0.serviceDate, code: $0.code, amount: $0.patientBalance,
                                 assisted: flagged && CopayAssistance.covers(code: $0.code)) }
            let assistedPrior = roundCents(prior.filter { $0.assisted }.reduce(0) { $0 + $1.amount })
            let balance: Double? = info?.historyAt == nil ? nil
                : roundCents(prior.filter { !$0.assisted }.reduce(0) { $0 + $1.amount })
            built.append(CopayVisit(id: visit.id, patientID: visit.patientID,
                                    patient: info?.name ?? "Patient \(visit.patientID)",
                                    time: visit.time,
                                    insurer: visit.insurer.isEmpty ? "No insurer on file" : visit.insurer,
                                    visitType: visit.visitType, kind: visit.kind,
                                    billingStatus: visit.billingStatus, lines: lines, priorBalance: balance,
                                    copayAssistance: flagged, assistedPrior: assistedPrior, priorLines: prior))
        }
        visits = built.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
        updateStatus()
    }

    private func updateStatus() {
        let locked = visits.filter { $0.kind != .unlocked }.count
        let expected = visits.reduce(0) { $0 + $1.today }
        status = "\(visits.count) visits · \(locked) locked · \(money(expected)) estimated today"
            + " · \(history.count) past codes on file"
    }

    // MARK: Copay, deductible or coinsurance

    /// The claims the estimates rest on are labelled copay, deductible or coinsurance from
    /// the insurer's remittance. Looked up once per past visit, then kept in the history file.
    private func labelBasisClaims() async {
        var wanted: [Int] = []
        var seen: Set<Int> = []
        for visit in visits {
            for line in visit.lines {
                for id in line.estimate.basisRecords {
                    guard id.hasPrefix("li:"), let r = history.records[id], r.split == nil,
                          r.adjudicated, r.patientTotal > 0, let appointment = r.appointment,
                          !seen.contains(appointment), !unlabelled.contains(appointment) else { continue }
                    seen.insert(appointment)
                    wanted.append(appointment)
                }
            }
        }
        if wanted.isEmpty { return }
        let batch = Array(wanted.prefix(Self.labelBudget))
        await withTaskGroup(of: Void.self) { group in
            for appointment in batch {
                group.addTask { await self.labelClaims(appointment: appointment) }
            }
        }
        recompute()
    }

    private func labelClaims(appointment: Int) async {
        guard let rows = try? await api.getAll("/api/transactions",
                                               query: ["appointment": String(appointment), "page_size": "250"]) else {
            unlabelled.insert(appointment)
            return
        }
        var byLine: [Int: [PatientAdjustment]] = [:]
        for row in rows {
            guard let line = intValue(row["line_item"]),
                  ((row["adjustment_group_code"] as? String) ?? "").uppercased() == "PR",
                  let reason = stringValue(row["adjustment_reason"]) else { continue }
            // Primary insurer's remittance only; a secondary repeats the same amounts.
            if let insurer = intValue(row["ins_name"]), insurer != 1 { continue }
            byLine[line, default: []].append(
                PatientAdjustment(reason: reason, amount: doubleValue(row["adjustment"]) ?? 0))
        }
        for r in history.records(forAppointment: appointment) where r.id.hasPrefix("li:") {
            guard let line = Int(r.id.dropFirst(3)) else { continue }
            history.setSplit(r.id, splitFromAdjustments(byLine[line] ?? [], patientTotal: r.patientTotal))
        }
    }

    // MARK: Excluding codes

    /// Leave a code out of the visit's estimate, or put it back.
    func toggleExcluded(visit visitID: Int, line lineID: String) {
        guard let v = visits.firstIndex(where: { $0.id == visitID }),
              let l = visits[v].lines.firstIndex(where: { $0.id == lineID }) else { return }
        visits[v].lines[l].excluded.toggle()
        var off = Set(excluded[String(visitID)] ?? [])
        if visits[v].lines[l].excluded { off.insert(lineID) } else { off.remove(lineID) }
        excluded[String(visitID)] = off.isEmpty ? nil : off.sorted()
        if let data = try? JSONEncoder().encode(excluded) { AppFiles.writePrivate(data, to: "excluded.json") }
        updateStatus()
    }

    // MARK: History

    /// Pick up billed codes changed in drchrono since the last update. At most every 30 minutes,
    /// and only after a full download has been done once.
    private func updateHistory() async {
        guard let last = history.lastSync, history.resumeURL == nil else { return }
        if let at = lastIncremental, Date().timeIntervalSince(at) < 1800 { return }
        var query = ["since": last, "page_size": "250"]
        for (key, value) in doctorQuery { query[key] = value }
        if let appointments = try? await api.getAll("/api/appointments", query: query) {
            for appointment in appointments { rememberAppointment(appointment) }
        }
        do {
            try await api.forEachPage("/api/line_items", query: query) { rows, _ in
                self.history.merge(rows.compactMap { self.record(from: $0) })
                return true
            }
            history.lastSync = dayString(Date())
            history.markDirty()
            lastIncremental = Date()
        } catch {
            // Try again on a later refresh.
        }
    }

    /// Download billed codes from drchrono starting 1 January of `year`. Can be resumed
    /// if drchrono's hourly limit stops it part way.
    func downloadHistory(fromYear year: Int) async {
        guard signedIn, !loading else { return }
        loading = true
        defer {
            loading = false
            busyText = nil
            historyCount = history.count
            canResumeDownload = history.resumeURL != nil
        }
        let since = String(format: "%04d-01-01", year)
        let today = dayString(Date())
        do {
            await loadProfiles()
            // Appointments, a month at a time, for each visit's insurer and visit type.
            let thisMonth = String(today.prefix(7))
            var month = String(since.prefix(7))
            while month <= thisMonth {
                if !history.apptMonths.contains(month) {
                    busyText = "Loading \(month) appointments…"
                    var query = ["date_range": month + "-01/" + lastDay(ofMonth: month), "page_size": "250"]
                    for (key, value) in doctorQuery { query[key] = value }
                    let rows = try await api.getAll("/api/appointments", query: query)
                    for appointment in rows { rememberAppointment(appointment) }
                    if month != thisMonth { history.apptMonths.insert(month) }
                    history.markDirty()
                    history.save()
                }
                month = monthAfter(month)
            }

            // Billed codes, page by page.
            var start = "/api/line_items"
            var query = ["since": since, "page_size": "250"]
            for (key, value) in doctorQuery { query[key] = value }
            if let resume = history.resumeURL, history.resumeFrom == since {
                start = resume
                query = [:]
            } else {
                history.resumeFrom = since
                history.resumeURL = nil
            }
            var loaded = 0
            var pages = 0
            try await api.forEachPage(start, query: query) { rows, next in
                self.history.merge(rows.compactMap { self.record(from: $0) })
                loaded += rows.count
                pages += 1
                self.history.resumeURL = next
                self.history.markDirty()
                if pages % 10 == 0 { self.history.save() }
                self.busyText = "Downloading history… \(loaded) billed codes so far"
                return true
            }
            history.resumeURL = nil
            history.resumeFrom = nil
            if history.downloadedFrom.map({ since < $0 }) ?? true { history.downloadedFrom = since }
            history.lastSync = today
            lastIncremental = Date()
            history.fillApptInfo()
            history.markDirty()
            history.save()
            recompute()
            notice = "History from \(year) onward is downloaded. \(history.count) past codes are on file."
            errorText = nil
        } catch {
            history.save()
            errorText = session.describe(error)
                + (history.resumeURL != nil ? " Choose Resume Download in the History menu to carry on from where it stopped." : "")
        }
    }

    /// Read a billing export (CSV or tab-separated) into the history.
    func importHistoryFile(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else {
            notice = "The file could not be opened."
            return
        }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        do {
            let result = try importHistory(text)
            history.merge(result.records)
            history.markDirty()
            history.save()
            historyCount = history.count
            if !raw.isEmpty { recompute() }
            let days = result.records.map { $0.serviceDate }.sorted()
            var lines = ["Added \(result.records.count) billed codes from \(days.first ?? "") to \(days.last ?? "")."]
            if result.rowsSkipped > 0 {
                lines.append("\(result.rowsSkipped) rows were skipped: no date, code or patient.")
            }
            if result.notProcessed > 0 {
                lines.append("\(result.notProcessed) rows show no insurance activity; they count toward typical codes but not toward amounts.")
            }
            lines += result.notes
            lines.append("Columns used: " + result.columnsUsed.joined(separator: "; ") + ".")
            notice = lines.joined(separator: "\n\n")
        } catch let error as ImportError {
            notice = error.message
        } catch {
            notice = error.localizedDescription
        }
    }

    func clearHistory() {
        history.clear()
        for key in Array(patients.keys) { patients[key]?.historyAt = nil }
        historyCount = 0
        canResumeDownload = false
        if !raw.isEmpty { recompute() }
    }

    // MARK: Auto-refresh

    private func scheduleAutoRefresh() {
        timer?.invalidate()
        timer = nil
        guard autoRefresh else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.autoInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.autoPass() }
        }
    }

    /// While today's schedule is showing, reload it so codes update as notes are locked.
    private func autoPass() async {
        guard autoRefresh, signedIn, dayString(date) == dayString(Date()) else { return }
        // Nobody asked for this refresh: it is skipped once half of the hour's DrChrono calls are spent.
        guard await session.tokens.roomForUnattended() else { return }
        await reload()
    }
}
