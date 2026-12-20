import Foundation

/// What an estimate for one code rests on.
public enum Basis: Equatable, Sendable {
    case patient(date: String, lastYear: Bool)      // this patient's own most recent claim
    case peers(count: Int, lastYear: Bool)          // other patients with the same insurance
    case none
}

public struct Estimate: Equatable, Sendable {
    public var copay: Double = 0
    public var deductible: Double = 0
    public var coinsurance: Double = 0
    public var unlabelled: Double = 0               // owed, but not yet labelled as one of the three
    public var basis: Basis = .none
    public var basisRecords: [String] = []          // history ids the estimate came from

    public init() {}

    public var total: Double { roundCents(copay + deductible + coinsurance + unlabelled) }
}

/// Where a code on today's visit came from.
public enum CodeSource: Equatable, Sendable {
    case billed                                     // on the locked visit
    case entered                                    // on the visit, note not locked yet
    case lastVisit(date: String)                    // this patient's last visit of this type
    case typical(percent: Int, visits: Int)         // usual for this visit type
}

public struct ExpectedCode: Equatable, Sendable {
    public var code: String
    public var modifiers: [String]
    public var quantity: Double
    public var source: CodeSource

    public init(code: String, modifiers: [String] = [], quantity: Double = 1, source: CodeSource) {
        self.code = code.uppercased()
        self.modifiers = modifiers
        self.quantity = quantity
        self.source = source
    }
}

struct PastVisit: Sendable {
    var patient: String
    var date: String
    var payer: String
    var profile: String
    var lines: [HistoryRecord]
    var year: Int { Int(date.prefix(4)) ?? 0 }
}

/// History arranged for lookups. Build once per refresh.
public struct HistoryIndex: Sendable {
    let byCode: [String: [HistoryRecord]]           // each list oldest first
    let visits: [PastVisit]                         // oldest first

    public init(_ records: [HistoryRecord]) {
        let sorted = records.sorted { ($0.serviceDate, $0.id) < ($1.serviceDate, $1.id) }
        var codes: [String: [HistoryRecord]] = [:]
        var grouped: [String: PastVisit] = [:]
        var order: [String] = []
        for r in sorted {
            codes[r.code, default: []].append(r)
            let key = r.patient + "|" + r.serviceDate
            if grouped[key] == nil {
                grouped[key] = PastVisit(patient: r.patient, date: r.serviceDate, payer: r.payer,
                                         profile: r.profile, lines: [])
                order.append(key)
            }
            grouped[key]?.lines.append(r)
            if grouped[key]?.payer.isEmpty == true { grouped[key]?.payer = r.payer }
            if grouped[key]?.profile.isEmpty == true { grouped[key]?.profile = r.profile }
        }
        byCode = codes
        visits = order.compactMap { grouped[$0] }
    }
}

private func median(_ values: [Double]) -> Double {
    if values.isEmpty { return 0 }
    let s = values.sorted()
    let mid = s.count / 2
    return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
}

/// Prefer past claims billed the same way (bilateral or not) when there are any.
private func alike(_ records: [HistoryRecord], bilateral: Bool) -> [HistoryRecord] {
    let same = records.filter { $0.modifiers.contains("50") == bilateral }
    return same.isEmpty ? records : same
}

private func units(_ r: HistoryRecord) -> Double { r.quantity > 0 ? r.quantity : 1 }

/// Estimate what the patient will owe for one code.
///
/// Order of preference, all from before the visit date:
///   1. this patient's most recent processed claim for the code, same calendar year
///   2. other patients with the same primary insurer, same code, same calendar year (median)
///   3. and 4. the same two looks at the previous calendar year
public func estimate(code rawCode: String, modifiers: [String] = [], quantity: Double = 1,
                     patientKeys: Set<String>, payer: String, visitDate: String,
                     index: HistoryIndex) -> Estimate {
    let code = rawCode.uppercased()
    let year = Int(visitDate.prefix(4)) ?? 0
    let wanted = quantity > 0 ? quantity : 1
    let bilateral = modifiers.contains("50")
    let usable = (index.byCode[code] ?? []).filter { $0.adjudicated && $0.serviceDate < visitDate }

    for (y, lastYear) in [(year, false), (year - 1, true)] {
        let inYear = usable.filter { $0.year == y }
        if inYear.isEmpty { continue }

        let own = inYear.filter {
            patientKeys.contains($0.patient) && (payer.isEmpty || $0.payer.isEmpty || $0.payer == payer)
        }
        if let pick = alike(own, bilateral: bilateral).last {
            var e = Estimate()
            let factor = wanted / units(pick)
            let total = roundCents(pick.patientTotal * factor)
            if let s = pick.split, s.sum > 0, total > 0 {
                let scale = min(1, total / (s.sum * factor)) * factor
                e.copay = roundCents(s.copay * scale)
                e.deductible = roundCents(s.deductible * scale)
                e.coinsurance = roundCents(s.coinsurance * scale)
                e.unlabelled = max(0, roundCents(total - e.copay - e.deductible - e.coinsurance))
            } else {
                e.unlabelled = max(0, total)
            }
            e.basis = .patient(date: pick.serviceDate, lastYear: lastYear)
            e.basisRecords = [pick.id]
            return e
        }

        if payer.isEmpty { continue }
        let peers = alike(inYear.filter { !patientKeys.contains($0.patient) && $0.payer == payer },
                          bilateral: bilateral)
        if peers.isEmpty { continue }
        var e = Estimate()
        let total = roundCents(median(peers.map { $0.patientTotal / units($0) }) * wanted)
        let labelled = peers.filter { $0.split != nil && $0.patientTotal > 0 }
        let owed = labelled.reduce(0) { $0 + $1.patientTotal }
        if total > 0, owed > 0 {
            // Share of each label across the peers whose claims have been labelled.
            let copayShare = labelled.reduce(0) { $0 + ($1.split?.copay ?? 0) } / owed
            let deductibleShare = labelled.reduce(0) { $0 + ($1.split?.deductible ?? 0) } / owed
            let coinsuranceShare = labelled.reduce(0) { $0 + ($1.split?.coinsurance ?? 0) } / owed
            let shares = copayShare + deductibleShare + coinsuranceShare
            let scale = shares > 1 ? 1 / shares : 1
            e.copay = roundCents(total * copayShare * scale)
            e.deductible = roundCents(total * deductibleShare * scale)
            e.coinsurance = roundCents(total * coinsuranceShare * scale)
            e.unlabelled = max(0, roundCents(total - e.copay - e.deductible - e.coinsurance))
        } else {
            e.unlabelled = max(0, total)
        }
        e.basis = .peers(count: peers.count, lastYear: lastYear)
        // The most recent peers that owed something are the ones worth labelling.
        e.basisRecords = Array(peers.filter { $0.patientTotal > 0 }.suffix(5).map { $0.id })
        return e
    }
    return Estimate()
}

/// The codes to expect on a visit whose note is not locked yet.
///
///   1. this patient's most recent visit of the same type
///   2. codes on at least half of the visits of this type: same insurer first, then any insurer;
///      this calendar year first, then last year (needs three visits to go on)
///   3. this patient's most recent visit of any type
public func expectedCodes(patientKeys: Set<String>, payer: String, profile: String,
                          visitDate: String, index: HistoryIndex,
                          ignored: CodeFilter = CodeFilter([])) -> [ExpectedCode] {
    let year = Int(visitDate.prefix(4)) ?? 0
    let recent = index.visits.filter { $0.date < visitDate && ($0.year == year || $0.year == year - 1) }
    let own = recent.filter { patientKeys.contains($0.patient) }

    func lines(of visit: PastVisit) -> [ExpectedCode] {
        visit.lines.filter { !ignored.contains($0.code) }.map {
            ExpectedCode(code: $0.code, modifiers: $0.modifiers, quantity: $0.quantity,
                         source: .lastVisit(date: visit.date))
        }
    }

    if !profile.isEmpty, let last = own.last(where: { $0.profile == profile }) {
        let found = lines(of: last)
        if !found.isEmpty { return found }
    }

    if !profile.isEmpty {
        for y in [year, year - 1] {
            for insurer in [payer, ""] {            // same insurer, then any insurer
                let pool = recent.filter {
                    $0.year == y && $0.profile == profile && (insurer.isEmpty || $0.payer == insurer)
                }
                if pool.count < 3 { continue }
                var counts: [String: Int] = [:]
                var latest: [String: HistoryRecord] = [:]
                for visit in pool {
                    for code in Set(visit.lines.map { $0.code }) where !ignored.contains(code) {
                        counts[code, default: 0] += 1
                    }
                    for line in visit.lines { latest[line.code] = line }
                }
                let usual = counts.filter { $0.value * 2 >= pool.count }
                    .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
                if usual.isEmpty { continue }
                return usual.map { entry in
                    ExpectedCode(code: entry.key, modifiers: latest[entry.key]?.modifiers ?? [],
                                 quantity: latest[entry.key]?.quantity ?? 1,
                                 source: .typical(percent: Int((Double(entry.value) / Double(pool.count) * 100).rounded()),
                                                  visits: pool.count))
                }
            }
        }
    }

    if let last = own.last { return lines(of: last) }
    return []
}

// MARK: - Codes left out of every estimate

/// Codes that never count toward an estimate: exact codes, and patterns with a star.
/// "G*" is every code that starts with G, "*F" every code that ends in F. Capitals do not matter.
public struct CodeFilter: Equatable, Sendable {
    /// Left out unless Settings says otherwise: the practice's own CASH and PHONE lines, and reporting
    /// codes that carry no charge to the patient (M and G codes, and CPT II codes, which end in F).
    public static let defaults = ["CASH", "PHONE", "M*", "G*", "*F"]
    /// Counted even though a pattern above would leave them out: G2211 is a G code the patient is charged for.
    public static let defaultKept = ["G2211"]

    private let kept: Set<String>
    private let exact: Set<String>
    private let prefixes: [String]
    private let suffixes: [String]

    /// `keep` lists exact codes that always count, whatever the patterns say.
    public init(_ patterns: [String], keep: [String] = []) {
        kept = Set(keep.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty })
        var exact = Set<String>(), prefixes: [String] = [], suffixes: [String] = []
        for raw in patterns {
            let p = raw.trimmingCharacters(in: .whitespaces).uppercased()
            let core = p.replacingOccurrences(of: "*", with: "")
            guard !core.isEmpty else { continue }       // a bare star would leave out everything
            if p.hasSuffix("*") && !p.hasPrefix("*") {
                prefixes.append(core)
            } else if p.hasPrefix("*") && !p.hasSuffix("*") {
                suffixes.append(core)
            } else if !p.contains("*") {
                exact.insert(core)
            }
        }
        self.exact = exact; self.prefixes = prefixes; self.suffixes = suffixes
    }

    public func contains(_ code: String) -> Bool {
        let c = code.trimmingCharacters(in: .whitespaces).uppercased()
        if kept.contains(c) { return false }
        return exact.contains(c) || prefixes.contains { c.hasPrefix($0) } || suffixes.contains { c.hasSuffix($0) }
    }
}

// MARK: - Copay assistance

/// Patients flagged "Copay Assistance" in DrChrono have their drug and its injection paid by a
/// manufacturer or foundation programme, so those codes are left out of what the patient is asked for.
public enum CopayAssistance {
    private static func letters(_ s: String) -> String {
        String(s.lowercased().filter { $0 >= "a" && $0 <= "z" })
    }

    /// "Copay Assistance", "Co-pay assistance", "COPAY ASSIST" ...
    public static func isFlag(_ name: String) -> Bool {
        letters(name).contains("copayassist")
    }

    /// The codes the programme pays: the drug (any J code, or a Q code, which some biosimilars bill
    /// under) and the intravitreal injection, 67028.
    public static func covers(code: String) -> Bool {
        // The code alone: anything after it (a modifier written as "67028-RT" or "J0178 JW") is dropped.
        let c = String(code.trimmingCharacters(in: .whitespaces).uppercased().prefix { $0.isLetter || $0.isNumber })
        if c == "67028" { return true }
        return c.count == 5 && (c.hasPrefix("J") || c.hasPrefix("Q")) && c.dropFirst().allSatisfy { $0.isNumber }
    }

    /// Whether a patient (as /api/patients returns them) carries the flag. `typeNames` maps a flag
    /// type's id to its name, for flags that come back as an id only.
    public static func flagged(patient: [String: Any], typeNames: [Int: String] = [:]) -> Bool {
        func int(_ any: Any?) -> Int? {
            if let n = any as? NSNumber { return n.intValue }
            if let s = any as? String { return Int(s) }
            return nil
        }
        func on(_ any: Any?) -> Bool { (any as? NSNumber)?.boolValue ?? false }
        for flag in (patient["patient_flags"] as? [[String: Any]]) ?? [] where !on(flag["archived"]) {
            if isFlag((flag["name"] as? String) ?? "") { return true }
        }
        for flag in (patient["patient_flags_attached"] as? [[String: Any]]) ?? [] {
            if let id = int(flag["flag_type"]), isFlag(typeNames[id] ?? "") { return true }
            if isFlag((flag["flag_text"] as? String) ?? "") { return true }
        }
        return false
    }
}
