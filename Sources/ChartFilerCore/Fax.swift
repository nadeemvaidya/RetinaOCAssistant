import Foundation

// MARK: - Which surgery center, and how to address the fax

public enum FaxRouter {
    /// Letters and digits only, lower-case: the name matches however it is spaced, cased or broken over lines.
    static func key(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }
    }

    /// The listed recipients whose name is printed in the document.
    /// When one name is part of another ("Newport Bay Surgery Center" inside "Newport Bay Surgery Center
    /// North") and both are found, only the longer one counts. Entries that share a fax number count once.
    public static func matches(text: String, recipients: [FaxRecipient]) -> [FaxRecipient] {
        let doc = key(text)
        let found = recipients.filter { r in
            let k = key(r.name)
            return k.count >= 5 && doc.contains(k)
        }
        return narrow(found)
    }

    /// Of the centers found: when one name is part of another only the longer one counts, and entries
    /// that send to the same place count once.
    private static func narrow(_ found: [FaxRecipient]) -> [FaxRecipient] {
        let longest = found.filter { r in
            let k = key(r.name)
            return !found.contains { key($0.name) != k && key($0.name).contains(k) }
        }
        var seen = Set<String>()
        return longest.filter { seen.insert(sameDestination($0)).inserted }
    }

    /// Words that are in most centers' names and so do not tell one from another.
    private static let common: Set<String> = ["surgery", "surgical", "surgicenter", "center", "centre", "hospital", "medical",
                                              "outpatient", "ambulatory", "institute", "clinic", "associates", "group",
                                              "forms", "form", "physician", "patient", "packet"]

    /// The words of a center's name that could stand for it in a file name: four letters or more, not a common one.
    static func words(_ name: String) -> [String] {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .split { !(($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9")) }.map(String.init)
            .filter { $0.count >= 4 && !common.contains($0) }
    }

    /// The listed centers a file name names: by the whole name ("Barranca Surgery Center Forms.pdf") or, when
    /// none is written out, by a word that only one center has ("Barranca - physician forms.pdf").
    /// Spacing, case and punctuation do not matter ("LaVeta", "la_veta").
    public static func named(inFileName file: String, recipients: [FaxRecipient]) -> [FaxRecipient] {
        var stem = file
        if let dot = stem.lastIndex(of: "."), stem.distance(from: dot, to: stem.endIndex) <= 5 { stem = String(stem[..<dot]) }
        let doc = key(stem)
        let whole = recipients.filter { key($0.name).count >= 5 && doc.contains(key($0.name)) }
        if !whole.isEmpty { return narrow(whole) }
        let byWord = recipients.filter { r in
            let others = Set(recipients.filter { sameDestination($0) != sameDestination(r) }.flatMap { words($0.name) })
            let own = Set(words(r.name)).subtracting(others)
            // Two words of a name written together count too: "La Veta" as "laveta".
            let joined = key(r.name.split(separator: " ").filter { !common.contains($0.lowercased()) }.joined())
            return own.contains { doc.contains($0) } || (joined.count >= 5 && doc.contains(joined) && !others.contains(joined))
        }
        var seen = Set<String>()
        return byWord.filter { seen.insert(sameDestination($0)).inserted }
    }

    /// Which center a PDF saved in the surgical forms folder goes to. The file name decides when it names
    /// one listed center: a form can print one center in its heading and have another ticked, and the
    /// name is what the person saving it chose. Only when the file name names none is the PDF's text used.
    public static func choose(fileName: String, text: String, recipients: [FaxRecipient])
        -> (center: FaxRecipient?, byName: Bool, problem: String) {
        let named = named(inFileName: fileName, recipients: recipients)
        if named.count == 1 { return (named[0], true, "") }
        if named.count > 1 {
            return (nil, true, "more than one surgery center is named in the file name (" + named.map { $0.name }.joined(separator: ", ") + ")")
        }
        let found = matches(text: text, recipients: recipients)
        if found.count == 1 { return (found[0], false, "") }
        if found.isEmpty {
            return (nil, false, "none of the surgery centers listed in Settings is named in the file name or in the PDF")
        }
        return (nil, false, "more than one surgery center is named in the PDF (" + found.map { $0.name }.joined(separator: ", ")
                + "); put the one it is for in the file name and save it in the folder again")
    }

    /// Entries that would send to the same place count once.
    private static func sameDestination(_ r: FaxRecipient) -> String {
        switch r.delivery {
        case .fax: return "fax:" + digits(r.fax)
        case .email: return "email:" + r.email.trimmingCharacters(in: .whitespaces).lowercased()
        }
    }

    static func digits(_ s: String) -> String { s.filter { $0 >= "0" && $0 <= "9" } }

    /// Nextiva's email-to-fax address: 1 + the ten-digit number @ the fax domain. nil when the number is not usable.
    public static func address(fax: String, domain: String) -> String? {
        var d = digits(fax)
        if d.count == 11 && d.hasPrefix("1") { d.removeFirst() }
        guard d.count == 10, let first = d.first, first != "0", first != "1" else { return nil }
        let host = domain.trimmingCharacters(in: .whitespaces).lowercased()
        guard !host.isEmpty, !host.contains("@"), !host.contains(" ") else { return nil }
        return "1\(d)@\(host)"
    }

    /// A plain email address (one @, a dotted domain, no spaces), trimmed; nil when it is not one.
    public static func emailAddress(_ s: String) -> String? {
        let a = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = a.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, a.allSatisfy({ $0.isASCII && !$0.isWhitespace }),
              !a.contains(where: { "<>,;:\"()[]\\".contains($0) }) else { return nil }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }), (labels.last?.count ?? 0) >= 2 else { return nil }
        return a
    }

    /// Where this recipient's forms are emailed: Nextiva's fax address for a fax, the address itself for an email.
    public static func destination(for r: FaxRecipient, domain: String) -> String? {
        switch r.delivery {
        case .fax: return address(fax: r.fax, domain: domain)
        case .email: return emailAddress(r.email)
        }
    }

    private static func header(_ s: String) -> String {
        // Header values stay on one line; anything that is not plain ASCII is encoded.
        let oneLine = s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        if oneLine.allSatisfy({ $0.isASCII }) { return oneLine }
        return "=?UTF-8?B?\(Data(oneLine.utf8).base64EncodedString())?="
    }

    /// The email that carries the forms: the PDF as the only attachment. The body is empty for a fax
    /// (Nextiva would fax any text as a cover page) and a short fixed line for an email to a person.
    /// Nextiva refuses attachments whose file name has special characters, so the name is fixed and plain
    /// (which also keeps patient names out of the email).
    public static func mime(from: String, to: String, subject: String, pdf: Data,
                            attachmentName: String = "SurgicalForms.pdf", body: String = "", boundary: String) -> Data {
        var head = ""
        head += "From: \(header(from))\r\n"
        head += "To: \(header(to))\r\n"
        head += "Subject: \(header(subject))\r\n"
        head += "MIME-Version: 1.0\r\n"
        head += "Content-Type: multipart/mixed; boundary=\"\(boundary)\"\r\n\r\n"
        head += "--\(boundary)\r\n"
        if body.isEmpty {
            head += "Content-Type: text/plain; charset=\"UTF-8\"\r\n\r\n\r\n"
        } else {
            let text = Data(body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n").utf8)
            head += "Content-Type: text/plain; charset=\"UTF-8\"\r\n"
            head += "Content-Transfer-Encoding: base64\r\n\r\n"
            head += text.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
            head += "\r\n"
        }
        head += "--\(boundary)\r\n"
        head += "Content-Type: application/pdf; name=\"\(attachmentName)\"\r\n"
        head += "Content-Disposition: attachment; filename=\"\(attachmentName)\"\r\n"
        head += "Content-Transfer-Encoding: base64\r\n\r\n"
        var out = Data(head.utf8)
        out.append(Data(pdf.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]).utf8))
        out.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return out
    }
}
