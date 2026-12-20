import Foundation
import LetterCore

// `swift run LetterSelfTest` - checks the rules with made-up data. No network, no DrChrono, no real patients.

var failures = 0
var checks = 0

func expect(_ ok: Bool, _ what: String) {
    checks += 1
    if !ok {
        failures += 1
        print("FAILED: \(what)")
    }
}

func same<T: Equatable>(_ got: T, _ want: T, _ what: String) {
    checks += 1
    if got != want {
        failures += 1
        print("FAILED: \(what)\n   got:  \(got)\n   want: \(want)")
    }
}

func json(_ text: String) -> Any {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? [:]
}

func object(_ text: String) -> [String: Any] { (json(text) as? [String: Any]) ?? [:] }

// MARK: reading DrChrono's answers

let locked = VisitSummary(object("""
{"id": 501, "patient": 77, "doctor": 9, "office": 3, "scheduled_time": "2026-11-27T10:30:00", "status": "Complete",
 "icd10_codes": ["H35.3211", "E11.9"], "clinical_note": {"locked": true, "pdf": null, "updated_at": "2026-11-27T11:02:00"}}
"""))
expect(locked != nil, "a locked visit is read")
same(locked?.locked, true, "locked flag")
same(locked?.day, "2026-11-27", "visit day")
same(locked?.time, "10:30", "visit time")
same(locked?.icd10 ?? [], ["H35.3211", "E11.9"], "diagnosis codes")
same(locked?.happened, true, "a completed visit happened")

let open = VisitSummary(object("""
{"id": "502", "patient": "78", "scheduled_time": "2026-11-27T11:00:00", "status": "No Show", "clinical_note": {"locked": false}}
"""))
same(open?.id, 502, "IDs sent as text are read")
same(open?.locked, false, "unlocked note")
same(open?.happened, false, "a no-show did not happen")
expect(VisitSummary(object("{\"id\": 503, \"patient\": null, \"scheduled_time\": \"2026-11-27T12:00:00\"}")) == nil, "a break has no visit")
same(VisitSummary(object("{\"id\": 1, \"patient\": 1, \"scheduled_time\": \"\"}"))?.id, 1, "an ID of 1 is a number, not true")
same(VisitSummary(object("{\"id\": 504, \"patient\": 5, \"scheduled_time\": \"2026-11-27T12:00:00\"}"))?.locked, false,
     "no clinical_note means not locked")

let patient = PatientInfo(object("""
{"id": 77, "first_name": "Pat", "last_name": "Example", "date_of_birth": "1950-03-07",
 "primary_care_physician": "Dr. Robin Hale",
 "referring_doctor": {"first_name": "Jane", "middle_name": "", "last_name": "Smith", "suffix": "MD", "fax": "714-555-0123", "phone": "714-555-0100", "specialty": "Optometry"}}
"""))!
same(patient.fullName, "Pat Example", "patient name")
same(patient.listName, "Example, Pat", "patient list name")
same(patient.referring?.displayName, "Jane Smith, MD", "referring doctor name")
same(patient.referring?.fax, "714-555-0123", "referring doctor fax")
same(patient.primaryCare, "Dr. Robin Hale", "primary care name")
expect(PatientInfo(object("{\"id\": 5, \"referring_doctor\": {\"first_name\": \"\", \"last_name\": \"\"}}"))?.referring == nil,
       "an empty referring doctor section is no referring doctor")

same(Days.long("2026-11-27T10:30:00"), "November 27, 2026", "long date")
same(Days.short("1950-03-07"), "03/07/1950", "short date")
same(ICD.dotted("H353211"), "H35.3211", "dot added to a code")
same(ICD.dotted("h35.3211"), "H35.3211", "dot kept in a code")
same(ICD.dotted("E11"), "E11", "three-character code")

// MARK: note text

same(NoteText.clean("<p>Continue&nbsp;AREDS2.</p><p>Return   in 4 weeks<br/>for injection</p>"),
     "Continue AREDS2.\nReturn in 4 weeks\nfor injection", "HTML is removed")
same(NoteText.clean("IOP < 21 & stable"), "IOP < 21 & stable", "a bare < is kept")
same(NoteText.line(name: "Plan", templateName: "Plan", dataType: "String", value: "Observe."), "Observe.", "plan box has no label")
same(NoteText.line(name: "Follow up", templateName: "Plan", dataType: "String", value: "4 weeks"), "Follow up: 4 weeks", "other boxes keep their label")
same(NoteText.line(name: "OCT ordered", templateName: "Plan", dataType: "Checkbox", value: "True"), "OCT ordered", "ticked box")
expect(NoteText.line(name: "OCT ordered", templateName: "Plan", dataType: "Checkbox", value: "False") == nil, "unticked box")
same(NoteText.line(name: "Injection today", templateName: "Plan", dataType: "NullCheckbox", value: "2"), "Injection today: Yes", "yes box")
same(NoteText.line(name: "Injection today", templateName: "Plan", dataType: "NullCheckbox", value: "1"), "Injection today: No", "no box")
expect(NoteText.line(name: "Injection today", templateName: "Plan", dataType: "NullCheckbox", value: "0") == nil, "unanswered box")
same(NoteText.line(name: "VA", templateName: "Exam", dataType: "TwoStrings", value: "20/40/20/25"), "VA: 20 / 40 / 20 / 25", "two strings")
expect(NoteText.line(name: "Drawing", templateName: "Exam", dataType: "FreeDraw", value: "https://x/y.png") == nil, "drawings are left out")
expect(NoteText.line(name: "Plan", templateName: "Plan", dataType: "String", value: "  <br> ") == nil, "an empty value is left out")

var rules = FieldRules()
expect(rules.includes(fieldID: 1, fieldName: "Free text", templateName: "Assessment and Plan"), "template named Plan is in by default")
expect(!rules.includes(fieldID: 2, fieldName: "HPI", templateName: "Subjective"), "other templates are out by default")
rules.set(2, included: true)
rules.set(1, included: false)
expect(rules.includes(fieldID: 2, fieldName: "HPI", templateName: "Subjective"), "a ticked field is in")
expect(!rules.includes(fieldID: 1, fieldName: "Free text", templateName: "Assessment and Plan"), "an unticked field is out")
rules.set(2, included: false)
same(rules.include, [], "unticking removes the tick")

let catalog = FieldCatalog(file: nil)
catalog.learn(fields: [FieldInfo(id: 10, name: "Plan", dataType: "String", templateID: 4),
                       FieldInfo(id: 11, name: "Follow up", dataType: "String", templateID: 4),
                       FieldInfo(id: 12, name: "OCT ordered", dataType: "Checkbox", templateID: 4)],
              template: (id: 4, name: "Plan"))
catalog.learn(fields: [FieldInfo(id: 20, name: "HPI", dataType: "String", templateID: 5)], template: (id: 5, name: "Subjective"))
let items = NoteText.items(values: [NoteValue(fieldID: 20, value: "Blurry vision OD."), NoteValue(fieldID: 10, value: "Eylea OD today."),
                                    NoteValue(fieldID: 11, value: "4 weeks"), NoteValue(fieldID: 12, value: "False"),
                                    NoteValue(fieldID: 99, value: "unknown field")],
                           catalog: catalog, rules: FieldRules())
same(items.map { $0.id }, [20, 10, 11], "filled-in, known fields in note order")
same(items.filter { $0.included }.map { $0.text }, ["Eylea OD today.", "Follow up: 4 weeks"], "only plan fields are in by default")

// MARK: the letter

var settings = LetterSettings()
settings.practiceLines = "1 Main St\nIrvine, CA 92618\n\nPhone (949) 555-0100"
let body = LetterWriter.body(patientName: "Pat Example", visitDay: "2026-11-27",
                             diagnoses: [Diagnosis(code: "H353211", name: "Exudative age-related macular degeneration, right eye, with active choroidal neovascularization"),
                                         Diagnosis(code: "E11.9", name: "")],
                             plan: ["Eylea OD today.\nTolerated well.", "Follow up: 4 weeks"], settings: settings)
expect(body.contains("care of Pat Example, who was seen in our office on November 27, 2026."), "opening sentence is filled in")
expect(body.contains("Diagnoses:\n\u{2022} Exudative age-related macular degeneration, right eye, with active choroidal neovascularization\n\u{2022} E11.9"), "diagnosis list: names without codes; a code only when there is no name")
expect(body.contains("Plan:\n\u{2022} Eylea OD today.\n   Tolerated well.\n\u{2022} Follow up: 4 weeks"), "plan list")
expect(body.hasSuffix("contact our office with any questions."), "closing sentence")
settings.showCodes = false
expect(!LetterWriter.body(patientName: "P", visitDay: "2026-11-27", diagnoses: [Diagnosis(code: "H353211", name: "AMD")], plan: [], settings: settings).contains("H35"),
       "codes can be hidden")
expect(!LetterWriter.body(patientName: "P", visitDay: "2026-11-27", diagnoses: [], plan: [], settings: settings).contains("Plan:"), "no empty headings")

same(LetterWriter.salutation(for: "Jane Smith, MD"), "Dear Dr. Smith:", "doctor with a suffix")
same(LetterWriter.salutation(for: "Dr. Robin Hale"), "Dear Dr. Hale:", "doctor with a title")
same(LetterWriter.salutation(for: "Jane Q. Smith OD"), "Dear Dr. Smith:", "credential without a comma")
same(LetterWriter.salutation(for: "Sam Lee, NP"), "Dear Sam Lee:", "not a doctor")
same(LetterWriter.salutation(for: "Pat Jones"), "Dear Pat Jones:", "no credentials at all")
same(LetterWriter.titled("Pat Jones"), "Pat Jones", "no title without a doctoral degree")
same(LetterWriter.titled("Lee Park, DO"), "Dr. Lee Park", "DO")
same(LetterWriter.titled("Jane Smith, MD"), "Dr. Jane Smith", "Dr. takes the place of MD")
same(LetterWriter.titled("Jane Q. Smith OD"), "Dr. Jane Q. Smith", "trailing credential")
same(LetterWriter.titled("Dr. Robin Hale"), "Dr. Robin Hale", "not titled twice")
same(LetterWriter.titled("Sam Lee, NP"), "Sam Lee, NP", "an NP keeps the letters and gets no title")
same(LetterWriter.titled("Sam Lee NP"), "Sam Lee, NP", "NP without a comma")
same(LetterWriter.titled("John Smith Jr, MD"), "Dr. John Smith, Jr", "suffix kept")
same(LetterWriter.titled("Smith, Jane MD"), "Dr. Jane Smith", "a name written last-first")
same(LetterWriter.salutation(for: "Smith, Jane MD"), "Dear Dr. Smith:", "last-first salutation")
same(LetterWriter.titled("Newport Eye Center"), "Newport Eye Center", "an office is not a doctor")
same(LetterWriter.salutation(for: "Newport Eye Center"), "To whom it may concern:", "an office")
same(LetterWriter.salutation(for: ""), "To whom it may concern:", "no name")
same(LetterWriter.salutation(for: "John Smith Jr, MD"), "Dear Dr. Smith:", "suffix before the credential")

let content = LetterWriter.content(recipientName: "Jane Smith, MD", recipientFax: "7145550123", patient: patient, visitDay: "2026-11-27",
                                   body: body, doctorName: "Alex Doe, MD", settings: settings,
                                   today: Date(timeIntervalSince1970: 1_795_000_000))
same(content.recipient, ["Dr. Jane Smith", "Fax (714) 555-0123"], "recipient block")
same(content.regarding, ["RE: Pat Example", "Date of birth: 03/07/1950", "Date of visit: November 27, 2026"], "regarding block")
same(content.practiceLines, ["1 Main St", "Irvine, CA 92618", "Phone (949) 555-0100"], "letterhead lines")
same(content.closing, ["Sincerely,", "Alex Doe, MD", "Electronically signed", "Retina Orange County"], "closing block")
settings.signature = "A. Doe, MD, FASRS"
same(LetterWriter.content(recipientName: "X", recipientFax: "", patient: patient, visitDay: "2026-11-27", body: "b", doctorName: "Alex Doe, MD",
                          settings: settings, today: Date()).closing[1], "A. Doe, MD, FASRS", "signature from Settings wins")

// MARK: fax

same(FaxRouter.address(fax: "(714) 555-0123", domain: "nextivafax.com"), "17145550123@nextivafax.com", "fax address")
same(FaxRouter.address(fax: "1-714-555-0123", domain: " NextivaFax.com "), "17145550123@nextivafax.com", "leading 1 and spaces")
expect(FaxRouter.address(fax: "555-0123", domain: "nextivafax.com") == nil, "seven digits is not a fax number")
expect(FaxRouter.address(fax: "014-555-0123", domain: "nextivafax.com") == nil, "area code cannot start with 0")
expect(FaxRouter.address(fax: "7145550123", domain: "a@b.com") == nil, "domain cannot hold an @")
same(FaxNumber.pretty("7145550123"), "(714) 555-0123", "pretty number")
same(FaxNumber.dashed("(714) 555-0123"), "714-555-0123", "dashed number")
let pdf = Data((0..<300).map { UInt8($0 % 251) })
let mime = String(decoding: FaxRouter.mime(from: "admin@retinaoc.com", to: "17145550123@nextivafax.com", subject: "Letter", pdf: pdf, boundary: "B0"), as: UTF8.self)
expect(mime.hasPrefix("From: admin@retinaoc.com\r\nTo: 17145550123@nextivafax.com\r\nSubject: Letter\r\n"), "email headers")
expect(mime.contains("filename=\"Letter.pdf\""), "attachment name is plain")
expect(mime.hasSuffix("\r\n--B0--\r\n"), "email is closed")
expect(!mime.contains("Example"), "no patient name in the email")
let encoded = mime.components(separatedBy: "base64\r\n\r\n").last?.components(separatedBy: "\r\n--B0--").first ?? ""
same(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters), pdf, "the PDF survives the email")

// MARK: recipients

let first = Recipients.candidates(previous: [], patient: patient, book: [])
same(first.map { $0.contact.name }, ["Jane Smith, MD", "Dr. Robin Hale"], "first visit: the chart's doctors are offered")
expect(first.allSatisfy { !$0.selected }, "first visit: nobody is ticked")
same(first[0].origin, .chart, "referring doctor comes from the chart")
expect(!first[1].contact.faxIsUsable, "primary care has no fax number in DrChrono")

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString).json")
let book = RecipientBook(file: tmp)
var hale = Contact(name: "Robin Hale, MD", fax: "949-555-0177")
hale.needsEntry = true
book.remember(patient: 77, recipients: [first[0].contact, hale, Contact(name: "No Fax", fax: "")])
let reopened = RecipientBook(file: tmp)
same(reopened.previous(patient: 77).map { $0.name }, ["Jane Smith, MD", "Robin Hale, MD"], "recipients are remembered per patient")
same(reopened.previous(patient: 78), [], "another patient has none")
same(reopened.toEnter.map { $0.name }, ["Robin Hale, MD"], "the added contact is waiting to be entered in DrChrono")

let second = Recipients.candidates(previous: reopened.previous(patient: 77), patient: patient, book: reopened.contacts)
same(second.map { $0.contact.name }, ["Jane Smith, MD", "Robin Hale, MD"], "second visit: no duplicates of the chart's doctors")
expect(second.allSatisfy { $0.selected && $0.origin == .previous }, "second visit: previous recipients are ticked")

var moved = patient
moved.referring?.fax = "714-555-0999"
let third = Recipients.candidates(previous: reopened.previous(patient: 77), patient: moved, book: reopened.contacts)
same(third.count, 3, "a new fax number in the chart is offered as its own row")
same(third[2].selected, false, "and is not ticked")

var other = PatientInfo(id: 80)
other.primaryCare = "Robin Hale MD"
let fromBook = Recipients.candidates(previous: [], patient: other, book: reopened.contacts)
same(fromBook.first?.contact.fax, "949-555-0177", "primary care fax comes from the address book")
same(fromBook.first?.selected, false, "but still needs ticking")

reopened.remember(patient: 77, recipients: [hale])
same(reopened.previous(patient: 77).map { $0.name }, ["Robin Hale, MD"], "the next visit starts from the last letter's recipients")
same(reopened.contacts.count, 2, "the address book keeps everyone")
reopened.setNeedsEntry(reopened.contacts.first { $0.name.hasPrefix("Robin") }!.id, false)
reopened.upsert(hale)
same(reopened.toEnter.count, 0, "a contact marked as entered stays entered")
same(reopened.search("hale rob").count, 1, "address book search")
try? FileManager.default.removeItem(at: tmp)

// MARK: NPI registry

var q = NPIRegistry.Query()
q.last = "Smith"; q.first = "Ja"; q.state = "ca"
let lookupURL = NPIRegistry.url(q)?.absoluteString ?? ""
expect(lookupURL.contains("last_name=Smith") && lookupURL.contains("first_name=Ja*") && lookupURL.contains("state=CA")
       && lookupURL.contains("enumeration_type=NPI-1") && lookupURL.contains("version=2.1"), "NPI search address")
q.last = "1234567893"; q.first = ""
expect(NPIRegistry.url(q)?.absoluteString.contains("number=1234567893") == true, "a typed NPI is searched as a number")
q.last = "S"
expect(NPIRegistry.url(q) == nil, "one letter is not searched")

let found = NPIRegistry.parse(json("""
{"result_count": 2, "results": [
 {"number": "1234567893", "enumeration_type": "NPI-1",
  "basic": {"first_name": "JANE", "last_name": "SMITH", "middle_name": "Q", "credential": "M.D.", "status": "A"},
  "addresses": [
    {"address_purpose": "MAILING", "address_1": "PO BOX 1", "city": "IRVINE", "state": "CA", "postal_code": "926180001", "telephone_number": "949-555-0000"},
    {"address_purpose": "LOCATION", "address_1": "100 MAIN ST", "address_2": "STE 200", "city": "IRVINE", "state": "CA", "postal_code": "926181234", "telephone_number": "949-555-0100", "fax_number": "949-555-0101"}],
  "practiceLocations": [
    {"address_1": "5 OAK AVE", "city": "TUSTIN", "state": "CA", "postal_code": "92780", "telephone_number": "714-555-0200"}],
  "taxonomies": [{"desc": "Internal Medicine", "primary": false}, {"desc": "Optometrist", "primary": true}]},
 {"number": 1999999992, "enumeration_type": "NPI-2",
  "basic": {"organization_name": "NEWPORT EYE CENTER", "status": "A"},
  "addresses": [{"address_purpose": "LOCATION", "address_1": "9 BAY RD", "city": "NEWPORT BEACH", "state": "CA", "postal_code": "92660", "fax_number": "9495550909"}],
  "taxonomies": []}
]}
"""))
same(found.count, 3, "one row per practice address")
same(found[0].name, "Jane Smith, MD", "registry name is tidied")
same(found[0].fax, "(949) 555-0101", "registry fax")
same(found[0].address, "100 Main St, Ste 200, Irvine, CA 92618", "registry address")
same(found[0].specialty, "Optometrist", "primary specialty")
same(found[0].npi, "1234567893", "NPI")
same(found[1].name, "Newport Eye Center", "organizations are read")
same(found[1].npi, "1999999992", "an NPI sent as a number is read")
same(found[2].address, "5 Oak Ave, Tustin, CA 92780", "rows without a fax number come last")
expect(found.allSatisfy { $0.needsEntry }, "registry contacts are waiting to be entered in DrChrono")
same(found[0].cardText, "First name: Jane\nMiddle name: Q\nLast name: Smith\nSuffix: MD\nNPI: 1234567893\nSpecialty: Optometrist\nAddress: 100 Main St, Ste 200, Irvine, CA 92618\nPhone: (949) 555-0100\nFax: (949) 555-0101",
     "contact card text")
same(NPIRegistry.parse(json("{\"Errors\": [{\"description\": \"x\"}]}")).count, 0, "an error answer gives no rows")

// MARK: what was sent

let log = SentLog(file: nil)
same(log.state(appointment: 501), .ready, "nothing sent yet")
log.record(SentFax(appointment: 501, patient: 77, recipient: "Jane Smith, MD", fax: "(949) 555-0199", at: Date(), gmailID: "t1", test: true))
same(log.state(appointment: 501), .ready, "a test fax does not count as sent")
expect(!log.alreadySent(appointment: 501, fax: "9495550199"), "a test fax can be followed by the real one")
log.recordUnknown(appointment: 501, fax: "714-555-0123")
same(log.state(appointment: 501), .check, "an unanswered send needs a person")
expect(log.outcomeUnknown(appointment: 501, fax: "(714) 555-0123"), "unknown outcome is per number")
log.record(SentFax(appointment: 501, patient: 77, recipient: "Jane Smith, MD", fax: "1 (714) 555-0123", at: Date(), gmailID: "m1", test: false))
same(log.state(appointment: 501), .sent, "sent")
expect(log.alreadySent(appointment: 501, fax: "714.555.0123"), "the same number is not faxed twice")
expect(!log.alreadySent(appointment: 502, fax: "714.555.0123"), "another visit is another letter")
log.setSkipped(502, true)
same(log.state(appointment: 502), .skipped, "skipped")
log.setSkipped(502, false)
same(log.state(appointment: 502), .ready, "un-skipped")

// MARK: settings

let empty = try? JSONDecoder().decode(Config.self, from: Data("{}".utf8))
same(empty, Config(), "an empty settings file gives the defaults")
same(Config().testMode, true, "the app starts in test mode")
same(Config().faxFrom, "admin@retinaoc.com", "fax sender")
documentChecks()

// MARK: last visit

do {
    func v(_ id: Int, _ when: String, _ status: String = "Complete") -> VisitSummary {
        VisitSummary(id: id, patientID: 7, doctorID: 1, officeID: 1, scheduled: when, status: status, locked: true, icd10: [])
    }
    let all = [v(1, "2026-03-02T09:00:00"), v(2, "2026-11-20T14:30:00"), v(3, "2026-12-01T08:00:00", "Cancelled"),
               v(4, "2027-01-15T10:00:00"), v(5, "2026-11-20T08:15:00"), v(6, "2026-12-19T16:00:00", "No Show")]
    same(LastVisit.recent(all, today: "2026-12-19").map { $0.id }, [2, 5, 1], "last visit: latest first, without cancelled, no-show or future ones")
    same(LastVisit.recent(all, today: "2026-12-19", limit: 1).map { $0.id }, [2], "last visit: the limit")
    same(LastVisit.recent([v(4, "2027-01-15T10:00:00")], today: "2026-12-19").count, 0, "last visit: only a future appointment")
    let w = LastVisit.windows(today: Days.date("2026-12-19")!)
    same(w.count, 3, "last visit: three years of windows")
    same(w.first?.to, "2026-12-19", "last visit: the first window ends today")
    same(w.first?.from, "2025-12-19", "last visit: the first window is a year long")
    same(w.count == 3 && w[1].to < w[0].from && w[2].to < w[1].from, true, "last visit: the windows do not overlap")
}

print(failures == 0 ? "Self-test passed (\(checks) checks)." : "Self-test: \(failures) of \(checks) checks FAILED.")
exit(failures == 0 ? 0 : 1)
