import DrChronoKit
import Foundation

// A referral for someone who has no chart yet: what the document must say before a chart is made,
// who might already be that person, and the email that tells the patient how to book.

/// What a document says about a patient who is not in DrChrono.
public struct NewPatientDetails: Equatable {
    public var first: String
    public var last: String
    public var dob: SimpleDate
    /// "Male" or "Female", as DrChrono spells them.
    public var sex: String
    /// The patient's own email, only when the document leaves no doubt whose it is.
    public var email: String?
    /// The patient's own phone, only when it is labelled as the patient's.
    public var phone: String?

    public init(first: String, last: String, dob: SimpleDate, sex: String, email: String? = nil, phone: String? = nil) {
        self.first = first; self.last = last; self.dob = dob; self.sex = sex; self.email = email; self.phone = phone
    }
}

public enum NewPatientFinder {
    static let sexPattern = #"(?:\bsex|\bgender)\s*(?:at\s*birth)?\s*[:#]?\s*(female|male|f|m)\b"#
    static let emailPattern = #"[A-Z0-9._%+\-]+@[A-Z0-9\-]+(?:\.[A-Z0-9\-]+)*\.[A-Z]{2,}"#
    static let phonePattern = #"\(?\b(\d{3})\)?[\s.\-]{0,2}(\d{3})[\s.\-]{0,2}(\d{4})\b"#
    /// Words that mark a line as being about the sender, not the patient.
    static let notThePatient = #"\b(?:office|practice|clinic|provider|physician|doctor|referring|referred\s*by|fax|from|sender|contact\s*us|reply)\b"#

    /// "Male" or "Female" when the document states the patient's sex; nil when it does not, or says both.
    public static func sex(in text: String) -> String? {
        var found = Set<String>()
        for m in Rx.all(sexPattern, text) {
            guard let word = m[1]?.lowercased() else { continue }
            found.insert(word.hasPrefix("f") ? "Female" : "Male")
        }
        return found.count == 1 ? found.first : nil
    }

    /// The patient's email. Taken only when it is labelled as the patient's, or when it is the one
    /// address in the whole document and sits on a line that is not about the sending office.
    public static func email(in text: String) -> String? {
        if let m = Rx.first(#"(?:patient|pt)\.?(?:'s)?\s*e-?mail(?:\s*address)?\s*[:#]?\s*("# + emailPattern + ")", text),
           let e = m[1] {
            return e.lowercased()
        }
        let all = Set(Rx.all(emailPattern, text).compactMap { $0[0]?.lowercased() })
        guard all.count == 1, let only = all.first else { return nil }
        for line in text.components(separatedBy: "\n") where line.lowercased().contains(only) {
            if Rx.test(#"\be-?mail\b"#, line) && !Rx.test(notThePatient, line) { return only }
        }
        return nil
    }

    /// The patient's phone, only from a line that labels it as the patient's, a home or a cell number.
    public static func phone(in text: String) -> String? {
        let label = #"(?:(?:patient|pt)\.?(?:'s)?\s*(?:phone|tel|telephone|cell|mobile)|home\s*(?:phone|tel|#)|cell(?:\s*phone)?|mobile(?:\s*phone)?)\s*(?:number|no\.?|#)?\s*[:#]?\s*"#
        guard let m = Rx.first(label + phonePattern, text), let a = m[1], let b = m[2], let c = m[3] else { return nil }
        return "\(a)-\(b)-\(c)"
    }

    /// Enough to make a chart: a first and last name, a date of birth in the past, and the sex.
    public static func details(candidate c: PatientCandidate, text: String, today: SimpleDate = SimpleDate(Date())) -> NewPatientDetails? {
        let first = c.first.trimmingCharacters(in: .whitespaces), last = c.last.trimmingCharacters(in: .whitespaces)
        guard Names.norm(first).count >= 2, Names.norm(last).count >= 2, let dob = c.dob, dob < today,
              let sex = sex(in: text) else { return nil }
        return NewPatientDetails(first: tidy(first), last: tidy(last), dob: dob, sex: sex,
                                 email: email(in: text), phone: phone(in: text))
    }

    /// "DOE" or "doe" -> "Doe"; a name already in mixed case is left as it is.
    static func tidy(_ name: String) -> String {
        let letters = name.filter { $0.isLetter }
        guard !letters.isEmpty, letters == letters.uppercased() || letters == letters.lowercased() else { return name }
        return name.lowercased().split(separator: " ").map { word in
            word.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
        }.joined(separator: " ")
    }
}

/// A new patient's details typed by a person, for a scan the app could not read them from.
public enum HandEntry {
    /// The details when everything needed is there, or what is missing in words a person can act on.
    public static func details(first: String, last: String, dob: String, sex: String, email: String, phone: String,
                               today: SimpleDate = SimpleDate(Date())) -> (details: NewPatientDetails?, problem: String) {
        let f = first.trimmingCharacters(in: .whitespaces), l = last.trimmingCharacters(in: .whitespaces)
        guard Names.norm(f).count >= 2, Names.norm(l).count >= 2 else { return (nil, "Enter the first and the last name.") }
        guard let born = Dates.parse(dob.trimmingCharacters(in: .whitespaces)) else {
            return (nil, "Enter the date of birth as MM/DD/YYYY.")
        }
        guard born < today else { return (nil, "The date of birth must be in the past.") }
        guard sex == "Male" || sex == "Female" else { return (nil, "Choose the sex.") }
        var mail: String?
        let e = email.trimmingCharacters(in: .whitespaces).lowercased()
        if !e.isEmpty {
            guard Rx.test("^" + NewPatientFinder.emailPattern + "$", e) else { return (nil, "The email address does not look complete.") }
            mail = e
        }
        var number: String?
        let digits = phone.filter { $0.isNumber }
        if !digits.isEmpty {
            let ten = digits.count == 11 && digits.hasPrefix("1") ? String(digits.dropFirst()) : digits
            guard ten.count == 10 else { return (nil, "The phone number needs ten digits.") }
            number = "\(ten.prefix(3))-\(ten.dropFirst(3).prefix(3))-\(ten.suffix(4))"
        }
        return (NewPatientDetails(first: NewPatientFinder.tidy(f), last: NewPatientFinder.tidy(l), dob: born, sex: sex,
                                  email: mail, phone: number), "")
    }

    /// First and last name from "First Last, born 1950-03-07" as shown beside a Not Filed document.
    public static func start(from who: String?) -> (first: String, last: String, dob: String) {
        guard let who = who, !who.isEmpty else { return ("", "", "") }
        let parts = who.components(separatedBy: ", born ")
        let words = parts[0].split(separator: " ").map(String.init)
        let born = parts.count > 1 ? Dates.parse(parts[1])?.us ?? "" : ""
        guard let last = words.last else { return ("", "", born) }
        return (words.dropLast().joined(separator: " "), last, born)
    }
}

public enum DuplicateCheck {
    /// For a chart a person asks for: who is already this very person (same name, same date of birth), and
    /// who else might be (the same name born within five years, or born the same day with a similar name).
    public static func sort(_ d: NewPatientDetails, named: [PatientRecord], sameDOB: [PatientRecord])
        -> (same: [PatientRecord], close: [PatientRecord]) {
        let c = PatientCandidate(last: d.last, first: d.first, dob: d.dob)
        let same = sameDOB.filter { $0.dob.hasPrefix(d.dob.iso) && Resolver.nameMatches($0, c) }
        var close = sameNameTooClose(d, named: named.filter { Resolver.nameMatches($0, c) })
        for r in possible(d, sameDOB: sameDOB) where !close.contains(r) { close.append(r) }
        return (same, close.filter { !same.contains($0) })
    }

    /// How many single-letter changes turn one word into the other.
    static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var previous = row[0]
            row[0] = i
            for j in 1...y.count {
                let keep = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (x[i - 1] == y[j - 1] ? 0 : 1))
                previous = keep
            }
        }
        return row[y.count]
    }

    /// The same name, one inside the other, or a letter or two apart.
    public static func similar(_ a: String, _ b: String) -> Bool {
        let x = Names.norm(a), y = Names.norm(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x == y || x.hasPrefix(y) || y.hasPrefix(x) { return true }
        return distance(x, y) <= (min(x.count, y.count) >= 5 ? 2 : 1)
    }

    /// How far apart two birth years must be before a patient with the same name counts as someone else.
    public static let yearsApart = 5

    /// Patients with this very name who could be this person with a mistyped date of birth: born within
    /// five years of the date on the document, or with no readable date of birth on file. A namesake born
    /// more than five years away is a different person and is not returned.
    public static func sameNameTooClose(_ d: NewPatientDetails, named: [PatientRecord]) -> [PatientRecord] {
        named.filter { r in
            guard let year = Int(r.dob.prefix(4)), r.dob.count >= 10 else { return true }
            return abs(year - d.dob.year) <= yearsApart
        }
    }

    /// Patients born the same day who could be this person under another spelling: a similar last name,
    /// or a similar first name (a changed surname). Deliberately wide: when in doubt no chart is made.
    public static func possible(_ d: NewPatientDetails, sameDOB: [PatientRecord]) -> [PatientRecord] {
        sameDOB.filter { $0.dob.hasPrefix(d.dob.iso) || $0.dob.isEmpty }
            .filter { similar($0.last, d.last) || similar($0.first, d.first) }
    }
}

extension DrChrono {
    /// The first doctor on the account, for a chart that has to belong to one.
    public func firstDoctorID() async throws -> Int? {
        J.int(try await getAll("/api/doctors", maxPages: 1).first?["id"])
    }

    /// Makes a chart. Sent once; when DrChrono does not answer, the error is thrown and nothing is repeated.
    public func createPatient(_ d: NewPatientDetails, doctor: Int) async throws -> PatientRecord {
        var body: [String: Any] = ["doctor": doctor, "first_name": d.first, "last_name": d.last,
                                   "date_of_birth": d.dob.iso, "gender": d.sex]
        if let e = d.email { body["email"] = e }
        if let p = d.phone { body["cell_phone"] = p }
        let r = try await send("POST", "/api/patients", json: body)
        let made = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any] ?? [:]
        guard let id = J.int(made["id"]) else {
            throw DCError.unexpected("DrChrono accepted the new patient but returned no ID")
        }
        return PatientRecord(id: id, doctor: J.int(made["doctor"]) ?? doctor, first: d.first, last: d.last, dob: d.dob.iso)
    }
}

public enum WelcomeEmail {
    private static func header(_ s: String) -> String {
        let oneLine = s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        if oneLine.allSatisfy({ $0.isASCII }) { return oneLine }
        return "=?UTF-8?B?\(Data(oneLine.utf8).base64EncodedString())?="
    }

    /// A plain text email. Neither the subject nor the text should name the patient.
    public static func mime(from: String, to: String, subject: String, body: String) -> Data {
        var head = ""
        head += "From: \(header(from))\r\n"
        head += "To: \(header(to))\r\n"
        head += "Subject: \(header(subject))\r\n"
        head += "MIME-Version: 1.0\r\n"
        head += "Content-Type: text/plain; charset=\"UTF-8\"\r\n"
        head += "Content-Transfer-Encoding: base64\r\n\r\n"
        let text = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        let options: Data.Base64EncodingOptions = [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]
        return Data((head + Data(text.utf8).base64EncodedString(options: options) + "\r\n").utf8)
    }
}

// MARK: - Finding a chart by hand

public enum PatientSearch {
    /// What to ask DrChrono for, from what a person typed: a date of birth, "last, first", "first last",
    /// or a last name alone. nil when there is nothing to search for.
    public static func query(_ text: String) -> [(String, String)]? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2 else { return nil }
        if t.contains(where: { $0.isNumber }), let dob = Dates.parse(t) { return [("date_of_birth", dob.iso)] }
        if let comma = t.firstIndex(of: ",") {
            let last = t[..<comma].trimmingCharacters(in: .whitespaces)
            let first = t[t.index(after: comma)...].trimmingCharacters(in: .whitespaces)
            guard !last.isEmpty else { return nil }
            return first.isEmpty ? [("last_name", last)] : [("last_name", last), ("first_name", first)]
        }
        let words = t.split(separator: " ").map(String.init)
        guard let last = words.last else { return nil }
        return words.count == 1 ? [("last_name", last)] : [("last_name", last), ("first_name", words[0])]
    }
}

extension DrChrono {
    /// Charts for a person to pick from. See `PatientSearch.query` for what can be typed.
    public func patients(search text: String) async throws -> [PatientRecord] {
        guard let query = PatientSearch.query(text) else { return [] }
        return try await getAll("/api/patients", query: query, maxPages: 2).compactMap { PatientRecord($0) }
            .sorted { ($0.last + $0.first).lowercased() < ($1.last + $1.first).lowercased() }
    }
}
