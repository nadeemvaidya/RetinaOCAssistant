import XCTest
@testable import CopayCore

final class CopayCoreTests: XCTestCase {
    private let me: Set<String> = ["id:1", "chart:ab12"]

    private func rec(_ id: String, patient: String = "id:1", code: String, date: String,
                     payer: String = "aetna", profile: String = "injection", total: Double,
                     split: Split? = nil, quantity: Double = 1, modifiers: [String] = [],
                     adjudicated: Bool = true) -> HistoryRecord {
        HistoryRecord(id: id, patient: patient, code: code, modifiers: modifiers, quantity: quantity,
                      serviceDate: date, payer: payer, profile: profile, allowed: 100,
                      patientTotal: total, adjudicated: adjudicated, split: split)
    }

    // MARK: Estimates

    func testOwnHistorySameYearWins() {
        let index = HistoryIndex([
            rec("a", code: "92134", date: "2026-03-01", total: 40, split: Split(copay: 40)),
            rec("b", code: "92134", date: "2026-08-01", total: 12, split: Split(coinsurance: 12)),
            rec("c", patient: "id:2", code: "92134", date: "2026-09-01", total: 99),
        ])
        let e = estimate(code: "92134", patientKeys: me, payer: "aetna", visitDate: "2026-11-28", index: index)
        XCTAssertEqual(e.total, 12)
        XCTAssertEqual(e.coinsurance, 12)
        XCTAssertEqual(e.basis, .patient(date: "2026-08-01", lastYear: false))
    }

    func testFallsBackToSameInsurerThisYear() {
        let index = HistoryIndex([
            rec("a", code: "92134", date: "2025-10-01", total: 5),                       // own, last year
            rec("b", patient: "id:2", code: "92134", date: "2026-02-01", total: 10),
            rec("c", patient: "id:3", code: "92134", date: "2026-03-01", total: 20),
            rec("d", patient: "id:4", code: "92134", date: "2026-04-01", total: 30),
            rec("e", patient: "id:5", code: "92134", date: "2026-04-01", payer: "cigna", total: 500),
        ])
        let e = estimate(code: "92134", patientKeys: me, payer: "aetna", visitDate: "2026-11-28", index: index)
        XCTAssertEqual(e.total, 20)                                                      // median of 10, 20, 30
        XCTAssertEqual(e.basis, .peers(count: 3, lastYear: false))
    }

    func testFallsBackToLastYear() {
        let index = HistoryIndex([
            rec("a", code: "67028", date: "2025-11-01", total: 55, split: Split(deductible: 55)),
            rec("b", patient: "id:2", code: "67028", date: "2025-12-01", total: 80),
        ])
        let e = estimate(code: "67028", patientKeys: me, payer: "aetna", visitDate: "2026-01-10", index: index)
        XCTAssertEqual(e.total, 55)
        XCTAssertEqual(e.deductible, 55)
        XCTAssertEqual(e.basis, .patient(date: "2025-11-01", lastYear: true))
    }

    func testNothingOlderThanLastYearAndNothingFromTheFuture() {
        let index = HistoryIndex([
            rec("a", code: "92134", date: "2024-06-01", total: 40),
            rec("b", code: "92134", date: "2026-12-05", total: 40),
            rec("c", code: "92134", date: "2026-11-28", total: 40),                      // same day
        ])
        let e = estimate(code: "92134", patientKeys: me, payer: "aetna", visitDate: "2026-11-28", index: index)
        XCTAssertEqual(e.basis, .none)
        XCTAssertEqual(e.total, 0)
    }

    func testUnprocessedClaimsAreIgnored() {
        let index = HistoryIndex([
            rec("a", code: "92134", date: "2026-10-01", total: 0, adjudicated: false),
            rec("b", code: "92134", date: "2026-05-01", total: 25),
        ])
        let e = estimate(code: "92134", patientKeys: me, payer: "aetna", visitDate: "2026-11-28", index: index)
        XCTAssertEqual(e.total, 25)
    }

    func testOwnClaimUnderDifferentInsurerIsSkipped() {
        let index = HistoryIndex([
            rec("a", code: "92134", date: "2026-02-01", payer: "cigna", total: 70),
            rec("b", patient: "id:2", code: "92134", date: "2026-03-01", total: 15),
        ])
        let e = estimate(code: "92134", patientKeys: me, payer: "aetna", visitDate: "2026-11-28", index: index)
        XCTAssertEqual(e.total, 15)
        XCTAssertEqual(e.basis, .peers(count: 1, lastYear: false))
    }

    func testQuantityScales() {
        let index = HistoryIndex([
            rec("a", code: "J0178", date: "2026-06-01", total: 180, split: Split(coinsurance: 180), quantity: 2),
        ])
        let e = estimate(code: "J0178", quantity: 4, patientKeys: me, payer: "aetna",
                         visitDate: "2026-11-28", index: index)
        XCTAssertEqual(e.total, 360)
        XCTAssertEqual(e.coinsurance, 360)
    }

    func testUnlabelledAmountStaysUnlabelled() {
        let index = HistoryIndex([rec("a", code: "92134", date: "2026-06-01", total: 33)])
        let e = estimate(code: "92134", patientKeys: me, payer: "aetna", visitDate: "2026-11-28", index: index)
        XCTAssertEqual(e.unlabelled, 33)
        XCTAssertEqual(e.copay + e.deductible + e.coinsurance, 0)
    }

    func testPeerLabelsFollowLabelledPeers() {
        let index = HistoryIndex([
            rec("b", patient: "id:2", code: "92014", date: "2026-02-01", total: 40, split: Split(copay: 40)),
            rec("c", patient: "id:3", code: "92014", date: "2026-03-01", total: 40, split: Split(copay: 40)),
            rec("d", patient: "id:4", code: "92014", date: "2026-04-01", total: 40),
        ])
        let e = estimate(code: "92014", patientKeys: me, payer: "aetna", visitDate: "2026-11-28", index: index)
        XCTAssertEqual(e.total, 40)
        XCTAssertEqual(e.copay, 40)
    }

    func testMatchesPatientByChartKey() {
        let index = HistoryIndex([rec("a", patient: "chart:ab12", code: "92134", date: "2026-06-01", total: 21)])
        let e = estimate(code: "92134", patientKeys: me, payer: "aetna", visitDate: "2026-11-28", index: index)
        XCTAssertEqual(e.basis, .patient(date: "2026-06-01", lastYear: false))
    }

    // MARK: Expected codes

    func testExpectedCodesFromOwnLastVisitOfSameType() {
        let index = HistoryIndex([
            rec("a", code: "67028", date: "2026-09-01", total: 0),
            rec("b", code: "J0178", date: "2026-09-01", total: 0, quantity: 2),
            rec("c", code: "92014", date: "2026-10-01", profile: "exam", total: 0),
        ])
        let codes = expectedCodes(patientKeys: me, payer: "aetna", profile: "injection",
                                  visitDate: "2026-11-28", index: index)
        XCTAssertEqual(Set(codes.map { $0.code }), ["67028", "J0178"])
        XCTAssertEqual(codes.first { $0.code == "J0178" }?.quantity, 2)
        XCTAssertEqual(codes.first?.source, .lastVisit(date: "2026-09-01"))
    }

    func testExpectedCodesTypicalForVisitType() {
        var records: [HistoryRecord] = []
        for n in 2...5 {
            records.append(rec("x\(n)", patient: "id:\(n)", code: "92134", date: "2026-05-0\(n)", total: 0))
            records.append(rec("y\(n)", patient: "id:\(n)", code: "92014", date: "2026-05-0\(n)", total: 0))
        }
        records.append(rec("z", patient: "id:2", code: "92250", date: "2026-05-02", total: 0))   // 1 of 4 visits
        let codes = expectedCodes(patientKeys: me, payer: "aetna", profile: "injection",
                                  visitDate: "2026-11-28", index: HistoryIndex(records))
        XCTAssertEqual(codes.map { $0.code }, ["92014", "92134"])
        XCTAssertEqual(codes.first?.source, .typical(percent: 100, visits: 4))
    }

    func testExpectedCodesEmptyWithoutHistory() {
        let codes = expectedCodes(patientKeys: me, payer: "aetna", profile: "injection",
                                  visitDate: "2026-11-28", index: HistoryIndex([]))
        XCTAssertTrue(codes.isEmpty)
    }

    // MARK: Labels and heat

    func testSplitFromAdjustments() {
        let adjustments = [PatientAdjustment(reason: "1", amount: 50),
                           PatientAdjustment(reason: "2", amount: 30),
                           PatientAdjustment(reason: "3", amount: 20),
                           PatientAdjustment(reason: "45", amount: 400)]
        XCTAssertEqual(splitFromAdjustments(adjustments, patientTotal: 100),
                       Split(copay: 20, deductible: 50, coinsurance: 30))
        // A secondary insurer paid half: every label is halved.
        XCTAssertEqual(splitFromAdjustments(adjustments, patientTotal: 50),
                       Split(copay: 10, deductible: 25, coinsurance: 15))
        XCTAssertEqual(splitFromAdjustments([], patientTotal: 50), Split())
    }

    func testHeat() {
        XCTAssertNil(heatLevel(0, hotAt: 300))
        XCTAssertEqual(heatLevel(150, hotAt: 300), 0.5)
        XCTAssertEqual(heatLevel(900, hotAt: 300), 1)
        XCTAssertGreaterThan(heatHue(0.1), heatHue(0.9))                                 // blue down to red
        XCTAssertEqual(heatHue(1), 0)
    }

    // MARK: File import

    func testParseDelimitedHandlesQuotes() {
        let rows = parseDelimited("a,b,c\r\n\"Smith, Jo\",\"say \"\"hi\"\"\",3\n\n4,5,6")
        XCTAssertEqual(rows, [["a", "b", "c"], ["Smith, Jo", "say \"hi\"", "3"], ["4", "5", "6"]])
    }

    func testParseMoneyAndDay() {
        XCTAssertEqual(parseMoney("$1,234.50"), 1234.5)
        XCTAssertEqual(parseMoney("(20.00)"), -20)
        XCTAssertNil(parseMoney(""))
        XCTAssertEqual(parseDay("3/4/2025"), "2025-03-04")
        XCTAssertEqual(parseDay("2025-03-04T09:30:00"), "2025-03-04")
        XCTAssertEqual(parseDay("03/04/25 9:30 AM"), "2025-03-04")
        XCTAssertNil(parseDay("n/a"))
    }

    func testImportWithLabelledColumns() throws {
        let csv = """
        Patient ID,Service Date,CPT Code,Modifiers,Primary Insurer,Appointment Profile,Allowed,Ins Paid,Copay,Deductible,Coinsurance
        77,01/15/2025,92134,RT,Blue Shield of CA,Injection,45.00,36.00,,,9.00
        77,01/15/2025,67028-RT,,Blue Shield of CA,Injection,110.00,88.00,,,22.00
        78,02/01/2025,92014,,Medicare,Exam,130.00,0,,130.00,
        """
        let result = try importHistory(csv)
        XCTAssertEqual(result.records.count, 3)
        let first = result.records[0]
        XCTAssertEqual(first.patient, "id:77")
        XCTAssertEqual(first.serviceDate, "2025-01-15")
        XCTAssertEqual(first.payer, "blueshieldofca")
        XCTAssertEqual(first.profile, "injection")
        XCTAssertEqual(first.patientTotal, 9)
        XCTAssertEqual(first.split, Split(coinsurance: 9))
        XCTAssertEqual(result.records[1].code, "67028")
        XCTAssertEqual(result.records[1].modifiers, ["RT"])
        XCTAssertEqual(result.records[2].split, Split(deductible: 130))
        XCTAssertTrue(result.records.allSatisfy { $0.adjudicated })
    }

    func testImportWithPaidAndBalanceAndNames() throws {
        let csv = """
        Practice export
        Patient,DOS,Code,Insurance,Allowed,Insurance Paid,Patient Paid,Patient Balance
        "Doe, Jane",2025-03-04,92134,Aetna,$45.00,$36.00,$5.00,$4.00
        "Doe, Jane",2025-03-04,92134,Aetna,$45.00,$36.00,$5.00,$4.00
        "Roe, Sam",2025-03-05,92134,Aetna,,,,
        """
        let result = try importHistory(csv)
        XCTAssertEqual(result.records.count, 3)
        XCTAssertEqual(result.records[0].patientTotal, 9)
        XCTAssertNil(result.records[0].split)
        XCTAssertNotEqual(result.records[0].id, result.records[1].id)                    // repeated rows kept apart
        XCTAssertEqual(result.records[0].patient, patientNameKey(first: "Jane", last: "Doe"))
        XCTAssertFalse(result.records[0].patient.lowercased().contains("doe"))            // name is not stored
        XCTAssertEqual(result.notProcessed, 1)
        XCTAssertFalse(result.records[2].adjudicated)
    }

    func testImportRejectsFileWithoutAmounts() {
        XCTAssertThrowsError(try importHistory("Patient ID,Service Date,Code\n1,2025-01-01,92134")) { error in
            XCTAssertTrue((error as? ImportError)?.message.contains("patient amount") == true)
        }
        XCTAssertThrowsError(try importHistory("foo,bar\n1,2"))
    }

    func testCodeFilterLeavesOutReportingCodesByDefault() {
        let f = CodeFilter(CodeFilter.defaults, keep: CodeFilter.defaultKept)
        for code in ["M1146", "G0008", "g9903", "2022F", "4040f", "CASH", "phone"] {
            XCTAssertTrue(f.contains(code), code)
        }
        XCTAssertTrue(CodeFilter(CodeFilter.defaults).contains("G2211"), "without the exception G2211 is a G code like any other")
        for code in ["92134", "67028", "J0178", "99214", "FM123", "G2211", "g2211"] {
            XCTAssertFalse(f.contains(code), code)
        }
        XCTAssertFalse(CodeFilter(["*", " ", "**"]).contains("92134"), "a bare star leaves nothing out")
        XCTAssertTrue(CodeFilter(["99*"]).contains("99214"))
        XCTAssertFalse(CodeFilter(["CASH", "PHONE"]).contains("G2211"), "without the patterns, G codes count")
    }

    // MARK: Square payments

    private func patient(_ id: Int, _ first: String, _ last: String, email: String = "", phone: String = "",
                         visit: Int? = nil, balances: [AppointmentBalance]? = nil) -> PaymentPatient {
        PaymentPatient(id: id, first: first, last: last, email: email, phones: phone.isEmpty ? [] : [phone],
                       visit: visit, balances: balances)
    }

    func testSquarePaymentIsRead() throws {
        let json = """
        {"id": "Kq5abc", "created_at": "2026-12-02T19:05:10.123Z", "status": "COMPLETED", "source_type": "CARD",
         "amount_money": {"amount": 2500, "currency": "USD"}, "total_money": {"amount": 2500, "currency": "USD"},
         "customer_id": "CUST1", "buyer_email_address": "Pat@Example.com", "receipt_number": "Kq5a",
         "card_details": {"card": {"card_brand": "VISA", "last_4": "4417", "cardholder_name": "DOE/JANE"}}}
        """
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let p = try XCTUnwrap(SquarePayment(object))
        XCTAssertEqual(p.dollars, "25.00")
        XCTAssertEqual(p.day(in: TimeZone(identifier: "America/Los_Angeles")!), "2026-12-02")
        XCTAssertEqual(p.paidWith, "VISA ending 4417")
        XCTAssertEqual(p.drchronoMethod, "SQRE")
        let who = PayerIdentity(payment: p, customer: SquareCustomer(id: "CUST1", first: "Jane", last: "Doe", phone: "+1 (714) 555-0100"))
        XCTAssertEqual(who.names, ["Jane Doe", "DOE/JANE"])
        XCTAssertEqual(who.emails, ["pat@example.com"])
        XCTAssertEqual(who.phones, ["7145550100"])
        XCTAssertEqual(who.searches.count, 2)
        XCTAssertEqual(who.searches[1].first, "JANE")
        XCTAssertEqual(SquarePayment(id: "x", createdAt: "2026-12-03T01:30:00Z", cents: 1005).day(in: TimeZone(identifier: "America/Los_Angeles")!),
                       "2026-12-02", "an evening payment belongs to the local day")
        XCTAssertEqual(SquarePayment(id: "x", createdAt: "", cents: 1005, sourceType: "CASH").drchronoMethod, "CASH")
        XCTAssertNil(SquarePayment(["id": "x"]), "no amount")
    }

    func testPayerNames() {
        XCTAssertTrue(PaymentMatcher.nameMatches("DOE/JANE Q", first: "Jane", last: "Doe"))
        XCTAssertTrue(PaymentMatcher.nameMatches("Jane Smith-Doe", first: "jane", last: "Smith Doe"))
        XCTAssertFalse(PaymentMatcher.nameMatches("John Doe", first: "Jane", last: "Doe"))
        XCTAssertFalse(PaymentMatcher.nameMatches("Jane", first: "Jane", last: "Doe"))
        XCTAssertNil(PaymentMatcher.split("VALUED CUSTOMER/"))
    }

    func testPaymentGoesOnTheDaysVisitWhenTheNameMatches() {
        let who = PayerIdentity(names: ["Jane Doe"])
        let found = PaymentMatcher.narrow(who, candidates: [patient(1, "Jane", "Doe", visit: 900), patient(2, "John", "Doe", visit: 901)])
        XCTAssertEqual(found.patient?.id, 1)
        XCTAssertEqual(PaymentMatcher.decide(cents: 2500, who: who, patient: found.patient!),
                       .post(patient: 1, appointment: 900, why: "the name matches a patient seen that day"))
    }

    func testPaymentWaitsWhenThereIsDoubt() {
        // No name at all.
        XCTAssertNil(PaymentMatcher.narrow(PayerIdentity(), candidates: [patient(1, "Jane", "Doe", visit: 900)]).patient)
        // Two patients with the name, neither told apart.
        let who = PayerIdentity(names: ["Jane Doe"])
        XCTAssertNil(PaymentMatcher.narrow(who, candidates: [patient(1, "Jane", "Doe"), patient(2, "Jane", "Doe")]).patient)
        // Two with the name, one seen that day.
        XCTAssertEqual(PaymentMatcher.narrow(who, candidates: [patient(1, "Jane", "Doe"), patient(2, "Jane", "Doe", visit: 5)]).patient?.id, 2)
        // The name matches one patient, but no visit that day and nothing else confirms it.
        if case .verify(_, let suggested) = PaymentMatcher.decide(cents: 2500, who: who, patient: patient(1, "Jane", "Doe", balances: [])) {
            XCTAssertEqual(suggested, 1)
        } else {
            XCTFail("a name alone, with no visit that day, must wait")
        }
    }

    func testPriorBalanceIsPaidOnlyWhenEverythingAgrees() {
        let who = PayerIdentity(names: ["Jane Doe"], emails: ["jane@example.com"])
        let one = [AppointmentBalance(appointment: 700, day: "2026-10-01", cents: 4000)]
        XCTAssertEqual(PaymentMatcher.decide(cents: 4000, who: who, patient: patient(1, "Jane", "Doe", email: "Jane@Example.com", balances: one)),
                       .post(patient: 1, appointment: 700, why: "the name and contact details match, and it equals the balance from 2026-10-01"))
        // A different amount, or two visits owing, waits.
        for (cents, balances) in [(2500, one), (4000, one + [AppointmentBalance(appointment: 701, day: "2026-11-01", cents: 4000)])] {
            if case .post = PaymentMatcher.decide(cents: cents, who: who, patient: patient(1, "Jane", "Doe", email: "jane@example.com", balances: balances)) {
                XCTFail("must wait for a person")
            }
        }
        // Balances not looked up: never posted.
        if case .post = PaymentMatcher.decide(cents: 4000, who: who, patient: patient(1, "Jane", "Doe", email: "jane@example.com")) {
            XCTFail("must wait for a person")
        }
    }

    func testBalancesAreAddedUpPerVisit() {
        let b = PaymentMatcher.balances(lines: [(700, "2026-10-01", 25), (700, "2026-10-01", 15.5), (701, "2026-11-01T00:00:00", 0),
                                                (702, "2026-11-15", 10), (702, "2026-11-15", -10)])
        XCTAssertEqual(b, [AppointmentBalance(appointment: 700, day: "2026-10-01", cents: 4050)])
    }

    func testCopayAssistanceCodes() {
        XCTAssertTrue(CopayAssistance.covers(code: "67028"))
        XCTAssertTrue(CopayAssistance.covers(code: "J0178"))
        XCTAssertTrue(CopayAssistance.covers(code: " j2778 "))
        XCTAssertTrue(CopayAssistance.covers(code: "Q5124"))
        XCTAssertTrue(CopayAssistance.covers(code: "67028-RT"))
        XCTAssertTrue(CopayAssistance.covers(code: "J0178 JW"))
        XCTAssertFalse(CopayAssistance.covers(code: "670280"))
        XCTAssertFalse(CopayAssistance.covers(code: "QUICK"))
        XCTAssertFalse(CopayAssistance.covers(code: "92134"))
        XCTAssertFalse(CopayAssistance.covers(code: "99214"))
        XCTAssertFalse(CopayAssistance.covers(code: "67036"))
        XCTAssertFalse(CopayAssistance.covers(code: "JOINT"))
        XCTAssertFalse(CopayAssistance.covers(code: "G2211"))
    }

    func testCopayAssistanceFlag() {
        XCTAssertTrue(CopayAssistance.isFlag("Copay Assistance"))
        XCTAssertTrue(CopayAssistance.isFlag("CO-PAY ASSISTANCE"))
        XCTAssertFalse(CopayAssistance.isFlag("Copay due at check-in"))
        XCTAssertFalse(CopayAssistance.isFlag(""))
        XCTAssertTrue(CopayAssistance.flagged(patient: ["patient_flags": [["id": 4, "name": "Copay Assistance", "archived": false]]]))
        XCTAssertFalse(CopayAssistance.flagged(patient: ["patient_flags": [["id": 4, "name": "Copay Assistance", "archived": true]]]))
        XCTAssertFalse(CopayAssistance.flagged(patient: ["patient_flags": [["id": 5, "name": "Needs interpreter"]]]))
        XCTAssertTrue(CopayAssistance.flagged(patient: ["patient_flags_attached": [["flag_type": 4, "flag_text": ""]]],
                                              typeNames: [4: "Copay Assistance"]))
        XCTAssertFalse(CopayAssistance.flagged(patient: ["patient_flags_attached": [["flag_type": 4, "flag_text": ""]]],
                                               typeNames: [5: "Copay Assistance"]))
        XCTAssertFalse(CopayAssistance.flagged(patient: ["first_name": "Pat"]))
    }

    func testPaymentGoesOnTheExamLine() {
        XCTAssertTrue(PaymentLine.isExam("99214"))
        XCTAssertTrue(PaymentLine.isExam("92014"))
        XCTAssertTrue(PaymentLine.isExam("99204"))
        XCTAssertFalse(PaymentLine.isExam("92134"))
        XCTAssertFalse(PaymentLine.isExam("67028"))
        XCTAssertFalse(PaymentLine.isExam("J0178"))
        XCTAssertFalse(PaymentLine.isExam("99024"))
        let visit = [VisitLine(id: 1, code: "J0178", balanceCents: 0), VisitLine(id: 2, code: "67028", balanceCents: 4000),
                     VisitLine(id: 3, code: "92134", balanceCents: 0), VisitLine(id: 4, code: "99214", balanceCents: 0)]
        XCTAssertEqual(PaymentLine.choose(visit)?.id, 4, "the exam, whatever the other lines owe")
        XCTAssertEqual(PaymentLine.choose(Array(visit.prefix(3)))?.id, 2, "no exam: the line owed most on")
        XCTAssertEqual(PaymentLine.choose([VisitLine(id: 1, code: "J0178", balanceCents: 0),
                                           VisitLine(id: 3, code: "92134", balanceCents: 0)])?.id, 3, "no exam, nothing owed: not the drug")
        XCTAssertEqual(PaymentLine.choose([VisitLine(id: 1, code: "J0178", balanceCents: 0)])?.id, 1, "only a drug line")
        XCTAssertNil(PaymentLine.choose([]), "no lines yet: wait")
    }
}
