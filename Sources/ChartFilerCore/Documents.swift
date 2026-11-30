import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Text with positions

/// One line of text on a page. `rect` is in the page's drawn space (points, origin bottom-left,
/// after the page's rotation), which is the space the redactor paints in.
public struct TextLine {
    public var page: Int
    public var text: String
    public var rect: CGRect

    public init(page: Int, text: String, rect: CGRect) {
        self.page = page; self.text = text; self.rect = rect
    }
}

public enum LineBuilder {
    /// PDFKit and OCR both return fragments (a table row often arrives as several pieces).
    /// Pieces on the same baseline become one line, left to right, joined by two spaces;
    /// lines are returned top to bottom.
    public static func merge(_ fragments: [TextLine]) -> [TextLine] {
        var out: [TextLine] = []
        let pages = Set(fragments.map { $0.page }).sorted()
        for p in pages {
            let frs = fragments
                .filter { $0.page == p && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .sorted { $0.rect.midY > $1.rect.midY }
            var groups: [[TextLine]] = []
            for f in frs {
                if let last = groups.last, let ref = last.first {
                    let tolerance = 0.6 * max(1, min(ref.rect.height, f.rect.height))
                    if abs(ref.rect.midY - f.rect.midY) <= tolerance {
                        groups[groups.count - 1].append(f)
                        continue
                    }
                }
                groups.append([f])
            }
            for g in groups {
                let sorted = g.sorted { $0.rect.minX < $1.rect.minX }
                let text = sorted
                    .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .joined(separator: "  ")
                let rect = sorted.dropFirst().reduce(sorted[0].rect) { $0.union($1.rect) }
                out.append(TextLine(page: p, text: text, rect: rect))
            }
        }
        return out
    }
}

// MARK: - What kind of document is it?

public enum DocKind: String, Codable {
    case eob, priorAuth, insuranceCard, general

    public var label: String {
        switch self {
        case .eob: return "EOB"
        case .priorAuth: return "Prior Auth"
        case .insuranceCard: return "Insurance Card"
        case .general: return "Document"
        }
    }
}

public enum Classifier {
    private static let eobStrong = [
        #"explanation\s+of\s+(?:benefits|payment)"#, #"remittance\s+advice"#, #"provider\s+remittance"#,
        #"\bPROV\s+PD\b"#, #"\bCLAIM\s+TOTALS\b"#, #"check\s*/\s*eft"#, #"electronic\s+remittance"#,
    ]
    private static let eobWeak = [
        #"\ballowed\b"#, #"co-?insurance|\bcoins\b"#, #"deductible|\bdeduct\b"#, #"patient\s+resp|pt\s+resp"#,
        #"\bICN\b|claim\s+(?:number|no\.?|#)"#, #"check\s+(?:number|no\.?|#|amount|date)"#, #"\bbilled\b"#,
        #"\bremark\s+codes?\b"#, #"amount\s+paid|paid\s+amount|net\s+payment"#,
    ]
    private static let authStrong = [
        #"prior\s+authori[sz]ation"#, #"pre-?authori[sz]ation"#, #"pre-?certification"#,
        #"authori[sz]ation\s+(?:number|no\.?|#|id)"#, #"auth\s*(?:number|no\.?|#)"#,
        #"notice\s+of\s+(?:approval|authori[sz]ation|determination)"#, #"referral\s+(?:number|#)"#,
        #"service\s+request\s+(?:number|#|id)"#,
    ]
    private static let authWeak = [
        #"\bapproved\b"#, #"medical\s+necessity"#, #"(?:units|visits)\s+(?:approved|authorized|requested)"#,
        #"effective\s+date|expiration\s+date|valid\s+(?:from|through)"#, #"\bdetermination\b"#,
        #"requesting\s+provider|servicing\s+provider"#, #"not\s+a\s+guarantee\s+of\s+payment"#,
    ]

    private static let cardStrong = [
        #"\brx\s*bin\b"#, #"\brx\s*pcn\b"#, #"\brx\s*gr(?:ou)?p\b"#, #"payer\s*id"#, #"medicare\s+health\s+insurance"#,
    ]
    private static let cardWeak = [
        #"member\s*(?:id|#|number|name)"#, #"subscriber\s*(?:id|#|number|name)"#, #"\bgroup\s*(?:number|no\.?|#|id)"#,
        #"co-?pay"#, #"(?:customer|member|provider)\s+services?"#, #"office\s+visit"#, #"\bPCP\b"#,
        #"\b(?:PPO|HMO|EPO)\b"#, #"medicare\s+number"#, #"\bpart\s+[ab]\b"#,
    ]

    /// How much a text looks like an insurance card (member, group and pharmacy numbers, copays).
    public static func cardScore(_ text: String) -> Int {
        cardStrong.filter { Rx.test($0, text) }.count * 3 + cardWeak.filter { Rx.test($0, text) }.count
    }

    public static func score(_ text: String) -> (eob: Int, auth: Int) {
        func s(_ strong: [String], _ weak: [String]) -> Int {
            strong.filter { Rx.test($0, text) }.count * 3 + weak.filter { Rx.test($0, text) }.count
        }
        return (s(eobStrong, eobWeak), s(authStrong, authWeak))
    }

    public static func classify(_ text: String) -> DocKind {
        let (e, a) = score(text)
        if e >= 4 && e > a { return .eob }
        if a >= 4 && a > e { return .priorAuth }
        // A card is short and is neither of the above. A longer page (a registration form also asks for
        // member and group numbers) counts only when it carries something printed on cards alone.
        if e < 4 && a < 4 && text.count < 2500 && cardScore(text) >= 4 {
            if text.count < 1200 || cardStrong.contains(where: { Rx.test($0, text) }) { return .insuranceCard }
        }
        return .general
    }
}

// MARK: - Which patients are in it, and where?

public struct PatientCandidate: Hashable {
    public var last: String
    public var first: String
    public var dob: SimpleDate?
    public var memberID: String?
    public var accountNumber: String?

    public init(last: String, first: String, dob: SimpleDate? = nil, memberID: String? = nil, accountNumber: String? = nil) {
        self.last = last; self.first = first; self.dob = dob; self.memberID = memberID; self.accountNumber = accountNumber
    }

    public var key: String { Names.norm(last) + "|" + Names.norm(first) }
}

/// One patient and the stretches of lines (indexes into the document's line list) that belong to them.
public struct PatientBlock {
    public var candidate: PatientCandidate
    public var ranges: [Range<Int>]

    public init(candidate: PatientCandidate, ranges: [Range<Int>]) {
        self.candidate = candidate; self.ranges = ranges
    }

    public var lineIndexes: [Int] { ranges.flatMap { Array($0) } }
}

public enum PatientFinder {
    private static let namePart = #"([A-Za-z][A-Za-z ,.'\-]{1,48}?)"#
    // The name ends at a wide gap, the next label, a digit, a colon, or the end of the line.
    private static let stop = #"(?=\s{2,}|\s+(?:dob|d\.o\.b|date|birth|member|subscriber|insured|claim|acct|account|acnt|patient|group|sex|gender|id|hic|mid|mbi|icn|policy|relationship|provider|page|plan|phone|address)\b|\s*[:#(\d]|\s*$)"#

    private static let medicare =
        #"^\s*NAME\s*:?\s*([A-Z][A-Z'\- ]*?)\s*,\s*([A-Z][A-Z'\-]*).*?\b(?:HIC|MID|MBI)\s*:?\s*([A-Z0-9]+)\s+ACNT\s*:?\s*(\S+)"#
    private static let tier1 = #"(?:patient(?:'s)?\s*name|patient)\s*[:#]\s*"# + namePart + stop
    private static let tier2 =
        #"(?:member\s*name|member|enrollee\s*name|enrollee|claimant\s*name|claimant|recipient\s*name|recipient|beneficiary\s*name|beneficiary)\s*[:#]\s*"#
        + namePart + stop
    private static let tier3 = #"^\s*name\s*[:#]\s*"# + namePart + stop

    static let dobPattern =
        #"(?:\bdob|d\.o\.b\.?|date\s*of\s*birth|birth\s*date|birthdate)\s*[:#]?\s*("# + Dates.pattern + ")"
    static let memberPattern =
        #"(?:member\s*(?:id|#|number|no\.?)|subscriber\s*(?:id|#|number)|insured\s*(?:id|#)|policy\s*(?:#|number|id)|\bhic\b|\bmbi\b|\bmid\b|medicare\s*(?:id|#|number))\s*[:#]?\s*([A-Z0-9][A-Z0-9\-]{4,19})"#
    static let accountPattern =
        #"(?:patient\s*(?:acct|account|control)\s*(?:#|no\.?|number|num)?|\bacnt\b|\bpcn\b)\s*[:#]?\s*([A-Z0-9][A-Z0-9\-]{2,19})"#

    private struct Anchor {
        var line: Int
        var candidate: PatientCandidate
    }

    private static func anchors(_ lines: [TextLine], pattern: String) -> [Anchor] {
        var out: [Anchor] = []
        for (i, l) in lines.enumerated() {
            guard let g = Rx.first(pattern, l.text), let raw = g[1], let n = Names.parse(raw) else { continue }
            out.append(Anchor(line: i, candidate: PatientCandidate(last: n.last, first: n.first)))
        }
        return out
    }

    private static func medicareAnchors(_ lines: [TextLine]) -> [Anchor] {
        var out: [Anchor] = []
        for (i, l) in lines.enumerated() {
            guard let g = Rx.first(medicare, l.text), let last = g[1], let first = g[2] else { continue }
            guard Names.norm(last).count >= 2, Names.norm(first).count >= 1 else { continue }
            out.append(Anchor(line: i, candidate: PatientCandidate(
                last: last.trimmingCharacters(in: .whitespaces), first: first,
                memberID: g[3], accountNumber: g[4])))
        }
        return out
    }

    private static func hasDigit(_ s: String) -> Bool { s.contains { $0.isNumber } }

    /// Patients named in the document, in order of first appearance, each with the lines that belong to them.
    /// A patient's stretch runs from the line that names them to the line that names the next patient.
    public static func blocks(in lines: [TextLine]) -> [PatientBlock] {
        var found = medicareAnchors(lines)
        if found.isEmpty { found = anchors(lines, pattern: tier1) }
        if found.isEmpty { found = anchors(lines, pattern: tier2) }
        if found.isEmpty { found = anchors(lines, pattern: tier3) }
        guard !found.isEmpty else { return [] }

        var order: [String] = []
        var byKey: [String: PatientBlock] = [:]
        for (n, a) in found.enumerated() {
            let end = n + 1 < found.count ? found[n + 1].line : lines.count
            var c = a.candidate
            // Details usually sit on the name line or just under it.
            let head = lines[a.line..<min(end, a.line + 8)].map { $0.text }.joined(separator: "\n")
            if c.dob == nil, let g = Rx.first(dobPattern, head), let d = Dates.parse(g[1] ?? "") { c.dob = d }
            if c.memberID == nil, let g = Rx.first(memberPattern, head), let v = g[1], hasDigit(v) { c.memberID = v }
            if c.accountNumber == nil, let g = Rx.first(accountPattern, head), let v = g[1], hasDigit(v) { c.accountNumber = v }

            if var b = byKey[c.key] {
                if b.candidate.dob == nil { b.candidate.dob = c.dob }
                if b.candidate.memberID == nil { b.candidate.memberID = c.memberID }
                if b.candidate.accountNumber == nil { b.candidate.accountNumber = c.accountNumber }
                if let lastRange = b.ranges.last, lastRange.upperBound == a.line {
                    b.ranges[b.ranges.count - 1] = lastRange.lowerBound..<end
                } else {
                    b.ranges.append(a.line..<end)
                }
                byKey[c.key] = b
            } else {
                order.append(c.key)
                byKey[c.key] = PatientBlock(candidate: c, ranges: [a.line..<end])
            }
        }
        return order.compactMap { byKey[$0] }
    }
}

// MARK: - What to keep and what to black out in one patient's copy

public struct CopyPlan {
    /// Pages to include, in order.
    public var pages: [Int]
    /// Indexes of the lines to black out (only lines on the included pages).
    public var redact: Set<Int>
}

public enum RedactionPlanner {
    /// The copy for `blocks[index]`: pages that mention this patient (plus cover pages that name nobody),
    /// with every other patient's lines blacked out. Shared lines above the first patient stay, unless
    /// they mention another patient by name, member ID or account number.
    public static func plan(lines: [TextLine], blocks: [PatientBlock], for index: Int) -> CopyPlan {
        let mine = Set(blocks[index].lineIndexes)
        let firstAnchor = blocks.flatMap { $0.ranges }.map { $0.lowerBound }.min() ?? lines.count

        var keep = Set(mine.map { lines[$0].page })
        var indexesByPage: [Int: [Int]] = [:]
        for i in lines.indices { indexesByPage[lines[i].page, default: []].append(i) }
        for (page, idx) in indexesByPage where idx.allSatisfy({ $0 < firstAnchor }) { keep.insert(page) }

        let me = blocks[index].candidate
        let others = blocks.enumerated().filter { $0.offset != index && $0.element.candidate.key != me.key }
            .map { $0.element.candidate }

        var redact = Set<Int>()
        for i in lines.indices where keep.contains(lines[i].page) {
            if i >= firstAnchor && !mine.contains(i) {
                redact.insert(i)
                continue
            }
            let letters = Names.norm(lines[i].text)
            let ids = alnumKey(lines[i].text)
            for o in others {
                let ol = Names.norm(o.last), of = Names.norm(o.first)
                var hit = ol.count + of.count >= 6 && letters.contains(ol) && letters.contains(of)
                if !hit, let m = o.memberID, alnumKey(m).count >= 6, ids.contains(alnumKey(m)) { hit = true }
                if !hit, let a = o.accountNumber, alnumKey(a).count >= 6, ids.contains(alnumKey(a)) { hit = true }
                if hit { redact.insert(i); break }
            }
        }
        return CopyPlan(pages: keep.sorted(), redact: redact)
    }
}
