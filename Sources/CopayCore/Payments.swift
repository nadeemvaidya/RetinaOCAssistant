import Foundation

// Square payments and the rules for deciding whose they are. No network and no UI here: the decisions
// are made from data handed in, so they can be checked with made-up payments.

/// One payment as Square reports it.
public struct SquarePayment: Equatable, Sendable, Identifiable {
    public var id: String
    /// When it was taken, as Square writes it (RFC 3339, UTC).
    public var createdAt: String
    /// The whole amount collected, in cents.
    public var cents: Int
    public var status: String
    /// CARD, CASH, EXTERNAL and so on.
    public var sourceType: String
    public var customerID: String
    public var buyerEmail: String
    public var note: String
    public var receiptNumber: String
    public var cardBrand: String
    public var last4: String
    public var cardholder: String

    public init(id: String, createdAt: String, cents: Int, status: String = "COMPLETED", sourceType: String = "CARD",
                customerID: String = "", buyerEmail: String = "", note: String = "", receiptNumber: String = "",
                cardBrand: String = "", last4: String = "", cardholder: String = "") {
        self.id = id; self.createdAt = createdAt; self.cents = cents; self.status = status; self.sourceType = sourceType
        self.customerID = customerID; self.buyerEmail = buyerEmail; self.note = note; self.receiptNumber = receiptNumber
        self.cardBrand = cardBrand; self.last4 = last4; self.cardholder = cardholder
    }

    /// From one entry of Square's ListPayments answer. nil when it has no ID or no amount.
    public init?(_ p: [String: Any]) {
        func s(_ v: Any?) -> String { (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        func money(_ v: Any?) -> Int? {
            guard let m = v as? [String: Any] else { return nil }
            if let n = m["amount"] as? Int { return n }
            if let n = m["amount"] as? NSNumber { return n.intValue }
            return nil
        }
        let id = s(p["id"])
        guard !id.isEmpty, let cents = money(p["total_money"]) ?? money(p["amount_money"]) else { return nil }
        self.id = id
        self.cents = cents
        createdAt = s(p["created_at"])
        status = s(p["status"])
        sourceType = s(p["source_type"])
        customerID = s(p["customer_id"])
        buyerEmail = s(p["buyer_email_address"])
        note = s(p["note"])
        receiptNumber = s(p["receipt_number"])
        let card = ((p["card_details"] as? [String: Any])?["card"] as? [String: Any]) ?? [:]
        cardBrand = s(card["card_brand"])
        last4 = s(card["last_4"])
        cardholder = s(card["cardholder_name"])
    }

    /// "25.00": the amount as DrChrono wants it.
    public var dollars: String { String(format: "%d.%02d", cents / 100, abs(cents) % 100) }

    public var date: Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: createdAt) ?? ISO8601DateFormatter().date(from: createdAt)
    }

    /// The day it was taken, in the practice's own time zone (YYYY-MM-DD); empty when the time is unreadable.
    public func day(in zone: TimeZone) -> String {
        guard let d = date else { return "" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// "VISA ending 4417", "Cash", or the source as Square names it.
    public var paidWith: String {
        if !last4.isEmpty { return "\(cardBrand.isEmpty ? "Card" : cardBrand.replacingOccurrences(of: "_", with: " ")) ending \(last4)" }
        return sourceType.isEmpty ? "Square" : sourceType.prefix(1) + sourceType.dropFirst().lowercased()
    }

    /// How DrChrono should record the method: cash taken through Square is still cash.
    public var drchronoMethod: String { sourceType == "CASH" ? "CASH" : "SQRE" }
}

/// A customer profile in Square's directory.
public struct SquareCustomer: Equatable, Sendable {
    public var id: String
    public var first = ""
    public var last = ""
    public var email = ""
    public var phone = ""

    public init(id: String, first: String = "", last: String = "", email: String = "", phone: String = "") {
        self.id = id; self.first = first; self.last = last; self.email = email; self.phone = phone
    }

    public init?(_ c: [String: Any]) {
        func s(_ v: Any?) -> String { (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let id = s(c["id"])
        guard !id.isEmpty else { return nil }
        self.id = id
        first = s(c["given_name"]); last = s(c["family_name"])
        email = s(c["email_address"]); phone = s(c["phone_number"])
    }
}

/// Everything Square knows about who paid.
public struct PayerIdentity: Equatable, Sendable {
    /// Full names as written: the customer profile's, and the name on the card.
    public var names: [String] = []
    public var emails: [String] = []
    public var phones: [String] = []

    public init(names: [String] = [], emails: [String] = [], phones: [String] = []) {
        self.names = names; self.emails = emails; self.phones = phones
    }

    public init(payment: SquarePayment, customer: SquareCustomer?) {
        var names: [String] = []
        if let c = customer {
            let full = [c.first, c.last].filter { !$0.isEmpty }.joined(separator: " ")
            if !c.first.isEmpty && !c.last.isEmpty { names.append(full) }
            if !c.email.isEmpty { emails.append(c.email.lowercased()) }
            if let p = PaymentMatcher.phoneKey(c.phone) { phones.append(p) }
        }
        if !payment.cardholder.isEmpty { names.append(payment.cardholder) }
        if !payment.buyerEmail.isEmpty && !emails.contains(payment.buyerEmail.lowercased()) {
            emails.append(payment.buyerEmail.lowercased())
        }
        self.names = names
    }

    /// First and last names to look up in DrChrono, from every name Square gave.
    public var searches: [(first: String, last: String)] {
        var out: [(first: String, last: String)] = []
        for name in names {
            guard let pair = PaymentMatcher.split(name),
                  !out.contains(where: { $0.first == pair.first && $0.last == pair.last }) else { continue }
            out.append(pair)
        }
        return out
    }
}

/// A visit that still has a patient balance.
public struct AppointmentBalance: Equatable, Sendable, Identifiable {
    public var appointment: Int
    /// YYYY-MM-DD
    public var day: String
    public var cents: Int
    public var id: Int { appointment }
    public init(appointment: Int, day: String, cents: Int) { self.appointment = appointment; self.day = day; self.cents = cents }
}

/// A patient who might be the one who paid.
public struct PaymentPatient: Equatable, Sendable, Identifiable {
    public var id: Int
    public var first: String
    public var last: String
    public var email = ""
    public var phones: [String] = []
    public var doctor: Int?
    /// The patient's appointment on the day of the payment, when there is one.
    public var visit: Int?
    /// Earlier visits with a patient balance; nil when they have not been looked up.
    public var balances: [AppointmentBalance]?

    public init(id: Int, first: String, last: String, email: String = "", phones: [String] = [], doctor: Int? = nil,
                visit: Int? = nil, balances: [AppointmentBalance]? = nil) {
        self.id = id; self.first = first; self.last = last; self.email = email; self.phones = phones
        self.doctor = doctor; self.visit = visit; self.balances = balances
    }

    public var name: String { [first, last].filter { !$0.isEmpty }.joined(separator: " ") }
}

public enum PaymentDecision: Equatable, Sendable {
    /// Certain enough to post without asking.
    case post(patient: Int, appointment: Int, why: String)
    /// A person must confirm. `suggested` is the likeliest patient, when there is one.
    case verify(reason: String, suggested: Int?)
}

public enum PaymentMatcher {
    static func key(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .filter { $0 >= "a" && $0 <= "z" }
    }

    /// Ten digits, without a leading 1; nil for anything else.
    public static func phoneKey(_ s: String) -> String? {
        var d = s.filter { $0.isNumber }
        if d.count == 11 && d.hasPrefix("1") { d.removeFirst() }
        return d.count == 10 ? d : nil
    }

    private static func words(_ name: String) -> [String] {
        name.split(whereSeparator: { !($0.isLetter || $0 == "-" || $0 == "'") }).map(String.init).filter { !key($0).isEmpty }
    }

    /// A payer's name as first and last: "Jane Q Doe", "DOE/JANE" (as cards write it) or "Doe, Jane".
    public static func split(_ name: String) -> (first: String, last: String)? {
        let separators: [Character] = ["/", ","]
        if let cut = name.firstIndex(where: { separators.contains($0) }) {
            let last = words(String(name[..<cut])), first = words(String(name[name.index(after: cut)...]))
            guard let f = first.first, !last.isEmpty else { return nil }
            return (f, last.joined(separator: " "))
        }
        let w = words(name)
        guard w.count >= 2, let f = w.first, let l = w.last else { return nil }
        return (f, l)
    }

    /// Whether a payer's name is this patient's: the same first and last name, whatever sits between them
    /// and however it is capitalised or ordered.
    public static func nameMatches(_ payer: String, first: String, last: String) -> Bool {
        let tokens = Set(words(payer).flatMap { $0.split(separator: "-").map { key(String($0)) } })
        let firstKey = key(first)
        let lastKeys = last.split(whereSeparator: { $0 == " " || $0 == "-" }).map { key(String($0)) }.filter { !$0.isEmpty }
        guard !firstKey.isEmpty, !lastKeys.isEmpty else { return false }
        return tokens.contains(firstKey) && lastKeys.allSatisfy { tokens.contains($0) }
    }

    /// Whether Square's email or phone for the payer is the one on the patient's chart.
    public static func contactMatches(_ who: PayerIdentity, _ p: PaymentPatient) -> Bool {
        if !p.email.isEmpty && who.emails.contains(p.email.lowercased()) { return true }
        let phones = Set(p.phones.compactMap { phoneKey($0) })
        return who.phones.contains { phones.contains($0) }
    }

    /// The one patient the payer's name points to, or why there is not exactly one.
    public static func narrow(_ who: PayerIdentity, candidates: [PaymentPatient]) -> (patient: PaymentPatient?, reason: String) {
        if who.names.isEmpty { return (nil, "Square has no name for this payment") }
        let named = candidates.filter { c in who.names.contains { nameMatches($0, first: c.first, last: c.last) } }
        if named.isEmpty { return (nil, "no patient in DrChrono is named \(who.names.joined(separator: " or "))") }
        if named.count == 1 { return (named[0], "") }
        let byContact = named.filter { contactMatches(who, $0) }
        if byContact.count == 1 { return (byContact[0], "") }
        let visiting = named.filter { $0.visit != nil }
        if visiting.count == 1 { return (visiting[0], "") }
        return (nil, "\(named.count) patients are named \(named[0].name)")
    }

    /// What to do with a payment once the payer's name points to one patient.
    ///
    /// Posted without asking in two cases only. The patient has a visit on the day of the payment: it goes
    /// on that visit. Or Square's email or phone for the payer is the one on the chart, and exactly one
    /// earlier visit has a patient balance of exactly this amount: it goes on that visit. Anything else
    /// waits for a person, with this patient suggested.
    public static func decide(cents: Int, who: PayerIdentity, patient p: PaymentPatient) -> PaymentDecision {
        guard cents > 0 else { return .verify(reason: "the amount is not a payment", suggested: p.id) }
        if let visit = p.visit {
            return .post(patient: p.id, appointment: visit, why: "the name matches a patient seen that day")
        }
        guard contactMatches(who, p) else {
            return .verify(reason: "\(p.name) has no visit that day, and Square's email or phone does not confirm it is the same person",
                           suggested: p.id)
        }
        guard let balances = p.balances else {
            return .verify(reason: "\(p.name) has no visit that day; earlier balances were not checked", suggested: p.id)
        }
        let owing = balances.filter { $0.cents > 0 }
        if owing.count == 1, owing[0].cents == cents {
            return .post(patient: p.id, appointment: owing[0].appointment,
                         why: "the name and contact details match, and it equals the balance from \(owing[0].day)")
        }
        if owing.isEmpty {
            return .verify(reason: "\(p.name) has no visit that day and no earlier visit with a balance", suggested: p.id)
        }
        return .verify(reason: "\(p.name) has no visit that day; choose which earlier balance this pays", suggested: p.id)
    }

    /// Visits with a patient balance, from DrChrono's billing lines (each: appointment, service_date, balance_pt),
    /// newest first. A visit's lines are added up; a visit that nets to nothing owed is left out.
    public static func balances(lines: [(appointment: Int, day: String, balance: Double)]) -> [AppointmentBalance] {
        var total: [Int: Int] = [:]
        var day: [Int: String] = [:]
        for l in lines {
            total[l.appointment, default: 0] += Int((l.balance * 100).rounded())
            if day[l.appointment] == nil || day[l.appointment] == "" { day[l.appointment] = String(l.day.prefix(10)) }
        }
        return total.filter { $0.value > 0 }
            .map { AppointmentBalance(appointment: $0.key, day: day[$0.key] ?? "", cents: $0.value) }
            .sorted { $0.day != $1.day ? $0.day > $1.day : $0.appointment > $1.appointment }
    }
}

// MARK: - Which billing line a payment goes on

/// One billing line of a visit, as /api/line_items returns it.
public struct VisitLine: Equatable, Sendable {
    public var id: Int
    public var code: String
    /// What the patient still owes on this line, in cents.
    public var balanceCents: Int
    public init(id: Int, code: String, balanceCents: Int) { self.id = id; self.code = code; self.balanceCents = balanceCents }
}

public enum PaymentLine {
    /// Office visits and eye exams: 99202-99215, consultations 99241-99245, and 92002 / 92004 / 92012 / 92014.
    public static func isExam(_ code: String) -> Bool {
        let c = code.trimmingCharacters(in: .whitespaces)
        guard c.count == 5, let n = Int(c) else { return false }
        return (99202...99215).contains(n) || (99241...99245).contains(n) || [92002, 92004, 92012, 92014].contains(n)
    }

    private static func isDrug(_ code: String) -> Bool {
        let c = code.trimmingCharacters(in: .whitespaces).uppercased()
        return c.count == 5 && (c.hasPrefix("J") || c.hasPrefix("Q")) && c.dropFirst().allSatisfy { $0.isNumber }
    }

    /// The line a patient's payment for the visit is put on: the exam. A visit with no exam on it (an
    /// injection-only visit, say) takes the line the patient owes most on, else its first line that is
    /// not a drug, else its first line. nil when the visit has no lines yet.
    public static func choose(_ lines: [VisitLine]) -> VisitLine? {
        if let exam = lines.first(where: { isExam($0.code) }) { return exam }
        if let owed = lines.filter({ $0.balanceCents > 0 }).max(by: { $0.balanceCents < $1.balanceCents }) { return owed }
        return lines.first(where: { !isDrug($0.code) }) ?? lines.first
    }
}
