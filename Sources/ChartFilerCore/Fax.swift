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
        let longest = found.filter { r in
            let k = key(r.name)
            return !found.contains { key($0.name) != k && key($0.name).contains(k) }
        }
        var seen = Set<String>()
        return longest.filter { seen.insert(digits($0.fax)).inserted }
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

    private static func header(_ s: String) -> String {
        // Header values stay on one line; anything that is not plain ASCII is encoded.
        let oneLine = s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        if oneLine.allSatisfy({ $0.isASCII }) { return oneLine }
        return "=?UTF-8?B?\(Data(oneLine.utf8).base64EncodedString())?="
    }

    /// The email that carries the fax: an empty body and the PDF as the only attachment.
    /// Nextiva refuses attachments whose file name has special characters, so the name is fixed and plain
    /// (which also keeps patient names out of the email).
    public static func mime(from: String, to: String, subject: String, pdf: Data,
                            attachmentName: String = "SurgicalForms.pdf", boundary: String) -> Data {
        var head = ""
        head += "From: \(header(from))\r\n"
        head += "To: \(header(to))\r\n"
        head += "Subject: \(header(subject))\r\n"
        head += "MIME-Version: 1.0\r\n"
        head += "Content-Type: multipart/mixed; boundary=\"\(boundary)\"\r\n\r\n"
        head += "--\(boundary)\r\n"
        head += "Content-Type: text/plain; charset=\"UTF-8\"\r\n\r\n\r\n"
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
