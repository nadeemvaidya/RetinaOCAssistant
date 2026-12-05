import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Who a letter goes to: the chart's referring doctor, the people this patient's letters went to before,
// and anyone added by hand or from the public NPI registry.

/// Someone letters can be faxed to.
public struct Contact: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    /// As printed on the letter: "Jane Smith, MD" or "Newport Eye Center".
    public var name = ""
    public var fax = ""
    public var phone = ""
    public var address = ""
    public var npi = ""
    public var specialty = ""
    /// The name in parts, when known (needed to fill in DrChrono's Referring Doctor section).
    public var first = ""
    public var middle = ""
    public var last = ""
    public var suffix = ""
    /// true while this contact still has to be typed into DrChrono's Contacts by a staff member.
    public var needsEntry = false

    public init() {}

    public init(name: String, fax: String) {
        self.name = name.trimmingCharacters(in: .whitespaces)
        self.fax = fax.trimmingCharacters(in: .whitespaces)
    }

    public init(_ r: ReferringDoctor) {
        name = r.displayName
        fax = r.fax; phone = r.phone; specialty = r.specialty
        first = r.first; middle = r.middle; last = r.last; suffix = r.suffix
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        fax = try c.decodeIfPresent(String.self, forKey: .fax) ?? ""
        phone = try c.decodeIfPresent(String.self, forKey: .phone) ?? ""
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
        npi = try c.decodeIfPresent(String.self, forKey: .npi) ?? ""
        specialty = try c.decodeIfPresent(String.self, forKey: .specialty) ?? ""
        first = try c.decodeIfPresent(String.self, forKey: .first) ?? ""
        middle = try c.decodeIfPresent(String.self, forKey: .middle) ?? ""
        last = try c.decodeIfPresent(String.self, forKey: .last) ?? ""
        suffix = try c.decodeIfPresent(String.self, forKey: .suffix) ?? ""
        needsEntry = try c.decodeIfPresent(Bool.self, forKey: .needsEntry) ?? false
    }

    /// The contact as labelled lines, for pasting somewhere in one go.
    public var card: [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        if last.isEmpty {
            rows.append(("Name", name))
        } else {
            rows.append(("First name", first))
            if !middle.isEmpty { rows.append(("Middle name", middle)) }
            rows.append(("Last name", last))
            if !suffix.isEmpty { rows.append(("Suffix", suffix)) }
        }
        if !npi.isEmpty { rows.append(("NPI", npi)) }
        if !specialty.isEmpty { rows.append(("Specialty", specialty)) }
        if !address.isEmpty { rows.append(("Address", address)) }
        if !phone.isEmpty { rows.append(("Phone", FaxNumber.pretty(phone))) }
        if !fax.isEmpty { rows.append(("Fax", FaxNumber.pretty(fax))) }
        return rows.filter { !$0.value.isEmpty }
    }

    public var cardText: String { card.map { "\($0.label): \($0.value)" }.joined(separator: "\n") }

    public var faxIsUsable: Bool { FaxNumber.ten(fax) != nil }

    /// Two entries are the same recipient when the name and the fax number both match.
    public func isSame(as other: Contact) -> Bool {
        nameKey(name) == nameKey(other.name) && FaxNumber.digits(fax) == FaxNumber.digits(other.fax)
    }
}

/// One row of the recipient list for a visit.
public struct Candidate: Identifiable, Equatable, Sendable {
    public enum Origin: String, Sendable {
        case previous = "Sent before"
        case chart = "Referring doctor in DrChrono"
        case primaryCare = "Primary care in DrChrono"
        case added = "Added"
    }

    public var contact: Contact
    public var origin: Origin
    public var selected: Bool
    public var id: UUID { contact.id }

    public init(contact: Contact, origin: Origin, selected: Bool) {
        self.contact = contact; self.origin = origin; self.selected = selected
    }
}

public enum Recipients {
    /// The list shown for a visit.
    ///  - People this patient's letters went to before come first, already ticked: they only need approving.
    ///  - The chart's referring doctor and primary care physician follow, NOT ticked, unless they are already
    ///    in the first group. The first letter for a patient therefore always needs a deliberate choice.
    ///  - DrChrono keeps the primary care physician as a name only; the fax number is filled in from the
    ///    address book when that name is in it, and otherwise has to be typed or looked up.
    public static func candidates(previous: [Contact], patient: PatientInfo, book: [Contact]) -> [Candidate] {
        var out = previous.map { Candidate(contact: $0, origin: .previous, selected: $0.faxIsUsable) }

        if let r = patient.referring {
            let c = Contact(r)
            let known = out.contains { $0.contact.isSame(as: c) }
                || (!c.faxIsUsable && out.contains { nameKey($0.contact.name) == nameKey(c.name) })
            if !known { out.append(Candidate(contact: c, origin: .chart, selected: false)) }
        }

        let pcp = patient.primaryCare
        if !nameKey(pcp).isEmpty && !out.contains(where: { nameMatches($0.contact.name, pcp) }) {
            if let hit = book.first(where: { nameMatches($0.name, pcp) }) {
                out.append(Candidate(contact: hit, origin: .primaryCare, selected: false))
            } else {
                out.append(Candidate(contact: Contact(name: pcp, fax: ""), origin: .primaryCare, selected: false))
            }
        }
        return out
    }

    /// "Jane Smith, MD" and "Dr. Jane Smith" are the same name; "Jane Smith" and "John Smith" are not.
    static func nameMatches(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> [String] {
            let drop: Set<String> = ["dr", "doctor", "md", "do", "od", "np", "pa", "pac", "phd", "dpm", "jr", "sr"]
            return s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { nameKey(String($0)) }
                .filter { $0.count > 1 && !drop.contains($0) }
        }
        let x = words(a), y = words(b)
        return !x.isEmpty && x == y
    }
}

// MARK: - What is remembered

/// The address book and each patient's letter recipients. Kept in recipients.json.
/// The file holds doctors' names and fax numbers and DrChrono patient IDs; it holds no patient names.
public final class RecipientBook: @unchecked Sendable {
    private struct Saved: Codable {
        var contacts: [Contact] = []
        var patients: [String: [UUID]] = [:]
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

    private func persist() {
        guard let file = file, let d = try? JSONEncoder().encode(saved) else { return }
        try? d.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public var contacts: [Contact] {
        lock.lock(); defer { lock.unlock() }
        return saved.contacts.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// The people this patient's last letter went to.
    public func previous(patient: Int) -> [Contact] {
        lock.lock(); defer { lock.unlock() }
        return (saved.patients[String(patient)] ?? []).compactMap { id in saved.contacts.first { $0.id == id } }
    }

    private func upsertLocked(_ c: Contact) -> Contact {
        if let i = saved.contacts.firstIndex(where: { $0.id == c.id || $0.isSame(as: c) }) {
            var merged = c
            merged.id = saved.contacts[i].id
            merged.needsEntry = saved.contacts[i].needsEntry        // already entered stays entered
            // Keep details the new entry lacks (an NPI found earlier, for instance).
            let old = saved.contacts[i]
            if merged.npi.isEmpty { merged.npi = old.npi }
            if merged.phone.isEmpty { merged.phone = old.phone }
            if merged.address.isEmpty { merged.address = old.address }
            if merged.specialty.isEmpty { merged.specialty = old.specialty }
            if merged.last.isEmpty { merged.first = old.first; merged.middle = old.middle; merged.last = old.last; merged.suffix = old.suffix }
            saved.contacts[i] = merged
            return merged
        }
        saved.contacts.append(c)
        return c
    }

    /// Adds a contact to the address book, or updates the entry with the same name and fax number.
    @discardableResult
    public func upsert(_ c: Contact) -> Contact {
        lock.lock(); defer { lock.unlock() }
        let out = upsertLocked(c)
        persist()
        return out
    }

    /// After a letter went out: these people are this patient's recipients for the next visit.
    public func remember(patient: Int, recipients: [Contact]) {
        lock.lock(); defer { lock.unlock() }
        var ids: [UUID] = []
        for c in recipients where c.faxIsUsable {
            let stored = upsertLocked(c)
            if !ids.contains(stored.id) { ids.append(stored.id) }
        }
        saved.patients[String(patient)] = ids
        persist()
    }

    /// Contacts found in the NPI registry or typed in, which are not in DrChrono until someone enters them.
    public var toEnter: [Contact] { contacts.filter { $0.needsEntry } }

    public func setNeedsEntry(_ id: UUID, _ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        if let i = saved.contacts.firstIndex(where: { $0.id == id }) { saved.contacts[i].needsEntry = value }
        persist()
    }

    public func delete(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        saved.contacts.removeAll { $0.id == id }
        for key in saved.patients.keys { saved.patients[key]?.removeAll { $0 == id } }
        persist()
    }

    /// Address-book entries whose name contains every word typed.
    public func search(_ text: String) -> [Contact] {
        let words = text.split(separator: " ").map { nameKey(String($0)) }.filter { !$0.isEmpty }
        if words.isEmpty { return contacts }
        return contacts.filter { c in
            let hay = nameKey(c.name)
            return words.allSatisfy { hay.contains($0) }
        }
    }
}

// MARK: - The public NPI registry

/// Looks doctors up in the NPPES NPI Registry (npiregistry.cms.hhs.gov), a free public service of CMS.
/// Only what is typed in the search box is sent; no patient information leaves this Mac.
/// The registry's fax numbers are entered by the doctors themselves and are often out of date.
public enum NPIRegistry {
    public struct Query: Equatable, Sendable {
        public var last = ""
        public var first = ""
        public var state = ""
        public var organization = false
        public init() {}
    }

    public static func url(_ q: Query) -> URL? {
        var c = URLComponents(string: "https://npiregistry.cms.hhs.gov/api/")
        var items = [URLQueryItem(name: "version", value: "2.1"), URLQueryItem(name: "limit", value: "200")]
        let last = q.last.trimmingCharacters(in: .whitespaces)
        let first = q.first.trimmingCharacters(in: .whitespaces)
        let state = q.state.trimmingCharacters(in: .whitespaces).uppercased()
        let digits = FaxNumber.digits(last)
        if digits.count == 10 && digits == last {
            items.append(URLQueryItem(name: "number", value: digits))        // an NPI was typed
        } else if q.organization {
            guard last.count >= 2 else { return nil }
            items.append(URLQueryItem(name: "enumeration_type", value: "NPI-2"))
            items.append(URLQueryItem(name: "organization_name", value: last + "*"))
        } else {
            guard last.count >= 2 else { return nil }
            items.append(URLQueryItem(name: "enumeration_type", value: "NPI-1"))
            items.append(URLQueryItem(name: "last_name", value: last))
            // A trailing * matches "Rob" to "Robert"; the registry needs two letters before it.
            if first.count >= 2 { items.append(URLQueryItem(name: "first_name", value: first + "*")) }
        }
        if state.count == 2 { items.append(URLQueryItem(name: "state", value: state)) }
        c?.queryItems = items
        return c?.url
    }

    /// The registry prints names in capitals: "JANE" -> "Jane", "O'BRIEN" -> "O'Brien", "MCDONALD" stays "Mcdonald".
    static func tidy(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t == t.uppercased() else { return t }
        return t.lowercased().capitalized
    }

    /// "M.D." -> "MD"
    static func credential(_ s: String) -> String {
        s.filter { $0.isLetter || $0 == "-" || $0 == " " || $0 == "," }.trimmingCharacters(in: .whitespaces).uppercased()
    }

    /// One contact per practice address, the ones with a fax number first. A doctor with three offices is three rows.
    public static func parse(_ json: Any) -> [Contact] {
        guard let top = json as? [String: Any], let results = top["results"] as? [[String: Any]] else { return [] }
        var out: [Contact] = []
        for r in results {
            let basic = (r["basic"] as? [String: Any]) ?? [:]
            if J.str(basic["status"]).uppercased() == "D" { continue }      // deactivated
            var base = Contact()
            base.needsEntry = true
            base.npi = J.str(r["number"])
            let org = tidy(J.str(basic["organization_name"]))
            if !org.isEmpty {
                base.name = org
            } else {
                base.first = tidy(J.str(basic["first_name"]))
                base.middle = tidy(J.str(basic["middle_name"]))
                base.last = tidy(J.str(basic["last_name"]))
                base.suffix = credential(J.str(basic["credential"]))
                base.name = [base.first, base.last].filter { !$0.isEmpty }.joined(separator: " ")
                if !base.suffix.isEmpty && !base.name.isEmpty { base.name += ", " + base.suffix }
            }
            if base.name.isEmpty { continue }
            let taxonomies = (r["taxonomies"] as? [[String: Any]]) ?? []
            let primary = taxonomies.first { J.bool($0["primary"]) } ?? taxonomies.first
            base.specialty = J.str(primary?["desc"])

            let addresses = ((r["addresses"] as? [[String: Any]]) ?? []) + ((r["practiceLocations"] as? [[String: Any]]) ?? [])
            // Practice locations first; a mailing address is used only when it is all there is.
            let located = addresses.filter { J.str($0["address_purpose"]).uppercased() != "MAILING" }
            var seen = Set<String>()
            for a in (located.isEmpty ? addresses : located) {
                var c = base
                c.id = UUID()
                c.fax = FaxNumber.pretty(J.str(a["fax_number"]))
                c.phone = FaxNumber.pretty(J.str(a["telephone_number"]))
                let street = [J.str(a["address_1"]), J.str(a["address_2"])].map { tidy($0) }.filter { !$0.isEmpty }.joined(separator: ", ")
                let zip = String(J.str(a["postal_code"]).prefix(5))
                let city = [tidy(J.str(a["city"])), J.str(a["state"]).uppercased()].filter { !$0.isEmpty }.joined(separator: ", ")
                c.address = [street, [city, zip].filter { !$0.isEmpty }.joined(separator: " ")].filter { !$0.isEmpty }.joined(separator: ", ")
                if seen.insert(FaxNumber.digits(c.fax) + "|" + nameKey(c.address)).inserted { out.append(c) }
            }
            if addresses.isEmpty { out.append(base) }
        }
        // Stable: rows with a usable fax number first, otherwise the registry's order.
        return out.filter { $0.faxIsUsable } + out.filter { !$0.faxIsUsable }
    }

    // MARK: One search box

    /// The words of a search, lowercased: "Nadeem Vaidya, Irvine ophthalmologist" -> nadeem, vaidya, irvine, ophthalmologist.
    public static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "-") })
            .map(String.init).filter { !$0.isEmpty }
    }

    /// The registry can only be asked for a name, so a typed search is tried as several name searches, most
    /// likely first; the words not used for the name (a city, a specialty) then narrow what comes back.
    public static func plans(text: String, state: String, organization: Bool) -> [(query: Query, rest: [String])] {
        let w = words(text)
        guard let first = w.first else { return [] }
        func query(last: String, first: String = "") -> Query {
            var q = Query()
            q.last = last; q.first = first; q.state = state; q.organization = organization
            return q
        }
        if let number = w.first(where: { $0.count == 10 && $0.allSatisfy { $0.isNumber } }) {
            var q = query(last: number)
            q.state = ""
            return [(q, [])]
        }
        if organization || w.count == 1 { return [(query(last: first), Array(w.dropFirst()))] }
        let second = w[1], others = Array(w.dropFirst(2))
        return [(query(last: second, first: first), others),            // "jane smith ..."
                (query(last: first, first: second), others),            // "smith jane ..."
                (query(last: first), Array(w.dropFirst())),             // "smith irvine ..."
                (query(last: second), [first] + others)]                // "dr smith ..."
            .filter { $0.query.last.count >= 2 }
    }

    /// Whether a word of the search fits a contact: it, or its stem ("ophthalmologist" fits "Ophthalmology"),
    /// appears in the name, the specialty or the address.
    static func fits(_ word: String, _ c: Contact) -> Bool {
        let hay = [c.name, c.specialty, c.address].joined(separator: " ").lowercased()
        if hay.contains(word) { return true }
        guard word.count >= 6 else { return false }
        return hay.contains(String(word.prefix(max(5, word.count - 3))))
    }

    /// The contacts that fit every remaining word of the search.
    public static func narrow(_ found: [Contact], by rest: [String]) -> [Contact] {
        found.filter { c in rest.allSatisfy { fits($0, c) } }
    }

    /// A search typed into one box: a name in either order, an NPI, and any of a city, a ZIP or a specialty.
    public static func search(text: String, state: String, organization: Bool) async throws -> [Contact] {
        let tries = plans(text: text, state: state, organization: organization)
        guard !tries.isEmpty else {
            throw DCError.unexpected("Type a name: at least two letters of the last name, or a ten-digit NPI.")
        }
        for plan in tries {
            let found = narrow((try? await search(plan.query)) ?? [], by: plan.rest)
            if !found.isEmpty { return found }
        }
        return []
    }

    /// The specialties among some results, most common first, for a filter.
    public static func specialties(in found: [Contact]) -> [String] {
        var count: [String: Int] = [:]
        for c in found where !c.specialty.isEmpty { count[c.specialty, default: 0] += 1 }
        return count.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { $0.key }
    }

    public static func search(_ q: Query) async throws -> [Contact] {
        guard let url = url(q) else {
            throw DCError.unexpected("Type at least two letters of the last name (or a ten-digit NPI).")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.data(for: req)
        } catch {
            throw DCError.network(error.localizedDescription)
        }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status), let json = try? JSONSerialization.jsonObject(with: result.0) else {
            throw DCError.unexpected("The NPI registry answered \(status).")
        }
        if let errors = (json as? [String: Any])?["Errors"] as? [[String: Any]], let first = errors.first {
            throw DCError.unexpected("The NPI registry refused the search: \(J.str(first["description"]))")
        }
        return parse(json)
    }
}

// MARK: - Writing the referring doctor to the chart (optional)

extension DrChrono {
    /// What is sent to DrChrono for a contact. The specialty is left out: DrChrono accepts only its own
    /// list of specialty names, and the registry's wording does not match it.
    static func referringDoctorBody(_ c: Contact) -> [String: Any]? {
        guard !c.last.isEmpty, !c.first.isEmpty else { return nil }
        var d: [String: Any] = ["first_name": c.first, "last_name": c.last]
        if !c.middle.isEmpty { d["middle_name"] = c.middle }
        if !c.suffix.isEmpty { d["suffix"] = c.suffix }
        if FaxNumber.digits(c.npi).count == 10 { d["npi"] = FaxNumber.digits(c.npi) }
        let fax = FaxNumber.dashed(c.fax), phone = FaxNumber.dashed(c.phone)
        if !fax.isEmpty { d["fax"] = fax }
        if !phone.isEmpty { d["phone"] = phone }
        if !c.address.isEmpty { d["address"] = c.address }
        return d
    }

    /// Fills in the Referring Doctor section of a chart, but only when it is empty: an existing referring
    /// doctor is never replaced. The chart is read first and read back afterwards.
    /// DrChrono's API cannot create an entry in the Contacts list; this section is the nearest thing it can write.
    public func setReferringDoctor(patient: Int, contact: Contact) async throws {
        guard let body = Self.referringDoctorBody(contact) else {
            throw DCError.unexpected("DrChrono needs a first and a last name; this contact was not saved to the chart")
        }
        let before = try await self.patient(patient)
        if let existing = before.referring {
            throw DCError.unexpected("the chart already has a referring doctor (\(existing.displayName)); it was left as it is")
        }
        try await patchPatient(patient, json: ["referring_doctor": body])
        let after = try await self.patient(patient)
        guard let now = after.referring, nameKey(now.last) == nameKey(contact.last) else {
            throw DCError.unexpected("DrChrono accepted the referring doctor, but reading the chart back did not show it")
        }
    }
}
