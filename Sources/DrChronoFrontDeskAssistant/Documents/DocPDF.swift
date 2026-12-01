import AppKit
import CoreText
import LetterCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// A PDF on screen whose form boxes can be typed in. It is loaded once for each `id`, so what has been
/// typed stays when the rest of the window redraws. `register` is given a way to read the PDF as it stands.
struct EditablePDF: NSViewRepresentable {
    let id: UUID
    let data: Data
    let register: (@escaping () -> Data?) -> Void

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
        register { [weak view] in
            // Leaving the box being typed in puts its text into the document.
            view?.window?.makeFirstResponder(nil)
            return view?.document?.dataRepresentation()
        }
    }
}

/// The PDF work for the visit documents: filling forms, short letters, joining, printing and saving.
enum DocPDF {
    // MARK: Forms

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
    /// A check box is ticked when its text is yes, true, x or on.
    static func fill(_ pdf: Data, values: [String: String]) -> Data? {
        guard let doc = PDFDocument(data: pdf) else { return nil }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations {
                guard let name = a.fieldName, let value = values[name] else { continue }
                if a.widgetFieldType == .button {
                    let on = ["yes", "true", "x", "on"].contains(value.lowercased())
                    a.buttonWidgetState = on ? .onState : .offState
                } else {
                    a.widgetStringValue = value
                }
            }
        }
        return doc.dataRepresentation()
    }

    /// Several PDFs one after another. Empty data when none could be opened.
    static func join(_ pdfs: [Data]) -> Data {
        let out = PDFDocument()
        for data in pdfs {
            guard let doc = PDFDocument(data: data) else { continue }
            for i in 0..<doc.pageCount {
                if let page = doc.page(at: i), let copy = page.copy() as? PDFPage {
                    out.insert(copy, at: out.pageCount)
                }
            }
        }
        return out.pageCount == 0 ? Data() : (out.dataRepresentation() ?? Data())
    }

    // MARK: Short letters

    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let margin: CGFloat = 72

    private static func image(_ url: URL?) -> CGImage? {
        guard let url = url, let image = NSImage(contentsOf: url) else { return nil }
        var rect = CGRect(origin: .zero, size: CGSize(width: image.size.width * 3, height: image.size.height * 3))
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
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

        if let head = image(letterhead) {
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

        if let sig = image(signature), y - 60 > bottom {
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
