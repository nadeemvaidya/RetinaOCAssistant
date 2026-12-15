import DrChronoKit
import Foundation

// The documents the front desk makes for a visit: which kinds exist, what goes into them, and their wording.
// No UI and no PDF work here, so all of it can be checked with made-up data.

// MARK: - The kinds of document

/// One button under a visit. To add a kind: add it to `DocumentCatalog.builtIn` (or, for a PDF form
/// that only needs the patient's details filled in, add it in Settings > Documents with no code at all).
public struct DocumentType: Codable, Identifiable, Equatable, Sendable {
    public enum Style: String, Codable, Sendable {
        /// The visit summary faxed to the patient's referrers.
        case referrerLetter
        /// A letter to the patient naming the doctor they are referred to, and a fax to that doctor.
        case referralRequest
        /// "To whom it may concern".
        case workExcuse
        /// A PDF form from Settings with the patient's details filled in.
        case pdfForm
        /// PDFs from Settings, handed out as they are.
        case handouts
        /// What the referrer letter says, for the patient: letterhead, a title, and the note's chosen fields.
        case visitSummary
        /// The day's scans (OCT) from the patient's chart, to print or send.
        case images
    }

    public var id: String
    public var title: String
    /// An SF Symbol name.
    public var icon: String
    public var style: Style
    /// What the picker is called when this kind has a list to choose from ("Surgery center"); empty = no picker.
    public var choiceLabel = ""
    public var offersChart = true
    /// No longer used: every kind that offers Save to Chart is saved once it is printed, emailed or faxed.
    public var chartOnPrint = false
    /// Read the vision fields from the visit's note before filling the form.
    public var usesVision = false
    /// Save a copy to the chart by itself once the document is printed, emailed or faxed. When false the
    /// Save to Chart button is still there, and nothing is filed until it is clicked.
    public var autoChart = true

    public init(id: String, title: String, icon: String, style: Style, choiceLabel: String = "",
                offersChart: Bool = true, chartOnPrint: Bool = false, usesVision: Bool = false, autoChart: Bool = true) {
        self.id = id; self.title = title; self.icon = icon; self.style = style
        self.choiceLabel = choiceLabel; self.offersChart = offersChart
        self.chartOnPrint = chartOnPrint; self.usesVision = usesVision; self.autoChart = autoChart
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "doc"
        style = try c.decodeIfPresent(Style.self, forKey: .style) ?? .pdfForm
        choiceLabel = try c.decodeIfPresent(String.self, forKey: .choiceLabel) ?? ""
        offersChart = try c.decodeIfPresent(Bool.self, forKey: .offersChart) ?? true
        chartOnPrint = try c.decodeIfPresent(Bool.self, forKey: .chartOnPrint) ?? false
        usesVision = try c.decodeIfPresent(Bool.self, forKey: .usesVision) ?? false
        autoChart = try c.decodeIfPresent(Bool.self, forKey: .autoChart) ?? true
    }

    /// A plain file name for this kind: "Work Excuse" -> "WorkExcuse.pdf". Never holds a patient's name.
    public var fileName: String { fileName(adding: "") }

    /// "SurgicalPacketPhysicianForms.pdf" for adding "Physician Forms".
    public func fileName(adding more: String) -> String {
        let plain = (title + more).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return (plain.isEmpty ? "Document" : plain) + ".pdf"
    }
}

public enum DocumentCatalog {
    public static let referrerLetter = "referrer-letter"
    public static let visitSummary = "visit-summary"
    public static let images = "images"

    /// The buttons, in the order they are shown.
    public static let builtIn: [DocumentType] = [
        DocumentType(id: referrerLetter, title: "Referrer Letter", icon: "envelope", style: .referrerLetter),
        DocumentType(id: "referral-request", title: "Referral Request", icon: "arrowshape.turn.up.right", style: .referralRequest),
        DocumentType(id: "dmv", title: "DMV Form", icon: "car", style: .pdfForm, usesVision: true),
        DocumentType(id: "work-excuse", title: "Work Excuse", icon: "briefcase", style: .workExcuse, chartOnPrint: true),
        DocumentType(id: "low-vision", title: "Low Vision Referral", icon: "eyeglasses", style: .pdfForm, usesVision: true),
        DocumentType(id: "surgical-packet", title: "Surgical Packet", icon: "cross.case", style: .pdfForm,
                     choiceLabel: "Surgery center", offersChart: false),
        DocumentType(id: "handouts", title: "Handouts", icon: "doc.on.doc", style: .handouts, offersChart: false),
        DocumentType(id: "drug-auth", title: "Drug Authorization", icon: "pills", style: .pdfForm,
                     choiceLabel: "Insurance company"),
        DocumentType(id: visitSummary, title: "After Visit Summary", icon: "doc.text", style: .visitSummary, autoChart: false),
        DocumentType(id: images, title: "Images", icon: "photo.on.rectangle", style: .images, offersChart: false),
    ]
}

// MARK: - The patient's details

public struct PatientDemographics: Equatable, Sendable {
    public var id: Int
    public var first = "", middle = "", last = ""
    /// YYYY-MM-DD
    public var dob = ""
    public var sex = ""
    public var address = "", city = "", state = "", zip = ""
    public var homePhone = "", cellPhone = "", email = ""
    public var insurer = "", memberID = "", groupNumber = ""
    public var secondaryInsurer = "", secondaryMemberID = ""

    public init(id: Int) { self.id = id }

    /// From DrChrono's patient record (asked for with verbose=true, which adds the insurance).
    public init?(_ p: [String: Any]) {
        guard let id = J.int(p["id"]) else { return nil }
        self.id = id
        func s(_ key: String, in d: [String: Any]) -> String { J.str(d[key]).trimmingCharacters(in: .whitespacesAndNewlines) }
        first = s("first_name", in: p); middle = s("middle_name", in: p); last = s("last_name", in: p)
        dob = s("date_of_birth", in: p)
        sex = s("gender", in: p)
        address = s("address", in: p); city = s("city", in: p); state = s("state", in: p); zip = s("zip_code", in: p)
        homePhone = s("home_phone", in: p); cellPhone = s("cell_phone", in: p); email = s("email", in: p)
        if let i = p["primary_insurance"] as? [String: Any] {
            insurer = s("insurance_company", in: i); memberID = s("insurance_id_number", in: i)
            groupNumber = s("insurance_group_number", in: i)
        }
        if let i = p["secondary_insurance"] as? [String: Any] {
            secondaryInsurer = s("insurance_company", in: i); secondaryMemberID = s("insurance_id_number", in: i)
        }
    }

    public var fullName: String {
        let joined = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        return joined.isEmpty ? "Patient \(id)" : joined
    }
    public var lastFirst: String { [last, first].filter { !$0.isEmpty }.joined(separator: ", ") }
    public var phone: String { cellPhone.isEmpty ? homePhone : cellPhone }
    public var cityStateZip: String {
        let cs = [city, state].filter { !$0.isEmpty }.joined(separator: ", ")
        return [cs, zip].filter { !$0.isEmpty }.joined(separator: " ")
    }
    public var fullAddress: String { [address, cityStateZip].filter { !$0.isEmpty }.joined(separator: ", ") }
    public var sexWord: String {
        switch sex.lowercased() {
        case "male", "m": return "Male"
        case "female", "f": return "Female"
        default: return sex
        }
    }

    /// Whole years on a given day; nil when the date of birth is unreadable.
    public func age(on day: Date) -> Int? {
        let parts = dob.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let cal = Calendar(identifier: .gregorian)
        let now = cal.dateComponents([.year, .month, .day], from: day)
        guard let y = now.year, let m = now.month, let d = now.day else { return nil }
        var years = y - parts[0]
        if (m, d) < (parts[1], parts[2]) { years -= 1 }
        return years >= 0 ? years : nil
    }
}

extension DrChrono {
    public func demographics(patient id: Int) async throws -> PatientDemographics {
        guard let p = PatientDemographics(try await object("/api/patients/\(id)", query: [("verbose", "true")])),
              p.id == id else {
            throw DCError.unexpected("DrChrono did not return patient \(id)")
        }
        return p
    }
}

// MARK: - Filling a PDF form

/// Something a form field can be filled with.
public struct FormVariable: Identifiable, Equatable, Sendable {
    public var key: String
    public var label: String
    public var id: String { key }
}

/// A person or place picked for a form: a surgery center, an insurance company.
public struct FormChoice: Codable, Identifiable, Equatable, Sendable {
    public enum Delivery: String, Codable, Sendable { case fax, email }
    public var id = UUID()
    public var name = ""
    public var fax = ""
    public var phone = ""
    /// Where the finished form goes when `delivery` is `.email`.
    public var email = ""
    /// How the finished form is sent to this place.
    public var delivery: Delivery = .fax
    public init() {}
    public init(name: String, fax: String = "", phone: String = "", email: String = "", delivery: Delivery = .fax) {
        self.name = name; self.fax = fax; self.phone = phone; self.email = email; self.delivery = delivery
    }

    /// Whether there is anywhere to send to: a fax number or an email address, whichever is chosen.
    public var canSend: Bool {
        delivery == .email ? Outbound.emailAddress(email) != nil : FaxNumber.ten(fax) != nil
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        fax = try c.decodeIfPresent(String.self, forKey: .fax) ?? ""
        phone = try c.decodeIfPresent(String.self, forKey: .phone) ?? ""
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        delivery = (try? c.decodeIfPresent(Delivery.self, forKey: .delivery)) ?? .fax
    }
}

public enum FormVariables {
    public static let vision = ["visionOD", "visionOS", "pinholeOD", "pinholeOS"]
    public static let pressure = ["iopOD", "iopOS"]
    /// Everything read from the visit's Vital Flowsheet or note.
    public static let measured = vision + pressure
    /// What is planned next, as written in the Vital Flowsheet: when, which eyes are dilated, and the
    /// procedure pencilled in for each eye. Free text, so found only by name, never read out of a sentence.
    public static let followUp = ["nextVisit", "nextDil", "nextProcOD", "nextProcOS"]
    /// Every value looked up by name in the Vital Flowsheet or the note.
    /// The surgery planned for each eye, as written under "Surgery OD" and "Surgery OS" in the note's plan.
    /// These hold the whole entry (risks and all); forms get the tidied `procedure` variables instead.
    public static let surgery = ["surgeryOD", "surgeryOS"]
    public static let named = measured + followUp + surgery

    public static let all: [FormVariable] = [
        FormVariable(key: "patient.fullName", label: "Patient: first and last name"),
        FormVariable(key: "patient.lastFirst", label: "Patient: last, first"),
        FormVariable(key: "patient.first", label: "Patient: first name"),
        FormVariable(key: "patient.middle", label: "Patient: middle name"),
        FormVariable(key: "patient.last", label: "Patient: last name"),
        FormVariable(key: "patient.dob", label: "Patient: date of birth"),
        FormVariable(key: "patient.age", label: "Patient: age"),
        FormVariable(key: "patient.sex", label: "Patient: sex"),
        FormVariable(key: "patient.address", label: "Patient: street address"),
        FormVariable(key: "patient.city", label: "Patient: city"),
        FormVariable(key: "patient.state", label: "Patient: state"),
        FormVariable(key: "patient.zip", label: "Patient: ZIP"),
        FormVariable(key: "patient.cityStateZip", label: "Patient: city, state ZIP"),
        FormVariable(key: "patient.fullAddress", label: "Patient: whole address on one line"),
        FormVariable(key: "patient.phone", label: "Patient: phone (cell, else home)"),
        FormVariable(key: "patient.homePhone", label: "Patient: home phone"),
        FormVariable(key: "patient.cellPhone", label: "Patient: cell phone"),
        FormVariable(key: "patient.email", label: "Patient: email"),
        FormVariable(key: "insurance.name", label: "Insurance: company"),
        FormVariable(key: "insurance.memberID", label: "Insurance: member ID"),
        FormVariable(key: "insurance.group", label: "Insurance: group number"),
        FormVariable(key: "insurance2.name", label: "Secondary insurance: company"),
        FormVariable(key: "insurance2.memberID", label: "Secondary insurance: member ID"),
        FormVariable(key: "visit.date", label: "Date of the visit"),
        FormVariable(key: "today", label: "Today's date"),
        FormVariable(key: "doctor.name", label: "Doctor's name"),
        FormVariable(key: "practice.name", label: "Practice name"),
        FormVariable(key: "practice.address", label: "Practice address and phone"),
        FormVariable(key: "visionOD", label: "Vision, right eye (visionOD)"),
        FormVariable(key: "visionOS", label: "Vision, left eye (visionOS)"),
        FormVariable(key: "pinholeOD", label: "Pinhole, right eye (pinholeOD)"),
        FormVariable(key: "pinholeOS", label: "Pinhole, left eye (pinholeOS)"),
        FormVariable(key: "iopOD", label: "Eye pressure, right eye (iopOD)"),
        FormVariable(key: "iopOS", label: "Eye pressure, left eye (iopOS)"),
        FormVariable(key: "procedure", label: "Surgery planned, both eyes (from Surgery OD / OS)"),
        FormVariable(key: "procedureOD", label: "Surgery planned, right eye (from Surgery OD)"),
        FormVariable(key: "procedureOS", label: "Surgery planned, left eye (from Surgery OS)"),
        FormVariable(key: "nextVisit", label: "Next appointment (nextVisit)"),
        FormVariable(key: "nextDil", label: "Eyes dilated next time (nextDil)"),
        FormVariable(key: "nextProcOD", label: "Next procedure, right eye (nextProcOD)"),
        FormVariable(key: "nextProcOS", label: "Next procedure, left eye (nextProcOS)"),
        FormVariable(key: "choice.name", label: "The surgery center or insurer picked: name"),
        FormVariable(key: "choice.fax", label: "The surgery center or insurer picked: fax"),
        FormVariable(key: "choice.phone", label: "The surgery center or insurer picked: phone"),
    ]

    /// Every variable's value for one patient. `vision` holds whichever of the vision fields were found.
    public static func values(patient p: PatientDemographics, visitDay: String, today: Date, doctorName: String,
                              practiceName: String, practiceLines: [String], vision: [String: String] = [:],
                              choice: FormChoice? = nil) -> [String: String] {
        var v: [String: String] = [
            "patient.fullName": p.fullName, "patient.lastFirst": p.lastFirst,
            "patient.first": p.first, "patient.middle": p.middle, "patient.last": p.last,
            "patient.dob": Days.short(p.dob), "patient.age": p.age(on: today).map(String.init) ?? "",
            "patient.sex": p.sexWord,
            "patient.address": p.address, "patient.city": p.city, "patient.state": p.state, "patient.zip": p.zip,
            "patient.cityStateZip": p.cityStateZip, "patient.fullAddress": p.fullAddress,
            "patient.phone": p.phone, "patient.homePhone": p.homePhone, "patient.cellPhone": p.cellPhone,
            "patient.email": p.email,
            "insurance.name": p.insurer, "insurance.memberID": p.memberID, "insurance.group": p.groupNumber,
            "insurance2.name": p.secondaryInsurer, "insurance2.memberID": p.secondaryMemberID,
            "visit.date": Days.short(visitDay), "today": Days.short(Days.iso(today)),
            "doctor.name": doctorName, "practice.name": practiceName,
            "practice.address": practiceLines.joined(separator: ", "),
            "choice.name": choice?.name ?? "", "choice.fax": choice.map { FaxNumber.pretty($0.fax) } ?? "",
            "choice.phone": choice?.phone ?? "",
        ]
        for key in vision.keys where FormVariables.named.contains(key) && !FormVariables.surgery.contains(key) { v[key] = vision[key] }
        // A consent form names the operation only: no risks and benefits, and nothing that is merely being considered.
        let right = SurgeryPlan.procedure(vision["surgeryOD"] ?? "", eye: "right eye") ?? ""
        let left = SurgeryPlan.procedure(vision["surgeryOS"] ?? "", eye: "left eye") ?? ""
        v["procedureOD"] = right
        v["procedureOS"] = left
        v["procedure"] = [right, left].filter { !$0.isEmpty }.joined(separator: "; ")
        return v
    }

    /// The variable a form field most likely wants, from the field's own name; nil when unsure.
    /// It is only a starting point: each field's choice is shown, and can be changed, in Settings.
    public static func guess(field: String) -> String? {
        let k = nameKey(field)
        func has(_ parts: String...) -> Bool { parts.contains { k.contains($0) } }
        let right = k.contains("right") || k.hasSuffix("od") || k.hasPrefix("od")
        let left = k.contains("left") || k.hasSuffix("os") || k.hasPrefix("os")
        if has("pinhole") {
            return right ? "pinholeOD" : left ? "pinholeOS" : nil
        }
        if has("procedure", "consent", "operation") && !has("date", "time", "phone", "sign", "witness", "name") {
            return right ? "procedureOD" : left ? "procedureOS" : "procedure"
        }
        if k.hasPrefix("iop") || has("pressure", "tonometry") {
            return right ? "iopOD" : left ? "iopOS" : nil
        }
        if has("vision", "acuity") || k.hasPrefix("va") {
            return right ? "visionOD" : left ? "visionOS" : nil
        }
        // Somebody else's details: only the doctor's name and the practice are known.
        if has("physician", "doctor", "provider", "prescriber", "surgeon") {
            return k.contains("name") ? "doctor.name" : nil
        }
        if has("employer", "guardian", "signature", "facility", "pharmacy", "spouse", "emergency") { return nil }
        if has("dob", "birth") { return "patient.dob" }
        if has("firstname", "fname", "givenname") { return "patient.first" }
        if has("lastname", "lname", "surname") { return "patient.last" }
        if has("middle") { return "patient.middle" }
        if has("email") { return "patient.email" }
        if has("cell", "mobile") { return "patient.cellPhone" }
        if has("homephone") { return "patient.homePhone" }
        if has("phone", "telephone") { return "patient.phone" }
        if has("citystatezip", "citystzip") { return "patient.cityStateZip" }
        if has("zip", "postal") { return "patient.zip" }
        if has("city") { return "patient.city" }
        if k == "state" || k == "st" || k.hasSuffix("state") { return "patient.state" }
        if has("address", "street") { return "patient.address" }
        if has("sex", "gender") { return "patient.sex" }
        if k == "age" || k == "patientage" { return "patient.age" }
        if has("memberid", "membernumber", "policy", "subscriberid", "insuranceid") { return "insurance.memberID" }
        if has("group") { return "insurance.group" }
        if has("insurance", "payer", "healthplan") { return "insurance.name" }
        if has("dateofservice", "visitdate", "examdate", "dateofexam", "dateseen") || k == "dos" { return "visit.date" }
        if k == "date" || has("todaysdate", "datesigned", "dateofrequest") { return "today" }
        if k == "name" || has("patientname", "fullname", "nameofpatient") || k == "patient" { return "patient.fullName" }
        return nil
    }

    /// The note's vision fields, found by the names set in Settings. `names` is variable -> the field's name
    /// in the DrChrono note; case, spaces and punctuation are ignored.
    public static func vision(note: [(name: String, value: String)], names: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for key in named {
            let wanted = nameKey(names[key] ?? key)
            guard !wanted.isEmpty else { continue }
            if let hit = note.first(where: { nameKey($0.name) == wanted && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }) {
                out[key] = hit.value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return out
    }

    /// The vision values written out in the note's own text, for when they are not kept in fields of
    /// their own: "VA OD 20/40 PH 20/30 OS 20/25", "visionOD: 20/40", "Pinhole OS NI". The first value
    /// found for each variable wins. `names` is the same variable -> name list as above.
    public static func vision(text: String, names: [String: String] = [:]) -> [String: String] {
        // kind: 0 vision, 1 pinhole, 2 eye pressure
        var joined: [String: (kind: Int, right: Bool)] = [
            "visionod": (0, true), "visionos": (0, false), "pinholeod": (1, true), "pinholeos": (1, false),
            "vaod": (0, true), "vaos": (0, false), "phod": (1, true), "phos": (1, false),
            "iopod": (2, true), "iopos": (2, false), "taod": (2, true), "taos": (2, false),
        ]
        for key in measured {
            let n = nameKey(names[key] ?? key)
            if n.count >= 4 { joined[n] = (key.hasPrefix("pinhole") ? 1 : key.hasPrefix("iop") ? 2 : 0, key.hasSuffix("OD")) }
        }
        let pressureWords: Set<String> = ["iop", "iops", "ta", "tapp", "tappl", "tonometry", "pressure", "pressures", "tonopen", "applanation"]
        let visionWords: Set<String> = ["va", "vision", "acuity", "vasc", "vacc", "dva", "bcva", "ucva", "visionsc", "visioncc"]
        let pinholeWords: Set<String> = ["ph", "pinhole", "pinholes"]
        let quiet: Set<String> = ["eye", "sc", "cc", "the", "distance", "dist", "visual", "with", "without", "correction",
                                  "uncorrected", "corrected", "is", "of", "at"]
        let loose = CharacterSet(charactersIn: ",;:|()[]=\u{00A0}").union(.whitespacesAndNewlines)
        let tokens = text.components(separatedBy: loose)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-")) }.filter { !$0.isEmpty }

        var out: [String: String] = [:]
        var right: Bool? = nil          // which eye the next value belongs to
        var pinhole = false             // ... and whether it is a pinhole value
        var leading = false             // "Pinhole: OD .. OS .." - pinhole stays on for both eyes
        var seen = false                // a vision or pinhole word came first, so a value here is an acuity
        var gotVision = false           // the eye in hand already has its vision ("OD 20/40 PH 20/30")
        var pressure = false            // "IOP OD 15 OS 16" - the numbers that follow are eye pressures
        var noise = 0
        func reset() { right = nil; pinhole = false; leading = false; seen = false; gotVision = false; pressure = false; noise = 0 }

        var i = 0
        while i < tokens.count {
            let raw = tokens[i]
            let word = raw.lowercased().filter { $0.isLetter }
            let plain = raw.lowercased() == word          // letters only
            i += 1
            if plain, let j = joined[word] {
                right = j.right; pinhole = j.kind == 1; pressure = j.kind == 2
                leading = false; seen = true; gotVision = false; noise = 0
            } else if plain, pressureWords.contains(word) {
                pressure = true; pinhole = false; leading = false; right = nil; noise = 0
            } else if plain, visionWords.contains(word) {
                pinhole = false; pressure = false; leading = false; seen = true; noise = 0
            } else if plain, pinholeWords.contains(word) {
                leading = !(right != nil && gotVision)
                pinhole = true; pressure = false; seen = true; noise = 0
            } else if pressure, let r = right, let value = pressureValue(raw) {
                let key = r ? "iopOD" : "iopOS"
                if out[key] == nil { out[key] = value }
                right = nil; noise = 0
            } else if plain, ["od", "right"].contains(word) || ["os", "left"].contains(word) {
                right = ["od", "right"].contains(word)
                if !leading { pinhole = false }
                gotVision = false; noise = 0
            } else if plain, word == "ou" || word == "both" {
                right = nil; noise = 0
            } else if var value = acuity(raw) {
                if ["CF", "HM"].contains(value), i < tokens.count, tokens[i].first.map({ $0.isNumber || $0 == "@" }) == true {
                    value += " " + tokens[i]; i += 1
                }
                if seen, let r = right {
                    let key = (pinhole ? "pinhole" : "vision") + (r ? "OD" : "OS")
                    if out[key] == nil { out[key] = value }
                    if !pinhole { gotVision = true }
                }
                noise = 0
            } else if !(plain && quiet.contains(word)) {
                noise += 1
                if noise > 4 { reset() }
            }
        }
        return out
    }

    /// "15", "15.5", "15mmHg" -> the number as written; nil for anything that is not a believable eye pressure.
    static func pressureValue(_ token: String) -> String? {
        var t = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
        if t.lowercased().hasSuffix("mmhg") { t = String(t.dropLast(4)) }
        guard !t.isEmpty, t.count <= 4, t.allSatisfy({ $0.isNumber || $0 == "." }), let n = Double(t), n >= 1, n <= 80 else { return nil }
        return t
    }

    /// "20/40", "20/25-2", "CF", "HM", "LP", "NLP", "NI" (no improvement) - or nil for anything else.
    static func acuity(_ token: String) -> String? {
        let t = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
        if ["CF", "HM", "LP", "NLP", "NI"].contains(t) { return t }
        let parts = t.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "20" else { return nil }
        let digits = parts[1].prefix { $0.isNumber }
        guard (2...3).contains(digits.count) else { return nil }
        let rest = parts[1].dropFirst(digits.count)
        guard rest.count <= 2, rest.allSatisfy({ "+-".contains($0) || $0.isNumber }) else { return nil }
        return t
    }
}

/// A PDF kept in Settings: a form to fill, or a handout.
public struct TemplateFile: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    /// What it is called in a list. For a form with a picker, the surgery center or insurer it belongs to
    /// (empty = used for every choice that has no form of its own).
    public var label = ""
    /// The file's name inside the app's Templates folder.
    public var file = ""
    /// Form field name -> variable key. A field that is not listed is left empty.
    public var mapping: [String: String] = [:]
    /// The entry of the picker's list (a surgery center, an insurer) this form belongs to; nil = every
    /// entry that has no forms of its own.
    public var choiceID: UUID?
    /// A form the physician works on later (kept fillable when saved), rather than one for the patient.
    /// Each surgery center can have both; they are filled and shown as two separate PDFs.
    public var forPhysician = false

    public init(label: String, file: String, mapping: [String: String] = [:], choiceID: UUID? = nil, forPhysician: Bool = false) {
        self.label = label; self.file = file; self.mapping = mapping; self.choiceID = choiceID
        self.forPhysician = forPhysician
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        file = try c.decodeIfPresent(String.self, forKey: .file) ?? ""
        mapping = try c.decodeIfPresent([String: String].self, forKey: .mapping) ?? [:]
        choiceID = try c.decodeIfPresent(UUID.self, forKey: .choiceID)
        forPhysician = try c.decodeIfPresent(Bool.self, forKey: .forPhysician) ?? false
    }

    /// What to put in each field of this form.
    public func fieldValues(_ variables: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (field, key) in mapping { if let v = variables[key], !v.isEmpty { out[field] = v } }
        return out
    }
}

// MARK: - Settings

public struct DocSettings: Codable, Equatable, Sendable {
    /// Printed under "Sincerely,".
    public var signerName = "Nadeem N. Vaidya, M.D."
    /// Image files in the Templates folder; empty = the letterhead is typed text and there is no signature image.
    public var letterheadFile = ""
    public var signatureFile = ""
    /// PDF forms for each kind of document, by the kind's id.
    public var templates: [String: [TemplateFile]] = [:]
    /// The picker's list for each kind that has one (surgery centers, insurance companies).
    public var choices: [String: [FormChoice]] = [:]
    /// Where each kind of form is sent when it has no picker: one place, by fax or by email.
    public var destinations: [String: FormChoice] = [:]
    public var handouts: [TemplateFile] = []
    /// Kinds added in Settings: PDF forms with the patient's details filled in.
    public var customTypes: [DocumentType] = []
    /// Variable -> the name of the field in the DrChrono note that holds it.
    public var visionFields: [String: String] = ["visionOD": "visionOD", "visionOS": "visionOS",
                                                 "pinholeOD": "pinholeOD", "pinholeOS": "pinholeOS"]
    /// {patient}, {date}, {return} and {practice} are filled in.
    public var workExcuse = "{patient} was seen at {practice} on {date}. Please excuse them from work. They may return to work on {return}."
    public var referralClosing = "Please call the office of your choice to schedule an appointment."
    public var referralRequest = "Please contact the patient to set up an appointment."
    /// An email to a patient. Never put patient details in either.
    public var emailSubject = "From Retina Orange County"
    public var emailBody = "Please see the attached document from our office."
    /// What the Images button looks for among the documents filed in the chart on the day of the visit,
    /// separated by commas. Each is matched by its words, in any order: "OCT Mac" finds "Macula OCT OU".
    public var imageTerms = "OCT Mac, OCT RNFL"

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = DocSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signerName = try c.decodeIfPresent(String.self, forKey: .signerName) ?? d.signerName
        letterheadFile = try c.decodeIfPresent(String.self, forKey: .letterheadFile) ?? ""
        signatureFile = try c.decodeIfPresent(String.self, forKey: .signatureFile) ?? ""
        templates = try c.decodeIfPresent([String: [TemplateFile]].self, forKey: .templates) ?? [:]
        choices = try c.decodeIfPresent([String: [FormChoice]].self, forKey: .choices) ?? [:]
        destinations = try c.decodeIfPresent([String: FormChoice].self, forKey: .destinations) ?? [:]
        handouts = try c.decodeIfPresent([TemplateFile].self, forKey: .handouts) ?? []
        customTypes = try c.decodeIfPresent([DocumentType].self, forKey: .customTypes) ?? []
        visionFields = try c.decodeIfPresent([String: String].self, forKey: .visionFields) ?? d.visionFields
        workExcuse = try c.decodeIfPresent(String.self, forKey: .workExcuse) ?? d.workExcuse
        referralClosing = try c.decodeIfPresent(String.self, forKey: .referralClosing) ?? d.referralClosing
        referralRequest = try c.decodeIfPresent(String.self, forKey: .referralRequest) ?? d.referralRequest
        emailSubject = try c.decodeIfPresent(String.self, forKey: .emailSubject) ?? d.emailSubject
        emailBody = try c.decodeIfPresent(String.self, forKey: .emailBody) ?? d.emailBody
        imageTerms = try c.decodeIfPresent(String.self, forKey: .imageTerms) ?? d.imageTerms
    }

    private static func stored(_ file: String) -> URL? {
        // Only a plain file name inside the Templates folder is ever opened.
        guard !file.isEmpty, !file.contains("/"), !file.contains("..") else { return nil }
        return AppPaths.templates.appendingPathComponent(file)
    }
    /// The uploaded letterhead and signature images, when there are any.
    public var letterheadURL: URL? { DocSettings.stored(letterheadFile) }
    public var signatureURL: URL? { DocSettings.stored(signatureFile) }

    /// Every button, built-in ones first.
    public var types: [DocumentType] {
        let taken = Set(DocumentCatalog.builtIn.map { $0.id })
        return DocumentCatalog.builtIn + customTypes.filter { !taken.contains($0.id) && !$0.title.isEmpty }
    }

    /// The entry of a kind's picker list a form belongs to: the one it was added under, or (for a form
    /// added before forms were grouped) the one whose name it was labelled with. nil = no entry.
    public func owner(of form: TemplateFile, type: String) -> FormChoice? {
        let list = choices[type] ?? []
        if let id = form.choiceID { return list.first { $0.id == id } }
        let label = nameKey(form.label)
        return label.isEmpty ? nil : list.first { !$0.name.isEmpty && nameKey($0.name) == label }
    }

    /// The forms to fill for a kind, in order. With a picked choice (a surgery center, an insurer): every
    /// form that belongs to it; when it has none of its own, the forms that belong to no choice. Without a
    /// picker: the forms that belong to no choice.
    public func forms(for type: String, choice: FormChoice?) -> [TemplateFile] {
        let list = templates[type] ?? []
        let general = list.filter { owner(of: $0, type: type) == nil && $0.choiceID == nil }
        guard let c = choice else { return general }
        let own = list.filter { owner(of: $0, type: type)?.id == c.id }
        return own.isEmpty ? general : own
    }

    /// The patient's forms or the physician's forms of `forms(for:choice:)`.
    public func forms(for type: String, choice: FormChoice?, physician: Bool) -> [TemplateFile] {
        forms(for: type, choice: choice).filter { $0.forPhysician == physician }
    }

    /// Whether a choice (a surgery center) has forms of both kinds, so the person is asked which to see.
    public func hasBothKinds(for type: String, choice: FormChoice?) -> Bool {
        let all = forms(for: type, choice: choice)
        return all.contains { $0.forPhysician } && all.contains { !$0.forPhysician }
    }

    /// The first of `forms(for:choice:)`.
    public func template(for type: String, choice: FormChoice?) -> TemplateFile? {
        forms(for: type, choice: choice).first ?? (templates[type] ?? []).first
    }

    public static func load(from url: URL) -> DocSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(DocSettings.self, from: data) else { return DocSettings() }
        return s
    }

    public func save(to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) { try? data.write(to: url, options: .atomic) }
    }
}

extension AppPaths {
    public static var documents: URL { support.appendingPathComponent("documents.json") }
    public static var directory: URL { support.appendingPathComponent("referral_directory.json") }
    /// The uploaded forms, handouts, letterhead and signature.
    public static var templates: URL {
        let dir = support.appendingPathComponent("Templates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

// MARK: - The doctors a patient can be referred to

public struct DirectoryDoctor: Codable, Identifiable, Equatable, Sendable {
    public var contact = Contact()
    public var city = ""
    public var zip = ""
    /// The medical groups this doctor belongs to ("Hoag Medical Group").
    public var groups: [String] = []
    public var id: UUID { contact.id }

    public init(contact: Contact, city: String = "", zip: String = "", groups: [String] = []) {
        self.contact = contact; self.city = city; self.zip = zip; self.groups = groups
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contact = try c.decodeIfPresent(Contact.self, forKey: .contact) ?? Contact()
        city = try c.decodeIfPresent(String.self, forKey: .city) ?? ""
        zip = try c.decodeIfPresent(String.self, forKey: .zip) ?? ""
        groups = try c.decodeIfPresent([String].self, forKey: .groups) ?? []
    }

    /// Name, specialty and place, for searching.
    var haystack: String { nameKey([contact.name, contact.specialty, contact.address, city, zip].joined(separator: " ")) }

    /// The lines printed for this doctor in a letter.
    public var block: [String] {
        var lines = [LetterWriter.titled(contact.name)]
        if !contact.specialty.isEmpty { lines.append(contact.specialty) }
        var place = contact.address
        let cityZip = [city, zip].filter { !$0.isEmpty && !nameKey(contact.address).contains(nameKey($0)) }.joined(separator: " ")
        if !cityZip.isEmpty { place = [place, cityZip].filter { !$0.isEmpty }.joined(separator: ", ") }
        if !place.isEmpty { lines.append(place) }
        if !contact.phone.isEmpty { lines.append("Phone: \(FaxNumber.pretty(contact.phone))") }
        if !contact.fax.isEmpty { lines.append("Fax: \(FaxNumber.pretty(contact.fax))") }
        return lines
    }
}

public enum ReferralDirectory {
    public static func load(from url: URL) -> [DirectoryDoctor] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([DirectoryDoctor].self, from: data)) ?? []
    }

    public static func save(_ doctors: [DirectoryDoctor], to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(doctors) { try? data.write(to: url, options: .atomic) }
    }

    /// The imported doctors plus the address book, one entry per doctor. An address-book contact that is
    /// also in the imported list takes the list's groups and place.
    public static func pool(imported: [DirectoryDoctor], book: [Contact]) -> [DirectoryDoctor] {
        var out = imported.filter { !$0.contact.name.isEmpty }
        for c in book where !c.name.isEmpty && !out.contains(where: { $0.contact.isSame(as: c) }) {
            out.append(DirectoryDoctor(contact: c))
        }
        return out.sorted { nameKey($0.contact.last + $0.contact.name) < nameKey($1.contact.last + $1.contact.name) }
    }

    public static func groups(in pool: [DirectoryDoctor]) -> [String] {
        Array(Set(pool.flatMap { $0.groups })).sorted()
    }

    /// Doctors whose name, specialty or place holds every word typed, in any of the ticked groups
    /// (no group ticked = everyone).
    public static func search(_ pool: [DirectoryDoctor], text: String, groups: Set<String>) -> [DirectoryDoctor] {
        let words = text.split(separator: " ").map { nameKey(String($0)) }.filter { !$0.isEmpty }
        return pool.filter { d in
            if !groups.isEmpty && groups.isDisjoint(with: d.groups) { return false }
            let hay = d.haystack
            return words.allSatisfy { hay.contains($0) }
        }
    }

    /// Up to `count` other doctors of the primary's specialty, picked at random, those in the patient's
    /// own city or ZIP first. None when the primary has no specialty on record.
    public static func alternates<G: RandomNumberGenerator>(primary: DirectoryDoctor, pool: [DirectoryDoctor],
                                                           patientCity: String, patientZip: String,
                                                           count: Int = 2, using rng: inout G) -> [DirectoryDoctor] {
        let specialty = nameKey(primary.contact.specialty)
        guard !specialty.isEmpty, count > 0 else { return [] }
        let same = pool.filter { nameKey($0.contact.specialty) == specialty && $0.id != primary.id
            && !$0.contact.isSame(as: primary.contact) }
        let city = nameKey(patientCity)
        let zip = String(patientZip.filter { $0.isNumber }.prefix(5))
        func near(_ d: DirectoryDoctor) -> Bool {
            if !zip.isEmpty && (d.zip.hasPrefix(zip) || d.contact.address.contains(zip)) { return true }
            if !city.isEmpty && (nameKey(d.city) == city || nameKey(d.contact.address).contains(city)) { return true }
            return false
        }
        let close = same.filter(near).shuffled(using: &rng)
        let far = same.filter { !near($0) }.shuffled(using: &rng)
        return Array((close + far).prefix(count))
    }

    // MARK: Reading a list of doctors from a spreadsheet saved as CSV

    /// Splits CSV text into rows of cells. Quoted cells may hold commas, line breaks and doubled quotes.
    public static func csvRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var cell = ""
        var quoted = false
        var chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if quoted {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" { cell.append("\""); i += 1 } else { quoted = false }
                } else { cell.append(ch) }
            } else if ch == "\"" {
                quoted = true
            } else if ch == "," || ch == "\t" {
                row.append(cell); cell = ""
            } else if ch == "\n" {
                row.append(cell); cell = ""
                rows.append(row); row = []
            } else {
                cell.append(ch)
            }
            i += 1
        }
        if !cell.isEmpty || !row.isEmpty { row.append(cell); rows.append(row) }
        return rows.filter { $0.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    /// Doctors from a CSV whose first row names the columns. Columns are found by their headings (name or
    /// first/last, specialty, group or affiliation, phone, fax, address, city, state, zip, npi) in any order.
    /// `group` is given to every row that names no group of its own.
    public static func parse(csv: String, group: String = "") -> [DirectoryDoctor] {
        let rows = csvRows(csv)
        guard let head = rows.first, rows.count > 1 else { return [] }
        let keys = head.map { nameKey($0) }
        func column(_ names: [String], not: [String] = []) -> Int? {
            keys.firstIndex { k in names.contains { k.contains($0) } && !not.contains { k.contains($0) } }
        }
        let firstCol = column(["firstname", "first"]), lastCol = column(["lastname", "last", "surname"])
        let nameCol = column(["physician", "provider", "doctor", "name"], not: ["first", "last", "group", "practice"])
        let specCol = column(["specialty", "speciality"]), groupCol = column(["group", "affiliat", "network", "ipa"])
        let phoneCol = column(["phone", "tel"]), faxCol = column(["fax"])
        let addrCol = column(["address", "street"]), cityCol = column(["city"]), stateCol = column(["state"])
        let zipCol = column(["zip", "postal"]), npiCol = column(["npi"]), credCol = column(["credential", "degree", "title", "suffix"])

        var out: [DirectoryDoctor] = []
        for r in rows.dropFirst() {
            func cell(_ i: Int?) -> String {
                guard let i = i, i < r.count else { return "" }
                return r[i].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var c = Contact()
            c.first = cell(firstCol); c.last = cell(lastCol)
            c.name = cell(nameCol)
            if c.name.isEmpty { c.name = [c.first, c.last].filter { !$0.isEmpty }.joined(separator: " ") }
            let cred = cell(credCol)
            if !cred.isEmpty && !nameKey(c.name).hasSuffix(nameKey(cred)) { c.name += ", " + cred; c.suffix = cred }
            guard !c.name.isEmpty else { continue }
            c.specialty = cell(specCol); c.phone = cell(phoneCol); c.fax = cell(faxCol); c.npi = cell(npiCol)
            let city = cell(cityCol), zip = cell(zipCol)
            let cityState = [city, cell(stateCol)].filter { !$0.isEmpty }.joined(separator: ", ")
            c.address = [cell(addrCol), [cityState, zip].filter { !$0.isEmpty }.joined(separator: " ")]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            let named = canonicalGroup(cell(groupCol))
            let fallback = canonicalGroup(group)
            out.append(DirectoryDoctor(contact: c, city: city, zip: zip,
                                       groups: [named.isEmpty ? fallback : named].filter { !$0.isEmpty }))
        }
        return out
    }

    /// One spelling for each group, however the spreadsheet words it.
    public static func canonicalGroup(_ s: String) -> String {
        let k = nameKey(s)
        if k.isEmpty { return "" }
        if k.contains("hoag") { return "Hoag Medical Group" }
        if k.contains("mission") { return "Mission Heritage" }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Adds a freshly read list to the saved one. A doctor already there gains the new groups, and any
    /// detail the saved entry lacks.
    public static func merge(_ saved: [DirectoryDoctor], adding new: [DirectoryDoctor]) -> [DirectoryDoctor] {
        var out = saved
        for n in new {
            if let i = out.firstIndex(where: { $0.contact.isSame(as: n.contact) }) {
                for g in n.groups where !out[i].groups.contains(g) { out[i].groups.append(g) }
                if out[i].contact.specialty.isEmpty { out[i].contact.specialty = n.contact.specialty }
                if out[i].contact.phone.isEmpty { out[i].contact.phone = n.contact.phone }
                if out[i].contact.fax.isEmpty { out[i].contact.fax = n.contact.fax }
                if out[i].contact.address.isEmpty { out[i].contact.address = n.contact.address }
                if out[i].city.isEmpty { out[i].city = n.city }
                if out[i].zip.isEmpty { out[i].zip = n.zip }
            } else {
                out.append(n)
            }
        }
        return out
    }
}

// MARK: - Short letters

/// A short letter on the practice's letterhead. The app lays it out as one PDF page.
public struct PlainLetter: Equatable, Sendable {
    public var practiceName = ""
    public var practiceLines: [String] = []
    public var date = ""
    /// Each line is one line on the page; an empty string is a blank line.
    public var body: [String] = []
    public var signOff = "Sincerely,"
    public var signer = ""
    public var footer = ""
    public init() {}
}

public enum ShortLetters {
    private static func start(_ s: LetterSettings, today: Date) -> PlainLetter {
        var l = PlainLetter()
        l.practiceName = s.practiceName
        l.practiceLines = s.practiceLines.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        l.date = Days.long(Days.iso(today))
        l.signOff = s.signOff.isEmpty ? "Sincerely," : s.signOff
        return l
    }

    /// The day after a YYYY-MM-DD day, written out; empty when the day is unreadable.
    public static func dayAfter(_ iso: String) -> String {
        let parts = iso.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return "" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? cal.timeZone
        guard let day = cal.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let next = cal.date(byAdding: .day, value: 1, to: day) else { return "" }
        let c = cal.dateComponents([.year, .month, .day], from: next)
        return Days.long(String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0))
    }

    public static func workExcuse(patientName: String, visitDay: String, letter: LetterSettings,
                                  docs: DocSettings, today: Date) -> PlainLetter {
        var l = start(letter, today: today)
        let text = docs.workExcuse
            .replacingOccurrences(of: "{patient}", with: patientName)
            .replacingOccurrences(of: "{practice}", with: letter.practiceName)
            .replacingOccurrences(of: "{date}", with: Days.long(visitDay))
            .replacingOccurrences(of: "{return}", with: dayAfter(visitDay))
        l.body = ["To whom it may concern:", "", text]
        l.signer = docs.signerName
        return l
    }

    /// The page added behind a faxed letter's copy in the chart: when it was faxed, and to whom.
    public static func faxRecord(recipients: [(name: String, fax: String)], at: Date,
                                 timeZone: TimeZone = .current) -> PlainLetter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "MMMM d, yyyy 'at' h:mm a"
        var l = PlainLetter()
        l.date = "Fax record"
        l.signOff = ""
        l.body = ["The letter before this page was faxed on \(f.string(from: at)) to:", ""]
        l.body += recipients.map { "\u{2022} \($0.name.isEmpty ? "Recipient" : $0.name), fax \(FaxNumber.pretty($0.fax))" }
        l.body += ["", "Sent through Nextiva from RetinaOC Assistant. Nextiva reports by email whether each fax went through."]
        if recipients.count > 1 {
            l.body += ["", "Each recipient's copy carried that recipient's own name and address; the copy kept here is the first one's."]
        }
        return l
    }

    /// The letter handed to the patient: who they are referred to, and two others they may see.
    public static func referralForPatient(patient: PatientDemographics, primary: DirectoryDoctor,
                                          alternates: [DirectoryDoctor], letter: LetterSettings,
                                          docs: DocSettings, today: Date) -> PlainLetter {
        var l = start(letter, today: today)
        var body = ["Dear \(patient.fullName),", "", "You are being referred to:", ""]
        body += primary.block
        if !alternates.isEmpty {
            body += ["", "You may also see:"]
            for a in alternates { body += [""] + a.block }
        }
        if !docs.referralClosing.isEmpty { body += ["", docs.referralClosing] }
        l.body = body
        l.signer = docs.signerName
        return l
    }

    /// The fax to the doctor the patient is referred to. The other choices are not named in it.
    public static func referralFax(patient p: PatientDemographics, primary: DirectoryDoctor, reason: String,
                                   letter: LetterSettings, docs: DocSettings, today: Date) -> PlainLetter {
        var l = start(letter, today: today)
        var body = ["To: \(LetterWriter.titled(primary.contact.name))"]
        if !primary.contact.fax.isEmpty { body.append("Fax: \(FaxNumber.pretty(primary.contact.fax))") }
        body += ["", "We are referring the following patient to your office:", ""]
        body.append("Name: \(p.fullName)")
        if !p.dob.isEmpty { body.append("Date of birth: \(Days.short(p.dob))") }
        if !p.sexWord.isEmpty { body.append("Sex: \(p.sexWord)") }
        if !p.fullAddress.isEmpty { body.append("Address: \(p.fullAddress)") }
        if !p.cellPhone.isEmpty { body.append("Cell phone: \(p.cellPhone)") }
        if !p.homePhone.isEmpty { body.append("Home phone: \(p.homePhone)") }
        if !p.email.isEmpty { body.append("Email: \(p.email)") }
        if !p.insurer.isEmpty {
            body.append("Insurance: \(p.insurer)" + (p.memberID.isEmpty ? "" : ", member ID \(p.memberID)"))
        }
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !why.isEmpty { body += ["", "Reason for referral: \(why)"] }
        if !docs.referralRequest.isEmpty { body += ["", docs.referralRequest] }
        l.body = body
        l.signer = docs.signerName
        l.footer = letter.footer
        return l
    }
}

// MARK: - An email with attachments

public enum Outbound {
    private static func header(_ s: String) -> String {
        let oneLine = s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        if oneLine.allSatisfy({ $0.isASCII }) { return oneLine }
        return "=?UTF-8?B?\(Data(oneLine.utf8).base64EncodedString())?="
    }

    /// A plain email address (one @, a dotted domain, no spaces), trimmed; nil when it is not one.
    public static func emailAddress(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = t.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix("."),
              !t.contains(where: { $0.isWhitespace || $0 == "," || $0 == ";" || $0 == "<" || $0 == ">" }) else { return nil }
        return t
    }

    /// An email with a short text and PDFs attached. Attachment names must be plain (see DocumentType.fileName).
    public static func mime(from: String, to: String, subject: String, body: String,
                            attachments: [(name: String, pdf: Data)], boundary: String) -> Data {
        var head = ""
        head += "From: \(header(from))\r\n"
        head += "To: \(header(to))\r\n"
        head += "Subject: \(header(subject))\r\n"
        head += "MIME-Version: 1.0\r\n"
        head += "Content-Type: multipart/mixed; boundary=\"\(boundary)\"\r\n\r\n"
        head += "--\(boundary)\r\n"
        head += "Content-Type: text/plain; charset=\"UTF-8\"\r\n"
        head += "Content-Transfer-Encoding: base64\r\n\r\n"
        let text = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        var out = Data(head.utf8)
        let options: Data.Base64EncodingOptions = [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]
        out.append(Data(Data(text.utf8).base64EncodedString(options: options).utf8))
        for a in attachments {
            var part = "\r\n--\(boundary)\r\n"
            part += "Content-Type: application/pdf; name=\"\(a.name)\"\r\n"
            part += "Content-Disposition: attachment; filename=\"\(a.name)\"\r\n"
            part += "Content-Transfer-Encoding: base64\r\n\r\n"
            out.append(Data(part.utf8))
            out.append(Data(a.pdf.base64EncodedString(options: options).utf8))
        }
        out.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return out
    }
}

// MARK: - Scans kept in the chart

/// A document in the patient's DrChrono chart.
public struct ChartDocument: Identifiable, Equatable, Sendable {
    public var id: Int
    public var description: String
    /// YYYY-MM-DD, the date the document is filed under.
    public var date: String
    /// DrChrono's own short-lived download address for the file.
    public var url: URL?

    public init(id: Int, description: String, date: String, url: URL?) {
        self.id = id; self.description = description; self.date = date; self.url = url
    }

    public init?(_ d: [String: Any]) {
        guard let id = J.int(d["id"]), !J.bool(d["archived"]) else { return nil }
        let link = URL(string: J.str(d["document"]))
        self.init(id: id, description: J.str(d["description"]).trimmingCharacters(in: .whitespacesAndNewlines),
                  date: String(J.str(d["date"]).prefix(10)), url: link?.scheme == "https" ? link : nil)
    }
}

public enum ChartImages {
    private static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// "OCT Mac, OCT RNFL" -> ["OCT Mac", "OCT RNFL"]
    public static func terms(_ list: String) -> [String] {
        list.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !words($0).isEmpty }
    }

    /// true when every word of one of the terms starts a word of the description, in any order:
    /// "OCT Mac" matches "OCT Macula OU" and "Mac OCT", but not "Octopus visual field".
    public static func matches(_ description: String, terms: [String]) -> Bool {
        let have = words(description)
        return terms.contains { term in
            let want = words(term)
            return !want.isEmpty && want.allSatisfy { w in have.contains { $0 == w || ($0.hasPrefix(w) && w.count >= 3) } }
        }
    }

    /// The day's documents that match, in the order DrChrono lists them.
    public static func pick(_ all: [ChartDocument], day: String, terms: String) -> [ChartDocument] {
        let wanted = self.terms(terms)
        return all.filter { $0.date == day && $0.url != nil && matches($0.description, terms: wanted) }
    }
}

extension DrChrono {
    /// The documents filed in a patient's chart on or after a day (asked for from the day before, since
    /// DrChrono filters by when a document was last changed, in its own clock).
    public func documents(patient: Int, since day: String) async throws -> [ChartDocument] {
        let from = Days.date(day).map { Days.iso($0.addingTimeInterval(-86_400)) } ?? day
        return try await getAll("/api/documents", query: [("patient", String(patient)), ("since", from), ("page_size", "100")])
            .compactMap { ChartDocument($0) }
    }
}

// MARK: - The operation named on a surgery center's forms

/// Turns a "Surgery OD" or "Surgery OS" entry of the note's plan into what a consent form should read.
public enum SurgeryPlan {
    /// Wording that means nothing is booked: the whole entry is ignored.
    static let notPlanned = ["to consider", "recommend observation", "recommends observation", "recommended observation"]
    /// Where the talk of risks and benefits starts; everything from there on is left out.
    static let talk = ["risk", "benefit", "alternativ", "r/b/a", "rba", "discuss", "consent", "complication",
                       "including but not limited", "understand", "explain", "informed", "agree", "wishes to",
                       "would like to", "question", "counsel", "aware", "verbaliz", "elects", "elected"]

    private static func squeeze(_ s: String) -> String {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }).joined(separator: " ")
    }

    /// "Recommend PPV, membrane peel, gas OD. Risks and benefits discussed including ..." with eye "right eye"
    /// -> "PPV, membrane peel, gas right eye". nil when the entry is empty, only being considered, or to
    /// be observed, or when nothing is left once the talk of risks is taken away.
    public static func procedure(_ entry: String, eye: String) -> String? {
        let text = entry.replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if notPlanned.contains(where: { lower.contains($0) }) { return nil }

        // Cut where the risks and benefits start. "rba" and the like must stand as words of their own.
        var cut = lower.endIndex
        for marker in talk {
            var from = lower.startIndex
            while let r = lower.range(of: marker, range: from..<lower.endIndex) {
                let startsWord = r.lowerBound == lower.startIndex || !lower[lower.index(before: r.lowerBound)].isLetter
                if startsWord {
                    if r.lowerBound < cut { cut = r.lowerBound }
                    break
                }
                from = r.upperBound
            }
        }
        var kept = String(text[..<String.Index(cut, within: text)!])
        if cut != lower.endIndex {
            // Drop the start of the sentence the talk began in ("... gas. I discussed the" -> "... gas.").
            if let end = kept.lastIndex(where: { $0 == "." || $0 == "\n" || $0 == ";" }) {
                let tail = kept[kept.index(after: end)...]
                if tail.trimmingCharacters(in: .whitespaces).isEmpty || tail.first == " " || kept[end] != "." {
                    kept = String(kept[..<end])
                }
            }
        }

        // One line per procedure becomes one list; opening words and a repeated eye are taken off.
        let opening = "^(i |we )?(would |will |do )?(recommend(ed|s|ing)?|plan(ned|ning)?( for| to)?|schedul(e|ed|ing)( for)?|proceed(ing)? with|book(ed)?( for)?|surgery|procedure)\\b[\\s:\\-]*"
        let eyeWords = "[\\s,\\-]*\\(?(in |of |to |on |for )?(the )?(right eye|left eye|both eyes|od|os|ou)\\)?$"
        var pieces: [String] = []
        for line in kept.components(separatedBy: "\n") {
            var piece = squeeze(line).trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-\u{2022}*"))
            var changed = true
            while changed {
                changed = false
                for pattern in [opening, eyeWords] {
                    if let r = piece.range(of: pattern, options: [.regularExpression, .caseInsensitive]), !r.isEmpty {
                        piece.removeSubrange(r)
                        piece = piece.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-"))
                        changed = true
                    }
                }
            }
            // Words left hanging where the sentence was cut.
            while let r = piece.range(of: "[\\s,]+(and|with|after|the|a|of|i|we|patient|pt)$", options: [.regularExpression, .caseInsensitive]) {
                piece.removeSubrange(r)
            }
            if piece.contains(where: { $0.isLetter }) { pieces.append(piece) }
        }
        guard !pieces.isEmpty else { return nil }
        return pieces.joined(separator: ", ") + " " + eye
    }
}
