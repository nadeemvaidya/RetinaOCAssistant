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

    public init() {}

    public func includes(fieldID: Int, fieldName: String, templateName: String) -> Bool {
        if include.contains(fieldID) { return true }
        if exclude.contains(fieldID) { return false }
        let hay = nameKey(fieldName) + " " + nameKey(templateName)
        return keywords.map { nameKey($0) }.contains { !$0.isEmpty && hay.contains($0) }
    }

    public mutating func set(_ fieldID: Int, included: Bool) {
        include.removeAll { $0 == fieldID }
        exclude.removeAll { $0 == fieldID }
        if included { include.append(fieldID) } else { exclude.append(fieldID) }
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
            out.append(NoteItem(id: field.id, template: template, name: field.name, text: text,
                                included: rules.includes(fieldID: field.id, fieldName: field.name, templateName: template)))
        }
        return out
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
}

public enum LetterWriter {
    private static func lines(_ s: String) -> [String] {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The part of the letter a person reviews and may edit: opening sentence, diagnoses, plan, closing sentence.
    /// It is the same for every recipient.
    public static func body(patientName: String, visitDay: String, diagnoses: [Diagnosis], plan: [String],
                            settings: LetterSettings) -> String {
        var parts: [String] = []
        let intro = settings.intro
            .replacingOccurrences(of: "{patient}", with: patientName)
            .replacingOccurrences(of: "{date}", with: Days.long(visitDay))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !intro.isEmpty { parts.append(intro) }

        if !diagnoses.isEmpty {
            let rows = diagnoses.map { d -> String in
                let code = ICD.dotted(d.code)
                if d.name.isEmpty { return "\u{2022} \(code)" }
                return settings.showCodes ? "\u{2022} \(d.name) (\(code))" : "\u{2022} \(d.name)"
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

        let closing = settings.closing.trimmingCharacters(in: .whitespacesAndNewlines)
        if !closing.isEmpty { parts.append(closing) }
        return parts.joined(separator: "\n\n")
    }

    /// "Dear Dr. Smith:" for a person with a doctoral suffix or title, otherwise "Dear Jane Smith:";
    /// "To whom it may concern:" for an office or a name the app cannot read as a person.
    public static func salutation(for recipientName: String) -> String {
        var name = recipientName.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return "To whom it may concern:" }
        let lower = " " + name.lowercased() + " "
        let places = ["center", "clinic", "group", "associates", "office", "hospital", "medical", "institute",
                      "health", "department", "pharmacy", "llc", "inc", "eye care", "optometry", "ophthalmology"]
        if places.contains(where: { lower.contains($0) }) { return "To whom it may concern:" }

        var isDoctor = false
        if let r = name.range(of: "^(dr\\.?|doctor)\\s+", options: [.regularExpression, .caseInsensitive]) {
            isDoctor = true
            name.removeSubrange(r)
        }
        // Credentials after a comma, or as trailing words: "Jane Smith, MD", "Jane Smith OD".
        var core = name
        var credentials = ""
        if let comma = name.firstIndex(of: ",") {
            core = String(name[..<comma])
            credentials = String(name[name.index(after: comma)...])
        }
        var words = core.split(separator: " ").map(String.init)
        let doctoral: Set<String> = ["md", "do", "od", "dpm", "dds", "dmd", "phd", "mbbs", "pharmd", "dc"]
        let other: Set<String> = ["np", "pa", "pac", "rn", "fnp", "aprn", "crnp", "jr", "sr", "ii", "iii", "iv"]
        let credentialKeys = credentials.split(whereSeparator: { $0 == "," || $0 == " " }).map { nameKey(String($0)) }
        if credentialKeys.contains(where: { doctoral.contains($0) }) { isDoctor = true }
        while let last = words.last, words.count > 1 {
            let k = nameKey(last)
            if doctoral.contains(k) { isDoctor = true; words.removeLast() }
            else if other.contains(k) { words.removeLast() }
            else { break }
        }
        guard let last = words.last, !last.isEmpty else { return "To whom it may concern:" }
        if isDoctor { return "Dear Dr. \(last):" }
        return "Dear \(words.joined(separator: " ")):"
    }

    public static func content(recipientName: String, recipientFax: String, patient: PatientInfo, visitDay: String,
                               body: String, doctorName: String, settings: LetterSettings, today: Date) -> LetterContent {
        var recipient = [recipientName.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty }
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
