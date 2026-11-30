import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// How a patient's share of one code was labelled by the insurer.
public struct Split: Codable, Equatable, Sendable {
    public var copay: Double
    public var deductible: Double
    public var coinsurance: Double

    public init(copay: Double = 0, deductible: Double = 0, coinsurance: Double = 0) {
        self.copay = copay
        self.deductible = deductible
        self.coinsurance = coinsurance
    }

    public var sum: Double { copay + deductible + coinsurance }
}

/// One billed code from a past visit, from drchrono or from an uploaded file.
public struct HistoryRecord: Codable, Equatable, Sendable {
    public var id: String                 // "li:<drchrono line item id>" or "up:<...>" for uploads
    public var patient: String            // "id:<drchrono id>", "chart:<chart id>" or "nm:<fingerprint>"
    public var appointment: Int?
    public var code: String
    public var modifiers: [String]
    public var quantity: Double
    public var serviceDate: String        // yyyy-MM-dd
    public var payer: String              // primary insurer name, normalised; "" = unknown
    public var profile: String            // visit type, normalised; "" = unknown
    public var allowed: Double
    public var patientTotal: Double       // what the patient owed for this code after insurance
    public var patientBalance: Double     // what the patient still owes on it
    public var adjudicated: Bool          // insurance has processed it
    public var split: Split?              // nil = not yet labelled

    public init(id: String, patient: String, appointment: Int? = nil, code: String,
                modifiers: [String] = [], quantity: Double = 1, serviceDate: String,
                payer: String = "", profile: String = "", allowed: Double = 0,
                patientTotal: Double = 0, patientBalance: Double = 0,
                adjudicated: Bool = true, split: Split? = nil) {
        self.id = id
        self.patient = patient
        self.appointment = appointment
        self.code = code.uppercased()
        self.modifiers = modifiers
        self.quantity = quantity
        self.serviceDate = serviceDate
        self.payer = payer
        self.profile = profile
        self.allowed = allowed
        self.patientTotal = patientTotal
        self.patientBalance = patientBalance
        self.adjudicated = adjudicated
        self.split = split
    }

    public var year: Int { Int(serviceDate.prefix(4)) ?? 0 }
}

/// Lower-case letters and digits only, so "Blue Shield of CA" and "BLUE SHIELD OF CA." match.
public func normalizeKey(_ text: String) -> String {
    var out = ""
    for ch in text.lowercased() where ch.isLetter || ch.isNumber { out.append(ch) }
    return out
}

/// A patient key built from the name, used only when a file has no patient or chart id.
/// The name itself is not kept: only a one-way fingerprint of it.
public func patientNameKey(first: String, last: String) -> String? {
    let firstToken = first.split(whereSeparator: { $0 == " " || $0 == "," }).first.map(String.init) ?? ""
    let text = normalizeKey(last) + "|" + normalizeKey(firstToken)
    if text.count < 3 { return nil }
    return "nm:" + fingerprint(text)
}

func fingerprint(_ text: String) -> String {
    #if canImport(CryptoKit)
    let digest = SHA256.hash(data: Data(text.utf8))
    return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    #else
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325          // FNV-1a, for builds without CryptoKit
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return String(hash, radix: 16)
    #endif
}

public func roundCents(_ value: Double) -> Double { (value * 100).rounded() / 100 }

/// One patient-responsibility adjustment from an insurer's remittance.
public struct PatientAdjustment: Equatable, Sendable {
    public var reason: String             // claim adjustment reason code: 1, 2 or 3
    public var amount: Double
    public init(reason: String, amount: Double) {
        self.reason = reason
        self.amount = amount
    }
}

/// Label a code's patient share from the insurer's patient-responsibility
/// adjustments: reason 1 is deductible, 2 coinsurance, 3 copay. If a secondary
/// insurer covered part of it, each label is scaled down to what the patient owed.
public func splitFromAdjustments(_ adjustments: [PatientAdjustment], patientTotal: Double) -> Split {
    var split = Split()
    for a in adjustments {
        switch a.reason.trimmingCharacters(in: .whitespaces) {
        case "1": split.deductible += abs(a.amount)
        case "2": split.coinsurance += abs(a.amount)
        case "3": split.copay += abs(a.amount)
        default: break
        }
    }
    let sum = split.sum
    if sum <= 0 || patientTotal <= 0 { return Split() }
    let factor = min(1, patientTotal / sum)
    return Split(copay: roundCents(split.copay * factor),
                 deductible: roundCents(split.deductible * factor),
                 coinsurance: roundCents(split.coinsurance * factor))
}

/// 0...1 for the heat colour of an amount; nil for nothing owed.
public func heatLevel(_ amount: Double, hotAt: Double) -> Double? {
    guard amount > 0.005, hotAt > 0 else { return nil }
    return min(1, amount / hotAt)
}

/// Hue for a heat level: blue when low, through green and yellow, to red when high.
public func heatHue(_ level: Double) -> Double {
    0.62 * (1 - min(1, max(0, level)))
}
