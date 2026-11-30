import AppKit
import ChartFilerCore
import PDFKit
import Vision

struct LoadedPDF {
    let url: URL
    let doc: PDFDocument
    /// Every line of text, top to bottom, page by page, with where it sits on the drawn page.
    let lines: [TextLine]
    let ocrPages: Int
}

enum PDFWork {
    /// 200 dots per inch: sharp enough to read and to OCR.
    static let scale: CGFloat = 200.0 / 72.0

    /// The size of the page as it is drawn (after its rotation), in points.
    static func drawnSize(_ page: PDFPage) -> CGSize {
        let box = page.bounds(for: .mediaBox)
        let rot = ((page.rotation % 360) + 360) % 360
        return (rot == 90 || rot == 270) ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// The page as a picture, optionally with black boxes painted over it.
    /// `rects` are in drawn-page points with the origin at the bottom left.
    static func render(_ page: PDFPage, blackOut rects: [CGRect] = []) -> CGImage? {
        let size = drawnSize(page)
        let w = Int((size.width * scale).rounded())
        let h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, w < 20_000, h < 20_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.saveGState()
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for r in rects { ctx.fill(r) }
        return ctx.makeImage()
    }

    /// Text recognition on a picture. Boxes come back as fractions of the picture (origin bottom left).
    static func ocr(_ image: CGImage) -> [(text: String, box: CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        var out: [(text: String, box: CGRect)] = []
        for o in request.results ?? [] {
            if let best = o.topCandidates(1).first { out.append((best.string, o.boundingBox)) }
        }
        return out
    }

    private static func ocrFragments(_ page: PDFPage, index: Int) -> [TextLine] {
        guard let image = render(page) else { return [] }
        let size = drawnSize(page)
        return ocr(image).map { piece in
            TextLine(page: index, text: piece.text,
                     rect: CGRect(x: piece.box.minX * size.width, y: piece.box.minY * size.height,
                                  width: piece.box.width * size.width, height: piece.box.height * size.height))
        }
    }

    private static func textFragments(_ page: PDFPage, index: Int) -> [TextLine] {
        guard let selection = page.selection(for: page.bounds(for: .mediaBox)) else { return [] }
        var out: [TextLine] = []
        for line in selection.selectionsByLine() {
            guard let s = line.string, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            out.append(TextLine(page: index, text: s, rect: line.bounds(for: page)))
        }
        return out
    }

    static func load(_ url: URL) throws -> LoadedPDF {
        guard let doc = PDFDocument(url: url) else { throw DCError.unexpected("the file is not a readable PDF") }
        if doc.isLocked { throw DCError.unexpected("the PDF is password-protected") }
        var fragments: [TextLine] = []
        var ocrPages = 0
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let upright = page.rotation % 360 == 0 && box.origin == .zero
            let letters = (page.string ?? "").filter { $0.isLetter || $0.isNumber }.count
            // The PDF's own text is used only where its positions are certain to line up with the
            // drawn page. Scans, rotated pages and pages with a shifted origin are read by OCR from
            // the drawn picture, so every box is where the eye sees the text.
            if letters >= 30 && upright {
                fragments += textFragments(page, index: i)
            } else {
                fragments += ocrFragments(page, index: i)
                ocrPages += 1
            }
        }
        return LoadedPDF(url: url, doc: doc, lines: LineBuilder.merge(fragments), ocrPages: ocrPages)
    }

    /// The first two pages as JPEG pictures, base64-encoded: the front and back of an insurance card.
    static func cardImages(_ url: URL) -> [String] {
        guard let doc = PDFDocument(url: url) else { return [] }
        var out: [String] = []
        for i in 0..<min(2, doc.pageCount) {
            guard let page = doc.page(at: i), let image = render(page),
                  let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else { continue }
            out.append(jpeg.base64EncodedString())
        }
        return out
    }

    /// Full-width bands covering the lines to black out on one page. Lines that follow one another
    /// are covered as one band, so whatever sits between them (stamps, handwriting) goes too.
    static func bands(_ lines: [TextLine], redact: Set<Int>, page: Int, width: CGFloat) -> [CGRect] {
        let idx = redact.filter { lines[$0].page == page }.sorted()
        var out: [CGRect] = []
        var run: [Int] = []
        func close() {
            guard let first = run.first else { return }
            var r = lines[first].rect
            for i in run.dropFirst() { r = r.union(lines[i].rect) }
            out.append(CGRect(x: 0, y: r.minY - 3, width: width, height: r.height + 6))
            run = []
        }
        for i in idx {
            if let last = run.last, i != last + 1 { close() }
            run.append(i)
        }
        close()
        return out
    }

    /// Writes one patient's copy. Pages with nothing to hide are copied as they are; pages with
    /// something to hide are turned into pictures with black boxes, so the hidden text is gone from
    /// the file, not just covered. Each such page is then read back by OCR: if another patient's
    /// name or ID can still be read, the copy is refused.
    static func writeCopy(of pdf: LoadedPDF, plan: CopyPlan, others: [PatientCandidate], to out: URL) throws {
        let result = PDFDocument()
        for p in plan.pages {
            guard let page = pdf.doc.page(at: p) else { continue }
            let rects = bands(pdf.lines, redact: plan.redact, page: p, width: drawnSize(page).width)
            if rects.isEmpty {
                guard let copy = page.copy() as? PDFPage else { throw DCError.unexpected("a page could not be copied") }
                result.insert(copy, at: result.pageCount)
                continue
            }
            guard let image = render(page, blackOut: rects) else {
                throw DCError.unexpected("a page could not be drawn for redaction")
            }
            let visible = ocr(image).map { $0.text }.joined(separator: " ")
            let letters = Names.norm(visible)
            let ids = alnumKey(visible)
            for o in others {
                let last = Names.norm(o.last), first = Names.norm(o.first)
                var leak = last.count + first.count >= 6 && letters.contains(last) && letters.contains(first)
                if !leak, let m = o.memberID, alnumKey(m).count >= 6, ids.contains(alnumKey(m)) { leak = true }
                if !leak, let a = o.accountNumber, alnumKey(a).count >= 6, ids.contains(alnumKey(a)) { leak = true }
                if leak { throw DCError.unexpected("another patient's details were still readable after redaction") }
            }
            guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]),
                  let picture = NSImage(data: jpeg) else {
                throw DCError.unexpected("a redacted page could not be saved")
            }
            picture.size = drawnSize(page)
            guard let newPage = PDFPage(image: picture) else {
                throw DCError.unexpected("a redacted page could not be saved")
            }
            result.insert(newPage, at: result.pageCount)
        }
        guard result.pageCount > 0, result.write(to: out) else {
            throw DCError.unexpected("the redacted copy could not be written")
        }
    }
}
