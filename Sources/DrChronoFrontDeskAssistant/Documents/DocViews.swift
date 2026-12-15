import LetterCore
import SwiftUI

/// The row of document buttons under a visit's codes. The buttons come from the list of document kinds,
/// so a kind added there (or in Settings > Documents) shows up here by itself.
struct DocumentButtons: View {
    @EnvironmentObject var docs: DocumentsModel
    @EnvironmentObject var letters: LettersModel
    let appointment: Int
    let patientID: Int
    let patientName: String
    let day: String
    let locked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Documents").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(docs.settings.types) { type in
                    button(type)
                }
            }
        }
    }

    @ViewBuilder
    private func button(_ type: DocumentType) -> some View {
        if type.style == .referrerLetter {
            let state = locked ? letters.state(appointment: appointment) : LetterState.ready
            Button {
                letters.open(appointment: appointment, patientID: patientID, patientName: patientName)
            } label: {
                Label(state == .sent ? "Referrer Letter (faxed)" : state == .check ? "Referrer Letter (check)" : type.title,
                      systemImage: state == .sent ? "checkmark.circle.fill" : state == .check ? "exclamationmark.triangle.fill" : type.icon)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .tint(state == .sent ? Color.green : state == .check ? Color.orange : Color.accentColor)
            .disabled(!locked)
            .help(!locked ? "Available once the note is locked in DrChrono"
                  : state == .sent ? "The letter for this visit was faxed. Click to see who it went to."
                  : state == .check ? "Gmail did not answer for a recipient. Click to see what to check."
                  : "Review this visit's letter and fax it to the patient's referrers")
        } else {
            Button {
                docs.open(type, appointment: appointment, patientID: patientID, patientName: patientName, day: day)
            } label: {
                Label(type.title, systemImage: type.icon).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
        }
    }
}

/// Print, Save to PDF, Email, Fax (when there is someone to fax), Save to Chart, and Done.
struct OutputBar: View {
    @EnvironmentObject var docs: DocumentsModel
    let onDone: () -> Void
    @State private var emailTo = ""
    @State private var confirmEmail = false
    @State private var confirmFax = false
    @State private var confirmPlace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let job = docs.job, job.type.offersChart, job.type.autoChart, !docs.savedToChart {
                Text("Printing, emailing or faxing this also saves a copy to the chart, as it is on screen then.")
                    .font(.caption).foregroundColor(.secondary)
            }
            ForEach(docs.notes) { note in
                Text(note.text).font(.callout).foregroundColor(note.failed ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if docs.busy { ProgressView().controlSize(.small) }
                if let job = docs.job {
                    Button("Print") { Task { await docs.printOut() } }
                        .help(job.type.offersChart && job.type.autoChart ? "Prints, then saves a copy to the chart" : "Print")
                    Button("Save to PDF") { docs.savePDF() }
                    TextField("Email address", text: $emailTo).frame(width: 190)
                    Button("Email") { confirmEmail = true }
                        .disabled(emailTo.trimmingCharacters(in: .whitespaces).isEmpty || docs.busy)
                    if let who = job.faxTo {
                        Button(docs.faxed ? "Faxed" : "Fax Request") { confirmFax = true }
                            .disabled(docs.faxed || docs.busy)
                            .help("Fax the referral request to \(who.name)")
                    }
                    if let place = job.sendTo {
                        Button(docs.sentToPlace ? "Sent" : (place.delivery == .email ? "Email to \(place.name)" : "Fax to \(place.name)")) {
                            confirmPlace = true
                        }
                        .disabled(docs.sentToPlace || docs.busy)
                        .help(place.delivery == .email ? "Email this form to \(place.email)" : "Fax this form to \(FaxNumber.pretty(place.fax))")
                    }
                    if job.type.offersChart {
                        Button(docs.savedToChart ? "Saved to Chart" : "Save to Chart") { Task { await docs.saveToChart() } }
                            .disabled(docs.savedToChart || docs.busy)
                    }
                }
                Spacer()
                Button("Done") { onDone() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(12)
        .onAppear { emailTo = docs.job?.emailTo ?? "" }
        .onChange(of: docs.job?.id) { _ in emailTo = docs.job?.emailTo ?? "" }
        .alert(docs.testMode ? "Test mode: nothing will be sent" : "Email this document?", isPresented: $confirmEmail) {
            Button(docs.testMode ? "Continue" : "Email") { Task { await docs.email(to: emailTo) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It goes to \(emailTo) as an ordinary email attachment from \(docs.letters.cfg.faxFrom). Ordinary email is not encrypted end to end, so send a document with patient details only to someone who has agreed to receive it that way.")
        }
        .alert(docs.testMode ? "Send a test fax?" : "Fax the referral request?", isPresented: $confirmFax) {
            Button(docs.testMode ? "Send Test" : "Fax") { Task { await docs.fax() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(faxText)
        }
        .alert(docs.testMode ? "Test mode: nothing goes to the real place" : "Send this form?", isPresented: $confirmPlace) {
            Button(docs.testMode ? "Continue" : "Send") { Task { await docs.sendToPlace() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(placeText)
        }
    }

    private var placeText: String {
        guard let place = docs.job?.sendTo else { return "" }
        if place.delivery == .email {
            return "The form, with the patient's details, is emailed to \(place.name) at \(place.email) as an ordinary attachment. Ordinary email is not encrypted end to end; use it only for a place that has agreed to receive forms that way."
        }
        return "The form, with the patient's details, is faxed to \(place.name) at \(FaxNumber.pretty(place.fax)). Check the number before faxing."
    }

    private var faxText: String {
        guard let who = docs.job?.faxTo else { return "" }
        if docs.testMode {
            return "Test mode is on, so nothing goes to \(who.name). It goes to the test fax number, or nowhere when none is set."
        }
        return "The request, with the patient's details, is faxed to \(who.name) at \(FaxNumber.pretty(who.fax)). Check the number before faxing."
    }
}

/// One document for one visit: what to choose on the left, the PDF on the right, the buttons underneath.
struct DocSheet: View {
    @EnvironmentObject var docs: DocumentsModel
    let target: DocTarget

    // A form with a picker
    @State private var choiceID: UUID?
    /// Which of a surgery center's two sets is on screen: the patient's forms or the physician's.
    @State private var physician = false
    // Handouts
    @State private var handouts: Set<UUID> = []
    // Images
    @State private var scans: Set<Int> = []
    // Referral request
    @State private var search = ""
    @State private var groups: Set<String> = []
    @State private var primary: DirectoryDoctor?
    @State private var others: [DirectoryDoctor] = []
    @State private var reason = ""
    @State private var showLookup = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(target.type.title).font(.title3.weight(.semibold))
                Text(target.patientName).foregroundColor(.secondary)
                Spacer()
                if docs.testMode {
                    Label("Test mode: nothing is sent or filed", systemImage: "testtube.2").font(.caption).foregroundColor(.purple)
                }
            }
            .padding(12)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) { setup }.padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 360)
                Divider()
                if let job = docs.job {
                    EditablePDF(id: job.id, data: job.pdf) { docs.livePDF = $0 }
                } else {
                    Text(docs.loading ? "Reading from DrChrono…" : "Nothing to show yet")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            OutputBar(onDone: { docs.close() })
        }
        .frame(width: 1040, height: 760)
        .onAppear {
            Task {
                await docs.load()
                start()
            }
        }
    }

    private var choices: [FormChoice] { (docs.settings.choices[target.type.id] ?? []).filter { !$0.name.isEmpty } }

    /// Kinds that need nothing chosen are made as soon as the patient's details are in.
    private func start() {
        guard docs.patient != nil else { return }
        switch target.type.style {
        case .workExcuse: docs.makeWorkExcuse()
        case .pdfForm:
            if target.type.choiceLabel.isEmpty || choices.isEmpty { docs.makeForm(choice: nil) }
        case .visitSummary: docs.makeSummary()
        case .images:
            scans = Set(docs.images.filter { $0.pdf != nil }.map { $0.id })
            docs.makeImages(scans)
        case .referrerLetter, .referralRequest, .handouts: break
        }
    }

    @ViewBuilder
    private var setup: some View {
        if let error = docs.loadError {
            Label(error, systemImage: "exclamationmark.triangle").foregroundColor(.orange)
            Button("Try Again") { Task { await docs.load(); start() } }
        } else if let p = docs.patient {
            Text(p.fullName).font(.headline)
            Text([Days.short(p.dob), p.fullAddress, p.phone].filter { !$0.isEmpty }.joined(separator: "\n"))
                .font(.caption).foregroundColor(.secondary)
            if !docs.notice.isEmpty {
                Label(docs.notice, systemImage: "info.circle").font(.caption).foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            switch target.type.style {
            case .workExcuse:
                Text("The date and the wording come from Settings > Documents.").font(.caption).foregroundColor(.secondary)
            case .pdfForm: formSetup
            case .handouts: handoutSetup
            case .visitSummary:
                Text("The summary uses the note fields ticked in the Referrer Letter, in the same order. To change what it says, change them there and open the summary again.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("A copy goes in the chart only when Save to Chart is clicked.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            case .images: imageSetup
            case .referralRequest: referralSetup(p)
            case .referrerLetter: EmptyView()
            }
        } else {
            ProgressView()
        }
    }

    @ViewBuilder
    private var formSetup: some View {
        if !target.type.choiceLabel.isEmpty {
            if choices.isEmpty {
                Text("No \(target.type.choiceLabel.lowercased()) has been added yet. Add them in Settings > Documents.")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                Picker(target.type.choiceLabel, selection: $choiceID) {
                    Text("Choose…").tag(UUID?.none)
                    ForEach(choices) { c in Text(c.name).tag(UUID?.some(c.id)) }
                }
                .onChange(of: choiceID) { id in
                    physician = false
                    if let c = choices.first(where: { $0.id == id }) { docs.makeForm(choice: c) }
                }
                if let c = choices.first(where: { $0.id == choiceID }), docs.settings.hasBothKinds(for: target.type.id, choice: c) {
                    Picker("Forms", selection: $physician) {
                        Text("Patient forms").tag(false)
                        Text("Physician forms").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: physician) { which in docs.makeForm(choice: c, physician: which) }
                    Text(physician
                         ? "Save to PDF keeps these fillable, with what you have typed, to finish later. Print and Email send them as they stand."
                         : "Print or email these to the patient, then switch to Physician forms. What you typed here is not carried over when you switch, so print or send first.")
                        .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Text("The patient's details are filled in from DrChrono. Click a box in the form to type in it or correct it; what you type is what is printed, sent and saved.")
            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var imageSetup: some View {
        if !docs.images.isEmpty {
            Text("Filed in the chart on \(Days.short(target.day))").font(.headline)
        }
        ForEach(docs.images) { scan in
            Toggle(scan.title.isEmpty ? "Scan" : scan.title, isOn: Binding(
                get: { scans.contains(scan.id) },
                set: { on in
                    if on { scans.insert(scan.id) } else { scans.remove(scan.id) }
                    docs.makeImages(scans)
                }))
                .disabled(scan.pdf == nil)
        }
        Text("These are already in the chart, so nothing more is saved there.")
            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var handoutSetup: some View {
        if docs.settings.handouts.isEmpty {
            Text("No handouts have been added yet. Add the PDFs in Settings > Documents.")
                .font(.caption).foregroundColor(.secondary)
        }
        ForEach(docs.settings.handouts) { h in
            Toggle(h.label.isEmpty ? "Handout" : h.label, isOn: Binding(
                get: { handouts.contains(h.id) },
                set: { on in
                    if on { handouts.insert(h.id) } else { handouts.remove(h.id) }
                    docs.makeHandouts(handouts)
                }))
        }
    }

    @ViewBuilder
    private func referralSetup(_ p: PatientDemographics) -> some View {
        let pool = docs.pool
        let allGroups = ReferralDirectory.groups(in: pool)
        let shown = ReferralDirectory.search(pool, text: search, groups: groups)
        Text("Refer to").font(.headline)
        TextField("Search by name, specialty, city or ZIP", text: $search)
        ForEach(allGroups, id: \.self) { g in
            Toggle("\(g) only", isOn: Binding(
                get: { groups.contains(g) },
                set: { on in if on { groups.insert(g) } else { groups.remove(g) } }))
        }
        Button("Address Book, NPI Lookup or Type In…") { showLookup = true }
            .help("The same picker as the Referrer Letter: look a doctor up in the national NPI registry, or type one in")
            .sheet(isPresented: $showLookup) {
                AddRecipientSheet(patientID: p.id, onPick: { contact in
                    let doctor = pool.first { $0.contact.isSame(as: contact) } ?? DirectoryDoctor(contact: contact)
                    primary = doctor
                    others = docs.alternates(for: doctor, among: ReferralDirectory.search(docs.pool, text: "", groups: groups))
                })
                .environmentObject(docs.letters)
            }
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(shown.prefix(40))) { d in
                Button {
                    primary = d
                    others = docs.alternates(for: d, among: ReferralDirectory.search(pool, text: "", groups: groups))
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.contact.name).fontWeight(primary?.id == d.id ? .bold : .regular)
                        Text([d.contact.specialty, d.city.isEmpty ? d.contact.address : d.city].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 2)
            }
            if shown.count > 40 {
                Text("\(shown.count - 40) more. Type more of the name or place.").font(.caption).foregroundColor(.secondary)
            }
        }
        if let chosen = primary {
            Divider()
            Text("Referred to: \(chosen.contact.name)").font(.callout.weight(.semibold))
            if chosen.contact.fax.isEmpty {
                Label("No fax number on record, so the request cannot be faxed from here.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundColor(.orange)
            }
            Text(others.isEmpty
                 ? (chosen.contact.specialty.isEmpty ? "This doctor has no specialty on record, so no other choices can be offered."
                    : "No other \(chosen.contact.specialty) doctors are in the list.")
                 : "May also see: " + others.map { $0.contact.name }.joined(separator: "; "))
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Pick Two Others Again") {
                others = docs.alternates(for: chosen, among: ReferralDirectory.search(pool, text: "", groups: groups))
            }
            .disabled(chosen.contact.specialty.isEmpty)
            TextField("Reason for referral (optional, goes on the fax only)", text: $reason)
            Button("Write the Letter and the Request") {
                docs.makeReferral(primary: chosen, alternates: others, reason: reason)
            }
            .buttonStyle(.borderedProminent)
            Text("The patient's letter is shown. The request that is faxed names only \(chosen.contact.name), with \(p.fullName)'s details.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The finished referrer letter with the same Print, Save, Email and Save to Chart buttons.
struct LetterOutputSheet: View {
    @EnvironmentObject var docs: DocumentsModel
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let job = docs.job { EditablePDF(id: job.id, data: job.pdf) { docs.livePDF = $0 } }
            Divider()
            OutputBar(onDone: onDone)
        }
        .frame(width: 760, height: 780)
    }
}
