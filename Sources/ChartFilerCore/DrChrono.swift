import Foundation
@_exported import DrChronoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The sign-in, the token manager and the error type are shared with the rest of the app (DrChronoKit).
// The rules this client follows come from the project's DrChrono API guide:
//  - 429 is never retried in a loop; writes are never retried blindly;
//  - uploads send bytes; tags go up as a JSON list in a string; writes are read back;
//  - nothing here logs names, dates of birth, insurance IDs or response bodies.

// MARK: - HTTP

public struct Multipart {
    public var fields: [(String, String)]
    public var fileField: String
    public var filename: String
    public var mime: String
    public var data: Data

    public init(fields: [(String, String)], fileField: String, filename: String, mime: String = "application/pdf", data: Data) {
        self.fields = fields; self.fileField = fileField; self.filename = filename; self.mime = mime; self.data = data
    }

    func body(boundary: String) -> Data {
        var d = Data()
        func add(_ s: String) { d.append(Data(s.utf8)) }
        for (k, v) in fields {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n")
        }
        let plain = filename.folding(options: .diacriticInsensitive, locale: nil)
            .filter { $0.isASCII && $0 != "\"" && $0 != "\r" && $0 != "\n" }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(plain)\"\r\n")
        add("Content-Type: \(mime)\r\n\r\n")
        d.append(data)
        add("\r\n--\(boundary)--\r\n")
        return d
    }
}

public final class DrChrono {
    public let tokens: TokenManager
    private let session: URLSession
    private let base = "https://app.drchrono.com"

    public init(tokens: TokenManager) {
        self.tokens = tokens
        self.session = KeepSignInOnRedirect.session()
    }

    private func makeURL(_ pathOrURL: String, _ query: [(String, String)]) throws -> URL {
        let raw = pathOrURL.hasPrefix("http") ? pathOrURL : base + pathOrURL
        guard var comps = URLComponents(string: raw) else { throw DCError.unexpected("bad address") }
        // A "next page" address on the bare domain would be redirected to app.drchrono.com, and a redirect
        // drops the sign-in from the request, which DrChrono then answers with 401.
        if comps.host == "drchrono.com" || comps.host == "www.drchrono.com" { comps.host = "app.drchrono.com" }
        if !query.isEmpty {
            comps.queryItems = (comps.queryItems ?? []) + query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let u = comps.url, let host = u.host, u.scheme == "https",
              host == "drchrono.com" || host.hasSuffix(".drchrono.com") else {
            throw DCError.unexpected("refusing to send the DrChrono sign-in to another address")
        }
        return u
    }

    /// One call. A 401 is answered by one token refresh and one more try; nothing else is retried here.
    public func send(_ method: String, _ path: String, query: [(String, String)] = [],
                     json: Any? = nil, multipart: Multipart? = nil,
                     timeout: TimeInterval = 60) async throws -> (status: Int, data: Data) {
        let u = try makeURL(path, query)
        let label = "\(method) \(u.path)"
        var access = try await tokens.access()
        for attempt in 0..<2 {
            var req = URLRequest(url: u)
            req.httpMethod = method
            req.timeoutInterval = timeout
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            if let json = json {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: json)
            }
            if let m = multipart {
                // Built from bytes for every attempt, so a retry can never send an empty file.
                let boundary = "ChartFiler-\(UUID().uuidString)"
                req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                req.httpBody = m.body(boundary: boundary)
            }
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: req)
            } catch {
                // A read can always be repeated. A write is repeated only when it certainly never left
                // this Mac; otherwise it may have gone through, and sending it again could file it twice.
                let neverSent: [URLError.Code] = [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed]
                if method == "GET" { throw DCError.network(error.localizedDescription) }
                if let code = (error as? URLError)?.code, neverSent.contains(code) {
                    throw DCError.network(error.localizedDescription)
                }
                throw DCError.unexpected("DrChrono did not answer \(label); it may or may not have gone through, so it was not sent again - check the chart")
            }
            let data = result.0
            let http = result.1 as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 401 {
                if attempt == 0 {
                    access = try await tokens.refresh(ifStillUsing: access)
                    continue
                }
                throw DCError.http(401, label, "refused with a freshly renewed sign-in")
            }
            if status == 429 {
                throw DCError.rateLimited(await tokens.limited(retryAfter: Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0))
            }
            if (200..<300).contains(status) { return (status, data) }
            throw DCError.http(status, label, String(String(data: data, encoding: .utf8)?.prefix(300) ?? ""))
        }
        throw DCError.unexpected("request failed")
    }

    /// A read. Reads are safe to repeat, so a 5xx or a dropped connection gets three tries.
    public func getJSON(_ path: String, query: [(String, String)] = []) async throws -> Any {
        var lastError: Error = DCError.unexpected("no attempt made")
        for attempt in 0..<3 {
            do {
                let r = try await send("GET", path, query: query)
                return try JSONSerialization.jsonObject(with: r.data)
            } catch let e as DCError {
                switch e {
                case .http(let s, _, _) where s >= 500: lastError = e
                case .network: lastError = e
                default: throw e
                }
            }
            try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 2_000_000_000)
        }
        throw lastError
    }

    /// Every page of a list ("results" on most endpoints, "data" on a few newer ones).
    public func getAll(_ path: String, query: [(String, String)] = [], maxPages: Int = 40) async throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        var q = query
        if !q.contains(where: { $0.0 == "page_size" }) { q.append(("page_size", "250")) }
        var next: String? = path
        var pages = 0
        while let n = next, pages < maxPages {
            guard let d = try await getJSON(n, query: q) as? [String: Any] else { break }
            if let r = d["results"] as? [[String: Any]] {
                out += r
            } else if let r = d["data"] as? [[String: Any]] {
                out += r
            }
            next = d["next"] as? String      // `next` already carries the parameters
            q = []
            pages += 1
        }
        return out
    }

    private func object(_ data: Data) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
    }

    /// For the API check screen: the answer to a read, as a status only.
    public func probe(_ path: String, query: [(String, String)] = []) async -> String {
        do {
            let r = try await send("GET", path, query: query)
            return "\(r.status) OK"
        } catch let e as DCError {
            return e.description
        } catch {
            return "failed"
        }
    }
}

// MARK: - The calls this app makes

public struct PatientRecord: Hashable {
    public var id: Int
    public var doctor: Int?
    public var first: String
    public var last: String
    /// YYYY-MM-DD
    public var dob: String

    public init(id: Int, doctor: Int?, first: String, last: String, dob: String) {
        self.id = id; self.doctor = doctor; self.first = first; self.last = last; self.dob = dob
    }

    init?(_ d: [String: Any]) {
        guard let id = J.int(d["id"]) else { return nil }
        self.init(id: id, doctor: J.int(d["doctor"]), first: J.str(d["first_name"]),
                  last: J.str(d["last_name"]), dob: J.str(d["date_of_birth"]))
    }
}

extension DrChrono {
    public func patients(dob: String) async throws -> [PatientRecord] {
        try await getAll("/api/patients", query: [("date_of_birth", dob)]).compactMap { PatientRecord($0) }
    }

    public func patients(last: String, first: String) async throws -> [PatientRecord] {
        try await getAll("/api/patients", query: [("last_name", last), ("first_name", first)], maxPages: 4)
            .compactMap { PatientRecord($0) }
    }

    /// With insurance (only present when verbose is asked for).
    public func patientVerbose(_ id: Int) async throws -> [String: Any] {
        (try await getJSON("/api/patients/\(id)", query: [("verbose", "true")]) as? [String: Any]) ?? [:]
    }

    /// The DrChrono patient ID for a chart ID (the letters and digits shown on the chart in DrChrono,
    /// such as "LIJU07CC4758"). nil when no chart, or more than one, has it.
    public func patientID(chartID: String) async throws -> Int? {
        let wanted = chartID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !wanted.isEmpty else { return nil }
        let rows = try await getAll("/api/patients", query: [("chart_id", wanted)], maxPages: 1)
        // Compared here as well, in case the filter is ignored and DrChrono sends back everyone.
        let ids = rows.filter { J.str($0["chart_id"]).uppercased() == wanted }.compactMap { J.int($0["id"]) }
        return ids.count == 1 ? ids[0] : nil
    }

    public func currentUserID() async throws -> Int? {
        J.int((try await getJSON("/api/users/current") as? [String: Any])?["id"])
    }

    /// Uploads a PDF to a chart and reads it back. Returns the document ID.
    public func uploadDocument(patient: Int, doctor: Int?, date: String, description: String,
                               tags: [String], filename: String, data: Data) async throws -> Int {
        guard !data.isEmpty else { throw DCError.unexpected("the file is empty - nothing was uploaded") }
        var fields = [("patient", String(patient)), ("date", date), ("description", description)]
        if let d = doctor { fields.append(("doctor", String(d))) }
        if !tags.isEmpty, let t = try? JSONSerialization.data(withJSONObject: tags),
           let text = String(data: t, encoding: .utf8) {
            fields.append(("metatags", text))            // a JSON list, sent as a string
        }
        let r = try await send("POST", "/api/documents",
                               multipart: Multipart(fields: fields, fileField: "document", filename: filename, data: data),
                               timeout: 180)
        guard let id = J.int(object(r.data)["id"]) else {
            throw DCError.unexpected("DrChrono accepted the upload but returned no document ID")
        }
        let back = (try await getJSON("/api/documents/\(id)") as? [String: Any]) ?? [:]
        guard J.int(back["patient"]) == patient else {
            throw DCError.unexpected("document \(id) was uploaded but could not be read back on the right chart")
        }
        return id
    }

    /// The tags on a document, however DrChrono returns them (JSON text, a real list, or comma-separated text).
    static func tags(of doc: [String: Any]) -> [String] {
        let raw = doc["metatags"]
        if let list = raw as? [Any] { return list.map { J.str($0) } }
        guard let text = raw as? String, !text.isEmpty else { return [] }
        if let d = text.data(using: .utf8), let list = (try? JSONSerialization.jsonObject(with: d)) as? [Any] {
            return list.map { J.str($0) }
        }
        return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The patient's recent document that carries this fingerprint tag, if there is one. Every upload
    /// is given such a tag, so the same PDF saved on two Macs is filed once.
    public func documentID(patient: Int, tag: String, since: String) async throws -> Int? {
        let docs = try await getAll("/api/documents", query: [("patient", String(patient)), ("since", since)], maxPages: 4)
        for d in docs where (d["archived"] as? Bool) != true {
            if Self.tags(of: d).contains(tag), let id = J.int(d["id"]) { return id }
        }
        return nil
    }

    /// Insurance payers whose name, ID or state matches the search text (DrChrono's own list).
    public func payers(term: String, type: String = "emdeon") async throws -> [(name: String, id: String)] {
        let rows = try await getAll("/api/insurances", query: [("payer_type", type), ("term", term)], maxPages: 1)
        var out: [(name: String, id: String)] = []
        for r in rows {
            let id = J.str(r["payer_id"])
            if !id.isEmpty { out.append((name: J.str(r["payer_name"]), id: id)) }
        }
        return out
    }

    /// The patient record and what is on file in one insurance slot (empty when nothing is).
    public func insurance(patient: Int, slot: InsuranceSlot) async throws -> (patient: [String: Any], current: [String: Any]) {
        let p = try await patientVerbose(patient)
        guard J.int(p["id"]) == patient else { throw DCError.unexpected("DrChrono has no patient with ID \(patient)") }
        return (p, (p[slot.field] as? [String: Any]) ?? [:])
    }

    /// Writes one insurance slot and reads it back.
    public func saveInsurance(patient: Int, slot: InsuranceSlot, object: [String: Any]) async throws {
        let body: [String: Any] = [slot.field: object]
        _ = try await send("PATCH", "/api/patients/\(patient)", json: body, timeout: 120)
        let back = try await insurance(patient: patient, slot: slot).current
        let wanted = alnumKey(J.str(object["insurance_id_number"]))
        guard alnumKey(J.str(back["insurance_id_number"])) == wanted else {
            throw DCError.unexpected("DrChrono accepted the insurance, but reading it back did not show the new ID number")
        }
    }

    public func findEOB(trace: String, doctor: Int) async throws -> Int? {
        let all = try await getAll("/api/eobs", query: [("doctor", String(doctor))], maxPages: 8)
        let wanted = alnumKey(trace)
        for e in all where alnumKey(J.str(e["insurance_payer_trace_number"])) == wanted {
            if let id = J.int(e["id"]) { return id }
        }
        return nil
    }

    /// Creates the EOB record (payer, check number, date, total, scanned EOB) and reads it back.
    public func createEOB(doctor: Int, payerID: String, payerName: String, trace: String, checkDate: String?,
                          method: String, total: Decimal?, filename: String, data: Data) async throws -> Int {
        var fields = [("doctor", String(doctor)), ("insurance_payer_id", payerID),
                      ("insurance_payer_name", payerName), ("insurance_payer_trace_number", trace)]
        if let d = checkDate { fields.append(("check_date", d)) }
        if !method.isEmpty { fields.append(("payment_method", method)) }
        if let t = total { fields.append(("total_paid", Money.format(t))) }
        let r = try await send("POST", "/api/eobs",
                               multipart: Multipart(fields: fields, fileField: "scanned_eob", filename: filename, data: data),
                               timeout: 180)
        guard let id = J.int(object(r.data)["id"]) else {
            throw DCError.unexpected("DrChrono accepted the EOB but returned no ID")
        }
        _ = try await getJSON("/api/eobs/\(id)")
        return id
    }

    /// Adds a billing note to a visit and confirms it is there.
    public func addBillingNote(appointment: Int, text: String) async throws -> Bool {
        let start = String(text.prefix(60))
        // The same note may already be there (the same EOB handled on another Mac): it is not added twice.
        let before = try await getAll("/api/claim_billing_notes", query: [("appointment", String(appointment))], maxPages: 4)
        if before.contains(where: { J.str($0["text"]).contains(start) }) { return true }
        let body: [String: Any] = ["appointment": appointment, "text": text]
        _ = try await send("POST", "/api/claim_billing_notes", json: body)
        let notes = try await getAll("/api/claim_billing_notes", query: [("appointment", String(appointment))], maxPages: 4)
        return notes.contains { J.str($0["text"]).contains(start) }
    }

    public func authorizationNumbers(patient: Int) async throws -> [String] {
        try await getAll("/api/patient_authorizations", query: [("patient", String(patient))], maxPages: 4)
            .map { J.str($0["auth_number"]) }.filter { !$0.isEmpty }
    }

    public func openTaskStatusID() async throws -> Int? {
        let all = try await getAll("/api/task_statuses")
        let live = all.filter { ($0["archived"] as? Bool) != true }
        let open = live.first { ["O", ""].contains(J.str($0["status_category"])) } ?? live.first
        return J.int(open?["id"])
    }

    /// The ID of a user group such as "Front Office", found by name without regard to case or spacing.
    public func userGroupID(named name: String) async throws -> Int? {
        let wanted = Names.norm(name)
        guard !wanted.isEmpty else { return nil }
        for g in try await getAll("/api/user_groups") where (g["archived"] as? Bool) != true {
            if Names.norm(J.str(g["name"])) == wanted { return J.int(g["id"]) }
        }
        return nil
    }

    /// A task in DrChrono's task list, assigned to a user group (or, failing that, a user), linked to the
    /// chart and the document, with the details as its first note.
    public func createTask(title: String, statusID: Int, assigneeUser: Int?, assigneeGroup: Int?, note: String,
                           patient: Int?, document: Int?) async throws -> Int {
        var body: [String: Any] = ["title": title, "status": statusID, "priority": 20]
        if let g = assigneeGroup {
            body["assignee_group"] = g
        } else if let u = assigneeUser {
            body["assignee_user"] = u
        }
        var links: [[String: Any]] = []
        if let p = patient { links.append(["type": "Patient", "value": p]) }
        if let d = document { links.append(["type": "Document", "value": d]) }
        var r: (status: Int, data: Data)
        if links.isEmpty {
            r = try await send("POST", "/api/tasks", json: body)
        } else {
            var linked = body
            linked["associated_items"] = links
            do {
                r = try await send("POST", "/api/tasks", json: linked)
            } catch DCError.http(400, _, _) {
                // A 400 means nothing was created, so it is safe to send it again without the links.
                r = try await send("POST", "/api/tasks", json: body)
            }
        }
        guard let id = J.int(object(r.data)["id"]) else {
            throw DCError.unexpected("DrChrono accepted the task but returned no ID")
        }
        let noteBody: [String: Any] = ["task": id, "text": note]
        _ = try? await send("POST", "/api/task_notes", json: noteBody)
        return id
    }
}

// MARK: - Which chart does a name on a document belong to?

public enum Resolution {
    /// The patient, and what confirmed it.
    case confident(PatientRecord, String)
    /// Why not, and the likely patient when there is exactly one.
    case doubtful(String, PatientRecord?)
}

public struct Visit {
    public var appointment: Int
    public var doctor: Int?
    public var payerID: String
    public var payerName: String
    public var secondaryPayerID: String
    public var secondaryPayerName: String
    public var codes: Set<String>
}

public final class Resolver {
    private let api: DrChrono
    private var visitCache: [String: [Visit]] = [:]

    public init(api: DrChrono) { self.api = api }

    /// Same last name (or one a clear part of the other, for double surnames) and a matching first name.
    public static func nameMatches(_ r: PatientRecord, _ c: PatientCandidate) -> Bool {
        let rl = Names.norm(r.last), rf = Names.norm(r.first)
        let cl = Names.norm(c.last), cf = Names.norm(c.first)
        guard !rl.isEmpty, !rf.isEmpty, !cl.isEmpty, !cf.isEmpty else { return false }
        let lastOK = rl == cl || (min(rl.count, cl.count) >= 4 && (rl.hasPrefix(cl) || cl.hasPrefix(rl)))
        let n = min(3, min(rf.count, cf.count))
        let firstOK = rf.prefix(n) == cf.prefix(n)
        return lastOK && firstOK
    }

    /// The patient's visits on a date, with the procedure codes billed on each.
    public func visits(patient: Int, on dos: SimpleDate) async throws -> [Visit] {
        let key = "\(patient)|\(dos.iso)"
        if let v = visitCache[key] { return v }
        let appts = try await api.getAll("/api/appointments", query: [("patient", String(patient)), ("date", dos.iso)])
        var out: [Visit] = []
        for a in appts {
            if (a["deleted_flag"] as? Bool) == true || (a["appt_is_break"] as? Bool) == true { continue }
            let status = J.str(a["status"]).lowercased().filter { $0.isLetter }
            if ["cancelled", "canceled", "noshow", "rescheduled"].contains(status) { continue }
            guard let id = J.int(a["id"]) else { continue }
            let items = try await api.getAll("/api/line_items", query: [("appointment", String(id))])
            out.append(Visit(appointment: id, doctor: J.int(a["doctor"]),
                             payerID: J.str(a["primary_insurer_payer_id"]),
                             payerName: J.str(a["primary_insurer_name"]),
                             secondaryPayerID: J.str(a["secondary_insurer_payer_id"]),
                             secondaryPayerName: J.str(a["secondary_insurer_name"]),
                             codes: Set(items.map { J.str($0["code"]).uppercased() })))
        }
        visitCache[key] = out
        return out
    }

    /// The one visit on that date that billed any of these codes; nil when there is none or more than one.
    public func visit(patient: Int, on dos: SimpleDate, codes: Set<String>) async throws -> Visit? {
        let hits = try await visits(patient: patient, on: dos).filter { !$0.codes.isDisjoint(with: codes) }
        return hits.count == 1 ? hits[0] : nil
    }

    /// A name alone is never enough. It has to be backed by the date of birth, the insurance ID,
    /// or a visit on the date of service that billed the same procedure code.
    public func resolve(_ c: PatientCandidate, serviceDates: [SimpleDate] = [], codes: Set<String> = []) async throws -> Resolution {
        if let dob = c.dob {
            let hits = try await api.patients(dob: dob.iso).filter { Self.nameMatches($0, c) }
            if hits.count == 1 { return .confident(hits[0], "name and date of birth") }
            if hits.count > 1 { return .doubtful("\(hits.count) patients share this name and date of birth", nil) }
        }
        let named = try await api.patients(last: c.last, first: c.first).filter { Self.nameMatches($0, c) }
        if named.isEmpty {
            return .doubtful(c.dob == nil
                ? "no patient in DrChrono has the name on the document"
                : "no patient in DrChrono has the name and date of birth on the document", nil)
        }
        if c.dob != nil {
            return .doubtful("the name matches a patient, but the date of birth on the document does not",
                             named.count == 1 ? named[0] : nil)
        }
        var confirmed: [(PatientRecord, String)] = []
        for r in named.prefix(6) {
            if let m = c.memberID, alnumKey(m).count >= 5 {
                let p = try await api.patientVerbose(r.id)
                var ids: [String] = []
                for slot in ["primary_insurance", "secondary_insurance", "tertiary_insurance"] {
                    if let ins = p[slot] as? [String: Any] { ids.append(alnumKey(J.str(ins["insurance_id_number"]))) }
                }
                if ids.contains(alnumKey(m)) {
                    confirmed.append((r, "name and insurance ID"))
                    continue
                }
            }
            if codes.isEmpty { continue }
            for d in serviceDates.prefix(3) {
                let v = try await visit(patient: r.id, on: d, codes: codes)
                if v != nil {
                    confirmed.append((r, "name and a visit on the date of service with the same procedure code"))
                    break
                }
            }
        }
        if confirmed.count == 1 { return .confident(confirmed[0].0, confirmed[0].1) }
        if confirmed.count > 1 { return .doubtful("more than one patient fits this name", nil) }
        let who = named.count == 1 ? "a patient" : "\(named.count) patients"
        return .doubtful("the name matches \(who), but nothing else on the document confirms who it is",
                         named.count == 1 ? named[0] : nil)
    }

    /// For documents with no "Patient:" label: every past date in the text is tried as a date of birth,
    /// and a patient counts only when both their names also appear in the text.
    public func resolveByScan(text: String) async throws -> Resolution {
        let letters = Names.norm(text)
        var dates: [SimpleDate] = []
        if let g = Rx.first(PatientFinder.dobPattern, text), let d = Dates.parse(g[1] ?? "") { dates.append(d) }
        let lastYear = SimpleDate(Date()).year - 1
        for d in Dates.findAll(text) where !dates.contains(d) && d.year < lastYear { dates.append(d) }
        var hits: [PatientRecord] = []
        for d in dates.prefix(4) {
            for r in try await api.patients(dob: d.iso) {
                let l = Names.norm(r.last), f = Names.norm(r.first)
                if l.count >= 2, f.count >= 2, letters.contains(l), letters.contains(f), !hits.contains(r) {
                    hits.append(r)
                }
            }
        }
        if hits.count == 1 { return .confident(hits[0], "date of birth and name found in the text") }
        if hits.count > 1 { return .doubtful("more than one patient's name and date of birth appear in the document", nil) }
        return .doubtful("no patient's name and date of birth could be found in the document", nil)
    }
}
