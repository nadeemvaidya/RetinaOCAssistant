import Foundation
import LetterCore

/// The visit documents: form filling, the referral directory, the short letters and the email. Made-up data only.
func documentChecks() {
    guard let p = PatientDemographics(object("""
    {"id": 7, "first_name": "Pat", "last_name": "Example", "date_of_birth": "1950-03-07", "gender": "Female",
     "address": "1 Main St", "city": "Irvine", "state": "CA", "zip_code": "92618", "cell_phone": "714-555-0100",
     "email": "pat@example.com",
     "primary_insurance": {"insurance_company": "Acme Health", "insurance_id_number": "M123", "insurance_group_number": "G9"}}
    """)) else {
        expect(false, "patient details read")
        return
    }
    same(p.fullAddress, "1 Main St, Irvine, CA 92618", "address on one line")
    same(p.sexWord, "Female", "sex")
    let day = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 3, day: 6, hour: 12).date ?? Date()
    same(p.age(on: day), 75, "age the day before a birthday")

    let v = FormVariables.values(patient: p, visitDay: "2026-11-30", today: day, doctorName: "Dr A", practiceName: "Practice",
                                 practiceLines: ["1 St", "Phone 1"], vision: ["visionOD": "20/40", "other": "x"],
                                 choice: FormChoice(name: "Center A", fax: "7145550123"))
    same(v["patient.dob"], "03/07/1950", "dob variable")
    same(v["insurance.memberID"], "M123", "member ID variable")
    same(v["visit.date"], "11/30/2026", "visit date variable")
    same(v["visionOD"], "20/40", "vision variable")
    expect(v["other"] == nil, "only known vision keys are taken")
    same(v["choice.fax"], "(714) 555-0123", "choice fax variable")
    expect(Set(FormVariables.all.map { $0.key }).isSubset(of: Set(v.keys).union(FormVariables.vision)), "every listed variable has a value")

    same(FormVariables.guess(field: "Patient Last Name"), "patient.last", "guess last name")
    same(FormVariables.guess(field: "DOB"), "patient.dob", "guess dob")
    same(FormVariables.guess(field: "Visual Acuity OD"), "visionOD", "guess vision right")
    same(FormVariables.guess(field: "pinhole_left"), "pinholeOS", "guess pinhole left")
    same(FormVariables.guess(field: "Physician Phone"), nil, "the doctor's phone is not the patient's")
    same(FormVariables.guess(field: "Zip Code"), "patient.zip", "guess zip")
    same(FormVariables.guess(field: "Member ID #"), "insurance.memberID", "guess member ID")
    same(FormVariables.guess(field: "Signature"), nil, "signature is left alone")

    same(FormVariables.vision(note: [(name: "Vision OD", value: " 20/25 "), (name: "PinholeOS", value: "")],
                              names: ["visionOD": "visionod", "pinholeOS": "pinholeOS"]),
         ["visionOD": "20/25"], "vision fields found by name, empty ones skipped")

    var t = TemplateFile(label: "", file: "a.pdf", mapping: ["Name": "patient.fullName", "Fax": "choice.fax", "Mid": "patient.middle"])
    same(t.fieldValues(v), ["Name": "Pat Example", "Fax": "(714) 555-0123"], "form values, empty ones left out")
    var s = DocSettings()
    t.label = "Center A"
    s.templates["x"] = [TemplateFile(label: "", file: "all.pdf"), t]
    same(s.template(for: "x", choice: FormChoice(name: "center a"))?.file, "a.pdf", "a choice's own form")
    same(s.template(for: "x", choice: FormChoice(name: "Center B"))?.file, "all.pdf", "the unlabelled form for the rest")
    expect(s.template(for: "y", choice: nil) == nil, "no form added")
    s.customTypes = [DocumentType(id: "custom-1", title: "School Note", icon: "doc", style: .pdfForm)]
    same(s.types.count, DocumentCatalog.builtIn.count + 1, "a kind added in Settings gets a button")
    let back = (try? JSONEncoder().encode(s)).flatMap { try? JSONDecoder().decode(DocSettings.self, from: $0) }
    expect(back == s, "document settings round trip")
    expect((try? JSONDecoder().decode(DocSettings.self, from: Data("{}".utf8))) == DocSettings(), "empty settings load as defaults")
    same(DocumentCatalog.builtIn.map { $0.title }, ["Referrer Letter", "Referral Request", "DMV Form", "Work Excuse",
         "Low Vision Referral", "Surgical Packet", "Handouts", "Drug Authorization"], "the buttons, in order")
    same(DocumentCatalog.builtIn.filter { !$0.offersChart }.map { $0.id }, ["surgical-packet", "handouts"], "no Save to Chart for these")
    same(DocumentCatalog.builtIn[3].fileName, "WorkExcuse.pdf", "plain file name")

    // The directory
    let csv = "Name,Specialty,Group,Phone,Fax,Address,City,Zip\r\n\"Smith, Jane MD\",Cardiology,Hoag Med Grp,7145550001,7145550002,\"1 A St, Ste 2\",Irvine,92618\nBob Jones MD,Cardiology,Mission Heritage Medical Group,,7145550003,2 B St,Mission Viejo,92691\nAmy Wu MD,Cardiology,,,,3 C St,Irvine,92618\nCal Roe MD,Neurology,,,,4 D St,Irvine,92618\n"
    let found = ReferralDirectory.parse(csv: csv, group: "Hoag")
    same(found.count, 4, "four doctors read")
    guard found.count == 4 else { return }
    same(found[0].contact.name, "Smith, Jane MD", "quoted name with a comma")
    same(found[0].groups, ["Hoag Medical Group"], "group spelled one way")
    same(found[1].groups, ["Mission Heritage"], "second group")
    same(found[2].groups, ["Hoag Medical Group"], "a row with no group takes the one given")
    same(found[0].contact.address, "1 A St, Ste 2, Irvine 92618", "address with city and zip")
    same(ReferralDirectory.search(found, text: "cardio irvine", groups: []).count, 2, "search by specialty and city")
    same(ReferralDirectory.search(found, text: "", groups: ["Mission Heritage"]).map { $0.contact.name }, ["Bob Jones MD"], "group filter")
    same(ReferralDirectory.groups(in: found), ["Hoag Medical Group", "Mission Heritage"], "groups offered")
    var rng = SystemRandomNumberGenerator()
    let alts = ReferralDirectory.alternates(primary: found[0], pool: found, patientCity: "Irvine", patientZip: "92618-1234", using: &rng)
    same(alts.map { $0.contact.name }, ["Amy Wu MD", "Bob Jones MD"], "others of the same specialty, the patient's city first")
    expect(ReferralDirectory.alternates(primary: found[3], pool: found, patientCity: "", patientZip: "", using: &rng).isEmpty, "no one else in that specialty")
    let merged = ReferralDirectory.merge(found, adding: ReferralDirectory.parse(csv: "Name,Fax\nBob Jones MD,7145550003\n", group: "Hoag Medical Group"))
    same(merged.count, 4, "a doctor already listed is not added twice")
    same(merged[1].groups, ["Mission Heritage", "Hoag Medical Group"], "and gains the new group")
    same(ReferralDirectory.pool(imported: found, book: [Contact(name: "Bob Jones MD", fax: "7145550003"), Contact(name: "New Doc", fax: "")]).count, 5, "address book added once")

    // The letters
    var ls = LetterSettings()
    ls.practiceName = "Retina Orange County"
    let excuse = ShortLetters.workExcuse(patientName: "Pat Example", visitDay: "2026-11-30", letter: ls, docs: DocSettings(), today: day)
    same(excuse.body.last, "Pat Example was seen at Retina Orange County on November 30, 2026. Please excuse them from work. They may return to work on December 1, 2026.", "work excuse")
    same(excuse.body.first, "To whom it may concern:", "work excuse greeting")
    same(excuse.signer, "Nadeem N. Vaidya, M.D.", "signer")
    same(ShortLetters.dayAfter("2026-12-31"), "January 1, 2027", "day after, over the year end")
    let forPatient = ShortLetters.referralForPatient(patient: p, primary: found[0], alternates: alts, letter: ls, docs: DocSettings(), today: day)
    let text = forPatient.body.joined(separator: "\n")
    expect(text.contains("You are being referred to:\n\nDr. Jane Smith\nCardiology\n1 A St, Ste 2, Irvine 92618\nPhone: (714) 555-0001\nFax: (714) 555-0002"), "the patient's letter names the doctor with contact details")
    expect(text.contains("You may also see:\n\nDr. Amy Wu"), "and the other choices")
    let fax = ShortLetters.referralFax(patient: p, primary: found[0], reason: "Chest pain", letter: ls, docs: DocSettings(), today: day)
    let faxText = fax.body.joined(separator: "\n")
    expect(faxText.hasPrefix("To: Dr. Jane Smith\n"), "the fax addresses the doctor as Dr.")
    expect(faxText.contains("We are referring the following patient to your office:\n\nName: Pat Example\nDate of birth: 03/07/1950"), "the fax gives the patient's details")
    expect(faxText.contains("Insurance: Acme Health, member ID M123") && faxText.contains("Reason for referral: Chest pain"), "insurance and reason")
    expect(faxText.hasSuffix("Please contact the patient to set up an appointment."), "the request")
    expect(!faxText.contains("Amy Wu") && !faxText.contains("Bob Jones"), "the fax does not name the other choices")
    expect(!fax.footer.isEmpty && forPatient.footer.isEmpty, "confidentiality footer on the fax only")

    // Where a form is sent
    expect(FormChoice(name: "DMV", fax: "916-555-0100").canSend && !FormChoice(name: "DMV", fax: "555").canSend, "a place needs a ten-digit fax number")
    expect(FormChoice(name: "Clinic", email: "forms@clinic.example", delivery: .email).canSend
           && !FormChoice(name: "Clinic", fax: "9165550100", delivery: .email).canSend, "or, by email, a valid address")
    let oldChoice = try? JSONDecoder().decode(FormChoice.self, from: Data(#"{"name": "Center A", "fax": "7145550123"}"#.utf8))
    expect(oldChoice?.delivery == .fax && oldChoice?.email == "", "a place saved before email existed loads as fax")

    // The diagnosis list in a letter
    func dx(_ code: String, _ name: String) -> Diagnosis { Diagnosis(code: code, name: name) }
    let dry = "Nonexudative age-related macular degeneration"
    let tidy = DiagnosisCleanup.forLetter([
        dx("H35.3111", "\(dry), right eye, early dry stage"),
        dx("H35.3112", "\(dry), right eye, intermediate dry stage"),
        dx("H35.3122", "\(dry), left eye, intermediate dry stage"),
        dx("H43.811", "Vitreous degeneration, right eye"),
        dx("H43.812", "Vitreous degeneration, left eye"),
        dx("H25.13", "Age-related nuclear cataract, bilateral"),
        dx("H25.11", "Age-related nuclear cataract, right eye"),
        dx("E11.9", "Type 2 diabetes mellitus without complications"),
    ]).map { $0.name }
    same(tidy, ["\(dry), bilateral, intermediate dry stage", "Vitreous degeneration, bilateral",
                "Age-related nuclear cataract, bilateral", "Type 2 diabetes mellitus without complications"],
         "diagnoses: the worse stage per eye, a right and left pair as one bilateral line, a one-eye line dropped when bilateral is listed")
    same(DiagnosisCleanup.forLetter([dx("H35.3131", "\(dry), bilateral, early dry stage"),
                                     dx("H35.3211", "Exudative age-related macular degeneration, right eye, with active choroidal neovascularization")]).count, 2,
         "diagnoses: bilateral dry stays when only one eye has something worse")
    same(DiagnosisCleanup.forLetter([dx("H35.3112", "\(dry), right eye, intermediate dry stage"),
                                     dx("H35.3211", "Exudative age-related macular degeneration, right eye, with active choroidal neovascularization")]).map { $0.code },
         ["H35.3211"], "diagnoses: wet outranks dry in the same eye")
    same(DiagnosisCleanup.forLetter([dx("H35.031", "Hypertensive retinopathy, right eye"),
                                     dx("H35.032", "Hypertensive retinopathy, left eye, mild")]).count, 2,
         "diagnoses: look-alikes are not merged")

    // The order of the note's fields
    var rules = FieldRules()
    let noteItems = [NoteItem(id: 1, template: "Plan", name: "Plan", text: "A", included: true),
                     NoteItem(id: 2, template: "Exam", name: "IOP", text: "B", included: false),
                     NoteItem(id: 3, template: "Plan", name: "Follow up", text: "C", included: true)]
    let movedUp = rules.move(3, up: true, in: noteItems)
    same(movedUp.map { $0.id }, [3, 1, 2], "moving a ticked field up passes the unticked ones between")
    same(rules.sorted(noteItems).map { $0.id }, [3, 1, 2], "the order is remembered")
    same(rules.sorted(noteItems + [NoteItem(id: 9, template: "", name: "New", text: "D", included: true)]).map { $0.id },
         [3, 1, 2, 9], "a field never ordered comes after the ordered ones")
    same(rules.move(3, up: true, in: movedUp).map { $0.id }, [3, 1, 2], "the first field cannot move up")
    let oldRules = try? JSONDecoder().decode(FieldRules.self, from: Data(#"{"include": [5], "exclude": [], "keywords": ["plan"]}"#.utf8))
    expect(oldRules?.include == [5] && oldRules?.order == [], "field choices saved before ordering existed still load")

    // The record page behind a faxed letter in the chart
    let sentAt = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "America/Los_Angeles"),
                                year: 2026, month: 12, day: 1, hour: 16, minute: 21).date ?? Date()
    let record = ShortLetters.faxRecord(recipients: [(name: "Jane Smith MD", fax: "7145550002"), (name: "", fax: "949-555-0003")],
                                        at: sentAt, timeZone: TimeZone(identifier: "America/Los_Angeles") ?? .current)
    let recordText = record.body.joined(separator: "\n")
    expect(recordText.contains("faxed on December 1, 2026 at 4:21 PM to:"), "fax record: when")
    expect(recordText.contains("\u{2022} Jane Smith MD, fax (714) 555-0002") && recordText.contains("\u{2022} Recipient, fax (949) 555-0003"), "fax record: to whom")
    expect(record.signer.isEmpty && record.signOff.isEmpty, "fax record: not signed")

    // Email
    same(Outbound.emailAddress(" pat@example.com "), "pat@example.com", "email accepted")
    expect(Outbound.emailAddress("pat@example") == nil && Outbound.emailAddress("a b@example.com") == nil, "bad emails refused")
    let mime = String(decoding: Outbound.mime(from: "a@x.com", to: "b@y.com", subject: "From us", body: "Hello",
                                             attachments: [(name: "WorkExcuse.pdf", pdf: Data("%PDF".utf8))], boundary: "B"), as: UTF8.self)
    expect(mime.contains("To: b@y.com\r\n") && mime.contains("filename=\"WorkExcuse.pdf\"")
           && mime.contains(Data("Hello".utf8).base64EncodedString()) && mime.hasSuffix("\r\n--B--\r\n"), "email with a text and an attachment")
}
