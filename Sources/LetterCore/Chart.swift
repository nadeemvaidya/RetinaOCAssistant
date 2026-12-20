import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// What the app reads from DrChrono, and how each answer is turned into plain values.

/// One appointment, as the worklist needs it.
public struct VisitSummary: Identifiable, Equatable, Sendable {
    public var id: Int
    public var patientID: Int
    public var doctorID: Int?
    public var officeID: Int?
    /// "2026-11-29T10:30:00"
    public var scheduled: String
    public var status: String
    public var locked: Bool
    public var icd10: [String]

    /// "2026-11-29"
    public var day: String { String(scheduled.prefix(10)) }
    /// "10:30"
    public var time: String { scheduled.count >= 16 ? String(scheduled.dropFirst(11).prefix(5)) : "" }

    public init(id: Int, patientID: Int, doctorID: Int?, officeID: Int?, scheduled: String, status: String,
                locked: Bool, icd10: [String]) {
        self.id = id; self.patientID = patientID; self.doctorID = doctorID; self.officeID = officeID
        self.scheduled = scheduled; self.status = status; self.locked = locked; self.icd10 = icd10
    }

    /// nil for breaks (no patient) and for anything without an ID.
    /// The note's locked flag is only present when the appointment was asked for with verbose=true.
    public init?(_ a: [String: Any]) {
        guard let id = J.int(a["id"]), let patient = J.int(a["patient"]) else { return nil }
        if J.bool(a["deleted_flag"]) || J.bool(a["appt_is_break"]) { return nil }
        let note = a["clinical_note"] as? [String: Any]
        self.init(id: id, patientID: patient, doctorID: J.int(a["doctor"]), officeID: J.int(a["office"]),
                  scheduled: J.str(a["scheduled_time"]), status: J.str(a["status"]),
                  locked: J.bool(note?["locked"]),
                  icd10: ((a["icd10_codes"] as? [Any]) ?? []).map { J.str($0) }.filter { !$0.isEmpty })
    }

    /// Cancelled, no-show and rescheduled visits never get a letter.
    public var happened: Bool {
        let s = status.lowercased().filter { $0.isLetter }
        return !["cancelled", "canceled", "noshow", "rescheduled"].contains(s)
    }
}

/// The referring doctor on the patient's Demographics tab.
public struct ReferringDoctor: Equatable, Sendable {
    public var first = ""
    public var middle = ""
    public var last = ""
    public var suffix = ""
    public var fax = ""
    public var phone = ""
    public var specialty = ""

    public init() {}

    public init?(_ d: [String: Any]?) {
        guard let d = d else { return nil }
        first = J.str(d["first_name"]).trimmingCharacters(in: .whitespaces)
        middle = J.str(d["middle_name"]).trimmingCharacters(in: .whitespaces)
        last = J.str(d["last_name"]).trimmingCharacters(in: .whitespaces)
        suffix = J.str(d["suffix"]).trimmingCharacters(in: .whitespaces)
        fax = J.str(d["fax"]).trimmingCharacters(in: .whitespaces)
        phone = J.str(d["phone"]).trimmingCharacters(in: .whitespaces)
        specialty = J.str(d["specialty"]).trimmingCharacters(in: .whitespaces)
        if first.isEmpty && last.isEmpty { return nil }
    }

    /// "Jane Q. Smith, MD"
    public var displayName: String {
        var name = [first, middle, last].filter { !$0.isEmpty }.joined(separator: " ")
        if !suffix.isEmpty { name += ", " + suffix }
        return name
    }
}

public struct PatientInfo: Equatable, Sendable {
    public var id: Int
    public var first = ""
    public var last = ""
    /// YYYY-MM-DD
    public var dob = ""
    public var referring: ReferringDoctor?
    /// DrChrono keeps the primary care physician as a name only, with no fax number.
    public var primaryCare = ""

    public init(id: Int) { self.id = id }

    /// The referring doctor is only present when the patient was asked for with verbose=true.
    public init?(_ p: [String: Any]) {
        guard let id = J.int(p["id"]) else { return nil }
        self.id = id
        first = J.str(p["first_name"]).trimmingCharacters(in: .whitespaces)
        last = J.str(p["last_name"]).trimmingCharacters(in: .whitespaces)
        dob = J.str(p["date_of_birth"])
        referring = ReferringDoctor(p["referring_doctor"] as? [String: Any])
        primaryCare = J.str(p["primary_care_physician"]).trimmingCharacters(in: .whitespaces)
    }

    public var listName: String {
        let joined = [last, first].filter { !$0.isEmpty }.joined(separator: ", ")
        return joined.isEmpty ? "Patient \(id)" : joined
    }

    public var fullName: String {
        let joined = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        return joined.isEmpty ? "Patient \(id)" : joined
    }
}

/// One field of a clinical note template (a box the doctor fills in).
public struct FieldInfo: Codable, Equatable, Sendable {
    public var id: Int
    public var name: String
    /// "", "Checkbox", "NullCheckbox", "String", "TwoStrings", "FreeDraw", "Photo", "Header", "Subheader"
    public var dataType: String
    public var templateID: Int?

    public init(id: Int, name: String, dataType: String, templateID: Int?) {
        self.id = id; self.name = name; self.dataType = dataType; self.templateID = templateID
    }

    public init?(_ f: [String: Any]) {
        guard let id = J.int(f["id"]) else { return nil }
        self.init(id: id, name: J.str(f["name"]).trimmingCharacters(in: .whitespacesAndNewlines),
                  dataType: J.str(f["data_type"]), templateID: J.int(f["clinical_note_template"]))
    }
}

/// A value the doctor entered in one field for one visit.
public struct NoteValue: Equatable, Sendable {
    public var fieldID: Int
    public var value: String

    public init(fieldID: Int, value: String) { self.fieldID = fieldID; self.value = value }

    public init?(_ v: [String: Any]) {
        guard let field = J.int(v["clinical_note_field"]) else { return nil }
        self.init(fieldID: field, value: J.str(v["value"]))
    }
}

public struct PracticeInfo: Equatable {
    public var doctorName = ""
    public var officeName = ""
    public var officeLines: [String] = []
    public init() {}
}

/// Finding a patient's last visit, for a letter or a form made away from the day's schedule.
public enum LastVisit {
    /// The visits that took place on or before `today` (YYYY-MM-DD), latest first. Cancelled, no-show and
    /// rescheduled appointments, and anything still in the future, are left out.
    public static func recent(_ visits: [VisitSummary], today: String, limit: Int = 8) -> [VisitSummary] {
        Array(visits.filter { $0.happened && !$0.day.isEmpty && $0.day <= today }
            .sorted { $0.scheduled > $1.scheduled }.prefix(limit))
    }

    /// The year-long stretches to look through, latest first: each is (from, to), YYYY-MM-DD.
    public static func windows(today: Date, years: Int = 3) -> [(from: String, to: String)] {
        let cal = Calendar(identifier: .gregorian)
        return (0..<years).compactMap { n in
            guard let end = cal.date(byAdding: .day, value: -365 * n - (n == 0 ? 0 : n), to: today),
                  let start = cal.date(byAdding: .day, value: -365, to: end) else { return nil }
            return (Days.iso(start), Days.iso(end))
        }
    }
}

public enum Days {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    public static func iso(_ date: Date) -> String { formatter("yyyy-MM-dd").string(from: date) }

    /// "2026-11-29" -> that day; nil for anything unreadable.
    public static func date(_ iso: String) -> Date? { formatter("yyyy-MM-dd").date(from: String(iso.prefix(10))) }

    /// "2026-11-29..." -> "November 29, 2026". Anything unreadable is returned as it came.
    public static func long(_ iso: String) -> String {
        guard let d = formatter("yyyy-MM-dd").date(from: String(iso.prefix(10))) else { return iso }
        return formatter("MMMM d, yyyy").string(from: d)
    }

    /// "1950-03-07" -> "03/07/1950"
    public static func short(_ iso: String) -> String {
        guard let d = formatter("yyyy-MM-dd").date(from: String(iso.prefix(10))) else { return iso }
        return formatter("MM/dd/yyyy").string(from: d)
    }

    /// "2026-11-29" -> "Sun, Nov 29"
    public static func list(_ iso: String) -> String {
        guard let d = formatter("yyyy-MM-dd").date(from: String(iso.prefix(10))) else { return iso }
        return formatter("EEE, MMM d").string(from: d)
    }
}

// MARK: - The calls this app makes (all reads)

extension DrChrono {
    /// Appointments from `from` to `to` (YYYY-MM-DD, inclusive), with each note's locked flag.
    /// This is the same read CodingCleanup uses: the locked flag only comes back with verbose=true.
    public func visits(from: String, to: String, doctor: String) async throws -> [VisitSummary] {
        var query = [("verbose", "true"), ("page_size", "50")]
        query.append(from == to ? ("date", from) : ("date_range", "\(from)/\(to)"))
        let d = doctor.trimmingCharacters(in: .whitespaces)
        if !d.isEmpty { query.append(("doctor", d)) }
        return try await getAll("/api/appointments", query: query, maxPages: 60).compactMap { VisitSummary($0) }
    }

    /// One patient's appointments from `from` to `to` (YYYY-MM-DD, inclusive), with each note's locked flag.
    public func visits(patient: Int, from: String, to: String) async throws -> [VisitSummary] {
        try await getAll("/api/appointments", query: [("patient", String(patient)), ("date_range", "\(from)/\(to)"),
                                                      ("verbose", "true"), ("page_size", "50")], maxPages: 6)
            .compactMap { VisitSummary($0) }.filter { $0.patientID == patient }
    }

    public func visit(_ id: Int) async throws -> VisitSummary? {
        VisitSummary(try await object("/api/appointments/\(id)", query: [("verbose", "true")]))
    }

    public func patient(_ id: Int) async throws -> PatientInfo {
        guard let p = PatientInfo(try await object("/api/patients/\(id)", query: [("verbose", "true")])), p.id == id else {
            throw DCError.unexpected("DrChrono did not return patient \(id)")
        }
        return p
    }

    /// Everything the doctor entered in the note for this visit.
    public func noteValues(appointment: Int) async throws -> [NoteValue] {
        try await getAll("/api/clinical_note_field_values", query: [("appointment", String(appointment)), ("page_size", "250")])
            .compactMap { NoteValue($0) }
    }

    /// The visit's Vital Flowsheet entries as name -> value pairs, and where the note's PDF is (locked notes).
    /// The names come from /api/custom_vitals; when that list cannot be read the values come back unnamed
    /// and are of no use, so the list is empty.
    /// `unnamed` is true when the visit has entries but their names could not be read (sign in again).
    public func flowsheet(appointment: Int) async throws
        -> (vitals: [(name: String, value: String)], notePDF: URL?, unnamed: Bool) {
        let a = try await object("/api/appointments/\(appointment)", query: [("verbose", "true")])
        let note = a["clinical_note"] as? [String: Any]
        let pdf = URL(string: J.str(note?["pdf"]))
        let entries = (a["custom_vitals"] as? [[String: Any]]) ?? []
        let filled = entries.filter { !J.str($0["value"]).trimmingCharacters(in: .whitespaces).isEmpty }
        let link = pdf?.scheme == "https" ? pdf : nil
        guard !filled.isEmpty else { return ([], link, false) }
        var names: [Int: String] = [:]
        if let types = try? await getAll("/api/custom_vitals", query: [("page_size", "250")]) {
            for t in types { if let id = J.int(t["id"]) { names[id] = J.str(t["name"]) } }
        }
        let vitals = filled.compactMap { e -> (name: String, value: String)? in
            guard let id = J.int(e["vital_type"]), let name = names[id], !name.isEmpty else { return nil }
            return (name: name, value: J.str(e["value"]))
        }
        return (vitals, link, names.isEmpty)
    }

    public func fieldType(_ id: Int) async throws -> FieldInfo? {
        FieldInfo(try await object("/api/clinical_note_field_types/\(id)"))
    }

    public func fieldTypes(template: Int) async throws -> [FieldInfo] {
        try await getAll("/api/clinical_note_field_types",
                         query: [("clinical_note_template", String(template)), ("page_size", "250")])
            .compactMap { FieldInfo($0) }
    }

    public func templateName(_ id: Int) async throws -> String {
        J.str(try await object("/api/clinical_note_templates/\(id)")["name"]).trimmingCharacters(in: .whitespaces)
    }

    /// "Jane Smith, MD"
    public func doctorName(_ id: Int) async throws -> String {
        let d = try await object("/api/doctors/\(id)")
        var name = [J.str(d["first_name"]), J.str(d["last_name"])]
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        let suffix = J.str(d["suffix"]).trimmingCharacters(in: .whitespaces)
        if !suffix.isEmpty && !name.isEmpty { name += ", " + suffix }
        return name
    }

    /// Name, address, phone and fax of every office, for filling in the letterhead once.
    public func offices() async throws -> [(name: String, lines: [String])] {
        try await getAll("/api/offices").filter { !J.bool($0["archived"]) }.map { o in
            var lines: [String] = []
            let street = J.str(o["address"]).trimmingCharacters(in: .whitespaces)
            if !street.isEmpty { lines.append(street) }
            let cityState = [J.str(o["city"]), J.str(o["state"])].map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: ", ")
            let cityLine = [cityState, J.str(o["zip_code"])].filter { !$0.isEmpty }.joined(separator: " ")
            if !cityLine.isEmpty { lines.append(cityLine) }
            var contact: [String] = []
            let phone = FaxNumber.pretty(J.str(o["phone_number"]))
            let fax = FaxNumber.pretty(J.str(o["fax_number"]))
            if !phone.isEmpty { contact.append("Phone \(phone)") }
            if !fax.isEmpty { contact.append("Fax \(fax)") }
            if !contact.isEmpty { lines.append(contact.joined(separator: "   ")) }
            return (name: J.str(o["name"]).trimmingCharacters(in: .whitespaces), lines: lines)
        }
    }
}

// MARK: - Field names

/// Remembers what each note field is called, so DrChrono is asked once per template and not once per visit.
/// Kept in a file: field and template names are the practice's form layout, not patient information.
public final class FieldCatalog: @unchecked Sendable {
    private struct Saved: Codable {
        var fields: [String: FieldInfo] = [:]
        var templates: [String: String] = [:]
    }

    private let file: URL?
    private var saved = Saved()
    private let lock = NSLock()

    public init(file: URL?) {
        self.file = file
        if let file = file, let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            saved = s
        }
    }

    public func field(_ id: Int) -> FieldInfo? {
        lock.lock(); defer { lock.unlock() }
        return saved.fields[String(id)]
    }

    public func templateName(_ id: Int?) -> String {
        guard let id = id else { return "" }
        lock.lock(); defer { lock.unlock() }
        return saved.templates[String(id)] ?? ""
    }

    public func learn(fields: [FieldInfo], template: (id: Int, name: String)? = nil) {
        lock.lock(); defer { lock.unlock() }
        for f in fields { saved.fields[String(f.id)] = f }
        if let t = template { saved.templates[String(t.id)] = t.name }
        if let file = file, let d = try? JSONEncoder().encode(saved) { try? d.write(to: file, options: .atomic) }
    }

    /// Makes sure every one of these fields is known, asking DrChrono for the ones that are not.
    /// One unknown field costs three reads and brings in its whole template.
    public func resolve(_ ids: [Int], api: DrChrono) async throws {
        for id in ids where field(id) == nil {
            guard let one = try await api.fieldType(id) else { continue }
            guard let template = one.templateID else {
                learn(fields: [one])
                continue
            }
            var all = try await api.fieldTypes(template: template)
            if !all.contains(where: { $0.id == one.id }) { all.append(one) }
            // The list does not always repeat the template ID on each field.
            all = all.map { f in
                var g = f
                if g.templateID == nil { g.templateID = template }
                return g
            }
            let name = (try? await api.templateName(template)) ?? ""
            learn(fields: all, template: (id: template, name: name))
        }
    }
}

// MARK: - Diagnosis names

/// ICD-10-CM descriptions from the National Library of Medicine's free Clinical Tables service.
/// Only the code is sent; no patient information leaves this Mac.
public actor ICDLookup {
    private var cache: [String: String] = [:]
    private let file: URL?

    public init(file: URL?) {
        self.file = file
        if let file = file, let d = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: String].self, from: d) {
            cache = saved
        }
    }

    /// The description for each code that could be found, keyed by the code without its dot.
    public func names(for codes: [String]) async -> [String: String] {
        var out: [String: String] = [:]
        var learned = false
        for code in codes {
            let key = ICD.key(code)
            if key.count < 3 { continue }
            if let hit = cache[key] { out[key] = hit; continue }
            guard var c = URLComponents(string: "https://clinicaltables.nlm.nih.gov/api/icd10cm/v3/search") else { continue }
            c.queryItems = [URLQueryItem(name: "sf", value: "code"), URLQueryItem(name: "df", value: "code,name"),
                            URLQueryItem(name: "terms", value: ICD.dotted(code)), URLQueryItem(name: "maxList", value: "50")]
            guard let url = c.url else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            guard let result = try? await URLSession.shared.data(for: req),
                  let top = (try? JSONSerialization.jsonObject(with: result.0)) as? [Any], top.count > 3,
                  let rows = top[3] as? [[Any]] else { continue }
            for row in rows where row.count >= 2 {
                let k = ICD.key(J.str(row[0]))
                let name = J.str(row[1])
                if !k.isEmpty && !name.isEmpty { cache[k] = name; learned = true }
            }
            if let hit = cache[key] { out[key] = hit }
        }
        if learned, let file = file, let d = try? JSONEncoder().encode(cache) { try? d.write(to: file, options: .atomic) }
        return out
    }
}

public enum ICD {
    /// "h35.3211" or "H353211" -> "H353211"
    public static func key(_ code: String) -> String {
        code.uppercased().filter { ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") }
    }

    /// "H353211" -> "H35.3211"
    public static func dotted(_ code: String) -> String {
        let k = key(code)
        return k.count > 3 ? "\(k.prefix(3)).\(k.dropFirst(3))" : k
    }
}
