import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Faxing is the same as in ChartFiler: an email with the PDF attached, sent through Gmail to
// 1<ten digits>@nextivafax.com from the fax user's own address.

public enum FaxNumber {
    public static func digits(_ s: String) -> String { s.filter { $0 >= "0" && $0 <= "9" } }

    /// The ten digits of a US fax number, or nil when it is not one.
    public static func ten(_ s: String) -> String? {
        var d = digits(s)
        if d.count == 11 && d.hasPrefix("1") { d.removeFirst() }
        guard d.count == 10, let first = d.first, first != "0", first != "1" else { return nil }
        return d
    }

    /// "(714) 555-0123", or the text as typed when it is not a ten-digit number.
    public static func pretty(_ s: String) -> String {
        guard let d = ten(s) else { return s.trimmingCharacters(in: .whitespaces) }
        return "(\(d.prefix(3))) \(d.dropFirst(3).prefix(3))-\(d.suffix(4))"
    }

    /// "714-555-0123": the form DrChrono asks for.
    public static func dashed(_ s: String) -> String {
        guard let d = ten(s) else { return "" }
        return "\(d.prefix(3))-\(d.dropFirst(3).prefix(3))-\(d.suffix(4))"
    }
}

public enum FaxRouter {
    /// Nextiva's email-to-fax address: 1 + the ten-digit number @ the fax domain. nil when the number is not usable.
    public static func address(fax: String, domain: String) -> String? {
        guard let d = FaxNumber.ten(fax) else { return nil }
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
    /// (which also keeps patient names out of the email's headers).
    public static func mime(from: String, to: String, subject: String, pdf: Data,
                            attachmentName: String = "Letter.pdf", boundary: String) -> Data {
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
