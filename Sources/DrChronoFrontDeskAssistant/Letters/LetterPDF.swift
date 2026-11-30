import AppKit
import CoreText
import LetterCore
import PDFKit
import SwiftUI

/// Lays a letter out as a US Letter PDF: black text on white, sized to stay readable after faxing.
enum LetterPDF {
    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let margin: CGFloat = 72
    private static let footerHeight: CGFloat = 44

    private static func paragraph(_ alignment: NSTextAlignment, spacing: CGFloat = 0, indent: CGFloat = 0) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = alignment
        p.paragraphSpacing = spacing
        p.headIndent = indent
        p.lineBreakMode = .byWordWrapping
        return p
    }

    private static func attributed(_ c: LetterContent) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont(name: "Helvetica", size: 11.5) ?? NSFont.systemFont(ofSize: 11.5)
        let bold = NSFont(name: "Helvetica-Bold", size: 11.5) ?? NSFont.boldSystemFont(ofSize: 11.5)
        let title = NSFont(name: "Helvetica-Bold", size: 16) ?? NSFont.boldSystemFont(ofSize: 16)
        let small = NSFont(name: "Helvetica", size: 10) ?? NSFont.systemFont(ofSize: 10)

        func add(_ text: String, _ font: NSFont, _ style: NSParagraphStyle) {
            out.append(NSAttributedString(string: text + "\n", attributes: [
                .font: font, .paragraphStyle: style, .foregroundColor: NSColor.black]))
        }
        func gap() { add("", body, paragraph(.left)) }

        if !c.practiceName.isEmpty { add(c.practiceName, title, paragraph(.center, spacing: 2)) }
        for line in c.practiceLines { add(line, small, paragraph(.center)) }
        gap(); gap()
        add(c.date, body, paragraph(.left))
        gap()
        for line in c.recipient { add(line, body, paragraph(.left)) }
        gap()
        for (i, line) in c.regarding.enumerated() { add(line, i == 0 ? bold : body, paragraph(.left)) }
        gap()
        add(c.salutation, body, paragraph(.left))
        gap()
        for line in c.body.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Headings ("Diagnoses:", "Plan:") are bold; bullets and their continuation lines hang under the bullet.
            let isHeading = trimmed.hasSuffix(":") && trimmed.count <= 40 && !trimmed.hasPrefix("\u{2022}")
            let isListLine = trimmed.hasPrefix("\u{2022}") || line.hasPrefix("   ")
            add(line, isHeading ? bold : body, paragraph(.left, spacing: 1, indent: isListLine ? 12 : 0))
        }
        gap()
        for (i, line) in c.closing.enumerated() {
            add(line, body, paragraph(.left))
            if i == 0 { gap() }
        }
        // No trailing line break, so the text never spills one empty line onto an extra page.
        if out.length > 0 { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }

    /// The finished PDF, or empty data when it could not be made.
    static func render(_ content: LetterContent) -> Data {
        let data = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }

        let text = attributed(content)
        let setter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        let footerFont = NSFont(name: "Helvetica", size: 8) ?? NSFont.systemFont(ofSize: 8)
        let footer = NSAttributedString(string: content.footer, attributes: [
            .font: footerFont, .paragraphStyle: paragraph(.center), .foregroundColor: NSColor.black])
        let footerSetter = CTFramesetterCreateWithAttributedString(footer as CFAttributedString)

        let textRect = CGRect(x: margin, y: margin + footerHeight, width: page.width - 2 * margin,
                              height: page.height - 2 * margin - footerHeight)
        let footerRect = CGRect(x: margin, y: margin - 18, width: page.width - 2 * margin, height: footerHeight)

        var start = 0
        var pages = 0
        repeat {
            ctx.beginPDFPage(nil)
            ctx.textMatrix = .identity
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0),
                                                 CGPath(rect: textRect, transform: nil), nil)
            CTFrameDraw(frame, ctx)
            if footer.length > 0 {
                let f = CTFramesetterCreateFrame(footerSetter, CFRange(location: 0, length: 0),
                                                 CGPath(rect: footerRect, transform: nil), nil)
                CTFrameDraw(f, ctx)
            }
            ctx.endPDFPage()
            let visible = CTFrameGetVisibleStringRange(frame)
            pages += 1
            if visible.length <= 0 { break }
            start += visible.length
        } while start < text.length && pages < 20
        ctx.closePDF()
        return data as Data
    }
}

/// Shows a PDF inside the app, so no copy of the letter is written to disk for previewing.
struct PDFPreview: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(data: data)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        view.document = PDFDocument(data: data)
    }
}
