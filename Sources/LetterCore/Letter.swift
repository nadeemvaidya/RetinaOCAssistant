import Foundation

// How a locked note becomes the words of a letter. No network, no UI: all of this is checked by SelfTest.

public func nameKey(_ s: String) -> String {
    s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        .filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }
}

// MARK: - Which note fields go in the letter

/// The practice's choice of note fields. A field is in the letter when it was ticked by hand, or when it
/// was never ticked or unticked and its name (or its template's name) contains one of the key words.
public struct FieldRules: Codable, Equatable, Sendable {
    public var include: [Int] = []
    public var exclude: [Int] = []
    public var keywords: [String] = ["plan"]
    /// Field IDs in the order they are written in a letter. A field not listed keeps the note's own order,
    /// after the listed ones.
    public var order: [Int] = []
    /// The same three choices by the field's name (template and field), so that a choice made on one
    /// patient's note holds on another's even when DrChrono numbers the field differently there.
    public var includeNames: [String] = []
    public var excludeNames: [String] = []
    public var orderNames: [String] = []

    public init() {}

    /// A field's name as the choices are remembered under.
    public static func key(template: String, name: String) -> String { nameKey(template) + "|" + nameKey(name) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        include = try c.decodeIfPresent([Int].self, forKey: .include) ?? []
        exclude = try c.decodeIfPresent([Int].self, forKey: .exclude) ?? []
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? ["plan"]
        order = try c.decodeIfPresent([Int].self, forKey: .order) ?? []
        includeNames = try c.decodeIfPresent([String].self, forKey: .includeNames) ?? []
        excludeNames = try c.decodeIfPresent([String].self, forKey: .excludeNames) ?? []
        orderNames = try c.decodeIfPresent([String].self, forKey: .orderNames) ?? []
    }

    /// The fields as they should be listed: those with a saved place first, in that order; the rest as they came.
    public func sorted(_ items: [NoteItem]) -> [NoteItem] {
        guard !order.isEmpty || !orderNames.isEmpty else { return items }
        // By name first (it holds across patients); a field known only by its number keeps that place.
        var byName: [String: Int] = [:]
        for (i, k) in orderNames.enumerated() where byName[k] == nil { byName[k] = i }
        var byID: [Int: Int] = [:]
        for (i, id) in order.enumerated() where byID[id] == nil { byID[id] = i }
        func place(_ item: NoteItem) -> Int {
            byName[FieldRules.key(template: item.template, name: item.name)] ?? (orderNames.isEmpty ? byID[item.id] : nil) ?? Int.max
        }
        return items.enumerated().sorted { a, b in
            let pa = place(a.element), pb = place(b.element)
            return pa != pb ? pa < pb : a.offset < b.offset
        }.map { $0.element }
    }

    /// Moves a field one place up or down among the fields that are in the letter (a field that is not in
    /// the letter moves past its neighbour), and remembers the new order. Returns the list in its new order.
    public mutating func move(_ fieldID: Int, up: Bool, in items: [NoteItem]) -> [NoteItem] {
        var list = items
        guard let i = list.firstIndex(where: { $0.id == fieldID }) else { return items }
        let wanted = list[i].included
        var j = up ? i - 1 : i + 1
        while wanted, j >= 0, j < list.count, !list[j].included { j += up ? -1 : 1 }
        guard j >= 0, j < list.count else { return items }
        let moved = list.remove(at: i)
        list.insert(moved, at: j)
        remember(list)
        return list
    }

    /// Puts a field just before another one (dragging it there), and remembers the new order.
    public mutating func move(_ fieldID: Int, before target: Int, in items: [NoteItem]) -> [NoteItem] {
        var list = items
        guard fieldID != target, let i = list.firstIndex(where: { $0.id == fieldID }) else { return items }
        let moved = list.remove(at: i)
        guard let j = list.firstIndex(where: { $0.id == target }) else { return items }
        list.insert(moved, at: j)
        remember(list)
        return list
    }

    private mutating func remember(_ list: [NoteItem]) {
        let ids = list.map { $0.id }
        order = ids + order.filter { !ids.contains($0) }
        let names = list.map { FieldRules.key(template: $0.template, name: $0.name) }
        orderNames = names + orderNames.filter { !names.contains($0) }
    }

    public func includes(fieldID: Int, fieldName: String, templateName: String) -> Bool {
        if include.contains(fieldID) { return true }
        if exclude.contains(fieldID) { return false }
        let key = FieldRules.key(template: templateName, name: fieldName)
        if includeNames.contains(key) { return true }
        if excludeNames.contains(key) { return false }
        let hay = nameKey(fieldName) + " " + nameKey(templateName)
        return keywords.map { nameKey($0) }.contains { !$0.isEmpty && hay.contains($0) }
    }

    public mutating func set(_ fieldID: Int, included: Bool, template: String = "", name: String = "") {
        include.removeAll { $0 == fieldID }
        exclude.removeAll { $0 == fieldID }
        if included { include.append(fieldID) } else { exclude.append(fieldID) }
        guard !nameKey(name).isEmpty else { return }
        let key = FieldRules.key(template: template, name: name)
        includeNames.removeAll { $0 == key }
        excludeNames.removeAll { $0 == key }
        if included { includeNames.append(key) } else { excludeNames.append(key) }
    }
}

/// One filled-in field of the note, ready to show and to put in the letter.
public struct NoteItem: Identifiable, Equatable, Sendable {
    public var id: Int                 // the field's ID
    public var template: String
    public var name: String
    /// The line as it would read in the letter.
    public var text: String
    public var included: Bool

    public init(id: Int, template: String, name: String, text: String, included: Bool) {
        self.id = id; self.template = template; self.name = name; self.text = text; self.included = included
    }
}

public enum NoteText {
    /// Note values can carry HTML from DrChrono's editor. This leaves plain text with line breaks.
    public static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        s = s.replacingOccurrences(of: "(?i)<\\s*br\\s*/?\\s*>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</\\s*(p|div|li|tr|h[1-6])\\s*>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<\\s*li[^>]*>", with: "- ", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>\\n]{1,200}>", with: "", options: .regularExpression)
        for (entity, plain) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
                                ("&#39;", "'"), ("&apos;", "'")] {
            s = s.replacingOccurrences(of: entity, with: plain)
        }
        let lines = s.components(separatedBy: "\n").map { line in
            line.replacingOccurrences(of: "[ \\t\u{00A0}]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        // No blank lines inside one field's text.
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The letter line for one value, or nil when there is nothing to say (unticked boxes, drawings, headers).
    public static func line(name: String, templateName: String, dataType: String, value: String) -> String? {
        let label = clean(name)
        switch dataType {
        case "Header", "Subheader", "SubHeader", "FreeDraw", "Photo":
            return nil
        case "Checkbox":
            return value.lowercased() == "true" && !label.isEmpty ? label : nil
        case "NullCheckbox":
            guard !label.isEmpty else { return nil }
            if value == "2" { return "\(label): Yes" }
            if value == "1" { return "\(label): No" }
            return nil
        default:
            var text = clean(value)
            if dataType == "TwoStrings" {
                text = value.components(separatedBy: "/").map { clean($0) }.filter { !$0.isEmpty }.joined(separator: " / ")
            }
            if text.isEmpty { return nil }
            // A box called "Plan" inside the Plan template needs no label; "Follow up" does.
            let key = nameKey(label)
            if key.isEmpty || key == nameKey(templateName) || key.contains("plan") { return text }
            return "\(label): \(text)"
        }
    }

    /// Every filled-in field of a note, in the order DrChrono returned them, marked in or out by the rules.
    public static func items(values: [NoteValue], catalog: FieldCatalog, rules: FieldRules) -> [NoteItem] {
        var out: [NoteItem] = []
        var seen = Set<Int>()
        for v in values {
            guard let field = catalog.field(v.fieldID), seen.insert(v.fieldID).inserted else { continue }
            let template = catalog.templateName(field.templateID)
            guard let text = line(name: field.name, templateName: template, dataType: field.dataType, value: v.value) else { continue }
            // A field with nothing in it is not offered: no letters or digits at all, or only its own label.
            let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard said.contains(where: { $0.isLetter || $0.isNumber }), !said.hasSuffix(":") else { continue }
            out.append(NoteItem(id: field.id, template: template, name: field.name, text: text,
                                included: rules.includes(fieldID: field.id, fieldName: field.name, templateName: template)))
        }
        return rules.sorted(out)
    }
}

// MARK: - The letter

public struct Diagnosis: Equatable, Sendable {
    public var code: String
    public var name: String
    public init(code: String, name: String) { self.code = code; self.name = name }
}

/// The wording the practice sets once, in Settings.
public struct LetterSettings: Codable, Equatable, Sendable {
    public var practiceName = "Retina Orange County"
    /// Address, phone and fax, one per line, printed under the practice name.
    public var practiceLines = ""
    /// {patient} and {date} are filled in for each letter.
    public var intro = "Thank you for allowing us to participate in the care of {patient}, who was seen in our office on {date}. A summary of the visit follows."
    public var closing = "Please do not hesitate to contact our office with any questions."
    public var signOff = "Sincerely,"
    /// Empty = the visit's doctor, as named in DrChrono.
    public var signature = ""
    public var showCodes = true
    public var footer = "CONFIDENTIAL: This fax contains protected health information intended only for the recipient named above. If you received it in error, please call our office and destroy it."

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = LetterSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        practiceName = try c.decodeIfPresent(String.self, forKey: .practiceName) ?? d.practiceName
        practiceLines = try c.decodeIfPresent(String.self, forKey: .practiceLines) ?? d.practiceLines
        intro = try c.decodeIfPresent(String.self, forKey: .intro) ?? d.intro
        closing = try c.decodeIfPresent(String.self, forKey: .closing) ?? d.closing
        signOff = try c.decodeIfPresent(String.self, forKey: .signOff) ?? d.signOff
        signature = try c.decodeIfPresent(String.self, forKey: .signature) ?? d.signature
        showCodes = try c.decodeIfPresent(Bool.self, forKey: .showCodes) ?? d.showCodes
        footer = try c.decodeIfPresent(String.self, forKey: .footer) ?? d.footer
    }
}

/// A finished letter for one recipient, as blocks of text. The app lays these out as a PDF.
public struct LetterContent: Equatable, Sendable {
    public var practiceName: String
    public var practiceLines: [String]
    public var date: String
    public var recipient: [String]
    public var regarding: [String]
    public var salutation: String
    public var body: String
    public var closing: [String]
    public var footer: String
    /// Set for a summary: printed bold and centred under the letterhead, in place of the date, the
    /// recipient and the greeting. Empty for a letter.
    public var title = ""
}

public enum LetterWriter {
    private static func lines(_ s: String) -> [String] {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The part of the letter a person reviews and may edit: opening sentence, diagnoses, plan, closing sentence.
    /// It is the same for every recipient.
    /// `measured` holds visionOD, visionOS, iopOD and iopOS where they were found. `wording: false` leaves
    /// out the opening and closing sentences, which are written to a doctor (the After Visit Summary).
    public static func body(patientName: String, visitDay: String, diagnoses: [Diagnosis], plan: [String],
                            settings: LetterSettings, measured: [String: String] = [:], wording: Bool = true) -> String {
        var parts: [String] = []
        let intro = settings.intro
            .replacingOccurrences(of: "{patient}", with: patientName)
            .replacingOccurrences(of: "{date}", with: Days.long(visitDay))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if wording && !intro.isEmpty { parts.append(intro) }
        let exam = examSentence(measured)
        if !exam.isEmpty { parts.append(exam) }

        if !diagnoses.isEmpty {
            // Names only: the reader is a doctor, not a biller. A code is printed only for a diagnosis with no name.
            let rows = DiagnosisCleanup.forLetter(diagnoses).map { d -> String in
                d.name.isEmpty ? "\u{2022} \(ICD.dotted(d.code))" : "\u{2022} \(d.name)"
            }
            parts.append((["Diagnoses:"] + rows).joined(separator: "\n"))
        }

        let planRows = plan.flatMap { lines($0) }
        if !planRows.isEmpty {
            // One field may hold several lines; each field starts with a bullet and its other lines are indented.
            var rows: [String] = []
            for item in plan {
                let ls = lines(item)
                guard let first = ls.first else { continue }
                rows.append("\u{2022} \(first)")
                rows += ls.dropFirst().map { "   \($0)" }
            }
            parts.append((["Plan:"] + rows).joined(separator: "\n"))
        }

        let next = nextSentence(measured, toPatient: !wording)
        if !next.isEmpty { parts.append(next) }

        let closing = settings.closing.trimmingCharacters(in: .whitespacesAndNewlines)
        if wording && !closing.isEmpty { parts.append(closing) }
        return parts.joined(separator: "\n\n")
    }

    /// What comes next, from nextVisit, nextDil, nextProcOD and nextProcOS. To the patient: "Your next
    /// appointment will be in 4 weeks. You will be dilated in both eye(s). You are tentatively scheduled for
    /// Eylea right eye, Eylea left eye." To a doctor: "The patient's next appointment will be ... The
    /// patient is tentatively scheduled for ..." with nothing about dilation. A value that is blank is
    /// left out, and so is a sentence with nothing to say.
    public static func nextSentence(_ values: [String: String], toPatient: Bool) -> String {
        func value(_ key: String) -> String {
            var v = (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            while let last = v.last, ".,;".contains(last) { v.removeLast() }
            return v
        }
        var out: [String] = []
        let visit = value("nextVisit")
        if !visit.isEmpty { out.append("\(toPatient ? "Your" : "The patient's") next appointment will be \(visit).") }
        let dilated = value("nextDil")
        if toPatient && !dilated.isEmpty { out.append("You will be dilated in \(dilated) eye(s).") }
        let procedures = [(value("nextProcOD"), "right eye"), (value("nextProcOS"), "left eye")]
            .filter { !$0.0.isEmpty }.map { "\($0.0) \($0.1)" }
        if !procedures.isEmpty {
            out.append("\(toPatient ? "You are" : "The patient is") tentatively scheduled for \(procedures.joined(separator: ", ")).")
        }
        return out.joined(separator: " ")
    }

    /// "The vision was 20/40 in the right eye and 20/25 in the left eye. The intraocular pressures were
    /// 15mmHg right eye and 16mmHg left eye." An eye with no value is left out, and so is a sentence
    /// with no values at all.
    public static func examSentence(_ measured: [String: String]) -> String {
        func value(_ key: String) -> String { (measured[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func mmHg(_ key: String) -> String {
            var v = value(key)
            if let r = v.range(of: "\\s*mm\\s*hg\\.?$", options: [.regularExpression, .caseInsensitive]) { v.removeSubrange(r) }
            return v.isEmpty ? "" : v + "mmHg"
        }
        var out: [String] = []
        let vr = value("visionOD"), vl = value("visionOS")
        if !vr.isEmpty && !vl.isEmpty { out.append("The vision was \(vr) in the right eye and \(vl) in the left eye.") }
        else if !vr.isEmpty { out.append("The vision was \(vr) in the right eye.") }
        else if !vl.isEmpty { out.append("The vision was \(vl) in the left eye.") }
        let pr = mmHg("iopOD"), pl = mmHg("iopOS")
        if !pr.isEmpty && !pl.isEmpty { out.append("The intraocular pressures were \(pr) right eye and \(pl) left eye.") }
        else if !pr.isEmpty { out.append("The intraocular pressure was \(pr) right eye.") }
        else if !pl.isEmpty { out.append("The intraocular pressure was \(pl) left eye.") }
        return out.joined(separator: " ")
    }

    /// The After Visit Summary: the letterhead, the title, who and when, then the body. No recipient,
    /// greeting or signature.
    public static func summary(patientName: String, dob: String, visitDay: String, body: String,
                               settings: LetterSettings, today: Date) -> LetterContent {
        var regarding = [patientName]
        if !dob.isEmpty { regarding.append("Date of birth: \(Days.short(dob))") }
        regarding.append("Date of visit: \(Days.long(visitDay))")
        return LetterContent(practiceName: settings.practiceName.trimmingCharacters(in: .whitespaces),
                             practiceLines: lines(settings.practiceLines),
                             date: Days.long(Days.iso(today)), recipient: [], regarding: regarding, salutation: "",
                             body: body.trimmingCharacters(in: .whitespacesAndNewlines), closing: [],
                             footer: settings.footer.trimmingCharacters(in: .whitespacesAndNewlines),
                             title: "After Visit Summary")
    }

    /// A recipient's name taken apart. nil for an office, or a name that cannot be read as a person's.
    private static func person(_ recipientName: String) -> (given: [String], last: String, kept: [String], doctor: Bool)? {
        var name = recipientName.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return nil }
        let lower = " " + name.lowercased() + " "
        let places = ["center", "clinic", "group", "associates", "office", "hospital", "medical", "institute",
                      "health", "department", "pharmacy", "llc", "inc", "eye care", "optometry", "ophthalmology"]
        if places.contains(where: { lower.contains($0) }) { return nil }
        var doctor = false
        if let r = name.range(of: "^(dr\\.?|doctor)\\s+", options: [.regularExpression, .caseInsensitive]) {
            doctor = true
            name.removeSubrange(r)
        }
        // Credentials after a comma, or as trailing words: "Jane Smith, MD", "Jane Smith OD".
        var core = name
        var credentials: [String] = []
        if let comma = name.firstIndex(of: ",") {
            core = String(name[..<comma])
            credentials = name[name.index(after: comma)...].split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        }
        var words = core.split(separator: " ").map(String.init)
        let doctoral: Set<String> = ["md", "do", "od", "dpm", "dds", "dmd", "phd", "mbbs", "pharmd", "dc"]
        let other: Set<String> = ["np", "pa", "pac", "rn", "fnp", "aprn", "crnp", "jr", "sr", "ii", "iii", "iv"]
        // "Smith, Jane MD": what follows the comma holds the first name, so the name was written last-first.
        let givenAfterComma = credentials.filter { !doctoral.contains(nameKey($0)) && !other.contains(nameKey($0)) }
        if !givenAfterComma.isEmpty {
            words = givenAfterComma + words
            credentials.removeAll { givenAfterComma.contains($0) }
        }
        var trailing: [String] = []
        while let last = words.last, words.count > 1 {
            let k = nameKey(last)
            guard doctoral.contains(k) || other.contains(k) else { break }
            trailing.insert(words.removeLast(), at: 0)
        }
        guard let last = words.last, !last.isEmpty else { return nil }
        // A doctoral degree (MD, DO, OD and the like) makes the person "Dr.", which then stands in for the
        // letters. Anything else after the name (NP, PA, Jr) is kept as written, with no title added.
        let after = (trailing + credentials).filter { !nameKey($0).isEmpty }
        if after.contains(where: { doctoral.contains(nameKey($0)) }) { doctor = true }
        return (Array(words.dropLast()), last, after.filter { !doctoral.contains(nameKey($0)) }, doctor)
    }

    /// "Dear Dr. Smith:" for a doctor (MD, DO, OD or another doctoral degree, or a name already written
    /// with Dr.), otherwise "Dear Sam Lee:". "To whom it may concern:" for an office or a name the app
    /// cannot read as a person.
    public static func salutation(for recipientName: String) -> String {
        guard let p = person(recipientName) else { return "To whom it may concern:" }
        return p.doctor ? "Dear Dr. \(p.last):" : "Dear \((p.given + [p.last]).joined(separator: " ")):"
    }

    /// A person's name as it is written in a letter: "Dr. Jane Smith" for a doctor, "Sam Lee, NP" for
    /// anyone else. An office's name is left as it is.
    public static func titled(_ recipientName: String) -> String {
        let name = recipientName.trimmingCharacters(in: .whitespaces)
        guard let p = person(name) else { return name }
        let full = ((p.doctor ? ["Dr."] : []) + p.given + [p.last]).joined(separator: " ")
        return p.kept.isEmpty ? full : full + ", " + p.kept.joined(separator: ", ")
    }

    public static func content(recipientName: String, recipientFax: String, patient: PatientInfo, visitDay: String,
                               body: String, doctorName: String, settings: LetterSettings, today: Date) -> LetterContent {
        var recipient = [titled(recipientName)].filter { !$0.isEmpty }
        let fax = FaxNumber.pretty(recipientFax)
        if !fax.isEmpty { recipient.append("Fax \(fax)") }

        var regarding = ["RE: \(patient.fullName)"]
        if !patient.dob.isEmpty { regarding.append("Date of birth: \(Days.short(patient.dob))") }
        regarding.append("Date of visit: \(Days.long(visitDay))")

        let signer = settings.signature.trimmingCharacters(in: .whitespaces).isEmpty
            ? doctorName : settings.signature.trimmingCharacters(in: .whitespaces)
        var closing = lines(settings.signOff)
        if !signer.isEmpty {
            closing.append(signer)
            closing.append("Electronically signed")
        }
        if !settings.practiceName.isEmpty { closing.append(settings.practiceName) }

        return LetterContent(practiceName: settings.practiceName.trimmingCharacters(in: .whitespaces),
                             practiceLines: lines(settings.practiceLines),
                             date: Days.long(Days.iso(today)),
                             recipient: recipient, regarding: regarding,
                             salutation: salutation(for: recipientName),
                             body: body.trimmingCharacters(in: .whitespacesAndNewlines),
                             closing: closing, footer: settings.footer.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - Tidying the diagnosis list for a letter

/// The diagnosis list as a doctor would want to read it. The same ideas as the coding cleanup app, with one
/// difference: macular degeneration is tidied too, since nothing here is billed.
public enum DiagnosisCleanup {
    /// Age-related macular degeneration: which eyes a code covers and how advanced it is.
    /// Dry (H35.31): 1 early, 2 intermediate, 3 advanced atrophic. Wet (H35.32) ranks above all dry stages.
    /// nil for any other code, and for an unspecified eye or stage.
    static func amd(_ code: String) -> (eyes: Set<String>, rank: Int)? {
        let c = Array(ICD.key(code))
        guard c.count >= 6, let lat = c[5].wholeNumberValue else { return nil }
        let eyes: Set<String>
        switch lat {
        case 1: eyes = ["R"]
        case 2: eyes = ["L"]
        case 3: eyes = ["R", "L"]
        default: return nil
        }
        let family = String(c[0..<5])
        if family == "H3532" { return (eyes, 4) }
        guard family == "H3531", c.count == 7, let stage = c[6].wholeNumberValue else { return nil }
        switch stage {
        case 1: return (eyes, 1)
        case 2: return (eyes, 2)
        case 3, 4: return (eyes, 3)
        default: return nil
        }
    }

    /// Drops a macular degeneration diagnosis when every eye it covers has a more severe one on the list.
    public static func pruneAMD(_ list: [Diagnosis]) -> [Diagnosis] {
        let info = list.enumerated().compactMap { i, d in amd(d.code).map { (index: i, eyes: $0.eyes, rank: $0.rank) } }
        var drop = Set<Int>()
        for item in info {
            let covered = item.eyes.allSatisfy { eye in
                info.contains { $0.index != item.index && $0.eyes.contains(eye) && $0.rank > item.rank }
            }
            if covered { drop.insert(item.index) }
        }
        return list.enumerated().filter { !drop.contains($0.offset) }.map { $0.element }
    }

    private static func normal(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).joined(separator: " ")
    }

    private static func swap(_ name: String, _ from: String, _ to: String) -> String {
        name.replacingOccurrences(of: from, with: to, options: .caseInsensitive)
    }

    /// One line for both eyes. A right-eye and a left-eye diagnosis whose names are otherwise identical
    /// become one "bilateral" line, in the place of the first. A one-eye diagnosis is dropped when the
    /// same diagnosis is already listed as bilateral. Names that merely look alike are left as they are.
    public static func mergeBilateral(_ list: [Diagnosis]) -> [Diagnosis] {
        var out = list
        var changed = true
        while changed {
            changed = false
            for (i, d) in out.enumerated() {
                let name = normal(d.name)
                guard name.contains("right eye") || name.contains("left eye") else { continue }
                let side = name.contains("right eye") ? "right eye" : "left eye"
                let other = side == "right eye" ? "left eye" : "right eye"
                let both = name.replacingOccurrences(of: side, with: "bilateral")
                if out.contains(where: { normal($0.name) == both }) {
                    out.remove(at: i)                                   // already listed for both eyes
                    changed = true
                    break
                }
                guard side == "right eye",
                      let j = out.firstIndex(where: { normal($0.name) == name.replacingOccurrences(of: side, with: other) })
                else { continue }
                let first = min(i, j), second = max(i, j)
                out[first] = Diagnosis(code: "", name: swap(d.name, "right eye", "bilateral"))
                out.remove(at: second)
                changed = true
                break
            }
        }
        return out
    }

    public static func forLetter(_ list: [Diagnosis]) -> [Diagnosis] {
        var seen = Set<String>()
        let unique = list.filter { seen.insert(normal($0.name) + "|" + ($0.name.isEmpty ? ICD.key($0.code) : "")).inserted }
        return mergeBilateral(pruneAMD(unique))
    }
}
