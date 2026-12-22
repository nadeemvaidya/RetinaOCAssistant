import ChartFilerCore
import DrChronoKit
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Run with:  swift run FilerSelfTest
// Checks the reading rules against made-up documents. No network, no DrChrono, no real patients.

var checks = 0
var failures = 0

func expect(_ ok: Bool, _ what: String) {
    checks += 1
    if !ok {
        failures += 1
        print("FAIL: \(what)")
    }
}

func page(_ texts: [String], number: Int = 0) -> [TextLine] {
    texts.enumerated().map { i, t in
        TextLine(page: number, text: t, rect: CGRect(x: 36, y: 760 - Double(i) * 14, width: 500, height: 10))
    }
}

func money(_ s: String) -> Decimal { Decimal(string: s)! }

// MARK: dates, money, names

expect(Dates.parse("11/10/2026")?.iso == "2026-11-10", "date MM/DD/YYYY")
expect(Dates.parse("7/8/23")?.iso == "2023-07-08", "date with a two-digit year")
expect(Dates.parse("Jul/21/1952")?.iso == "1952-07-21", "date Mon/DD/YYYY")
expect(Dates.parse("March 4, 1950")?.iso == "1950-03-04", "date Month D, YYYY")
expect(Dates.parse("2026-11-03")?.iso == "2026-11-03", "date ISO")
expect(Dates.parse("13/45/2026") == nil, "impossible date refused")
expect(Dates.parseCompact("110326")?.iso == "2026-11-03", "date MMDDYY")
expect(Dates.findAll("Reference - 12/30/2021 Follow-Up - 7/8/2023").count == 2, "two dates in a line")
expect(Money.findAll("$1,234.56 (12.50) -3.00").map { Money.format($0) } == ["1234.56", "-12.50", "-3.00"], "money forms")
expect(Money.findAll("dated 01.15.2026").isEmpty, "a date is not money")
expect(Names.parse("DOE, JOHN A")?.last == "DOE" && Names.parse("DOE, JOHN A")?.first == "JOHN", "name Last, First M")
expect(Names.parse("John Q Smith")?.last == "Smith" && Names.parse("John Q Smith")?.first == "John", "name First M Last")
expect(Names.parse("Do, Thanh")?.last == "Do", "a two-letter surname is kept")
expect(Names.parse("Responsibility") == nil, "a single word is not a name")
expect(Names.norm("O'Neil-Smith") == "oneilsmith", "name normalising")

// MARK: Medicare remittance with two patients

let medicare = page([
    "NORIDIAN HEALTHCARE SOLUTIONS",
    "MEDICARE REMITTANCE ADVICE",
    "CHECK/EFT #: 889912345   DATE: 11/10/2026",
    "PERF PROV  SERV DATE  POS NOS  PROC  MODS  BILLED  ALLOWED  DEDUCT  COINS  GRP/RC-AMT  PROV PD",
    "NAME DOE, JOHN  MID 1EG4TE5MK73  ACNT 4455661  ICN 0226300123450  ASG Y  MOA MA01",
    "1234567890 1103 110326 11 1 92134 50  100.00 45.00 0.00 9.00 CO-45 55.00 36.00",
    "1234567890 1103 110326 11 1 92014     150.00 120.00 0.00 24.00 CO-45 30.00 96.00",
    "PT RESP 33.00  CARC 85.00  CLAIM TOTALS 250.00 165.00 0.00 33.00 85.00 132.00",
    "NET 132.00",
    "NAME ROE, MARY  MID 2FH5UF6NL84  ACNT 4455662  ICN 0226300123451  ASG Y  MOA MA01",
    "1234567890 1104 110426 11 1 67028 RT  300.00 100.00 0.00 20.00 CO-45 200.00 80.00",
    "PT RESP 20.00  CARC 200.00  CLAIM TOTALS 300.00 100.00 0.00 20.00 200.00 80.00",
    "NET 80.00",
    "TOTALS: # OF CLAIMS 2  CHECK AMT 212.00",
])
let medicareText = medicare.map { $0.text }.joined(separator: "\n")
expect(Classifier.classify(medicareText) == .eob, "Medicare remittance is classified as an EOB")
let mBlocks = PatientFinder.blocks(in: medicare)
expect(mBlocks.count == 2, "Medicare: two patients found (got \(mBlocks.count))")
if mBlocks.count == 2 {
    expect(mBlocks[0].candidate.last == "DOE" && mBlocks[0].candidate.first == "JOHN", "Medicare: first patient's name")
    expect(mBlocks[0].candidate.memberID == "1EG4TE5MK73", "Medicare: member ID")
    expect(mBlocks[0].candidate.accountNumber == "4455661", "Medicare: account number")
    expect(mBlocks[0].ranges == [4..<9] && mBlocks[1].ranges == [9..<14], "Medicare: each patient's lines")
    let e = EOBParser.parse(lines: medicare, blocks: mBlocks)
    expect(e.header.trace == "889912345", "Medicare: check number (got \(e.header.trace ?? "nil"))")
    expect(e.header.checkDate?.iso == "2026-11-10", "Medicare: check date")
    expect(e.header.total == money("212.00"), "Medicare: check total")
    expect(e.header.payer == "Noridian", "Medicare: payer (got \(e.header.payer ?? "nil"))")
    expect(e.claims.count == 2 && e.claims[0].lines.count == 2 && e.claims[1].lines.count == 1, "Medicare: service lines per claim")
    if e.claims.count == 2, e.claims[0].lines.count == 2, e.claims[1].lines.count == 1 {
        let l = e.claims[0].lines[0]
        expect(l.code == "92134" && l.modifiers == ["50"], "Medicare: code and modifier")
        expect(l.dos?.iso == "2026-11-03", "Medicare: date of service")
        expect(l.billed == money("100.00") && l.allowed == money("45.00") && l.coinsurance == money("9.00"), "Medicare: billed / allowed / coinsurance")
        expect(l.adjustment == money("55.00") && l.paid == money("36.00") && l.mapped, "Medicare: adjustment / paid")
        expect(l.reasons == ["CO-45"], "Medicare: reason code")
        expect(e.claims[1].lines[0].modifiers == ["RT"] && e.claims[1].lines[0].paid == money("80.00"), "Medicare: second claim")
        expect(e.claims[0].patientResp == money("33.00"), "Medicare: patient responsibility")
        expect(e.claims[0].claimNumber == "0226300123450", "Medicare: claim number")
        expect(e.sumOfPayments == money("212.00"), "Medicare: payments add up")
        expect(e.doubts.isEmpty, "Medicare: nothing in doubt (got \(e.doubts))")
        let note = EOBParser.noteText(header: e.header, claim: e.claims[0], lines: e.claims[0].lines)
        expect(note.contains("92134-50") && note.contains("PAID 36.00") && !note.uppercased().contains("DOE"), "billing note has codes and amounts and no name")
    }
    // John Doe's copy: Mary Roe's lines are blacked out, the shared heading stays.
    let plan = RedactionPlanner.plan(lines: medicare, blocks: mBlocks, for: 0)
    expect(plan.pages == [0], "redaction: page kept")
    expect(plan.redact == Set([9, 10, 11, 12, 13]), "redaction: the other patient's lines are hidden (got \(plan.redact.sorted()))")
    let plan2 = RedactionPlanner.plan(lines: medicare, blocks: mBlocks, for: 1)
    expect(plan2.redact == Set([4, 5, 6, 7, 8]), "redaction: and the other way round")
}

// MARK: a commercial EOB with a column heading

let commercial = page([
    "Aetna",
    "Explanation of Benefits",
    "Payment Date: 10/30/2026    Check Number: 0012345678    Payment Amount: $171.20",
    "Service Date   Procedure   Billed   Allowed   Deductible   Coinsurance   Paid",
    "Patient Name: SMITH, ANNA    Member ID: W123456789    Claim Number: E1234567890",
    "10/12/2026   92134   100.00   60.00   0.00   12.00   48.00",
    "10/12/2026   92014   150.00   110.00   0.00   22.00   88.00",
    "Patient Responsibility: $34.00",
    "Patient Name: JONES, ROBERT    Member ID: W987654321    Claim Number: E1234567891",
    "10/14/2026   92134   100.00   44.00   0.00   8.80   35.20",
    "Patient Responsibility: $8.80",
])
let cBlocks = PatientFinder.blocks(in: commercial)
expect(cBlocks.count == 2, "commercial EOB: two patients found (got \(cBlocks.count))")
if cBlocks.count == 2 {
    expect(cBlocks[0].candidate.last == "SMITH" && cBlocks[0].candidate.first == "ANNA", "commercial: name")
    expect(cBlocks[0].candidate.memberID == "W123456789", "commercial: member ID")
    let e = EOBParser.parse(lines: commercial, blocks: cBlocks)
    expect(e.header.payer == "Aetna" && e.header.trace == "0012345678", "commercial: payer and check number")
    expect(e.header.checkDate?.iso == "2026-10-30" && e.header.total == money("171.20"), "commercial: date and total")
    expect(e.header.method == "CHK", "commercial: paid by check")
    expect(e.claims[0].lines.count == 2 && e.claims[1].lines.count == 1, "commercial: service lines")
    if e.claims[0].lines.count == 2 {
        let l = e.claims[0].lines[1]
        expect(l.code == "92014" && l.dos?.iso == "2026-10-12", "commercial: code and date")
        expect(l.billed == money("150.00") && l.allowed == money("110.00") && l.coinsurance == money("22.00") && l.paid == money("88.00") && l.mapped,
               "commercial: amounts assigned by the column heading")
    }
    expect(e.claims[0].patientResp == money("34.00"), "commercial: patient responsibility")
    expect(e.claims[1].claimNumber == "E1234567891", "commercial: claim number")
    expect(e.doubts.isEmpty, "commercial: nothing in doubt (got \(e.doubts))")
}

// An EOB whose lines do not add up to the check must not be trusted.
var short = commercial
short[2].text = "Payment Date: 10/30/2026    Check Number: 0012345678    Payment Amount: $999.99"
let shortEOB = EOBParser.parse(lines: short, blocks: PatientFinder.blocks(in: short))
expect(!shortEOB.doubts.isEmpty, "an EOB that does not add up is flagged")

// MARK: prior authorization

let authText = [
    "Aetna Medicare",
    "Notice of Approval - Prior Authorization",
    "Patient Name: SMITH, ANNA   DOB: 03/04/1950   Member ID: W123456789",
    "Authorization Number: A123456789",
    "Status: Approved",
    "Effective Dates: 11/01/2026 - 04/30/2027",
    "Procedure Code: J0178 (aflibercept), CPT 67028",
    "Units Approved: 6",
].joined(separator: "\n")
expect(Classifier.classify(authText) == .priorAuth, "approval letter is classified as a prior authorization")
let auth = PriorAuthParser.parse(authText)
expect(auth.authNumber == "A123456789", "prior auth: number (got \(auth.authNumber ?? "nil"))")
expect(auth.status == "Approved", "prior auth: status")
expect(auth.startDate?.iso == "2026-11-01" && auth.endDate?.iso == "2027-04-30", "prior auth: dates")
expect(auth.units == 6 && auth.visits == nil, "prior auth: units (got \(String(describing: auth.units)), visits \(String(describing: auth.visits)))")
expect(auth.codes == ["J0178", "67028"], "prior auth: codes (got \(auth.codes))")
expect(auth.payer == "Aetna", "prior auth: payer")
expect(PriorAuthParser.doubts(auth).isEmpty, "prior auth: nothing in doubt")
expect(!PriorAuthParser.doubts(PriorAuthParser.parse("Prior authorization request received.")).isEmpty, "prior auth without a number is flagged")
let authBlocks = PatientFinder.blocks(in: page(authText.components(separatedBy: "\n")))
expect(authBlocks.count == 1 && authBlocks.first?.candidate.dob?.iso == "1950-03-04", "prior auth: patient and date of birth")

// MARK: other

expect(Classifier.classify("Patient: Doe, John DOB: Jul/21/1952\nThickness Map Change Report OU") == .general, "an imaging report is a general document")
expect(PatientFinder.blocks(in: page(["Patient ID: ---", "Patient Account Number: 12345"])).isEmpty, "labels that are not names are ignored")
let merged = LineBuilder.merge([
    TextLine(page: 0, text: "48.00", rect: CGRect(x: 400, y: 700, width: 40, height: 10)),
    TextLine(page: 0, text: "10/12/2026", rect: CGRect(x: 36, y: 701, width: 60, height: 10)),
    TextLine(page: 0, text: "Heading", rect: CGRect(x: 36, y: 740, width: 60, height: 10)),
])
expect(merged.count == 2 && merged[0].text == "Heading" && merged[1].text == "10/12/2026  48.00", "pieces on one baseline become one line, top first")
expect(Resolver.nameMatches(PatientRecord(id: 1, doctor: 2, first: "Maria", last: "Garcia-Lopez", dob: "1944-12-01"),
                            PatientCandidate(last: "GARCIA", first: "MARIA")), "double surname matches its first part")
expect(!Resolver.nameMatches(PatientRecord(id: 1, doctor: 2, first: "John", last: "Smith", dob: "1950-03-04"),
                             PatientCandidate(last: "SMITH", first: "ANNA")), "a different first name does not match")
// MARK: fax routing

let centers = [
    FaxRecipient(name: "Barranca Surgery Center", fax: "(949) 555-0101"),
    FaxRecipient(name: "Newport Bay Surgery Center", fax: "949-555-0102"),
    FaxRecipient(name: "Newport Bay Surgery Center North", fax: "9495550103"),
]
expect(FaxRouter.matches(text: "Surgery to be performed at BARRANCA  SURGERY\nCENTER on 12/01/2026", recipients: centers).map { $0.name }
       == ["Barranca Surgery Center"], "fax: center found whatever the case, spacing or line breaks")
expect(FaxRouter.matches(text: "Newport Bay Surgery Center North, Suite 2", recipients: centers).map { $0.name }
       == ["Newport Bay Surgery Center North"], "fax: the longer of two overlapping names wins")
expect(FaxRouter.matches(text: "Barranca Surgery Center or Newport Bay Surgery Center", recipients: centers).count == 2,
       "fax: two centers named means no automatic fax")
expect(FaxRouter.matches(text: "Some other facility", recipients: centers).isEmpty, "fax: no center named")
do {
    var barranca = FaxRecipient(); barranca.name = "Barranca Surgery Center"; barranca.fax = "9495550101"
    var laVeta = FaxRecipient(); laVeta.name = "La Veta Surgical Center"; laVeta.fax = "7145550102"
    var north = FaxRecipient(); north.name = "Newport Bay Surgery Center North"; north.fax = "9495550103"
    var bay = FaxRecipient(); bay.name = "Newport Bay Surgery Center"; bay.fax = "9495550104"
    let all = [barranca, laVeta, north, bay]
    let form = "LA VETA SURGICAL CENTER\nFacility: [ ] La Veta Surgical Center [x] Barranca Surgery Center"
    func to(_ file: String, _ text: String = form) -> String? { FaxRouter.choose(fileName: file, text: text, recipients: all).center?.name }
    expect(to("Barranca Surgery Center Physician Forms.pdf") == "Barranca Surgery Center", "fax: the file name decides over the form's heading")
    expect(to("barranca_forms_2026-12-21.PDF") == "Barranca Surgery Center", "fax: one word of the center's name in the file name is enough")
    expect(to("Smith LaVeta packet.pdf") == "La Veta Surgical Center", "fax: La Veta written as one word")
    expect(to("la veta surgical center.pdf") == "La Veta Surgical Center", "fax: whole name in the file name, any case")
    expect(to("Newport Bay Surgery Center North forms.pdf") == "Newport Bay Surgery Center North", "fax: the longer of two names in the file name")
    expect(to("scan0001.pdf") == nil, "fax: a form naming two centers is not sent when the file name names neither")
    expect(FaxRouter.choose(fileName: "scan0001.pdf", text: form, recipients: all).problem.contains("file name"), "fax: the reason says to use the file name")
    expect(to("scan0001.pdf", "Surgery at Barranca Surgery Center") == "Barranca Surgery Center", "fax: the PDF's text is used when the file name names no center")
    expect(to("Barranca and La Veta.pdf") == nil, "fax: two centers in the file name")
    expect(to("Surgery Center Forms.pdf", "nothing") == nil, "fax: common words alone name no center")
    expect(to("Barranca.pdf", "") == "Barranca Surgery Center", "fax: the file name is enough when the PDF has no text")
    expect(FaxRouter.choose(fileName: "Barranca.pdf", text: form, recipients: all).byName, "fax: says it went by the file name")
}
expect(FaxRouter.address(fax: "(949) 555-0101", domain: "nextivafax.com") == "19495550101@nextivafax.com", "fax address from a 10-digit number")
expect(FaxRouter.address(fax: "1-949-555-0101", domain: "nextivafax.com") == "19495550101@nextivafax.com", "fax address from an 11-digit number")
expect(FaxRouter.address(fax: "555-0101", domain: "nextivafax.com") == nil, "a short fax number is refused")
expect(FaxRouter.emailAddress("  forms@barrancasurgery.example ") == "forms@barrancasurgery.example", "email address is trimmed and accepted")
expect(FaxRouter.emailAddress("forms@barranca") == nil && FaxRouter.emailAddress("forms barranca@x.example") == nil
       && FaxRouter.emailAddress("a@b@c.example") == nil && FaxRouter.emailAddress("") == nil, "a malformed email address is refused")
let byEmail = FaxRecipient(name: "Harbor View Surgery Center", email: "Forms@HarborView.example")
expect(FaxRouter.destination(for: byEmail, domain: "nextivafax.com") == "Forms@HarborView.example", "an email center is sent to its own address")
expect(FaxRouter.destination(for: centers[0], domain: "nextivafax.com") == "19495550101@nextivafax.com", "a fax center is sent to Nextiva")
expect(FaxRouter.destination(for: FaxRecipient(name: "No Address Center", email: ""), domain: "nextivafax.com") == nil, "an email center with no address is refused")
// A fax number left over on a center that was switched to email is ignored, and the other way round.
var switched = centers[0]
switched.delivery = .email
switched.email = "or@barranca.example"
expect(FaxRouter.destination(for: switched, domain: "nextivafax.com") == "or@barranca.example", "a center switched to email uses the email address")
expect(FaxRouter.matches(text: "Barranca Surgery Center", recipients: [centers[0], switched]).count == 2, "the same center by fax and by email are two destinations")
expect(FaxRouter.matches(text: "Harbor View Surgery Center", recipients: [byEmail, FaxRecipient(name: "Harbor View Surgery Center", email: "forms@harborview.example ")]).count == 1,
       "two entries with the same email address count once")
// A list saved before email delivery existed still loads, as fax.
let oldList = Data(#"[{"id":"6B1F2A00-0000-4000-8000-000000000001","name":"Barranca Surgery Center","fax":"9495550101"}]"#.utf8)
let loaded = (try? JSONDecoder().decode([FaxRecipient].self, from: oldList)) ?? []
expect(loaded.count == 1 && loaded.first?.delivery == .fax && loaded.first?.email == "" && loaded.first?.fax == "9495550101", "an older surgery-center list loads as fax")
let roundTrip = (try? JSONDecoder().decode(FaxRecipient.self, from: JSONEncoder().encode(byEmail)))
expect(roundTrip == byEmail, "an email center survives saving and loading")
expect(Config().emailBody == "Please find the surgical forms attached.", "default email text")
let pdfBytes = Data("%PDF-1.4 test".utf8)
let email = String(data: FaxRouter.mime(from: "admin@example.com", to: "19495550101@nextivafax.com", subject: "Surgical Forms",
                                        pdf: pdfBytes, boundary: "B1"), encoding: .utf8) ?? ""
expect(email.contains("From: admin@example.com\r\n") && email.contains("To: 19495550101@nextivafax.com\r\n")
       && email.contains("Subject: Surgical Forms\r\n"), "fax email: sender, recipient, subject")
expect(email.contains("filename=\"SurgicalForms.pdf\"") && email.contains(pdfBytes.base64EncodedString())
       && email.hasSuffix("--B1--\r\n"), "fax email: the PDF is attached under a plain file name")
expect(email.contains("Content-Type: text/plain; charset=\"UTF-8\"\r\n\r\n\r\n--B1\r\n"), "fax email: the body is empty, so Nextiva adds no cover page")
let note = "Please find the surgical forms attached.\nThank you, Retina OC \u{2013} front desk"
let direct = String(data: FaxRouter.mime(from: "admin@example.com", to: "forms@harborview.example", subject: "Surgical Forms",
                                         pdf: pdfBytes, body: note, boundary: "B2"), encoding: .utf8) ?? ""
expect(direct.contains("To: forms@harborview.example\r\n") && direct.contains("filename=\"SurgicalForms.pdf\"")
       && direct.hasSuffix("--B2--\r\n"), "direct email: recipient and attachment")
let encodedNote = Data(note.replacingOccurrences(of: "\n", with: "\r\n").utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
expect(direct.contains("Content-Type: text/plain; charset=\"UTF-8\"\r\nContent-Transfer-Encoding: base64\r\n\r\n" + encodedNote + "\r\n--B2\r\n"),
       "direct email: the text is carried safely, accents and line breaks included")

// MARK: insurance cards

let commercialCard = """
Anthem Blue Cross
PPO
Member Name: JORDAN A SAMPLE
Member ID: XYZ123456789
Group No: 174062
Plan: Prudent Buyer PPO
RxBIN: 610575  RxGRP: WLHA
Payer ID: 47198
Office Visit Copay $20
Member Services 1-800-555-0100
"""
expect(Classifier.classify(commercialCard) == .insuranceCard, "card: a commercial card is recognised")
let cc = CardParser.parse(commercialCard)
expect(cc.company == "Anthem", "card: company (got \(cc.company))")
expect(cc.memberID == "XYZ123456789", "card: member ID (got \(cc.memberID))")
expect(cc.groupNumber == "174062", "card: group number, not the pharmacy group (got \(cc.groupNumber))")
expect(cc.payerID == "47198", "card: payer ID (got \(cc.payerID))")
expect(cc.planName == "Prudent Buyer PPO", "card: plan name (got \(cc.planName))")
expect(cc.memberName == "SAMPLE, JORDAN", "card: member name (got \(cc.memberName))")

let medicareCard = """
MEDICARE HEALTH INSURANCE
Name/Nombre
JORDAN A SAMPLE
Medicare Number/Número de Medicare
1EG4-TE5-MK73
Entitled to/Con derecho a   Coverage starts/Cobertura empieza
HOSPITAL (PART A)   03-01-2016
MEDICAL (PART B)    03-01-2016
"""
expect(Classifier.classify(medicareCard) == .insuranceCard, "card: a Medicare card is recognised")
let mc = CardParser.parse(medicareCard)
expect(mc.company == "Medicare" && mc.memberID == "1EG4-TE5-MK73", "card: Medicare number (got \(mc.company) / \(mc.memberID))")
expect(mc.memberName == "SAMPLE, JORDAN", "card: name under Name/Nombre (got \(mc.memberName))")
expect(Classifier.classify("Referral letter. Patient: SAMPLE, JORDAN  DOB: 01/02/1950. Thank you for seeing this patient.") == .general,
       "card: an ordinary letter is not a card")

let onFileSame: [String: Any] = ["insurance_id_number": "XYZ-123456789", "insurance_plan_type": "PPO",
                                 "photo_front": "https://example.com/a.jpg", "subscriber_first_name": NSNull()]
let keep = CardParser.merged(existing: onFileSame, card: cc)
expect(J.str(keep["insurance_plan_type"]) == "PPO" && keep["photo_front"] == nil && keep["subscriber_first_name"] == nil
       && J.str(keep["insurance_id_number"]) == "XYZ123456789" && J.str(keep["insurance_group_number"]) == "174062",
       "card: same ID number keeps what is on file, minus photo links and empty values")
expect(!CardParser.replaces(existing: onFileSame, card: cc), "card: same ID number is an update, not a replacement")
let onFileOther: [String: Any] = ["insurance_id_number": "OLD999", "insurance_plan_type": "HMO", "insurance_company": "Old Co"]
let fresh = CardParser.merged(existing: onFileOther, card: cc)
expect(fresh["insurance_plan_type"] == nil && J.str(fresh["insurance_company"]) == "Anthem"
       && (fresh["is_subscriber_the_patient"] as? Bool) == true, "card: a different insurance starts from an empty record")
expect(CardParser.replaces(existing: onFileOther, card: cc), "card: a different ID number is flagged as a replacement")
expect(!CardParser.replaces(existing: [:], card: cc), "card: an empty slot is not a replacement")
expect(InsuranceSlot.allCases.map { $0.field } == ["primary_insurance", "secondary_insurance", "tertiary_insurance"],
       "card: DrChrono field names for the three insurances")

// MARK: new patients

do {
    let referral = page([
        "Coastal Family Medicine    Fax 949-555-0199   office@coastalfm.example",
        "REFERRAL",
        "Patient: DOE, JANE",
        "DOB: 03/07/1950   Sex: F",
        "Home phone: (714) 555-0100",
        "Patient email: Jane.Doe@example.com",
        "Reason: retinal evaluation",
    ])
    let text = referral.map { $0.text }.joined(separator: "\n")
    let blocks = PatientFinder.blocks(in: referral)
    expect(blocks.count == 1, "new patient: one patient named on the referral")
    if let c = blocks.first?.candidate {
        let d = NewPatientFinder.details(candidate: c, text: text)
        expect(d?.first == "Jane" && d?.last == "Doe", "new patient: name put in ordinary capitals")
        expect(d?.dob.iso == "1950-03-07" && d?.sex == "Female", "new patient: date of birth and sex")
        expect(d?.email == "jane.doe@example.com", "new patient: the email labelled as the patient's, not the office's")
        expect(d?.phone == "714-555-0100", "new patient: the home phone, not the office fax")
        expect(NewPatientFinder.details(candidate: c, text: text.replacingOccurrences(of: "Sex: F", with: "")) == nil,
               "new patient: no chart without the sex")
        var noDOB = c
        noDOB.dob = nil
        expect(NewPatientFinder.details(candidate: noDOB, text: text) == nil, "new patient: no chart without a date of birth")
        if let d = d {
            let others = [PatientRecord(id: 1, doctor: 9, first: "Jayne", last: "Doe", dob: "1950-03-07"),
                          PatientRecord(id: 2, doctor: 9, first: "Robert", last: "Nguyen", dob: "1950-03-07"),
                          PatientRecord(id: 3, doctor: 9, first: "Jane", last: "Smith-Doe", dob: "1950-03-07"),
                          PatientRecord(id: 4, doctor: 9, first: "Maria", last: "Dow", dob: "1950-03-07")]
            expect(DuplicateCheck.possible(d, sameDOB: others).map { $0.id } == [1, 3, 4],
                   "new patient: same birthday with a similar first or last name is a possible duplicate")
            expect(DuplicateCheck.possible(d, sameDOB: [others[1]]).isEmpty, "new patient: a different person born the same day is not")
            let namesakes = [PatientRecord(id: 5, doctor: 9, first: "Jane", last: "Doe", dob: "1957-01-01"),
                             PatientRecord(id: 6, doctor: 9, first: "Jane", last: "Doe", dob: "1955-03-07"),
                             PatientRecord(id: 7, doctor: 9, first: "Jane", last: "Doe", dob: "1944-12-31"),
                             PatientRecord(id: 8, doctor: 9, first: "Jane", last: "Doe", dob: "")]
            expect(DuplicateCheck.sameNameTooClose(d, named: namesakes).map { $0.id } == [6, 8],
                   "new patient: a namesake born within five years, or with no date on file, may be the same person")
            expect(DuplicateCheck.sameNameTooClose(d, named: [namesakes[0], namesakes[2]]).isEmpty,
                   "new patient: namesakes born more than five years away are other people")
        }
    }
    expect(NewPatientFinder.sex(in: "Gender: Male") == "Male" && NewPatientFinder.sex(in: "Sex: M\nSex: F") == nil
           && NewPatientFinder.sex(in: "female patient") == nil, "new patient: sex only when stated once, with a label")
    expect(NewPatientFinder.email(in: "Email: pat@example.com") == "pat@example.com", "new patient: the only email, on a plain line")
    expect(NewPatientFinder.email(in: "Office email: front@clinic.example") == nil, "new patient: an office's email is not the patient's")
    expect(NewPatientFinder.email(in: "Email: a@example.com\nEmail: b@example.com") == nil, "new patient: two emails, neither labelled")
    expect(NewPatientFinder.phone(in: "Phone: 949-555-0101") == nil, "new patient: an unlabelled phone is not taken")
    expect(DuplicateCheck.similar("Hernandez", "Hernandes") && DuplicateCheck.similar("Li", "Lin")
           && !DuplicateCheck.similar("Garcia", "Nguyen"), "new patient: spelling distance")
    let welcome = String(decoding: WelcomeEmail.mime(from: "a@x.com", to: "b@y.com", subject: Config().newPatientSubject,
                                                    body: Config().newPatientBody), as: UTF8.self)
    expect(welcome.contains("To: b@y.com\r\n") && welcome.contains("Subject: Your referral to Retina Orange County\r\n")
           && !welcome.contains("multipart"), "new patient: plain booking email")
    expect(Config().newPatientBody.contains("(949) 732-0201") && Config().newPatientBody.contains("RetinaOC.com/appointment"),
           "new patient: the email says how to book")
    expect(Config().createNewPatients && Config().emailNewPatients, "new patient: on by default")
}

do {
    func q(_ text: String) -> String { (PatientSearch.query(text) ?? []).map { "\($0.0)=\($0.1)" }.joined(separator: "&") }
    expect(q("Doe, Jane") == "last_name=Doe&first_name=Jane", "chart search: last, first")
    expect(q("jane doe") == "last_name=doe&first_name=jane", "chart search: first last")
    expect(q("Doe") == "last_name=Doe", "chart search: last name alone")
    expect(q("3/7/1950") == "date_of_birth=1950-03-07", "chart search: date of birth")
    expect(PatientSearch.query(" ") == nil, "chart search: nothing typed")
    let old = try? JSONDecoder().decode(ReviewItem.self, from: Data(#"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","date":0,"filePath":"/a.pdf","originalName":"a.pdf","kind":"Document","reason":"x","resolved":false}"#.utf8))
    expect(old != nil && old?.block == nil && old?.canCreate == nil, "a Not Filed entry saved before the chart picker still loads")
    let item = ReviewItem(filePath: "/a.pdf", originalName: "a.pdf", kind: "Document", reason: "x", patientID: nil, taskID: nil,
                          sha: "abc", block: 1, canCreate: true, who: "Jane Doe, born 1950-03-07")
    expect(item.block == 1 && item.canCreate == true && item.who == "Jane Doe, born 1950-03-07", "a Not Filed entry a person can settle")
}

do {
    let day = SimpleDate(year: 2026, month: 12, day: 17)!
    func entry(_ f: String, _ l: String, _ d: String, _ s: String, _ e: String = "", _ p: String = "") -> (details: NewPatientDetails?, problem: String) {
        HandEntry.details(first: f, last: l, dob: d, sex: s, email: e, phone: p, today: day)
    }
    let ok = entry(" JANE ", "doe", "3/7/1950", "Female", " Jane@Example.com ", "(949) 555-0100").details
    expect(ok == NewPatientDetails(first: "Jane", last: "Doe", dob: SimpleDate(year: 1950, month: 3, day: 7)!, sex: "Female",
                                   email: "jane@example.com", phone: "949-555-0100"), "typed new patient: tidied and complete")
    expect(entry("Jane", "Doe", "3/7/1950", "Male").details?.email == nil && entry("Jane", "Doe", "3/7/1950", "Male").details?.phone == nil,
           "typed new patient: email and phone are optional")
    expect(entry("J", "Doe", "3/7/1950", "Male").details == nil, "typed new patient: needs both names")
    expect(entry("Jane", "Doe", "March", "Male").details == nil, "typed new patient: needs a date of birth")
    expect(entry("Jane", "Doe", "12/18/2026", "Male").details == nil, "typed new patient: born in the past")
    expect(entry("Jane", "Doe", "3/7/1950", "").details == nil, "typed new patient: needs the sex")
    expect(entry("Jane", "Doe", "3/7/1950", "Male", "jane@").details == nil, "typed new patient: a half-typed email is refused")
    expect(entry("Jane", "Doe", "3/7/1950", "Male", "", "555-0100").details == nil, "typed new patient: a short phone is refused")
    expect(entry("Jane", "Doe", "3/7/1950", "Male", "", "1 949 555 0100").details?.phone == "949-555-0100", "typed new patient: leading 1 dropped")
    let start = HandEntry.start(from: "Mary Ann Doe, born 1950-03-07")
    expect(start.first == "Mary Ann" && start.last == "Doe" && start.dob == "03/07/1950", "typed new patient: starts from what was read")
    expect(HandEntry.start(from: nil).last.isEmpty && HandEntry.start(from: "Doe").last == "Doe", "typed new patient: little or nothing read")
    if let d = ok {
        let a = PatientRecord(id: 1, doctor: 9, first: "Jane", last: "Doe", dob: "1950-03-07")
        let b = PatientRecord(id: 2, doctor: 9, first: "Jane", last: "Doe", dob: "1952-01-01")
        let c = PatientRecord(id: 3, doctor: 9, first: "Jane", last: "Doe", dob: "1990-01-01")
        let e = PatientRecord(id: 4, doctor: 9, first: "Jayne", last: "Dough", dob: "1950-03-07")
        let f = PatientRecord(id: 5, doctor: 9, first: "Robert", last: "Smith", dob: "1950-03-07")
        let found = DuplicateCheck.sort(d, named: [a, b, c], sameDOB: [a, e, f])
        expect(found.same.map { $0.id } == [1], "typed new patient: the same name and date of birth is the same person")
        expect(Set(found.close.map { $0.id }) == [2, 4], "typed new patient: near dates and similar names are possible duplicates")
        expect(DuplicateCheck.sort(d, named: [c], sameDOB: [f]).close.isEmpty, "typed new patient: a namesake born far away and a stranger born that day are not")
    }
}

expect(Rx.badPatterns.isEmpty, "every search pattern compiled (bad: \(Rx.badPatterns))")

// Holding big uploads until after hours
do {
    var c = Config()
    let p = BatchPolicy(c)
    expect(!p.isBatch(waiting: 0, fresh: 1) && !p.isBatch(waiting: 1, fresh: 1), "one or two files are filed straight away")
    expect(p.isBatch(waiting: 0, fresh: 3) && p.isBatch(waiting: 2, fresh: 1), "more than two waiting is a batch")
    expect(p.isBatch(waiting: 12, fresh: 0), "a pile left over at startup is a batch")
    expect(!p.open(hour: 9) && !p.open(hour: 17) && p.open(hour: 18) && p.open(hour: 23) && p.open(hour: 0) && p.open(hour: 5) && !p.open(hour: 6),
           "held files go from 6 PM to 6 AM")
    expect(p.startText == "6:00 PM", "the start time in words")
    c.batchFrom = 1; c.batchUntil = 5
    let night = BatchPolicy(c)
    expect(!night.open(hour: 0) && night.open(hour: 1) && night.open(hour: 4) && !night.open(hour: 5) && night.startText == "1:00 AM",
           "a window that does not cross midnight")
    c.batchFrom = 0; c.batchUntil = 0
    expect(BatchPolicy(c).open(hour: 13) && BatchPolicy(c).startText == "12:00 AM", "the same hour at both ends means any time")
    c = Config(); c.holdBatches = false
    expect(!BatchPolicy(c).isBatch(waiting: 50, fresh: 50) && BatchPolicy(c).open(hour: 10), "switched off: nothing is held")
    c = Config(); c.batchGap = 0; c.batchOver = 0
    expect(BatchPolicy(c).gap == 5 && BatchPolicy(c).over == 1, "the rest and the limit are never zero")
    let old = try! JSONDecoder().decode(Config.self, from: Data("{}".utf8))
    expect(old.manualTaskTitle == "File, Process and Notate" && old.taskGroupName == "Front Office",
           "the task for a PDF filed by hand goes to Front Office as File, Process and Notate")
    expect(old.holdBatches && old.batchOver == 2 && old.batchFrom == 18 && old.batchUntil == 6 && old.batchGap == 45,
           "settings saved by an earlier build get the defaults")
}

// Staying inside DrChrono's calls: 500 an hour from the top of the hour, and not too fast
do {
    let top = 3600.0 * 1000          // the top of some hour
    var p = CallPacer()
    expect(p.limit == 500 && p.allowed == 450 && p.unattended == 250, "500 an hour: the app uses 450, unattended work stops at 250")
    var delays: [Double] = []
    for _ in 0..<15 {
        if case .go(let d) = p.next(now: top + 10) { delays.append(d) }
    }
    expect(delays.prefix(10).allSatisfy { $0 == 0 }, "the first ten calls after a quiet spell go straight through")
    expect(abs(delays[10] - 0.6) < 0.001 && abs(delays[14] - 3.0) < 0.001, "after that they are spaced at a hundred a minute")
    // A long run, each call made when its turn comes.
    var long = CallPacer(limit: 100_000)
    var times: [Double] = []
    var clock = top
    for _ in 0..<400 {
        if case .go(let d) = long.next(now: clock) { clock += d; times.append(clock) }
    }
    let worst = times.map { t in times.filter { $0 >= t && $0 < t + 60 }.count }.max() ?? 0
    expect(worst <= 111, "a long run never goes over a hundred a minute plus the opening burst (worst minute: \(worst))")
    // The hour's calls, counted from the top of the hour.
    var hour = CallPacer(limit: 20, perMinute: 6000, burst: 100)      // allowed 18, unattended 10
    for i in 0..<10 { _ = hour.next(now: top + 100 + Double(i)) }
    expect(hour.used(now: top + 200) == 10 && !hour.roomForUnattended(now: top + 200), "unattended work stops at half")
    for i in 0..<8 { _ = hour.next(now: top + 300 + Double(i)) }
    expect(hour.next(now: top + 600) == .wait(seconds: 3005), "at nine tenths everything waits for the top of the hour")
    expect(hour.used(now: top + 3600 + 1) == 0 && hour.roomForUnattended(now: top + 3601), "the count starts again when the hour turns")
    if case .go = hour.next(now: top + 3601) {} else { expect(false, "a call goes through in the new hour") }
    // What was already spent is remembered when the app is reopened.
    var reopened = CallPacer(limit: 20, recent: (0..<18).map { top + 50 + Double($0) })
    expect(reopened.used(now: top + 100) == 18, "calls made before the app was reopened still count")
    expect(reopened.next(now: top + 100) == .wait(seconds: 3505), "and hold the next one back")
    // Calls from the hour before do not count.
    expect(CallPacer(limit: 20, recent: [top - 30, top - 5]).used(now: top + 1) == 0, "last hour's calls are not counted")
}

// The sign-in follows a redirect only to DrChrono itself
do {
    expect(KeepSignInOnRedirect.isDrChrono(URL(string: "https://app.drchrono.com/api/users/123")), "DrChrono's own address may have the sign-in")
    expect(KeepSignInOnRedirect.isDrChrono(URL(string: "https://drchrono.com/api/users/123")), "and so may its bare domain")
    expect(!KeepSignInOnRedirect.isDrChrono(URL(string: "http://app.drchrono.com/api/users/123")), "never without https")
    expect(!KeepSignInOnRedirect.isDrChrono(URL(string: "https://drchrono.com.example.org/api")), "never a look-alike address")
    expect(!KeepSignInOnRedirect.isDrChrono(URL(string: "https://example.org/drchrono.com")), "never another site")
    expect(!KeepSignInOnRedirect.isDrChrono(nil), "never nowhere")
}

print(failures == 0 ? "All \(checks) checks passed." : "\(failures) of \(checks) checks FAILED.")
exit(failures == 0 ? 0 : 1)
