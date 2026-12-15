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
    expect(Set(FormVariables.all.map { $0.key }).isSubset(of: Set(v.keys).union(FormVariables.named)), "every listed variable has a value")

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

    same(FormVariables.vision(text: "Exam\nVA: OD 20/40 PH 20/30, OS 20/25-2 PH NI\nIOP OD 15 OS 16"),
         ["visionOD": "20/40", "pinholeOD": "20/30", "visionOS": "20/25-2", "pinholeOS": "NI", "iopOD": "15", "iopOS": "16"],
         "vision and pressures read from lines of the note")
    same(FormVariables.vision(text: "visionOD: 20/50\nvisionOS: CF 3ft\npinholeOD: 20/40\npinholeOS:\nPlan: return 4 weeks"),
         ["visionOD": "20/50", "visionOS": "CF 3ft", "pinholeOD": "20/40"], "vision read from named lines, an empty one skipped")
    same(FormVariables.vision(text: "Pinhole: OD 20/30 OS 20/25. Visual acuity right eye 20/60, left eye HM."),
         ["pinholeOD": "20/30", "pinholeOS": "20/25", "visionOD": "20/60", "visionOS": "HM"], "pinhole first, then vision in words")
    same(FormVariables.vision(text: "Eylea OD today. Follow up in 20/40 days. Aim for 20/20."), [:], "no vision word, nothing taken")
    same(FormVariables.vision(text: "VA today was discussed at length with the patient and family. OD 20/40"), [:],
         "a value far from the vision word is not taken")
    same(FormVariables.vision(text: "Dist VA sc 20/80 20/100", names: [:]), [:], "values with no eye are not guessed")
    same(FormVariables.vision(text: "Acuity R: 20/30 Acuity L: 20/70", names: ["visionOD": "Acuity R", "visionOS": "Acuity L"]),
         [:], "names split into two words are not matched in running text")
    same(FormVariables.vision(text: "AcuityR 20/30 AcuityL 20/70", names: ["visionOD": "Acuity R", "visionOS": "Acuity L"]),
         ["visionOD": "20/30", "visionOS": "20/70"], "the names from Settings are recognised")
    same(FormVariables.vision(note: [(name: "visionOD", value: "20/40"), (name: "Weight", value: "150")], names: [:]),
         ["visionOD": "20/40"], "flowsheet entries found by name")

    same(FormVariables.vision(text: "VA OD 20/40 OS 20/25\nIOP: OD 15 OS 16mmHg\nPlan: return 4 weeks"),
         ["visionOD": "20/40", "visionOS": "20/25", "iopOD": "15", "iopOS": "16"], "eye pressures read from a line of the note")
    same(FormVariables.vision(text: "iopOD: 14.5\niopOS:\nBlood pressure right arm 120 over 80"), ["iopOD": "14.5"],
         "a pressure with no value is skipped, and blood pressure is not taken")
    same(FormVariables.vision(note: [(name: "iopOD", value: "18"), (name: "IOP OS", value: "21")], names: [:]),
         ["iopOD": "18", "iopOS": "21"], "flowsheet pressures found by name")
    same(FormVariables.guess(field: "IOP OS"), "iopOS", "guess pressure left")

    same(LetterWriter.examSentence(["visionOD": "20/40", "visionOS": "20/25", "iopOD": "15", "iopOS": "16 mmHg"]),
         "The vision was 20/40 in the right eye and 20/25 in the left eye. The intraocular pressures were 15mmHg right eye and 16mmHg left eye.",
         "the whole exam sentence")
    same(LetterWriter.examSentence(["visionOD": "20/40", "visionOS": "20/25", "iopOD": "15", "iopOS": " "]),
         "The vision was 20/40 in the right eye and 20/25 in the left eye. The intraocular pressure was 15mmHg right eye.",
         "one pressure missing")
    same(LetterWriter.examSentence(["visionOD": "20/40", "visionOS": "20/25"]),
         "The vision was 20/40 in the right eye and 20/25 in the left eye.", "no pressures, no pressure sentence")
    same(LetterWriter.examSentence(["pinholeOD": "20/30"]), "", "nothing found, no sentence")
    do {
        let ls = LetterSettings()
        let dx = [Diagnosis(code: "H353211", name: "Wet AMD, right eye")]
        let letter = LetterWriter.body(patientName: "Pat Example", visitDay: "2026-11-27", diagnoses: dx, plan: ["Eylea today"],
                                       settings: ls, measured: ["visionOD": "20/40", "visionOS": "20/25"])
        let at = { (s: String) in letter.range(of: s)?.lowerBound }
        expect(at("The vision was") != nil && at("Diagnoses:") != nil && at("The vision was")! < at("Diagnoses:")!,
               "the exam sentence comes before the diagnoses")
        let sum = LetterWriter.body(patientName: "Pat Example", visitDay: "2026-11-27", diagnoses: dx, plan: ["Eylea today"],
                                    settings: ls, measured: ["visionOD": "20/40", "visionOS": "20/25"], wording: false)
        expect(sum.hasPrefix("The vision was"), "the summary starts with the exam, not the sentence to the doctor")
        expect(sum.contains("Wet AMD, right eye") && sum.contains("Eylea today"), "the summary keeps the diagnoses and the plan")
        let intro = ls.intro.replacingOccurrences(of: "{patient}", with: "Pat Example")
            .replacingOccurrences(of: "{date}", with: Days.long("2026-11-27")).trimmingCharacters(in: .whitespacesAndNewlines)
        expect(intro.isEmpty || (letter.contains(intro) && !sum.contains(intro)), "only the letter has the opening sentence")
        let c = LetterWriter.summary(patientName: "Pat Example", dob: "1950-03-07", visitDay: "2026-11-27", body: sum,
                                     settings: ls, today: Date())
        same(c.title, "After Visit Summary", "summary title")
        expect(c.recipient.isEmpty && c.salutation.isEmpty && c.closing.isEmpty, "a summary has no recipient, greeting or signature")
        same(c.regarding, ["Pat Example", "Date of birth: 03/07/1950", "Date of visit: November 27, 2026"], "who and when")
    }

    let nextAll = ["nextVisit": "in 4 weeks.", "nextDil": "both", "nextProcOD": "Eylea", "nextProcOS": "Vabysmo"]
    same(LetterWriter.nextSentence(nextAll, toPatient: true),
         "Your next appointment will be in 4 weeks. You will be dilated in both eye(s). You are tentatively scheduled for Eylea right eye, Vabysmo left eye.",
         "what comes next, to the patient")
    same(LetterWriter.nextSentence(nextAll, toPatient: false),
         "The patient's next appointment will be in 4 weeks. The patient is tentatively scheduled for Eylea right eye, Vabysmo left eye.",
         "what comes next, to a doctor: no dilation")
    same(LetterWriter.nextSentence(["nextVisit": "in 4 weeks", "nextProcOS": "Eylea", "nextProcOD": " "], toPatient: true),
         "Your next appointment will be in 4 weeks. You are tentatively scheduled for Eylea left eye.", "one procedure and no dilation")
    same(LetterWriter.nextSentence(["nextDil": "right"], toPatient: false), "", "nothing for a doctor, no sentence")
    same(LetterWriter.nextSentence([:], toPatient: true), "", "nothing planned, no sentence")
    do {
        let ls = LetterSettings()
        let letter = LetterWriter.body(patientName: "Pat Example", visitDay: "2026-11-27", diagnoses: [], plan: ["Eylea today"],
                                       settings: ls, measured: nextAll)
        let sum = LetterWriter.body(patientName: "Pat Example", visitDay: "2026-11-27", diagnoses: [], plan: ["Eylea today"],
                                    settings: ls, measured: nextAll, wording: false)
        expect(sum.hasSuffix("Eylea right eye, Vabysmo left eye."), "the summary ends with what comes next")
        expect(letter.contains("The patient's next appointment") && !letter.contains("dilated"), "the letter says it to the doctor")
        let plan = letter.range(of: "Eylea today")!.lowerBound, next = letter.range(of: "The patient's next")!.lowerBound
        expect(plan < next, "what comes next follows the plan")
        let closing = ls.closing.trimmingCharacters(in: .whitespacesAndNewlines)
        expect(closing.isEmpty || letter.hasSuffix(closing), "the letter's closing sentence stays last")
    }
    same(FormVariables.vision(note: [(name: "nextVisit", value: "4 weeks"), (name: "Next Proc OD", value: "Eylea")], names: [:]),
         ["nextVisit": "4 weeks", "nextProcOD": "Eylea"], "next-visit entries found by name")
    same(FormVariables.vision(text: "nextVisit: 20/40 OD"), [:], "next-visit entries are never read out of a sentence")

    same(SurgeryPlan.procedure("Recommend PPV, membrane peel, gas OD. Risks, benefits and alternatives were discussed including infection, bleeding and retinal detachment. Patient wishes to proceed.", eye: "right eye"),
         "PPV, membrane peel, gas right eye", "the operation without the risks, eye written out once")
    same(SurgeryPlan.procedure("Pars plana vitrectomy with membrane peel\nRisks include infection, bleeding, loss of vision", eye: "left eye"),
         "Pars plana vitrectomy with membrane peel left eye", "risks on a line of their own")
    same(SurgeryPlan.procedure("PPV/EL/C3F8 - R/B/A discussed", eye: "left eye"), "PPV/EL/C3F8 left eye", "R/B/A in the same sentence")
    same(SurgeryPlan.procedure("Schedule for scleral buckle and cryotherapy in the right eye.", eye: "right eye"),
         "scleral buckle and cryotherapy right eye", "nothing about risks: the whole entry")
    same(SurgeryPlan.procedure("Vitrectomy\nEndolaser\nSilicone oil\nI discussed the risks of surgery at length.", eye: "right eye"),
         "Vitrectomy, Endolaser, Silicone oil right eye", "one procedure to a line")
    same(SurgeryPlan.procedure("To consider vitrectomy if the hemorrhage does not clear", eye: "right eye"), nil, "to consider: ignored")
    same(SurgeryPlan.procedure("Would recommend observation for now. Risks of surgery discussed.", eye: "left eye"), nil, "observation: ignored")
    same(SurgeryPlan.procedure("Risks and benefits were discussed.", eye: "left eye"), nil, "only risks: nothing to print")
    same(SurgeryPlan.procedure("  ", eye: "left eye"), nil, "an empty entry")
    same(SurgeryPlan.procedure("Trabeculectomy", eye: "left eye"), "Trabeculectomy left eye", "a word containing rba is not cut")
    do {
        let v = FormVariables.values(patient: p, visitDay: "2026-11-27", today: Date(), doctorName: "", practiceName: "",
                                     practiceLines: [], vision: ["surgeryOD": "Recommend PPV. Risks discussed.",
                                                                 "surgeryOS": "To consider PPV", "visionOD": "20/40"])
        same(v["procedureOD"], "PPV right eye", "the right eye's surgery on the form")
        same(v["procedureOS"], "", "an eye only being considered is left empty")
        same(v["procedure"], "PPV right eye", "the one box for both eyes")
        expect(v["surgeryOD"] == nil && v["visionOD"] == "20/40", "the whole entry, risks and all, is never put on a form")
        let both = FormVariables.values(patient: p, visitDay: "2026-11-27", today: Date(), doctorName: "", practiceName: "",
                                        practiceLines: [], vision: ["surgeryOD": "PPV", "surgeryOS": "Phaco/IOL"])
        same(both["procedure"], "PPV right eye; Phaco/IOL left eye", "both eyes in one box")
    }
    same(FormVariables.vision(note: [(name: "Surgery OD", value: "PPV"), (name: "Surgery OS", value: "none")], names: [:]),
         ["surgeryOD": "PPV", "surgeryOS": "none"], "the surgery entries found by name")
    same(FormVariables.guess(field: "Procedure"), "procedure", "guess the procedure box")
    same(FormVariables.guess(field: "Consent to read"), "procedure", "guess the consent box")
    expect(FormVariables.guess(field: "Procedure Date") != "procedure", "a procedure date is not the procedure")

    do {
        var ds = DocSettings()
        let center = FormChoice(name: "Hoag Surgery Center")
        let other = FormChoice(name: "Mission")
        ds.choices["surgical-packet"] = [center, other]
        ds.templates["surgical-packet"] = [
            TemplateFile(label: "Consent", file: "a.pdf", choiceID: center.id),
            TemplateFile(label: "Orders", file: "b.pdf", choiceID: center.id, forPhysician: true),
            TemplateFile(label: "History", file: "c.pdf", choiceID: center.id),
            TemplateFile(label: "Only one", file: "d.pdf", choiceID: other.id),
        ]
        same(ds.forms(for: "surgical-packet", choice: center, physician: false).map { $0.file }, ["a.pdf", "c.pdf"], "the patient's forms of a center")
        same(ds.forms(for: "surgical-packet", choice: center, physician: true).map { $0.file }, ["b.pdf"], "the physician's forms of a center")
        expect(ds.hasBothKinds(for: "surgical-packet", choice: center), "a center with both kinds offers the choice")
        expect(!ds.hasBothKinds(for: "surgical-packet", choice: other), "a center with one kind does not")
        let back = try! JSONDecoder().decode(DocSettings.self, from: JSONEncoder().encode(ds))
        same(back.forms(for: "surgical-packet", choice: center, physician: true).map { $0.file }, ["b.pdf"], "the kind is kept when settings are saved")
        let old = try! JSONDecoder().decode(TemplateFile.self, from: Data("{\"label\":\"x\",\"file\":\"x.pdf\"}".utf8))
        expect(!old.forPhysician, "forms added before this are patient forms")
        same(DocumentCatalog.builtIn.first { $0.id == "surgical-packet" }?.fileName(adding: " Physician Forms"),
             "SurgicalPacketPhysicianForms.pdf", "the physician's file has its own name")
    }

    same(ChartImages.terms(" OCT Mac, OCT RNFL ;; "), ["OCT Mac", "OCT RNFL"], "image names split")
    let wanted = ChartImages.terms("OCT Mac, OCT RNFL")
    expect(ChartImages.matches("OCT Macula OU", terms: wanted), "OCT Macula matches OCT Mac")
    expect(ChartImages.matches("Mac OCT", terms: wanted) && ChartImages.matches("oct-rnfl_OU", terms: wanted), "any order, any punctuation")
    expect(!ChartImages.matches("Octopus visual field", terms: wanted) && !ChartImages.matches("Fundus photo", terms: wanted)
           && !ChartImages.matches("OCT", terms: wanted), "other documents are not taken")
    let link = URL(string: "https://example.com/a.pdf")
    let filed = [ChartDocument(id: 1, description: "OCT Mac", date: "2026-11-27", url: link),
                 ChartDocument(id: 2, description: "OCT Mac", date: "2026-11-20", url: link),
                 ChartDocument(id: 3, description: "Referral", date: "2026-11-27", url: link),
                 ChartDocument(id: 4, description: "OCT RNFL", date: "2026-11-27", url: nil)]
    same(ChartImages.pick(filed, day: "2026-11-27", terms: "OCT Mac, OCT RNFL").map { $0.id }, [1], "only that day's scans with a file")
    expect(ChartDocument(["id": 9, "description": "x", "date": "2026-11-27", "document": "https://example.com/x", "archived": true]) == nil,
           "an archived document is skipped")
    same(ChartDocument(["id": 9, "description": " OCT Mac ", "date": "2026-11-27T10:00:00", "document": "http://example.com/x"])?.url, nil,
         "a link that is not https is not used")
    expect(DocumentCatalog.builtIn.first { $0.id == DocumentCatalog.visitSummary }.map { $0.offersChart && !$0.autoChart } == true,
           "the summary can be saved to the chart but is not saved by itself")
    expect(DocumentCatalog.builtIn.first { $0.id == DocumentCatalog.images }?.offersChart == false, "images are not saved to the chart again")

    let t = TemplateFile(label: "", file: "a.pdf", mapping: ["Name": "patient.fullName", "Fax": "choice.fax", "Mid": "patient.middle"])
    same(t.fieldValues(v), ["Name": "Pat Example", "Fax": "(714) 555-0123"], "form values, empty ones left out")
    var s = DocSettings()
    let centerA = FormChoice(name: "Center A"), centerB = FormChoice(name: "Center B"), centerC = FormChoice(name: "Center C")
    s.choices["x"] = [centerA, centerB, centerC]
    s.templates["x"] = [TemplateFile(label: "Consent", file: "all.pdf"),
                        TemplateFile(label: "Intake", file: "a1.pdf", choiceID: centerA.id),
                        TemplateFile(label: "History", file: "a2.pdf", choiceID: centerA.id),
                        TemplateFile(label: "center b", file: "b-old.pdf")]
    same(s.forms(for: "x", choice: centerA).map { $0.file }, ["a1.pdf", "a2.pdf"], "a surgery center's own forms, all of them, in order")
    same(s.forms(for: "x", choice: centerB).map { $0.file }, ["b-old.pdf"], "a form labelled with a center's name before grouping still belongs to it")
    same(s.forms(for: "x", choice: centerC).map { $0.file }, ["all.pdf"], "a center with no forms of its own gets the general ones")
    same(s.template(for: "x", choice: centerA)?.file, "a1.pdf", "the first form")
    expect(s.forms(for: "y", choice: nil).isEmpty, "no form added")
    s.customTypes = [DocumentType(id: "custom-1", title: "School Note", icon: "doc", style: .pdfForm)]
    same(s.types.count, DocumentCatalog.builtIn.count + 1, "a kind added in Settings gets a button")
    let back = (try? JSONEncoder().encode(s)).flatMap { try? JSONDecoder().decode(DocSettings.self, from: $0) }
    expect(back == s, "document settings round trip")
    expect((try? JSONDecoder().decode(DocSettings.self, from: Data("{}".utf8))) == DocSettings(), "empty settings load as defaults")
    same(DocumentCatalog.builtIn.map { $0.title }, ["Referrer Letter", "Referral Request", "DMV Form", "Work Excuse",
         "Low Vision Referral", "Surgical Packet", "Handouts", "Drug Authorization", "After Visit Summary", "Images"], "the buttons, in order")
    same(DocumentCatalog.builtIn.filter { !$0.offersChart }.map { $0.id }, ["surgical-packet", "handouts", "images"], "no Save to Chart for these")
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

    // One search box for the NPI registry
    let plans = NPIRegistry.plans(text: "Nadeem Vaidya, Irvine ophthalmologist", state: "CA", organization: false)
    same(plans.map { "\($0.query.first)/\($0.query.last)" }, ["nadeem/vaidya", "vaidya/nadeem", "/nadeem", "/vaidya"], "search: the name is tried in either order")
    same(plans[0].rest, ["irvine", "ophthalmologist"], "search: the other words narrow the results")
    same(plans[3].rest, ["nadeem", "irvine", "ophthalmologist"], "search: a last name alone keeps every other word")
    same(NPIRegistry.plans(text: "1234567890", state: "CA", organization: false).map { $0.query.last + "|" + $0.query.state }, ["1234567890|"], "search: an NPI, in any state")
    same(NPIRegistry.plans(text: "hoag eye irvine", state: "CA", organization: true).first?.rest, ["eye", "irvine"], "search: an organization")
    expect(NPIRegistry.plans(text: "  ", state: "CA", organization: false).isEmpty, "search: nothing typed")
    var eye = Contact(name: "Nadeem Vaidya, MD", fax: ""); eye.specialty = "Ophthalmology"; eye.address = "1 Main St, Irvine, CA 92618"
    var heart = Contact(name: "Nadeem Vaidya, MD", fax: ""); heart.specialty = "Cardiovascular Disease"; heart.address = "2 Oak St, Fresno, CA 93701"
    same(NPIRegistry.narrow([eye, heart], by: ["irvine", "ophthalmologist"]).count, 1, "search: city and specialty pick the right one")
    same(NPIRegistry.narrow([eye, heart], by: ["cardiologist"]).count, 0, "search: a word that fits nobody")
    same(NPIRegistry.narrow([eye, heart], by: ["92618"]).first?.specialty, "Ophthalmology", "search: a ZIP")
    same(NPIRegistry.specialties(in: [eye, heart, heart]), ["Cardiovascular Disease", "Ophthalmology"], "search: specialties to filter by")

    // Note fields remembered by name, across patients
    var byName = FieldRules()
    byName.set(101, included: false, template: "Exam", name: "IOP")
    expect(!byName.includes(fieldID: 999, fieldName: "iop", templateName: "EXAM"), "a field unticked on one note stays unticked under another number")
    byName.set(102, included: true, template: "Exam", name: "Fundus")
    expect(byName.includes(fieldID: 555, fieldName: "Fundus", templateName: "Exam"), "and a ticked one stays ticked")
    let one = [NoteItem(id: 1, template: "Plan", name: "Plan", text: "A", included: true),
               NoteItem(id: 2, template: "Exam", name: "Fundus", text: "B", included: true),
               NoteItem(id: 3, template: "Plan", name: "Follow up", text: "C", included: true)]
    same(byName.move(3, before: 1, in: one).map { $0.id }, [3, 1, 2], "a field dragged before another")
    let other = [NoteItem(id: 71, template: "Plan", name: "Plan", text: "A", included: true),
                 NoteItem(id: 72, template: "Exam", name: "Fundus", text: "B", included: true),
                 NoteItem(id: 73, template: "Plan", name: "Follow up", text: "C", included: true)]
    same(byName.sorted(other).map { $0.id }, [73, 71, 72], "the order holds on another patient's note, whose fields are numbered differently")

    // Email
    same(Outbound.emailAddress(" pat@example.com "), "pat@example.com", "email accepted")
    expect(Outbound.emailAddress("pat@example") == nil && Outbound.emailAddress("a b@example.com") == nil, "bad emails refused")
    let mime = String(decoding: Outbound.mime(from: "a@x.com", to: "b@y.com", subject: "From us", body: "Hello",
                                             attachments: [(name: "WorkExcuse.pdf", pdf: Data("%PDF".utf8))], boundary: "B"), as: UTF8.self)
    expect(mime.contains("To: b@y.com\r\n") && mime.contains("filename=\"WorkExcuse.pdf\"")
           && mime.contains(Data("Hello".utf8).base64EncodedString()) && mime.hasSuffix("\r\n--B--\r\n"), "email with a text and an attachment")
}
