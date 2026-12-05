import AppKit
import CoreText
import LetterCore
import PDFKit
import SwiftUI

/// Lays a letter out as a US Letter PDF: black text on white, sized to stay readable after faxing.
/// The letter is kept to one page where it can be: the type is made smaller, step by step, until it fits.
enum LetterPDF {
    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let footerHeight: CGFloat = 44
    /// Type sizes tried in turn; the first at which the letter fits one page is used.
    private static let sizes: [CGFloat] = [11.5, 11, 10.5, 10, 9.5, 9, 8.5, 8]

    private static func paragraph(_ alignment: NSTextAlignment, spacing: CGFloat = 0, indent: CGFloat = 0,
                                  tab: CGFloat? = nil) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = alignment
        p.paragraphSpacing = spacing
        p.headIndent = indent
        p.lineBreakMode = .byWordWrapping
        if let tab = tab { p.tabStops = [NSTextTab(textAlignment: .left, location: tab, options: [:])] }
        return p
    }

    private static func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
        NSFont(name: bold ? "Helvetica-Bold" : "Helvetica", size: size)
            ?? (bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size))
    }

    /// The three runs of text in a letter, set at one type size.
    private struct Parts {
        /// The typed practice name and address (not drawn when there is a letterhead image).
        var head = NSMutableAttributedString()
        /// The date through the sign-off.
        var main = NSMutableAttributedString()
        /// The signer's name and anything under it.
        var tail = NSMutableAttributedString()
    }

    private static func add(_ text: String, to out: NSMutableAttributedString, _ font: NSFont, _ style: NSParagraphStyle) {
        out.append(NSAttributedString(string: text + "\n", attributes: [
            .font: font, .paragraphStyle: style, .foregroundColor: NSColor.black]))
    }

    private static func trim(_ s: NSMutableAttributedString) {
        // No trailing line break, so the text never spills one empty line onto an extra page.
        if s.length > 0 { s.deleteCharacters(in: NSRange(location: s.length - 1, length: 1)) }
    }

    /// Bulleted lines set two to a row where both fit in half the width; a long one keeps a row to itself.
    private static func twoColumns(_ rows: [String], font: NSFont, width: CGFloat) -> [(text: String, paired: Bool)] {
        let half = width / 2
        func fits(_ s: String) -> Bool {
            (s as NSString).size(withAttributes: [.font: font]).width <= half - 10
        }
        var out: [(text: String, paired: Bool)] = []
        var i = 0
        while i < rows.count {
            if i + 1 < rows.count, fits(rows[i]), fits(rows[i + 1]) {
                out.append((rows[i] + "\t" + rows[i + 1], true))
                i += 2
            } else {
                out.append((rows[i], false))
                i += 1
            }
        }
        return out
    }

    private static func parts(_ c: LetterContent, size: CGFloat, width: CGFloat) -> Parts {
        var p = Parts()
        let body = font(size), bold = font(size, bold: true)
        let gapFont = font(size * 0.55)
        func gap(_ out: NSMutableAttributedString) { add("", to: out, gapFont, paragraph(.left)) }

        if !c.practiceName.isEmpty { add(c.practiceName, to: p.head, font(16, bold: true), paragraph(.center, spacing: 2)) }
        for line in c.practiceLines { add(line, to: p.head, font(10), paragraph(.center)) }
        trim(p.head)

        if c.title.isEmpty {
            add(c.date, to: p.main, body, paragraph(.left))
            gap(p.main)
            for line in c.recipient { add(line, to: p.main, body, paragraph(.left)) }
            gap(p.main)
            for (i, line) in c.regarding.enumerated() { add(line, to: p.main, i == 0 ? bold : body, paragraph(.left)) }
            gap(p.main)
            add(c.salutation, to: p.main, body, paragraph(.left))
            gap(p.main)
        } else {
            // A summary: the title, then who and when. No recipient and no greeting.
            add(c.title, to: p.main, font(size + 3, bold: true), paragraph(.center))
            gap(p.main)
            for (i, line) in c.regarding.enumerated() { add(line, to: p.main, i == 0 ? bold : body, paragraph(.left)) }
            gap(p.main)
        }

        let lines = c.body.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                gap(p.main)
                i += 1
                continue
            }
            // Headings ("Diagnoses:", "Plan:") are bold; bullets and their continuation lines hang under the bullet.
            let isHeading = trimmed.hasSuffix(":") && trimmed.count <= 40 && !trimmed.hasPrefix("\u{2022}")
            if isHeading && trimmed.lowercased().hasPrefix("diagnos") {
                add(line, to: p.main, bold, paragraph(.left, spacing: 1))
                var rows: [String] = []
                var j = i + 1
                while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("\u{2022}") {
                    rows.append(lines[j].trimmingCharacters(in: .whitespaces))
                    j += 1
                }
                for row in twoColumns(rows, font: body, width: width) {
                    add(row.text, to: p.main, body, paragraph(.left, spacing: 1, indent: 12, tab: row.paired ? width / 2 : nil))
                }
                i = j
                continue
            }
            let isListLine = trimmed.hasPrefix("\u{2022}") || line.hasPrefix("   ")
            add(line, to: p.main, isHeading ? bold : body, paragraph(.left, spacing: 1, indent: isListLine ? 12 : 0))
            i += 1
        }
        if let signOff = c.closing.first {
            gap(p.main)
            add(signOff, to: p.main, body, paragraph(.left))
        }
        trim(p.main)

        for line in c.closing.dropFirst() { add(line, to: p.tail, body, paragraph(.left)) }
        trim(p.tail)
        return p
    }

    private static func height(_ s: NSAttributedString, width: CGFloat) -> CGFloat {
        guard s.length > 0 else { return 0 }
        let setter = CTFramesetterCreateWithAttributedString(s as CFAttributedString)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                                CGSize(width: width, height: 100_000), nil)
        return ceil(size.height) + 2
    }

    private static func scaled(_ image: CGImage, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        let scale = min(maxWidth / CGFloat(image.width), maxHeight / CGFloat(image.height))
        return CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
    }

    /// The finished PDF, or empty data when it could not be made. `letterhead` (an image) takes the place
    /// of the typed practice name and address; `signature` (an image) goes between the sign-off and the name.
    static func render(_ content: LetterContent, letterhead: URL? = nil, signature: URL? = nil) -> Data {
        let data = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }

        let headImage = DocPDF.picture(letterhead, headerOnly: true)
        let signImage = DocPDF.picture(signature, headerOnly: false)
        let hasFooter = !content.footer.isEmpty

        // Choose the largest type at which everything fits one page; failing that, the smallest, over more pages.
        var size = sizes[sizes.count - 1]
        var margin: CGFloat = 54
        var chosen = Parts()
        for (n, candidate) in sizes.enumerated() {
            let m: CGFloat = candidate >= 11 ? 72 : 54
            let width = page.width - 2 * m
            let p = parts(content, size: candidate, width: width)
            let headHeight = headImage.map { scaled($0, maxWidth: width, maxHeight: 100).height + 16 }
                ?? (height(p.head, width: width) + 18)
            let signHeight = p.tail.length == 0 ? 0
                : (signImage.map { scaled($0, maxWidth: 180, maxHeight: 44).height + 6 } ?? candidate * 2.2)
            let total = headHeight + height(p.main, width: width) + signHeight + height(p.tail, width: width)
            let room = page.height - (headImage == nil ? m : 40) - m - (hasFooter ? footerHeight : 0)
            size = candidate; margin = m; chosen = p
            if total <= room || n == sizes.count - 1 { break }
        }

        let width = page.width - 2 * margin
        let bottom = margin + (hasFooter ? footerHeight : 0)
        let footer = NSAttributedString(string: content.footer, attributes: [
            .font: font(8), .paragraphStyle: paragraph(.center), .foregroundColor: NSColor.black])

        func drawFooter() {
            guard footer.length > 0 else { return }
            let setter = CTFramesetterCreateWithAttributedString(footer as CFAttributedString)
            let rect = CGRect(x: margin, y: margin - 18, width: width, height: footerHeight)
            ctx.textMatrix = .identity
            CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil), ctx)
        }

        /// Draws text from `start` downward from `top`. Returns where it stopped on the page and in the text.
        func draw(_ setter: CTFramesetter, from start: Int, top: CGFloat) -> (y: CGFloat, next: Int) {
            guard top - bottom > 4 else { return (top, start) }
            let rect = CGRect(x: margin, y: bottom, width: width, height: top - bottom)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: rect, transform: nil), nil)
            ctx.textMatrix = .identity
            CTFrameDraw(frame, ctx)
            let shown = CTFrameGetVisibleStringRange(frame)
            guard shown.length > 0 else { return (top, start) }
            let used = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: start, length: shown.length), nil,
                                                                    CGSize(width: width, height: top - bottom), nil)
            return (top - ceil(used.height) - 2, start + shown.length)
        }

        ctx.beginPDFPage(nil)
        drawFooter()
        var y = page.height - margin
        if let head = headImage {
            let s = scaled(head, maxWidth: width, maxHeight: 100)
            y = page.height - 40
            ctx.draw(head, in: CGRect(x: (page.width - s.width) / 2, y: y - s.height, width: s.width, height: s.height))
            y -= s.height + 16
        } else if chosen.head.length > 0 {
            y = draw(CTFramesetterCreateWithAttributedString(chosen.head as CFAttributedString), from: 0, top: y).y - 18
        }

        let mainSetter = CTFramesetterCreateWithAttributedString(chosen.main as CFAttributedString)
        var start = 0
        var pages = 1
        while start < chosen.main.length && pages < 20 {
            let step = draw(mainSetter, from: start, top: y)
            if step.next >= chosen.main.length {
                y = step.y
                start = step.next
                break
            }
            start = step.next
            ctx.endPDFPage()
            ctx.beginPDFPage(nil)
            drawFooter()
            y = page.height - margin
            pages += 1
        }

        if chosen.tail.length > 0 {
            let signSize = signImage.map { scaled($0, maxWidth: 180, maxHeight: 44) }
            let need = (signSize.map { $0.height + 6 } ?? size * 2.2) + height(chosen.tail, width: width)
            if y - need < bottom {
                ctx.endPDFPage()
                ctx.beginPDFPage(nil)
                drawFooter()
                y = page.height - margin
            }
            if let sign = signImage, let s = signSize {
                ctx.draw(sign, in: CGRect(x: margin, y: y - s.height - 3, width: s.width, height: s.height))
                y -= s.height + 6
            } else {
                y -= size * 2.2
            }
            _ = draw(CTFramesetterCreateWithAttributedString(chosen.tail as CFAttributedString), from: 0, top: y)
        }
        ctx.endPDFPage()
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
