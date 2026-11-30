import Foundation

// MARK: - Explanation of benefits

public struct EOBLine {
    public var dos: SimpleDate?
    public var code: String
    public var modifiers: [String] = []
    public var billed: Decimal?
    public var allowed: Decimal?
    public var deductible: Decimal?
    public var coinsurance: Decimal?
    public var copay: Decimal?
    public var adjustment: Decimal?
    public var patientResp: Decimal?
    public var paid: Decimal?
    public var reasons: [String] = []
    /// true when every amount on the line could be assigned to a known column
    public var mapped = false

    public init(dos: SimpleDate?, code: String) {
        self.dos = dos; self.code = code
    }
}

public struct EOBClaim {
    /// Index of the patient block this claim was read from.
    public var blockIndex: Int
    public var claimNumber: String?
    public var lines: [EOBLine] = []
    public var patientResp: Decimal?

    public var paid: Decimal { lines.compactMap { $0.paid }.reduce(0, +) }
    public var serviceDates: [SimpleDate] {
        var out: [SimpleDate] = []
        for d in lines.compactMap({ $0.dos }) where !out.contains(d) { out.append(d) }
        return out
    }
    public var codes: Set<String> { Set(lines.map { $0.code }) }
}

public struct EOBHeader {
    public var payer: String?
    public var trace: String?
    public var checkDate: SimpleDate?
    public var total: Decimal?
    /// DrChrono's values: "CHK", "ACH", "VPAY" or "" when unknown.
    public var method = ""
}

public struct ParsedEOB {
    public var header: EOBHeader
    public var claims: [EOBClaim]
    /// Reasons the numbers should not be trusted without a person looking.
    public var doubts: [String]

    public var sumOfPayments: Decimal { claims.map { $0.paid }.reduce(0, +) }
}

public enum EOBParser {
    enum Field { case billed, allowed, deductible, coinsurance, copay, adjustment, paid, patientResp }

    private static let knownPayers = [
        "Noridian", "Novitas", "Palmetto", "Aetna", "Anthem", "Blue Cross", "Blue Shield", "BCBS",
        "Cigna", "UnitedHealthcare", "United Healthcare", "UHC", "Humana", "Kaiser", "Health Net", "Molina",
        "Tricare", "Medi-Cal", "Medicaid", "Regence", "Premera", "Moda", "Providence", "PacificSource",
        "Oscar", "AARP", "UMR", "Meritain", "GEHA", "Mutual of Omaha", "Wellcare", "Centene", "Ambetter",
        "CareSource", "Highmark", "Devoted", "Alignment", "SCAN Health", "Clover", "Bright Health", "Tufts",
        // Last, so "Aetna Medicare" is read as Aetna.
        "Medicare",
    ]

    // MARK: header

    static func parseHeader(full: String, preamble: String, firstLines: [String]) -> EOBHeader {
        var h = EOBHeader()

        let tracePattern =
            #"(?:check\s*/\s*eft|eft\s*/\s*check|check|chk|eft|trace|payment)\s*(?:trace\s*)?(?:number|num|nbr|no\.?|#)\s*[:#]?\s*([A-Z0-9][A-Z0-9\-]{3,29})"#
        for source in [preamble, full] where h.trace == nil {
            for g in Rx.all(tracePattern, source) {
                if let v = g[1], v.contains(where: { $0.isNumber }) { h.trace = v; break }
            }
        }

        let datePattern =
            #"(?:check|chk|payment|eft|paid|issued?|remit(?:tance)?(?:\s*advice)?)\s*date\s*[:#]?\s*("# + Dates.pattern + ")"
        if let g = Rx.first(datePattern, preamble) ?? Rx.first(datePattern, full) {
            h.checkDate = Dates.parse(g[1] ?? "")
        }
        if h.checkDate == nil,
           let g = Rx.first(#"\bdate\s*[:#]\s*("# + Dates.pattern + ")", firstLines.joined(separator: "\n")) {
            h.checkDate = Dates.parse(g[1] ?? "")
        }

        let totalPattern =
            #"(?:check|chk|eft|payment|net|total|amount)\s*(?:amount|amt|total|paid|payment|pd)(?:\s*(?:amount|amt))?\s*[:#]?\s*("#
            + Money.pattern + ")"
        if let g = Rx.first(totalPattern, preamble) {
            h.total = Money.parse(g[1] ?? "")
        } else if let g = Rx.all(totalPattern, full).last {
            // No total above the first patient: the grand total is normally the last one printed.
            h.total = Money.parse(g[1] ?? "")
        }

        let top = firstLines.joined(separator: "\n")
        for name in knownPayers {
            if Rx.test(#"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\b"#, top) { h.payer = name; break }
        }
        if h.payer == nil {
            for name in knownPayers {
                if Rx.test(#"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\b"#, full) { h.payer = name; break }
            }
        }

        if Rx.test(#"virtual\s*(?:credit\s*)?card|\bvpay\b|\bvcp\b"#, full) {
            h.method = "VPAY"
        } else if Rx.test(#"\beft\b|\bach\b|electronic\s+funds|direct\s+deposit"#, full) {
            h.method = "ACH"
        } else if Rx.test(#"\bcheck\b|\bchk\b"#, full) {
            h.method = "CHK"
        }
        return h
    }

    // MARK: columns

    /// The amount columns of the first table heading found, left to right.
    static func columnOrder(_ texts: [String]) -> [Field] {
        let scan =
            #"(pt\.?\s*resp\w*|patient\s*resp\w*|member\s*resp\w*|you\s*owe|patient\s*owes)|(non-?covered|not\s+covered|disallow\w*|adjust\w*|discount\w*|contract\w*|write-?off|reduction|grp/rc|rc-amt)|(bill\w*|charge\w*|submitted)|(allow\w*|eligible|approved)|(deduct\w*|\bded\b)|(co-?ins\w*)|(co-?pay\w*)|(prov\s*pd|paid|payment|benefit\w*|\bnet\b)"#
        let fields: [Field] = [.patientResp, .adjustment, .billed, .allowed, .deductible, .coinsurance, .copay, .paid]
        for t in texts {
            // A heading has no amounts of its own.
            if !Money.findAll(t).isEmpty { continue }
            var order: [Field] = []
            for g in Rx.all(scan, t) {
                for (n, f) in fields.enumerated() where g[n + 1] != nil {
                    if order.last != f { order.append(f) }
                }
            }
            var seen = Set<String>()
            let distinct = order.filter { seen.insert("\($0)").inserted }
            if distinct.count >= 3 && distinct.count == order.count
                && (order.contains(.billed) || order.contains(.paid)) {
                return order
            }
        }
        return []
    }

    // MARK: service lines

    private static func reasons(in s: String) -> [String] {
        var out: [String] = []
        for g in Rx.all(#"\b(CO|PR|OA|PI|CR)\s?-?\s?([A-Z]?\d{1,3})\b"#, s, caseSensitive: true) {
            let r = "\(g[1] ?? "")-\(g[2] ?? "")"
            if !out.contains(r) { out.append(r) }
        }
        return out
    }

    private static func assign(_ line: inout EOBLine, _ field: Field, _ v: Decimal) {
        switch field {
        case .billed: line.billed = v
        case .allowed: line.allowed = v
        case .deductible: line.deductible = v
        case .coinsurance: line.coinsurance = v
        case .copay: line.copay = v
        case .adjustment: line.adjustment = v
        case .paid: line.paid = v
        case .patientResp: line.patientResp = v
        }
    }

    /// A Medicare standard paper remittance line:
    /// PERF-PROV  SERV-DATE(MMDD MMDDYY)  POS  NOS  PROC  MODS  BILLED  ALLOWED  DEDUCT  COINS  [GRP/RC-AMT]  PROV-PD
    static func medicareLine(_ t: String) -> EOBLine? {
        let p = #"^\s*\d{10}\s+\d{4}\s+(\d{6})\s+\d{1,2}\s+\d+(?:\.\d+)?\s+([A-Z0-9]{5})((?:\s+[A-Z0-9]{2})*?)\s+(-?\(?\d[\d,]*\.\d{2}.*)$"#
        guard let g = Rx.first(p, t), let code = g[2], let rest = g[4] else { return nil }
        var line = EOBLine(dos: Dates.parseCompact(g[1] ?? ""), code: code.uppercased())
        line.modifiers = (g[3] ?? "").split(separator: " ").map { String($0).uppercased() }
        line.reasons = reasons(in: rest)
        let a = Money.findAll(rest)
        if a.count == 5 {
            line.billed = a[0]; line.allowed = a[1]; line.deductible = a[2]; line.coinsurance = a[3]; line.paid = a[4]
            line.mapped = true
        } else if a.count == 6 {
            line.billed = a[0]; line.allowed = a[1]; line.deductible = a[2]; line.coinsurance = a[3]
            line.adjustment = a[4]; line.paid = a[5]
            line.mapped = true
        } else if a.count >= 2 {
            line.billed = a[0]; line.paid = a[a.count - 1]
        } else {
            return nil
        }
        return line
    }

    /// Any other payer: a line with a service date, a procedure code and at least two amounts.
    static func genericLine(_ t: String, columns: [Field]) -> EOBLine? {
        let dates = Dates.findAll(t)
        guard let dos = dates.first else { return nil }
        let amounts = Money.findAll(t)
        guard amounts.count >= 2 else { return nil }
        // The code is looked for after the dates are blanked out, so a year is never taken for one.
        let withoutDates = Rx.make(Dates.pattern).stringByReplacingMatches(
            in: t, options: [], range: NSRange(location: 0, length: (t as NSString).length), withTemplate: " ")
        guard let g = Rx.first(#"(?<![A-Z0-9.\-/$,])(\d{4}[0-9A-Z]|[A-Z]\d{4})(?![A-Z0-9.\-/,]|\.\d)"#, withoutDates, caseSensitive: true),
              let code = g[1] else { return nil }
        var line = EOBLine(dos: dos, code: code)
        line.reasons = reasons(in: t)
        if !columns.isEmpty && columns.count == amounts.count {
            for (f, v) in zip(columns, amounts) { assign(&line, f, v) }
            line.mapped = line.paid != nil
        } else {
            line.billed = amounts[0]
            line.paid = amounts[amounts.count - 1]
        }
        return line
    }

    // MARK: whole document

    public static func parse(lines: [TextLine], blocks: [PatientBlock]) -> ParsedEOB {
        let texts = lines.map { $0.text }
        let full = texts.joined(separator: "\n")
        let firstAnchor = blocks.flatMap { $0.ranges }.map { $0.lowerBound }.min() ?? texts.count
        let preamble = texts[0..<firstAnchor].joined(separator: "\n")
        let header = parseHeader(full: full, preamble: preamble, firstLines: Array(texts.prefix(12)))
        let columns = columnOrder(texts)

        var claims: [EOBClaim] = []
        for (bi, b) in blocks.enumerated() {
            var claim = EOBClaim(blockIndex: bi)
            for i in b.lineIndexes {
                let t = texts[i]
                if let l = medicareLine(t) ?? genericLine(t, columns: columns) {
                    claim.lines.append(l)
                    continue
                }
                if claim.claimNumber == nil,
                   let g = Rx.first(#"(?:\bICN|\bDCN|claim\s*(?:number|no\.?|#|id)|control\s*(?:number|no\.?|#))\s*[:#]?\s*([A-Z0-9][A-Z0-9\-]{5,24})"#, t),
                   let v = g[1], v.contains(where: { $0.isNumber }) {
                    claim.claimNumber = v
                }
                if claim.patientResp == nil,
                   let g = Rx.first(#"(?:PT\s*RESP|patient\s*responsibility|member\s*responsibility|you\s*(?:may\s*)?owe|patient\s*owes|amount\s*you\s*owe)[^\d\-(]{0,25}("#
                                    + Money.pattern + ")", t) {
                    claim.patientResp = Money.parse(g[1] ?? "")
                }
            }
            if claim.patientResp == nil {
                let parts = claim.lines.flatMap { [$0.patientResp, $0.deductible, $0.coinsurance, $0.copay] }.compactMap { $0 }
                let direct = claim.lines.compactMap { $0.patientResp }
                if !direct.isEmpty {
                    claim.patientResp = direct.reduce(0, +)
                } else if !parts.isEmpty {
                    claim.patientResp = parts.reduce(0, +)
                }
            }
            claims.append(claim)
        }

        var doubts: [String] = []
        let unmapped = claims.flatMap { $0.lines }.filter { !$0.mapped }.count
        if unmapped > 0 { doubts.append("the amount columns could not be identified on \(unmapped) service line(s)") }
        let empty = claims.filter { $0.lines.isEmpty }.count
        if empty > 0 { doubts.append("no service lines were found for \(empty) patient(s)") }
        if header.trace == nil { doubts.append("the check / EFT number was not found") }
        if let total = header.total {
            let sum = claims.map { $0.paid }.reduce(0, +)
            if abs(sum - total) > Decimal(string: "0.005")! {
                doubts.append("the line payments (\(Money.format(sum))) do not add up to the check total (\(Money.format(total)))")
            }
        }
        return ParsedEOB(header: header, claims: claims, doubts: doubts)
    }

    /// The text of the billing note for one visit. Codes and amounts only: no patient identifiers.
    public static func noteText(header: EOBHeader, claim: EOBClaim, lines: [EOBLine]) -> String {
        var head = "EOB"
        if let p = header.payer { head += " " + p }
        if let t = header.trace { head += ", check/EFT " + t }
        if let d = header.checkDate { head += ", dated " + d.us }
        if let c = claim.claimNumber { head += ", claim " + c }
        var rows: [String] = []
        for l in lines {
            var r = l.code
            if !l.modifiers.isEmpty { r += "-" + l.modifiers.joined(separator: "-") }
            func add(_ label: String, _ v: Decimal?) { if let v = v { r += " \(label) \(Money.format(v))" } }
            add("billed", l.billed); add("allowed", l.allowed); add("deductible", l.deductible)
            add("coinsurance", l.coinsurance); add("copay", l.copay); add("adjustment", l.adjustment)
            add("pt resp", l.patientResp); add("PAID", l.paid)
            if !l.reasons.isEmpty { r += " [" + l.reasons.joined(separator: ", ") + "]" }
            rows.append(r)
        }
        var text = head + ": " + rows.joined(separator: "; ")
        if let pr = claim.patientResp { text += ". Patient responsibility on this claim: " + Money.format(pr) }
        text += ". Read from the paper EOB by ChartFiler - payments still need to be posted."
        return text
    }
}

// MARK: - Prior authorization

public struct PriorAuth: Codable, Equatable {
    public var authNumber: String?
    public var referenceNumber: String?
    public var status: String?
    public var startDate: SimpleDate?
    public var endDate: SimpleDate?
    public var visits: Int?
    public var units: Int?
    public var codes: [String] = []
    public var payer: String?

    public init() {}

    /// Short text for the DrChrono document description.
    public var summary: String {
        var s = "Prior Auth " + (authNumber ?? "(number not read)")
        if let a = startDate, let b = endDate { s += " \(a.us)-\(b.us)" }
        else if let b = endDate { s += " exp \(b.us)" }
        if let st = status { s += " " + st }
        return s
    }
}

public enum PriorAuthParser {
    private static func number(_ labels: String, _ text: String) -> String? {
        let p = "(?:" + labels + #")\s*(?:reference\s*)?(?:number|num|nbr|no\.?|#|id)\s*[:#]?\s*#?\s*([A-Z0-9][A-Z0-9\-]{4,24})"#
        for g in Rx.all(p, text) {
            if let v = g[1], v.contains(where: { $0.isNumber }) { return v }
        }
        return nil
    }

    public static func parse(_ text: String) -> PriorAuth {
        var a = PriorAuth()
        a.authNumber = number(#"prior\s*authori[sz]ation|pre-?authori[sz]ation|authori[sz]ation|pre-?auth|\bauth|pre-?cert(?:ification)?|certification|approval|referral"#, text)
        a.referenceNumber = number(#"reference|tracking|case|service\s*request|request|confirmation"#, text)
        if a.authNumber == nil { a.authNumber = a.referenceNumber; a.referenceNumber = nil }

        if Rx.test(#"partial(?:ly)?\s+(?:approv|authoriz)"#, text) {
            a.status = "Partially approved"
        } else if Rx.test(#"\bdenied\b|\bdenial\b|not\s+(?:been\s+)?(?:approved|authorized)|adverse\s+determination"#, text) {
            a.status = "Denied"
        } else if Rx.test(#"\bapproved\b|\bapproval\b|has\s+been\s+authorized|\bauthorized\b"#, text) {
            a.status = "Approved"
        } else if Rx.test(#"\bpend(?:ed|ing)\b|under\s+review"#, text) {
            a.status = "Pending"
        }

        let d = "(" + Dates.pattern + ")"
        let sep = #"\s*(?:-|–|—|to|through|thru|until)\s*"#
        let labelled = #"(?:effective|valid|approved|authori[sz]ed|authori[sz]ation|auth|service|coverage)\s*(?:dates?|period|range|from)?\s*[:#]?\s*(?:from\s*)?"#
        if let g = Rx.first(labelled + d + sep + d, text) ?? Rx.first(d + sep + d, text) {
            a.startDate = Dates.parse(g[1] ?? ""); a.endDate = Dates.parse(g[2] ?? "")
        }
        if a.startDate == nil,
           let g = Rx.first(#"(?:start\s*date|effective\s*date|valid\s*from|begin(?:ning)?\s*date|from\s*date)\s*[:#]?\s*"# + d, text) {
            a.startDate = Dates.parse(g[1] ?? "")
        }
        if a.endDate == nil,
           let g = Rx.first(#"(?:end\s*date|expiration\s*date|expires?(?:\s*on)?|valid\s*(?:through|thru|until|to)|thru\s*date|through\s*date|to\s*date)\s*[:#]?\s*"# + d, text) {
            a.endDate = Dates.parse(g[1] ?? "")
        }
        if let s = a.startDate, let e = a.endDate, e < s { a.startDate = e; a.endDate = s }

        func count(_ noun: String) -> Int? {
            let after = "(?:" + noun + #")\s*(?:approved|authori[sz]ed|allowed)?\s*[:#]?\s*(\d{1,3})\b(?![/\-.\d])"#
            let before = #"(?<![/\-.\d])\b(\d{1,3})\s*(?:"# + noun + #")\b"#
            if let g = Rx.first(after, text), let n = Int(g[1] ?? "") { return n }
            if let g = Rx.first(before, text), let n = Int(g[1] ?? "") { return n }
            return nil
        }
        a.visits = count(#"visits?|treatments?|sessions?|injections?"#)
        a.units = count(#"units?|quantity|qty|doses?"#)

        var codes: [String] = []
        func take(_ s: String, _ p: String) {
            for g in Rx.all(p, s, caseSensitive: true) {
                if let c = g[1], !codes.contains(c) { codes.append(c) }
            }
        }
        // Drug and supply codes are unmistakable wherever they appear.
        take(text, #"(?<![A-Z0-9])([JQC]\d{4})(?![A-Z0-9])"#)
        // Five-digit codes only on lines that say they are procedure codes.
        for l in text.components(separatedBy: "\n") where Rx.test(#"\bcpt\b|hcpcs|procedure|service\s*code|\bcodes?\b"#, l) {
            take(l, #"(?<![A-Z0-9.\-/$])(\d{4}[0-9A-Z]|[A-Z]\d{4})(?![A-Z0-9.\-/]|\.\d)"#)
        }
        a.codes = codes

        for name in ["Aetna", "Anthem", "Blue Cross", "Blue Shield", "Cigna", "UnitedHealthcare",
                     "United Healthcare", "Humana", "Kaiser", "Health Net", "Molina", "Tricare", "Medi-Cal",
                     "Regence", "Premera", "Moda", "Providence", "PacificSource", "Wellcare", "Devoted",
                     "Alignment", "SCAN Health", "eviCore", "Carelon", "AIM Specialty", "Noridian", "Medicare"] {
            if Rx.test(#"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\b"#, text) { a.payer = name; break }
        }
        return a
    }

    /// What must be right before the parsed details are trusted without a look.
    public static func doubts(_ a: PriorAuth) -> [String] {
        var out: [String] = []
        if a.authNumber == nil { out.append("the authorization number could not be read") }
        if a.endDate == nil { out.append("the authorization dates could not be read") }
        return out
    }
}
