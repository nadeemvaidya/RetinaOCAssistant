import Foundation

/// Which of the patient's insurances in DrChrono a card is saved to.
public enum InsuranceSlot: String, Codable, CaseIterable, Identifiable {
    case primary, secondary, tertiary

    public var id: String { rawValue }
    /// The name of the field on the DrChrono patient.
    public var field: String { rawValue + "_insurance" }
    public var label: String { rawValue.capitalized }
}

/// What was read from an insurance card. Every field can be corrected by a person before it is saved.
public struct InsuranceCard: Codable, Equatable {
    public var company = ""
    public var memberID = ""
    public var groupNumber = ""
    public var planName = ""
    public var payerID = ""
    /// The member's name as printed, "Last, First" when it could be read.
    public var memberName = ""

    public init() {}
}

public enum CardParser {
    // More specific names first, so "Aetna Medicare" is read as Aetna.
    private static let payers = [
        "Aetna", "Anthem", "Blue Cross", "Blue Shield", "BCBS", "Cigna", "UnitedHealthcare", "United Healthcare",
        "UHC", "Humana", "Kaiser", "Health Net", "Molina", "Tricare", "Medi-Cal", "Regence", "Premera", "Moda",
        "Providence", "PacificSource", "Oscar", "AARP", "UMR", "Meritain", "GEHA", "Mutual of Omaha", "Wellcare",
        "Ambetter", "CareSource", "Highmark", "Devoted", "Alignment", "SCAN Health", "Clover", "CalOptima",
        "Brand New Day", "Central Health", "Blue Cross Blue Shield", "Medicaid", "Medicare",
    ]

    private static func hasDigit(_ s: String) -> Bool { s.contains { $0.isNumber } }

    /// A Medicare number: 11 characters in Medicare's fixed pattern, printed with or without dashes.
    static let mbi = #"\b[1-9][AC-HJKMNP-RT-Y][AC-HJKMNP-RT-Y0-9][0-9]-?[AC-HJKMNP-RT-Y][AC-HJKMNP-RT-Y0-9][0-9]-?[AC-HJKMNP-RT-Y]{2}[0-9]{2}\b"#

    static let memberLabel =
        #"(?:member\s*id(?:entification)?(?:\s*(?:number|no\.?|#))?|subscriber\s*id(?:\s*(?:number|no\.?|#))?|member\s*(?:number|no\.?|#)|subscriber\s*(?:number|no\.?|#)|identification\s*(?:number|no\.?|#)|(?<!payer\s)(?<!group\s)(?<!plan\s)(?<!provider\s)(?<!tax\s)(?<!issuer\s)\bid(?:\s*(?:number|no\.?|#))?)\s*[:#]?\s*([A-Z0-9][A-Z0-9\-]{4,19})"#
    static let groupLabel =
        #"(?<!rx)(?<!rx\s)(?:\bgroup\s*(?:number|no\.?|#|id)?|\bgrp\s*(?:number|no\.?|#)?)\s*[:#]?\s*([A-Z0-9][A-Z0-9\-]{2,19})"#
    static let payerLabel = #"payer\s*id\s*(?:number|no\.?|#)?\s*[:#]?\s*([A-Z0-9]{4,10})\b"#
    static let nameLabel =
        #"(?:member\s*name|subscriber\s*name|enrollee\s*name|\bmember|\bsubscriber|\benrollee|\bname)\s*[:#]\s*([A-Za-z][A-Za-z ,.'\-]{1,48}?)(?=\s{2,}|\s+(?:member|subscriber|id|group|grp|plan|dob|rx|payer|effective|issuer|pcp|copay)\b|\s*[:#(\d]|\s*$)"#
    static let planWords = #"\b(?:PPO|HMO|EPO|POS|HDHP|Medicare\s+Advantage|Medicare\s+Supplement|Medigap)\b"#

    public static func parse(_ text: String) -> InsuranceCard {
        var c = InsuranceCard()
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

        for p in payers where Rx.test(#"\b"# + NSRegularExpression.escapedPattern(for: p) + #"\b"#, text) {
            c.company = p
            break
        }

        if Rx.test(#"\bmedicare\b"#, text), let g = Rx.first(mbi, text.uppercased(), caseSensitive: true), let v = g[0] {
            c.memberID = v
        }
        if c.memberID.isEmpty {
            for g in Rx.all(memberLabel, text) {
                if let v = g[1], hasDigit(v) { c.memberID = v; break }
            }
        }
        for g in Rx.all(groupLabel, text) {
            if let v = g[1], hasDigit(v) { c.groupNumber = v; break }
        }
        if let g = Rx.first(payerLabel, text), let v = g[1] { c.payerID = v.uppercased() }

        if let g = Rx.first(#"\bplan(?:\s*name)?\s*[:#]\s*(.{3,40}?)(?=\s{2,}|\n|$)"#, text), let v = g[1] {
            c.planName = v.trimmingCharacters(in: .whitespaces)
        } else if let l = lines.first(where: { Rx.test(planWords, $0) && $0.count <= 50 }) {
            c.planName = l
        }

        // The member's name: on the label's own line, or (Medicare cards) on the line under "Name/Nombre".
        for l in lines {
            if let g = Rx.first(nameLabel, l), let raw = g[1], let n = Names.parse(raw) {
                c.memberName = "\(n.last), \(n.first)"
                break
            }
        }
        if c.memberName.isEmpty, let i = lines.firstIndex(where: { Rx.test(#"^name\s*/\s*nombre"#, $0) }), i + 1 < lines.count,
           let n = Names.parse(lines[i + 1]) {
            c.memberName = "\(n.last), \(n.first)"
        }
        return c
    }

    /// The insurance object to send to DrChrono for one slot.
    ///
    /// When the card is the insurance already in that slot (same ID number), the card's fields are laid
    /// over what is there, so nothing else on file is lost. When it is a different insurance, the object
    /// starts empty: details of the old insurance (plan type, subscriber, claims phone) must not carry over.
    /// Card photos already on file are never sent back; DrChrono returns them as links, not as images.
    public static func merged(existing: [String: Any], card: InsuranceCard) -> [String: Any] {
        let oldID = alnumKey(J.str(existing["insurance_id_number"]))
        let same = !oldID.isEmpty && oldID == alnumKey(card.memberID)
        var out: [String: Any] = [:]
        if same {
            for (k, v) in existing where !(v is NSNull) && k != "photo_front" && k != "photo_back" { out[k] = v }
        } else {
            out["is_subscriber_the_patient"] = true
        }
        func set(_ key: String, _ value: String) {
            let v = value.trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { out[key] = v }
        }
        set("insurance_company", card.company)
        set("insurance_id_number", card.memberID)
        set("insurance_group_number", card.groupNumber)
        set("insurance_plan_name", card.planName)
        set("insurance_payer_id", card.payerID)
        return out
    }

    /// true when saving this card would replace a different insurance that is on file in the slot
    public static func replaces(existing: [String: Any], card: InsuranceCard) -> Bool {
        let oldID = alnumKey(J.str(existing["insurance_id_number"]))
        return !oldID.isEmpty && oldID != alnumKey(card.memberID)
    }
}
