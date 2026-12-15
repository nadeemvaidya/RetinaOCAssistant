import AppKit
import CoreText
import ImageIO
import LetterCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// A PDF on screen whose form boxes can be typed in. It is loaded once for each `id`, so what has been
/// typed stays when the rest of the window redraws. `register` is given a way to read the PDF as it stands.
struct EditablePDF: NSViewRepresentable {
    let id: UUID
    let data: Data
    /// Hands back a way to get the PDF as it stands on screen: `true` for one plain PDF, `false` for the
    /// PDF with its boxes still fillable.
    let register: (@escaping (Bool) -> Data?) -> Void

    final class Coordinator {
        var shown: UUID?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        load(view, context.coordinator)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if context.coordinator.shown != id { load(view, context.coordinator) }
    }

    private func load(_ view: PDFView, _ coordinator: Coordinator) {
        view.document = PDFDocument(data: data)
        coordinator.shown = id
        register { [weak view] plain in
            // Leaving the box being typed in puts its text into the document.
            view?.window?.makeFirstResponder(nil)
            guard let document = view?.document else { return nil }
            return plain ? DocPDF.finished(document: document) : document.dataRepresentation()
        }
    }
}

/// The PDF work for the visit documents: filling forms, short letters, joining, printing and saving.
enum DocPDF {
    // MARK: Forms

    /// A file from the chart as a PDF: a PDF as it is, a picture (JPEG, PNG, TIFF) on a page of its own,
    /// turned sideways when the picture is wider than it is tall. nil for anything else.
    static func asPDF(_ file: Data) -> Data? {
        if let doc = PDFDocument(data: file), doc.pageCount > 0 { return file }
        guard let source = CGImageSourceCreateWithData(file as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0, image.height > 0 else { return nil }
        let wide = image.width > image.height
        var box = CGRect(x: 0, y: 0, width: wide ? 792 : 612, height: wide ? 612 : 792)
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        let room = box.insetBy(dx: 18, dy: 18)
        let scale = min(room.width / CGFloat(image.width), room.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        ctx.beginPDFPage(nil)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height))
        ctx.endPDFPage()
        ctx.closePDF()
        return out as Data
    }

    /// Every word in a PDF, page after page. Empty for a scan.
    static func text(of pdf: Data) -> String {
        PDFDocument(data: pdf)?.string ?? ""
    }

    /// The names of a PDF form's fillable fields, in page order, each once.
    static func fieldNames(of pdf: Data) -> [String] {
        guard let doc = PDFDocument(data: pdf) else { return [] }
        var names: [String] = []
        var seen = Set<String>()
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations {
                guard let name = a.fieldName, !name.isEmpty, seen.insert(name).inserted else { continue }
                names.append(name)
            }
        }
        return names
    }

    /// The form with the given fields filled in (field name -> text). nil when the PDF cannot be opened.
    /// A check box is ticked when its text is yes, true, x or on. A box the template already has
    /// something in (the practice's own details, a box ticked in advance) is left exactly as it is.
    static func fill(_ pdf: Data, values: [String: String]) -> Data? {
        guard let doc = PDFDocument(data: pdf) else { return nil }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations {
                guard let name = a.fieldName, let value = values[name] else { continue }
                if a.widgetFieldType == .button {
                    if a.buttonWidgetState == .onState { continue }
                    if ["yes", "true", "x", "on"].contains(value.lowercased()) { a.buttonWidgetState = .onState }
                } else {
                    let already = (a.widgetStringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !already.isEmpty { continue }
                    a.widgetStringValue = value
                }
            }
        }
        return doc.dataRepresentation()
    }

    /// Draws every page of the given PDFs, in order, into one new PDF written by the system's own PDF
    /// writer. What was typed into a form's boxes becomes part of the page, as when a form is printed to
    /// PDF. The result is a plain PDF with no form in it, which every other program reads without trouble:
    /// a filled form saved as it stands is refused by DrChrono as malformed.
    /// Empty data when nothing could be drawn.
    private static func redraw(_ pdfs: [Data]) -> Data {
        redraw(documents: pdfs.compactMap { PDFDocument(data: $0) })
    }

    private static func redraw(documents: [PDFDocument]) -> Data {
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else { return Data() }
        var pages = 0
        for doc in documents {
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                // The crop box is what a reader shows and prints. Some forms (the DMV's DL 62) sit on a
                // sheet twice as wide and are cropped to the letter-size half; drawing the whole sheet
                // put the form on the left half of a landscape page.
                let bounds = page.bounds(for: .cropBox)
                let sideways = page.rotation % 180 != 0
                var box = CGRect(x: 0, y: 0, width: sideways ? bounds.height : bounds.width,
                                 height: sideways ? bounds.width : bounds.height)
                guard box.width > 0, box.height > 0 else { continue }
                ctx.beginPage(mediaBox: &box)
                ctx.saveGState()
                page.draw(with: .cropBox, to: ctx)
                ctx.restoreGState()
                ctx.endPage()
                pages += 1
            }
        }
        ctx.closePDF()
        return pages == 0 ? Data() : out as Data
    }

    /// A PDF ready to leave the app (printed, saved, emailed, faxed or filed in a chart): the same pages,
    /// with anything typed into a form made part of them. The PDF itself when it cannot be redrawn.
    static func finished(_ pdf: Data) -> Data {
        let drawn = redraw([pdf])
        return drawn.count > 200 ? drawn : pdf
    }

    /// The same, straight from a PDF that is open on screen, so nothing typed into it is lost on the way.
    static func finished(document: PDFDocument) -> Data? {
        let drawn = redraw(documents: [document])
        return drawn.count > 200 ? drawn : document.dataRepresentation()
    }

    /// Several forms one after another with their boxes still fillable, for showing on screen. (What leaves
    /// the app is redrawn as a plain PDF afterwards.) Empty data when none could be opened.
    static func joinEditable(_ pdfs: [Data]) -> Data {
        let out = PDFDocument()
        for data in pdfs {
            guard let doc = PDFDocument(data: data) else { continue }
            for i in 0..<doc.pageCount {
                if let page = doc.page(at: i), let copy = page.copy() as? PDFPage { out.insert(copy, at: out.pageCount) }
            }
        }
        return out.pageCount == 0 ? Data() : (out.dataRepresentation() ?? Data())
    }

    /// Several PDFs one after another, in the same plain form. Empty data when none could be opened.
    static func join(_ pdfs: [Data]) -> Data {
        redraw(pdfs)
    }

    // MARK: Short letters

    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let margin: CGFloat = 72

    // MARK: Letterhead and signature images

    /// Opens a picture file (PNG, JPEG, TIFF, HEIC, or the first page of a PDF).
    private static func open(_ url: URL) -> CGImage? {
        if url.pathExtension.lowercased() == "pdf" {
            guard let doc = CGPDFDocument(url as CFURL), let pdfPage = doc.page(at: 1) else { return nil }
            let box = pdfPage.getBoxRect(.cropBox)
            let scale: CGFloat = 3
            let w = Int(box.width * scale), h = Int(box.height * scale)
            guard w > 0, h > 0, w < 12000, h < 12000,
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(pdfPage)
            return ctx.makeImage()
        }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        return NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// The part of a picture that has anything in it, in the picture's own pixels (top-left origin).
    /// With `headerOnly`, a picture shaped like a whole page (a scanned letterhead sheet) gives only its
    /// top block: everything above the first wide blank band. nil when the picture is blank or unreadable.
    private static func inked(_ image: CGImage, headerOnly: Bool) -> CGRect? {
        guard image.width > 0, image.height > 0 else { return nil }
        let w = min(300, image.width)
        let h = max(1, Int((CGFloat(image.height) * CGFloat(w) / CGFloat(image.width)).rounded()))
        guard h <= 6000 else { return nil }
        var pixels = [UInt8](repeating: 255, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        // Row 0 of the bitmap is the top of the picture.
        func rowHasInk(_ r: Int) -> Bool {
            for x in 0..<w where pixels[r * w + x] < 205 { return true }
            return false
        }
        guard let first = (0..<h).first(where: rowHasInk), var last = (0..<h).last(where: rowHasInk) else { return nil }
        if headerOnly && CGFloat(image.height) / CGFloat(image.width) > 0.9 {
            let band = max(4, h / 20)
            var blank = 0
            for r in first...last {
                blank = rowHasInk(r) ? 0 : blank + 1
                if blank >= band {
                    last = r - blank
                    break
                }
            }
        }
        var left = w - 1, right = 0
        for r in first...max(first, last) {
            for x in 0..<w where pixels[r * w + x] < 205 {
                if x < left { left = x }
                if x > right { right = x }
            }
        }
        guard right >= left else { return nil }
        let k = CGFloat(image.width) / CGFloat(w)
        let pad = 4 * k
        let rect = CGRect(x: CGFloat(left) * k - pad, y: CGFloat(first) * k - pad,
                          width: CGFloat(right - left + 1) * k + 2 * pad,
                          height: CGFloat(max(first, last) - first + 1) * k + 2 * pad)
        return rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// A letterhead or signature picture with its blank margins cut away, so it is drawn at a useful size.
    static func picture(_ url: URL?, headerOnly: Bool) -> CGImage? {
        guard let url = url, let image = open(url) else { return nil }
        guard let box = inked(image, headerOnly: headerOnly), box.width >= 8, box.height >= 8,
              let cut = image.cropping(to: box.integral) else { return image }
        return cut
    }

    private static func text(_ lines: [(String, NSFont, NSTextAlignment)]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (i, line) in lines.enumerated() {
            let p = NSMutableParagraphStyle()
            p.alignment = line.2
            p.lineBreakMode = .byWordWrapping
            out.append(NSAttributedString(string: line.0 + (i == lines.count - 1 ? "" : "\n"), attributes: [
                .font: line.1, .paragraphStyle: p, .foregroundColor: NSColor.black]))
        }
        return out
    }

    /// Draws text downward from `top` and returns the y it ended at.
    private static func draw(_ string: NSAttributedString, in ctx: CGContext, top: CGFloat, bottom: CGFloat) -> CGFloat {
        guard string.length > 0, top > bottom else { return top }
        let setter = CTFramesetterCreateWithAttributedString(string as CFAttributedString)
        let width = page.width - 2 * margin
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                                CGSize(width: width, height: top - bottom), nil)
        let height = min(ceil(size.height) + 2, top - bottom)
        let rect = CGRect(x: margin, y: top - height, width: width, height: height)
        ctx.textMatrix = .identity
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil), ctx)
        return top - height
    }

    /// One US Letter page. `letterhead` (an image) replaces the typed practice name and address at the top;
    /// `signature` (an image) is drawn between the sign-off and the signer's name.
    static func letter(_ l: PlainLetter, letterhead: URL?, signature: URL?) -> Data {
        let data = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        let body = NSFont(name: "Helvetica", size: 12) ?? NSFont.systemFont(ofSize: 12)
        let title = NSFont(name: "Helvetica-Bold", size: 16) ?? NSFont.boldSystemFont(ofSize: 16)
        let small = NSFont(name: "Helvetica", size: 10) ?? NSFont.systemFont(ofSize: 10)
        let tiny = NSFont(name: "Helvetica", size: 8) ?? NSFont.systemFont(ofSize: 8)

        ctx.beginPDFPage(nil)
        let bottom = margin + (l.footer.isEmpty ? 0 : 36)
        var y = page.height - 48

        if let head = picture(letterhead, headerOnly: true) {
            // The whole width between the margins, at most 110 points tall.
            let scale = min((page.width - 2 * margin) / CGFloat(head.width), 110 / CGFloat(head.height))
            let w = CGFloat(head.width) * scale, h = CGFloat(head.height) * scale
            ctx.draw(head, in: CGRect(x: (page.width - w) / 2, y: y - h, width: w, height: h))
            y -= h + 24
        } else {
            var top: [(String, NSFont, NSTextAlignment)] = []
            if !l.practiceName.isEmpty { top.append((l.practiceName, title, .center)) }
            for line in l.practiceLines { top.append((line, small, .center)) }
            y = draw(text(top), in: ctx, top: y, bottom: bottom) - 30
        }

        var lines: [(String, NSFont, NSTextAlignment)] = [(l.date, body, .left), ("", body, .left)]
        for line in l.body { lines.append((line, body, .left)) }
        lines += [("", body, .left), (l.signOff, body, .left)]
        y = draw(text(lines), in: ctx, top: y, bottom: bottom)

        if let sig = picture(signature, headerOnly: false), y - 60 > bottom {
            let scale = min(180 / CGFloat(sig.width), 50 / CGFloat(sig.height))
            let w = CGFloat(sig.width) * scale, h = CGFloat(sig.height) * scale
            ctx.draw(sig, in: CGRect(x: margin, y: y - h - 4, width: w, height: h))
            y -= h + 8
        } else {
            y -= 36
        }
        _ = draw(text([(l.signer, body, .left)]), in: ctx, top: y, bottom: bottom)

        if !l.footer.isEmpty {
            _ = draw(text([(l.footer, tiny, .center)]), in: ctx, top: margin + 18, bottom: margin - 24)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    // MARK: Out of the app

    /// Shows the print dialog. true when it was printed, false when cancelled or it could not be opened.
    @MainActor
    static func printPDF(_ pdf: Data) -> Bool {
        guard let doc = PDFDocument(data: pdf) else { return false }
        let info = NSPrintInfo()
        info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
        guard let op = doc.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else { return false }
        return op.run()
    }

    /// Asks where to save. The URL it was written to, or nil when cancelled or the write failed.
    @MainActor
    static func save(_ pdf: Data, suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = suggestedName
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try pdf.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// Asks for one file. `images` allows pictures as well as PDFs (a letterhead, a signature).
    @MainActor
    static func chooseFile(images: Bool = false, csv: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = csv ? [.commaSeparatedText, .tabSeparatedText, .plainText]
            : images ? [.png, .jpeg, .tiff, .pdf] : [.pdf]
        return panel.runModal() == .OK ? panel.url : nil
    }
}
