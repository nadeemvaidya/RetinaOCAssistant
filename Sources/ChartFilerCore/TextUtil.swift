import Foundation

// MARK: - Regular expressions

/// Small wrapper around NSRegularExpression. Patterns are constants in this code base;
/// a pattern that fails to compile becomes a never-matching one instead of crashing.
public enum Rx {
    private static var cache: [String: NSRegularExpression] = [:]
    private static let lock = NSLock()
    public private(set) static var badPatterns: [String] = []

    public static func make(_ pattern: String, caseSensitive: Bool = false) -> NSRegularExpression {
        let key = (caseSensitive ? "S|" : "I|") + pattern
        lock.lock(); defer { lock.unlock() }
        if let r = cache[key] { return r }
        var opts: NSRegularExpression.Options = [.anchorsMatchLines]
        if !caseSensitive { opts.insert(.caseInsensitive) }
        let r: NSRegularExpression
        if let ok = try? NSRegularExpression(pattern: pattern, options: opts) {
            r = ok
        } else {
            badPatterns.append(pattern)
            r = try! NSRegularExpression(pattern: "(?!)", options: [])
        }
        cache[key] = r
        return r
    }

    private static func groups(_ m: NSTextCheckingResult, _ ns: NSString) -> [String?] {
        (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    /// Every match; each is its capture groups (index 0 = the whole match, missing groups nil).
    public static func all(_ pattern: String, _ s: String, caseSensitive: Bool = false) -> [[String?]] {
        let ns = s as NSString
        return make(pattern, caseSensitive: caseSensitive)
            .matches(in: s, options: [], range: NSRange(location: 0, length: ns.length))
            .map { groups($0, ns) }
    }

    public static func first(_ pattern: String, _ s: String, caseSensitive: Bool = false) -> [String?]? {
        let ns = s as NSString
        guard let m = make(pattern, caseSensitive: caseSensitive)
            .firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        return groups(m, ns)
    }

    public static func test(_ pattern: String, _ s: String, caseSensitive: Bool = false) -> Bool {
        first(pattern, s, caseSensitive: caseSensitive) != nil
    }
}

// MARK: - Dates

public struct SimpleDate: Hashable, Codable, Comparable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init?(year: Int, month: Int, day: Int) {
        guard (1900...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        var c = DateComponents()
        c.year = year; c.month = month; c.day = day
        let cal = Calendar(identifier: .gregorian)
        guard let d = cal.date(from: c) else { return nil }
        let back = cal.dateComponents([.year, .month, .day], from: d)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        self.year = year; self.month = month; self.day = day
    }

    public init(_ date: Date) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        year = c.year ?? 2000; month = c.month ?? 1; day = c.day ?? 1
    }

    /// 2026-01-05
    public var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }
    /// 01/05/2026
    public var us: String { String(format: "%02d/%02d/%04d", month, day, year) }
    public var description: String { iso }

    public static func < (a: SimpleDate, b: SimpleDate) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }
}

public enum Dates {
    /// One capture-free alternation that finds a date written in any of the supported ways.
    public static let pattern =
        #"(?:\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[/\-.]\d{1,2}[/\-.]\d{2,4}|[A-Za-z]{3,9}\.?[ /\-]\d{1,2},?[ /\-]\d{4}|\d{1,2}[ \-][A-Za-z]{3,9}\.?,?[ \-]\d{4})"#

    private static let months: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]

    private static func month(_ word: String) -> Int? {
        let w = word.lowercased()
        guard w.count >= 3 else { return nil }
        let full = ["january", "february", "march", "april", "may", "june", "july", "august",
                    "september", "october", "november", "december", "sept"]
        guard w.count == 3 || full.contains(w) else { return nil }
        return months[String(w.prefix(3))]
    }

    /// 26 -> 2026, 52 -> 1952 (anything later than next year is taken as the 1900s).
    public static func expandYear(_ y: Int) -> Int {
        if y >= 100 { return y }
        let cur = Calendar(identifier: .gregorian).component(.year, from: Date()) % 100
        return y <= cur + 1 ? 2000 + y : 1900 + y
    }

    public static func parse(_ raw: String) -> SimpleDate? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let g = Rx.first(#"^(\d{4})-(\d{1,2})-(\d{1,2})$"#, s),
           let y = Int(g[1] ?? ""), let m = Int(g[2] ?? ""), let d = Int(g[3] ?? "") {
            return SimpleDate(year: y, month: m, day: d)
        }
        if let g = Rx.first(#"^(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{2}|\d{4})$"#, s),
           let m = Int(g[1] ?? ""), let d = Int(g[2] ?? ""), let y = Int(g[3] ?? "") {
            return SimpleDate(year: expandYear(y), month: m, day: d)
        }
        if let g = Rx.first(#"^([A-Za-z]{3,9})\.?[ /\-](\d{1,2}),?[ /\-](\d{4})$"#, s),
           let m = month(g[1] ?? ""), let d = Int(g[2] ?? ""), let y = Int(g[3] ?? "") {
            return SimpleDate(year: y, month: m, day: d)
        }
        if let g = Rx.first(#"^(\d{1,2})[ \-]([A-Za-z]{3,9})\.?,?[ \-](\d{4})$"#, s),
           let d = Int(g[1] ?? ""), let m = month(g[2] ?? ""), let y = Int(g[3] ?? "") {
            return SimpleDate(year: y, month: m, day: d)
        }
        return nil
    }

    /// MMDDYY, MMDDYYYY or YYYYMMDD with no separators (Medicare remittances print dates this way).
    public static func parseCompact(_ raw: String) -> SimpleDate? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.allSatisfy({ $0.isNumber }) else { return nil }
        func n(_ from: Int, _ len: Int) -> Int {
            let a = s.index(s.startIndex, offsetBy: from)
            return Int(s[a..<s.index(a, offsetBy: len)]) ?? -1
        }
        if s.count == 6 { return SimpleDate(year: expandYear(n(4, 2)), month: n(0, 2), day: n(2, 2)) }
        if s.count == 8 {
            if let d = SimpleDate(year: n(0, 4), month: n(4, 2), day: n(6, 2)) { return d }
            return SimpleDate(year: n(4, 4), month: n(0, 2), day: n(2, 2))
        }
        return nil
    }

    /// Every valid date in the text, in order, without duplicates.
    public static func findAll(_ s: String) -> [SimpleDate] {
        var out: [SimpleDate] = []
        for g in Rx.all(#"(?<![\d/\-.])"# + pattern + #"(?![\d/\-])"#, s) {
            if let d = parse(g[0] ?? ""), !out.contains(d) { out.append(d) }
        }
        return out
    }
}

// MARK: - Money

public enum Money {
    /// 1,234.56  $36.00  -12.50  (12.50). Never part of a date such as 01.15.2026.
    public static let pattern = #"(?<![\d.,/])-?\(?\$?\d[\d,]*\.\d{2}\)?(?!\d|[/.]\d)"#

    public static func parse(_ raw: String) -> Decimal? {
        let negative = raw.contains("(") || raw.contains("-")
        let digits = raw.filter { $0.isNumber || $0 == "." }
        guard let d = Decimal(string: digits) else { return nil }
        return negative ? -d : d
    }

    public static func findAll(_ s: String) -> [Decimal] {
        Rx.all(pattern, s).compactMap { parse($0[0] ?? "") }
    }

    public static func format(_ d: Decimal) -> String {
        String(format: "%.2f", NSDecimalNumber(decimal: d).doubleValue)
    }
}

// MARK: - Names

public enum Names {
    /// Lower-case letters only, accents removed: "O'Neil-Smith" -> "oneilsmith".
    public static func norm(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
            .filter { $0 >= "a" && $0 <= "z" }
    }

    private static let notNames: Set<String> = [
        "information", "responsibility", "account", "number", "id", "name", "date", "address", "phone",
        "signature", "copay", "balance", "paid", "amount", "payment", "portion", "liability", "owes",
        "billed", "total", "totals", "services", "service", "control", "claim", "status", "relationship",
        "self", "spouse", "child", "unknown", "attached", "none",
    ]
    // Deliberately short: "Do", "Od" and similar are real surnames.
    private static let suffixes: Set<String> = ["jr", "sr", "ii", "iii", "iv"]

    /// "DOE, JOHN A" or "John A Doe" -> (last, first). nil when it does not look like a person's name.
    public static func parse(_ raw: String) -> (last: String, first: String)? {
        let cleaned = raw.replacingOccurrences(of: ".", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        func words(_ s: String) -> [String] {
            s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init).filter { w in
                !w.isEmpty && w.allSatisfy { $0.isLetter || $0 == "'" || $0 == "-" }
            }
        }
        var last = "", first = ""
        if let comma = cleaned.firstIndex(of: ",") {
            var l = words(String(cleaned[cleaned.startIndex..<comma]))
            if l.count > 1 { l = l.filter { !suffixes.contains($0.lowercased()) } }
            let f = words(String(cleaned[cleaned.index(after: comma)...]))
            guard !l.isEmpty, let f0 = f.first else { return nil }
            last = l.joined(separator: " "); first = f0
        } else {
            var w = words(cleaned)
            while let tail = w.last, suffixes.contains(tail.lowercased()), w.count > 2 { w.removeLast() }
            guard w.count >= 2, w.count <= 5 else { return nil }
            first = w[0]; last = w[w.count - 1]
        }
        let all = (last + " " + first).lowercased().split(separator: " ").map(String.init)
        if all.contains(where: { notNames.contains($0) }) { return nil }
        guard norm(last).count >= 2, norm(first).count >= 2 else { return nil }
        return (last, first)
    }
}

/// Letters and digits only, upper-cased: for comparing member IDs and account numbers.
public func alnumKey(_ s: String) -> String {
    s.uppercased().filter { $0.isLetter || $0.isNumber }
}
