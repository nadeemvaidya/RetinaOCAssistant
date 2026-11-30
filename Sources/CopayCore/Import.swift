import Foundation

/// Split CSV or tab-separated text into rows of cells. Handles quoted cells,
/// doubled quotes inside them, and line breaks inside quotes.
public func parseDelimited(_ text: String) -> [[String]] {
    let firstLine = text.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? ""
    let tabs = firstLine.filter { $0 == "\t" }.count
    let commas = firstLine.filter { $0 == "," }.count
    let delimiter: Character = tabs > commas ? "\t" : ","

    var rows: [[String]] = []
    var row: [String] = []
    var cell = ""
    var quoted = false
    var chars = text.makeIterator()
    var pending: Character? = nil

    func isBlank(_ r: [String]) -> Bool { r.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }

    while true {
        let next: Character?
        if let p = pending { next = p; pending = nil } else { next = chars.next() }
        guard let ch = next else { break }
        if quoted {
            if ch == "\"" {
                let after = chars.next()
                if after == "\"" { cell.append("\"") } else { quoted = false; pending = after }
            } else {
                cell.append(ch)
            }
        } else if ch == "\"" && cell.isEmpty {
            quoted = true
        } else if ch == delimiter {
            row.append(cell)
            cell = ""
        } else if ch.isNewline {                  // "\r\n" is one Character in Swift
            row.append(cell)
            cell = ""
            if !isBlank(row) { rows.append(row) }
            row = []
        } else {
            cell.append(ch)
        }
    }
    row.append(cell)
    if !isBlank(row) { rows.append(row) }
    return rows
}

/// "$1,234.50", "(20.00)" and "-20" all read as numbers; blank reads as nil.
public func parseMoney(_ raw: String) -> Double? {
    var text = raw.trimmingCharacters(in: .whitespaces)
    if text.isEmpty { return nil }
    var negative = false
    if text.hasPrefix("(") && text.hasSuffix(")") {
        negative = true
        text = String(text.dropFirst().dropLast())
    }
    text = text.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
        .trimmingCharacters(in: .whitespaces)
    guard let value = Double(text) else { return nil }
    return negative ? -value : value
}

/// Accepts 2025-03-14, 3/14/2025, 03/14/25 and the same with a time after it.
public func parseDay(_ raw: String) -> String? {
    let head = raw.trimmingCharacters(in: .whitespaces)
        .split(whereSeparator: { $0 == " " || $0 == "T" }).first.map(String.init) ?? ""
    let parts = head.split(whereSeparator: { $0 == "-" || $0 == "/" || $0 == "." }).compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var year: Int, month: Int, day: Int
    if parts[0] > 31 {
        (year, month, day) = (parts[0], parts[1], parts[2])
    } else {
        (month, day, year) = (parts[0], parts[1], parts[2])
        if year < 100 { year += 2000 }
    }
    guard (1...12).contains(month), (1...31).contains(day), (1990...2100).contains(year) else { return nil }
    return String(format: "%04d-%02d-%02d", year, month, day)
}

public struct ImportError: Error, Equatable {
    public let message: String
}

public struct ImportResult: Sendable {
    public var records: [HistoryRecord] = []
    public var rowsRead = 0
    public var rowsSkipped = 0                    // no date, code or patient on the row
    public var notProcessed = 0                   // rows with no sign that insurance processed them
    public var columnsUsed: [String] = []         // "what it is: column name in the file"
    public var notes: [String] = []
}

private let columnNames: [(field: String, label: String, names: [String])] = [
    ("lineItem", "line item id", ["lineitemid", "lineitem", "lineid"]),
    ("patientID", "patient id", ["patientid", "ptid", "patientsid", "drchronopatientid"]),
    ("chart", "chart id", ["chartid", "chart", "chartnumber", "patientchartid", "mrn", "chartno"]),
    ("name", "patient name", ["patientname", "patient", "name", "patientfullname"]),
    ("first", "first name", ["firstname", "patientfirstname", "first", "patientfirst"]),
    ("last", "last name", ["lastname", "patientlastname", "last", "patientlast"]),
    ("date", "service date", ["servicedate", "dateofservice", "dos", "svcdate", "appointmentdate",
                              "apptdate", "visitdate", "scheduledtime", "date", "fromdate"]),
    ("code", "code", ["code", "cpt", "cptcode", "procedurecode", "cpthcpcs", "cpthcpcscode",
                      "billingcode", "procedure", "hcpcs", "cptcodes"]),
    ("modifiers", "modifiers", ["modifiers", "modifier", "mods", "mod", "modifier1"]),
    ("quantity", "quantity", ["quantity", "qty", "units", "unit"]),
    ("payer", "primary insurer", ["primaryinsurer", "primaryinsurername", "primaryinsurance",
                                  "primaryinsurancecompany", "primaryins", "insurance",
                                  "insurer", "insurancecompany", "payer", "payername",
                                  "ins1name", "primarypayer", "insurancename"]),
    ("profile", "visit type", ["appointmentprofile", "profile", "visittype", "appointmenttype",
                               "appttype", "apptprofile", "examtype", "reason"]),
    ("appointment", "appointment id", ["appointmentid", "apptid", "appointment"]),
    ("allowed", "allowed", ["allowed", "allowedamount", "insallowed", "totalallowed"]),
    ("insPaid", "insurance paid", ["inspaid", "insurancepaid", "instotal", "ins1paid", "primarypaid",
                                   "totalinspaid", "insurancepayments", "inspayments", "insurancepayment"]),
    ("ptPaid", "patient paid", ["ptpaid", "patientpaid", "patientpayments", "patientpayment", "ptpayments"]),
    ("ptBalance", "patient balance", ["ptbalance", "patientbalance", "balancept", "ptbal", "patientbal"]),
    ("ptResp", "patient responsibility", ["patientresponsibility", "ptresp", "ptresponsibility",
                                          "patientresp", "patientportion", "ptportion"]),
    ("copay", "copay", ["copay", "copayment", "copayamount", "copay3", "pr3"]),
    ("deductible", "deductible", ["deductible", "deductibleamount", "ded", "pr1"]),
    ("coinsurance", "coinsurance", ["coinsurance", "coins", "coinsuranceamount", "coinsamount", "pr2"]),
]

private func mapHeader(_ header: [String]) -> [String: Int] {
    let normalised = header.map { normalizeKey($0) }
    var found: [String: Int] = [:]
    for column in columnNames {
        for name in column.names {
            if let i = normalised.firstIndex(of: name), !found.values.contains(i) {
                found[column.field] = i
                break
            }
        }
    }
    return found
}

/// Read a billing export (CSV or tab-separated) into history records.
///
/// The file needs a header row. It must have a service date, a code, something to
/// tell patients apart (patient id, chart id or name) and at least one patient amount:
/// patient responsibility, copay/deductible/coinsurance, or patient paid/patient balance.
public func importHistory(_ text: String) throws -> ImportResult {
    let rows = parseDelimited(text)
    // The header is the first of the opening rows that names both a date and a code.
    var headerAt: Int? = nil
    var map: [String: Int] = [:]
    for (i, row) in rows.prefix(15).enumerated() {
        let m = mapHeader(row)
        if m["date"] != nil && m["code"] != nil {
            headerAt = i
            map = m
            break
        }
    }
    guard let start = headerAt else {
        throw ImportError(message: "No header row with both a service date column and a code column was found. "
            + "The first row reads: " + (rows.first?.prefix(12).joined(separator: ", ") ?? "(empty file)"))
    }
    let header = rows[start]
    var missing: [String] = []
    if map["patientID"] == nil && map["chart"] == nil && map["name"] == nil
        && !(map["first"] != nil && map["last"] != nil) {
        missing.append("a patient id, chart id or patient name")
    }
    let hasParts = map["copay"] != nil || map["deductible"] != nil || map["coinsurance"] != nil
    if map["ptResp"] == nil && !hasParts && map["ptPaid"] == nil && map["ptBalance"] == nil {
        missing.append("a patient amount (patient responsibility, copay/deductible/coinsurance, or patient paid and patient balance)")
    }
    if !missing.isEmpty {
        throw ImportError(message: "The file is missing " + missing.joined(separator: " and ")
            + ". Its columns are: " + header.joined(separator: ", "))
    }

    var result = ImportResult()
    for column in columnNames {
        if let i = map[column.field], i < header.count {
            result.columnsUsed.append("\(column.label): \(header[i].trimmingCharacters(in: .whitespaces))")
        }
    }
    if map["payer"] == nil {
        result.notes.append("No insurer column was found, so these rows only help estimates for the same patient.")
    }
    if map["profile"] == nil {
        result.notes.append("No visit type column was found, so these rows do not help predict typical codes by visit type.")
    }

    var seen: [String: Int] = [:]
    for row in rows.dropFirst(start + 1) {
        result.rowsRead += 1
        func cell(_ field: String) -> String {
            guard let i = map[field], i < row.count else { return "" }
            return row[i].trimmingCharacters(in: .whitespaces)
        }
        guard let day = parseDay(cell("date")) else { result.rowsSkipped += 1; continue }
        // "92134-RT" or "92134 RT" in the code column: keep the code, move the rest to modifiers.
        var codeParts = cell("code").uppercased()
            .split(whereSeparator: { $0 == "-" || $0 == " " || $0 == "," || $0 == ":" }).map(String.init)
        guard !codeParts.isEmpty else { result.rowsSkipped += 1; continue }
        let code = codeParts.removeFirst()
        var modifiers = codeParts.filter { $0.count == 2 }
        modifiers += cell("modifiers").uppercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count == 2 }

        var patient = ""
        if !cell("patientID").isEmpty {
            patient = "id:" + cell("patientID")
        } else if !cell("chart").isEmpty {
            patient = "chart:" + normalizeKey(cell("chart"))
        } else if !cell("last").isEmpty || !cell("first").isEmpty {
            patient = patientNameKey(first: cell("first"), last: cell("last")) ?? ""
        } else {
            let name = cell("name")
            if let comma = name.firstIndex(of: ",") {                     // "Last, First"
                patient = patientNameKey(first: String(name[name.index(after: comma)...]),
                                         last: String(name[..<comma])) ?? ""
            } else {                                                      // "First Last"
                let words = name.split(separator: " ").map(String.init)
                if words.count >= 2 {
                    patient = patientNameKey(first: words[0], last: words[words.count - 1]) ?? ""
                }
            }
        }
        guard !patient.isEmpty else { result.rowsSkipped += 1; continue }

        let copay = parseMoney(cell("copay"))
        let deductible = parseMoney(cell("deductible"))
        let coinsurance = parseMoney(cell("coinsurance"))
        let responsibility = parseMoney(cell("ptResp"))
        let partsGiven = copay != nil || deductible != nil || coinsurance != nil
        let partsSum = abs(copay ?? 0) + abs(deductible ?? 0) + abs(coinsurance ?? 0)
        let paid = abs(parseMoney(cell("ptPaid")) ?? 0)
        let balance = parseMoney(cell("ptBalance")) ?? 0
        let total: Double
        if let r = responsibility { total = abs(r) }
        else if partsGiven { total = partsSum }
        else { total = max(0, paid + balance) }

        let allowed = abs(parseMoney(cell("allowed")) ?? 0)
        let insPaid = abs(parseMoney(cell("insPaid")) ?? 0)
        let processed = allowed > 0 || insPaid > 0 || responsibility != nil || partsGiven
        if !processed { result.notProcessed += 1 }

        var split: Split? = nil
        if partsGiven {
            split = splitFromAdjustments([PatientAdjustment(reason: "3", amount: copay ?? 0),
                                          PatientAdjustment(reason: "1", amount: deductible ?? 0),
                                          PatientAdjustment(reason: "2", amount: coinsurance ?? 0)],
                                         patientTotal: total)
        }

        let id: String
        if !cell("lineItem").isEmpty {
            id = "li:" + cell("lineItem")
        } else {
            let base = "up:\(patient)|\(day)|\(code)|\(modifiers.joined(separator: ","))"
            let n = seen[base, default: 0]
            seen[base] = n + 1
            id = n == 0 ? base : base + "|\(n)"
        }
        result.records.append(HistoryRecord(
            id: id, patient: patient, appointment: Int(cell("appointment")), code: code,
            modifiers: modifiers, quantity: parseMoney(cell("quantity")).flatMap { $0 > 0 ? $0 : nil } ?? 1,
            serviceDate: day, payer: normalizeKey(cell("payer")), profile: normalizeKey(cell("profile")),
            allowed: allowed, patientTotal: roundCents(total), patientBalance: roundCents(balance),
            adjudicated: processed, split: split))
    }
    if result.records.isEmpty {
        throw ImportError(message: "No usable rows were found. Each row needs a service date, a code and a patient.")
    }
    return result
}
