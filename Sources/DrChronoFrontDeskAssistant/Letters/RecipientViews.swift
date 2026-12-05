import LetterCore
import SwiftUI

/// A contact laid out for copying into DrChrono: one Copy button per field, and one for the whole card.
struct ContactCardView: View {
    @EnvironmentObject var model: LettersModel
    let contact: Contact
    /// The patient whose chart "Save as Referring Doctor" would write to (only offered when that is
    /// switched on in Settings).
    var chartPatient: Int?
    @State private var copied = ""
    @State private var chartMessage = ""
    @State private var saving = false

    private var needsEntry: Bool {
        model.toEnter.contains { $0.id == contact.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(contact.name).font(.title3.weight(.semibold))
                Spacer()
                Button(copied == "all" ? "Copied" : "Copy All") {
                    model.copy(contact.cardText)
                    copied = "all"
                }
            }
            ForEach(contact.card, id: \.label) { row in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.label)
                        .foregroundColor(.secondary)
                        .frame(width: 96, alignment: .trailing)
                    Text(row.value)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(copied == row.label ? "Copied" : "Copy") {
                        model.copy(row.value)
                        copied = row.label
                    }
                    .controlSize(.small)
                }
            }
            if !contact.npi.isEmpty {
                Text("From the public NPI registry. Its fax numbers are entered by the doctors themselves and can be out of date: confirm the number before relying on it.")
                    .font(.caption).foregroundColor(.secondary)
            }
            if model.book.contacts.contains(where: { $0.id == contact.id }) {
                Toggle("Entered in DrChrono", isOn: Binding(get: { !needsEntry },
                                                             set: { model.markEntered(contact.id, $0) }))
                    .help("Tick once this contact has been typed into DrChrono; it then leaves the \"To enter\" list")
            }
            if let patient = chartPatient, model.cfg.writeReferringDoctor, !contact.last.isEmpty {
                HStack {
                    Button("Save as Referring Doctor on This Chart") {
                        saving = true
                        Task {
                            chartMessage = await model.saveToChart(contact, patient: patient)
                            saving = false
                        }
                    }
                    .disabled(saving)
                    Text(chartMessage).font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }
}

/// Every contact that was added here and still has to be typed into DrChrono.
struct ContactsToEnterSheet: View {
    @EnvironmentObject var model: LettersModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Contacts to enter in DrChrono").font(.title3.weight(.semibold))
            Text("DrChrono's API cannot add to its Contacts list, so new contacts are entered by hand. Copy each field, then tick \"Entered in DrChrono\".")
                .font(.callout).foregroundColor(.secondary)
            if model.toEnter.isEmpty {
                Text("Nothing waiting.").foregroundColor(.secondary).padding(.vertical, 30)
                    .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(model.toEnter) { contact in
                            GroupBox {
                                ContactCardView(contact: contact).padding(6)
                            }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 600)
    }
}

/// Adds a referrer for a patient: from the address book, from the public NPI registry, or typed in.
/// A new contact's card is shown straight away, ready to copy into DrChrono.
struct AddRecipientSheet: View {
    @EnvironmentObject var model: LettersModel
    @Environment(\.dismiss) private var dismiss
    let patientID: Int
    /// Set when the sheet is used to choose a doctor for something else (a referral request): the doctor
    /// picked is handed back and is not added to this patient's referrers.
    var onPick: ((Contact) -> Void)? = nil

    private enum Mode: String, CaseIterable, Identifiable {
        case book = "Address Book"
        case lookup = "NPI Lookup"
        case typed = "Type It In"
        var id: String { rawValue }
    }

    @State private var mode = Mode.book
    @State private var search = ""
    @State private var query = NPIRegistry.Query()
    @State private var results: [Contact] = []
    @State private var message = ""
    @State private var searching = false
    @State private var typedName = ""
    @State private var typedFax = ""
    /// Set once a new contact was added: the sheet then shows its card.
    @State private var added: Contact?
    @State private var queryText = ""
    @State private var specialty = ""
    @State private var typedSpecialty = ""
    @State private var typedAddress = ""
    @State private var typedPhone = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let contact = added {
                Text("Added as a referrer for this patient").font(.title3.weight(.semibold))
                Text("This contact is not in DrChrono yet. Copy the fields into DrChrono now, or later from \"To enter in DrChrono\" in the toolbar.")
                    .font(.callout).foregroundColor(.secondary)
                GroupBox {
                    ContactCardView(contact: contact, chartPatient: patientID).padding(6)
                }
                Spacer()
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                Text(onPick == nil ? "Add a referrer" : "Choose the doctor to refer to").font(.title3.weight(.semibold))
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                switch mode {
                case .book: bookView
                case .lookup: lookupView
                case .typed: typedView
                }
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 620, height: 560)
        .onAppear {
            query.state = model.cfg.lookupState
            if model.book.contacts.isEmpty { mode = .lookup }
        }
    }

    // Everyone in the address book: people letters have gone to before, for any patient.
    private var bookView: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search the address book", text: $search).textFieldStyle(.roundedBorder)
            let found = model.book.search(search)
            if found.isEmpty {
                Text("Nobody in the address book matches. Try the NPI lookup.").foregroundColor(.secondary)
            }
            List(found) { contact in
                row(contact, isNew: false)
            }
        }
    }

    private var lookupView: some View {
        let specialties = NPIRegistry.specialties(in: results)
        let shown = specialty.isEmpty ? results : results.filter { $0.specialty == specialty }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(query.organization ? "Organization name, then city or anything else on its listing"
                                             : "Name, then city or specialty: nadeem vaidya irvine ophthalmologist", text: $queryText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { runLookup() }
                TextField("State", text: $query.state)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 54)
                    .help("Two letters. Leave it empty to search every state.")
                    .onSubmit { runLookup() }
                Button("Search") { runLookup() }
                    .disabled(searching)
            }
            HStack {
                Toggle("Search organizations instead of people", isOn: $query.organization)
                Spacer()
                if specialties.count > 1 {
                    Picker("Specialty", selection: $specialty) {
                        Text("All specialties (\(results.count))").tag("")
                        ForEach(specialties, id: \.self) { s in Text(s).tag(s) }
                    }
                    .frame(width: 300)
                }
            }
            Text("Type the name in either order, or a ten-digit NPI, followed by a city, a ZIP or a specialty to narrow it down. Searches the public NPI registry (CMS). Only what you type here is sent; nothing about the patient.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if searching { ProgressView().controlSize(.small) }
            if !message.isEmpty { Text(message).foregroundColor(.orange) }
            List(shown) { contact in
                row(contact, isNew: true)
            }
        }
    }

    private var typedView: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Name as it should appear on the letter, e.g. Jane Smith, MD", text: $typedName)
                .textFieldStyle(.roundedBorder)
            TextField("Specialty (optional)", text: $typedSpecialty)
                .textFieldStyle(.roundedBorder)
            TextField("Address (optional): street, city, state and ZIP", text: $typedAddress)
                .textFieldStyle(.roundedBorder)
            HStack {
                TextField("Fax number", text: $typedFax)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                TextField("Phone number (optional)", text: $typedPhone)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
            if !typedFax.isEmpty && FaxNumber.ten(typedFax) == nil {
                Text("A fax number needs ten digits.").font(.caption).foregroundColor(.orange)
            }
            Button(onPick == nil ? "Add Referrer" : "Use This Doctor") {
                var contact = Contact(name: typedName.trimmingCharacters(in: .whitespaces), fax: FaxNumber.pretty(typedFax))
                contact.specialty = typedSpecialty.trimmingCharacters(in: .whitespaces)
                contact.address = typedAddress.trimmingCharacters(in: .whitespaces)
                contact.phone = FaxNumber.ten(typedPhone) == nil ? typedPhone.trimmingCharacters(in: .whitespaces) : FaxNumber.pretty(typedPhone)
                contact.needsEntry = true
                add(contact, isNew: true)
            }
            .disabled(typedName.trimmingCharacters(in: .whitespaces).isEmpty || FaxNumber.ten(typedFax) == nil)
        }
    }

    private func row(_ contact: Contact, isNew: Bool) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.name).fontWeight(.medium)
                if !contact.specialty.isEmpty {
                    Text(contact.specialty).font(.caption).foregroundColor(.secondary)
                }
                if !contact.address.isEmpty {
                    Text(contact.address).font(.caption).foregroundColor(.secondary)
                }
                Text(contact.faxIsUsable ? "Fax \(FaxNumber.pretty(contact.fax))" : "No fax number listed")
                    .font(.caption)
                    .foregroundColor(contact.faxIsUsable ? Color.primary : Color.orange)
            }
            Spacer()
            Button("Add") { add(contact, isNew: isNew) }
        }
        .padding(.vertical, 2)
    }

    private func runLookup() {
        guard !searching else { return }
        searching = true
        message = ""
        let q = query
        Task {
            let answer = await model.lookup(text: queryText, state: q.state, organization: q.organization)
            results = answer.results
            specialty = ""
            message = answer.message
            searching = false
            let state = q.state.trimmingCharacters(in: .whitespaces).uppercased()
            if state.count == 2 && state != model.cfg.lookupState {
                model.cfg.lookupState = state
                model.saveConfig()
            }
        }
    }

    private func add(_ contact: Contact, isNew: Bool) {
        if let pick = onPick {
            // A doctor found by lookup or typed in is kept in the address book, so they can be found again.
            pick(isNew ? model.book.upsert(contact) : contact)
            dismiss()
            return
        }
        model.addReferrer(patient: patientID, contact)
        if isNew {
            // Show the stored copy, so "Entered in DrChrono" on the card ticks the right entry.
            added = model.book.contacts.first { $0.isSame(as: contact) } ?? contact
        } else {
            dismiss()
        }
    }
}
