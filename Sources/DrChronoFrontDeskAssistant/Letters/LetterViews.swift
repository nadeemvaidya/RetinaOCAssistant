import LetterCore
import SwiftUI

// MARK: - A patient's referrers

/// The people a patient's letters go to: shown under each visit on the schedule and again on the letter.
/// Ticked referrers get the letter; they are remembered for the patient's next visit.
struct ReferrersList: View {
    @EnvironmentObject var model: LettersModel
    let patientID: Int
    /// What happened for each referrer the last time Fax was clicked (on the letter only).
    var results: [UUID: String] = [:]

    @State private var showAdd = false
    @State private var cardContact: Contact?

    var body: some View {
        let list = model.referrers[patientID]
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.referrerErrors[patientID] {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundColor(.orange)
                    Button("Try Again") { Task { await model.reloadReferrers(patient: patientID) } }
                }
            } else if list == nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Reading the chart's referring doctor…").foregroundColor(.secondary)
                }
            } else if let list = list, list.isEmpty {
                Text("DrChrono has no referring doctor or primary care physician for this patient, and no letter has gone out before. Add a referrer.")
                    .foregroundColor(.secondary)
            } else if let list = list, !list.contains(where: { $0.origin == .previous || $0.selected }) {
                Text("No referrer is chosen for this patient yet: tick who should get the letters. They stay ticked for the next visit.")
                    .font(.callout).foregroundColor(.secondary)
            }
            ForEach(list ?? []) { c in
                row(c)
                Divider()
            }
            Button {
                showAdd = true
            } label: {
                Label("Add Referrer…", systemImage: "plus")
            }
            .disabled(list == nil && model.referrerErrors[patientID] == nil)
        }
        .task(id: patientID) { await model.loadReferrers(patient: patientID) }
        .sheet(isPresented: $showAdd) {
            AddRecipientSheet(patientID: patientID).environmentObject(model)
        }
        .sheet(item: $cardContact) { contact in
            VStack(alignment: .leading, spacing: 12) {
                ContactCardView(contact: contact, chartPatient: patientID)
                HStack {
                    Spacer()
                    Button("Done") { cardContact = nil }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 520)
            .environmentObject(model)
        }
    }

    private func row(_ c: Candidate) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { c.selected }, set: { model.setSelected(patient: patientID, c.id, $0) }))
                .labelsHidden()
                .disabled(!c.contact.faxIsUsable)
                .help("Ticked: this patient's letters are faxed to this referrer")
            VStack(alignment: .leading, spacing: 2) {
                Text(c.contact.name.isEmpty ? "(no name)" : c.contact.name).fontWeight(.medium)
                Text(c.origin.rawValue + (c.contact.needsEntry ? " · not entered in DrChrono yet" : ""))
                    .font(.caption).foregroundColor(.secondary)
                if !c.contact.faxIsUsable {
                    Text("Needs a ten-digit fax number").font(.caption).foregroundColor(.orange)
                }
                if let result = results[c.id] {
                    Text(result).font(.caption)
                        .foregroundColor(result.hasPrefix("Not") ? Color.red : Color.green)
                }
            }
            Spacer()
            TextField("Fax number", text: Binding(get: { c.contact.fax },
                                                  set: { model.setFax(patient: patientID, c.id, $0) }))
                .textFieldStyle(.roundedBorder)
                .frame(width: 150)
            Button {
                cardContact = c.contact
            } label: {
                Image(systemName: "person.text.rectangle")
            }
            .buttonStyle(.borderless)
            .help("Contact card, to copy into DrChrono")
            Button {
                model.removeReferrer(patient: patientID, c.id)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Take off this patient's list (the contact stays in the address book)")
        }
    }
}

// MARK: - One letter

/// The letter for one locked visit: who gets it, what it says, and the Fax button.
/// Opened by the Fax Letter button on the schedule.
struct LetterSheet: View {
    @EnvironmentObject var model: LettersModel
    @EnvironmentObject var docs: DocumentsModel
    let target: LetterTarget

    @State private var showPreview = false
    @State private var showOutput = false
    @State private var previewData = Data()
    @State private var confirmSend = false
    @State private var fieldsOpen = false

    var body: some View {
        VStack(spacing: 0) {
            if model.cfg.testMode {
                Label("Test mode: nothing is faxed to a real recipient", systemImage: "testtube.2")
                    .font(.caption)
                    .foregroundColor(.purple)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            if let draft = model.draft {
                letter(draft)
            } else {
                Group {
                    if let error = model.draftError {
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundColor(.orange)
                            Text(error).multilineTextAlignment(.center)
                            Button("Try Again") { Task { await model.loadDraft() } }
                        }
                        .padding(40)
                    } else {
                        ProgressView("Reading the note from DrChrono…")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                HStack {
                    Text(target.patientName).foregroundColor(.secondary)
                    Spacer()
                    Button("Close") { model.close() }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
            }
        }
        .frame(width: 820, height: 760)
    }

    private func state(_ d: Draft) -> LetterState {
        model.state(appointment: d.visit.id)
    }

    private func ticked(_ d: Draft) -> [Candidate] {
        (model.referrers[d.patient.id] ?? []).filter { $0.selected }
    }

    private func letter(_ d: Draft) -> some View {
        let chosen = ticked(d)
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(d)
                    if !d.warning.isEmpty {
                        Label(d.warning, systemImage: "info.circle").foregroundColor(.orange)
                    }
                    GroupBox {
                        ReferrersList(patientID: d.patient.id, results: d.results)
                            .padding(6)
                    } label: {
                        Text("Recipients").font(.headline)
                    }
                    letterText(d)
                    fields(d)
                    history(d)
                }
                .padding(20)
            }
            Divider()
            HStack(spacing: 10) {
                if d.sending { ProgressView().controlSize(.small) }
                Text(d.message)
                    .font(.callout)
                    .foregroundColor(d.failed ? .red : .secondary)
                    .lineLimit(3)
                Spacer()
                Button("Close") { model.close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(d.sending)
                Button("Preview") {
                    previewData = model.previewPDF()
                    showPreview = true
                }
                Button("Print, Save, Email…") {
                    if let type = DocumentCatalog.builtIn.first(where: { $0.id == DocumentCatalog.referrerLetter }) {
                        docs.present(model.previewPDF(), type: type, patientID: d.patient.id, day: d.visit.day, emailTo: "")
                        showOutput = true
                    }
                }
                .help("Print this letter, save it as a PDF, email it, or save it to the chart")
                Button(model.cfg.testMode ? "Test Fax (\(chosen.count))" : "Fax to \(chosen.count)") {
                    confirmSend = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(chosen.isEmpty || d.sending)
            }
            .padding(12)
        }
        .sheet(isPresented: $showPreview) {
            VStack(spacing: 0) {
                PDFPreview(data: previewData)
                Divider()
                HStack {
                    Text("Each recipient gets this letter with their own name and fax number at the top.")
                        .font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button("Close") { showPreview = false }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
            }
            .frame(width: 660, height: 780)
        }
        .sheet(isPresented: $showOutput) {
            LetterOutputSheet { showOutput = false }.environmentObject(docs)
        }
        .alert(model.cfg.testMode ? "Send a test fax?" : "Fax this letter?", isPresented: $confirmSend) {
            Button(model.cfg.testMode ? "Send Test" : "Fax") { Task { await model.send() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmText(d, chosen))
        }
    }

    private func confirmText(_ d: Draft, _ chosen: [Candidate]) -> String {
        let list = chosen.map { "\($0.contact.name)  \(FaxNumber.pretty($0.contact.fax))" }.joined(separator: "\n")
        if model.cfg.testMode {
            let test = FaxNumber.pretty(model.cfg.faxTestNumber)
            return test.isEmpty
                ? "Test mode with no test fax number: nothing will be sent.\n\n\(list)"
                : "Test mode: every letter goes to \(test), not to the recipients.\n\n\(list)"
        }
        return "The letter about \(d.patient.fullName) will be faxed to:\n\n\(list)"
    }

    private func header(_ d: Draft) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(d.patient.fullName).font(.title2.weight(.semibold))
            HStack(spacing: 14) {
                if !d.patient.dob.isEmpty { Text("DOB \(Days.short(d.patient.dob))") }
                Text("Seen \(Days.long(d.visit.day))")
                if !d.doctorName.isEmpty { Text(d.doctorName) }
                Label("Note locked", systemImage: "lock.fill")
            }
            .font(.callout)
            .foregroundColor(.secondary)
        }
    }

    private func letterText(_ d: Draft) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                TextEditor(text: Binding(get: { model.draft?.body ?? "" }, set: { model.setBody($0) }))
                    .font(.body)
                    .frame(minHeight: 280)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                HStack {
                    Text("The letterhead, date, recipient, patient line, greeting and signature are added around this text. Preview shows the whole page.")
                        .font(.caption).foregroundColor(.secondary)
                    Spacer()
                    if d.edited {
                        Button("Rewrite From the Note") { model.rebuildBody() }
                            .help("Throw away your typing and write the letter again from the note")
                    }
                }
            }
            .padding(6)
        } label: {
            Text("Letter").font(.headline)
        }
    }

    private func fields(_ d: Draft) -> some View {
        let count = d.items.filter { $0.included }.count
        return GroupBox {
            DisclosureGroup(isExpanded: $fieldsOpen) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tick the fields that belong in letters, and drag them (or use the arrows) into the order they should read. Both are remembered for every patient. Fields with nothing in them are not shown.")
                        .font(.caption).foregroundColor(.secondary)
                    if d.edited {
                        Text("You have typed in this letter, so ticking a field will not change it. Use \"Rewrite From the Note\" to apply the ticks.")
                            .font(.caption).foregroundColor(.orange)
                    }
                    ForEach(d.items) { item in
                        HStack(alignment: .top) {
                            Image(systemName: "line.3.horizontal").foregroundColor(.secondary)
                                .help("Drag to move this field")
                            Toggle(isOn: Binding(get: { item.included }, set: { model.setField(item.id, included: $0) })) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.template.isEmpty ? item.name : "\(item.template) › \(item.name)")
                                        .font(.caption).foregroundColor(.secondary)
                                    Text(item.text).lineLimit(4)
                                }
                            }
                            Spacer(minLength: 8)
                            if item.included {
                                Button { model.moveField(item.id, up: true) } label: { Image(systemName: "arrow.up") }
                                    .buttonStyle(.borderless).help("Move this earlier in the letter")
                                Button { model.moveField(item.id, up: false) } label: { Image(systemName: "arrow.down") }
                                    .buttonStyle(.borderless).help("Move this later in the letter")
                            }
                        }
                        .contentShape(Rectangle())
                        .draggable(String(item.id))
                        .dropDestination(for: String.self) { dropped, _ in
                            guard let id = dropped.first.flatMap({ Int($0) }) else { return false }
                            model.moveField(id, before: item.id)
                            return true
                        }
                    }
                }
                .padding(.top, 6)
            } label: {
                Text("Fields from the note (\(count) of \(d.items.count) in the letter)").font(.headline)
            }
            .padding(6)
        }
    }

    private func history(_ d: Draft) -> some View {
        let faxes = model.sentFaxes()
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return VStack(alignment: .leading, spacing: 6) {
            if state(d) == .check {
                Label("Gmail did not answer for at least one recipient, so that fax may or may not have gone. Look in the Sent folder of \(model.cfg.faxFrom).",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                Button("I Checked: It Was Not Sent") { model.clearUnknown() }
            }
            if !faxes.isEmpty {
                Text("Sent").font(.headline)
                ForEach(faxes) { f in
                    Text("\(f.test ? "TEST · " : "")\(f.recipient)  \(FaxNumber.pretty(f.fax))  ·  \(formatter.string(from: f.at))")
                        .font(.callout).foregroundColor(.secondary)
                }
            }
        }
    }
}
