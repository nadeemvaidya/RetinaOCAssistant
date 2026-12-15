import LetterCore
import SwiftUI

/// Settings > Documents: the forms, handouts, pickers' lists, the referral directory and the wording.
struct DocumentsSettingsTab: View {
    @EnvironmentObject var docs: DocumentsModel
    @State private var mapping: MappingTarget?
    @State private var importGroup = ""
    @State private var importMessage = ""

    /// The form whose fields are being matched: which kind's list it is in ("" = none), and which form.
    struct MappingTarget: Identifiable {
        let id: UUID
        let type: String
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func templates(_ type: String) -> Binding<[TemplateFile]> {
        Binding(get: { docs.settings.templates[type] ?? [] }, set: { docs.settings.templates[type] = $0 })
    }

    private func destination(_ type: String) -> Binding<FormChoice> {
        Binding(get: { docs.settings.destinations[type] ?? FormChoice() }, set: { docs.settings.destinations[type] = $0 })
    }

    private func choices(_ type: String) -> Binding<[FormChoice]> {
        Binding(get: { docs.settings.choices[type] ?? [] }, set: { docs.settings.choices[type] = $0 })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                letterhead
                ForEach(docs.settings.types.filter { $0.style == .pdfForm }) { type in
                    formBox(type)
                }
                handouts
                custom
                directory
                wording
            }
            .padding(12)
        }
        .onChange(of: docs.settings) { _ in docs.saveSettings() }
        .sheet(item: $mapping) { target in
            FieldMappingSheet(type: target.type, templateID: target.id) { mapping = nil }
                .environmentObject(docs)
        }
    }

    private func fileRow(_ title: String, file: Binding<String>) -> some View {
        HStack {
            Text(title)
            Text(file.wrappedValue.isEmpty ? "none" : "added").foregroundColor(.secondary)
            Button("Choose…") {
                if let url = DocPDF.chooseFile(images: true), let name = docs.store(url) { file.wrappedValue = name }
            }
            Button("Clear") { file.wrappedValue = "" }.disabled(file.wrappedValue.isEmpty)
        }
    }

    private var letterhead: some View {
        GroupBox("Letterhead and signature") {
            VStack(alignment: .leading, spacing: 6) {
                fileRow("Letterhead image", file: $docs.settings.letterheadFile)
                fileRow("Signature image", file: $docs.settings.signatureFile)
                HStack { Text("Name under the signature"); TextField("Name", text: $docs.settings.signerName) }
                note("Used by the Referral Request and the Work Excuse. A PNG or JPEG works best. With no letterhead image, the practice name and address from the Letters tab are printed at the top instead.")
            }
            .padding(6)
        }
    }

    private func addForm(_ type: String, choice: UUID?) {
        if let url = DocPDF.chooseFile(), var t = docs.newTemplate(from: url, label: url.deletingPathExtension().lastPathComponent) {
            t.choiceID = choice
            templates(type).wrappedValue.append(t)
        }
    }

    /// The forms that belong to one entry of a picker's list (nil = to no entry).
    private func forms(_ type: String, choice: FormChoice?) -> [Binding<TemplateFile>] {
        let all = templates(type)
        return all.wrappedValue.indices.compactMap { i in
            let form = all.wrappedValue[i]
            let owner = docs.settings.owner(of: form, type: type)
            let mine = choice == nil ? (owner == nil && form.choiceID == nil) : owner?.id == choice?.id
            return mine ? all[i] : nil
        }
    }

    private func formRows(_ type: DocumentType, choice: FormChoice?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(forms(type.id, choice: choice), id: \.wrappedValue.id) { t in
                TemplateRow(template: t, kinds: type.id == "surgical-packet",
                            onFields: { mapping = MappingTarget(id: t.wrappedValue.id, type: type.id) },
                            onRemove: { templates(type.id).wrappedValue.removeAll { $0.id == t.wrappedValue.id } })
            }
        }
    }

    private func formBox(_ type: DocumentType) -> some View {
        GroupBox(type.title) {
            VStack(alignment: .leading, spacing: 6) {
                if type.choiceLabel.isEmpty {
                    formRows(type, choice: nil)
                    Button(templates(type.id).wrappedValue.isEmpty ? "Add the PDF Form…" : "Add Another PDF Form…") { addForm(type.id, choice: nil) }
                    Divider()
                    Text("Send the finished form to").font(.callout.weight(.semibold))
                    ChoiceRow(choice: destination(type.id), onRemove: nil)
                    note("Optional. With a name and a fax number or an email address here, the finished form gets a Fax or Email button for this place. The form must be a fillable PDF; Fields… shows which of the patient's details goes in each box.")
                } else {
                    note("Add each \(type.choiceLabel.lowercased()), then the forms that belong to it. Picking it under a visit fills all of its forms and puts them one after another, in this order.")
                    ForEach(choices(type.id)) { c in
                        GroupBox {
                            VStack(alignment: .leading, spacing: 4) {
                                ChoiceRow(choice: c, onRemove: {
                                    let id = c.wrappedValue.id
                                    templates(type.id).wrappedValue.removeAll { $0.choiceID == id }
                                    choices(type.id).wrappedValue.removeAll { $0.id == id }
                                })
                                formRows(type, choice: c.wrappedValue)
                                Button("Add a PDF Form for This \(type.choiceLabel)…") { addForm(type.id, choice: c.wrappedValue.id) }
                            }
                            .padding(4)
                        }
                    }
                    Button("Add a \(type.choiceLabel)") { choices(type.id).wrappedValue.append(FormChoice()) }
                    Divider()
                    Text("Forms for any \(type.choiceLabel.lowercased()) that has none of its own").font(.callout.weight(.semibold))
                    formRows(type, choice: nil)
                    Button("Add a PDF Form…") { addForm(type.id, choice: nil) }
                }
            }
            .padding(6)
        }
    }

    private var handouts: some View {
        GroupBox("Handouts") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach($docs.settings.handouts) { h in
                    HandoutRow(handout: h) { docs.settings.handouts.removeAll { $0.id == h.wrappedValue.id } }
                }
                Button("Add a Handout PDF…") {
                    if let url = DocPDF.chooseFile(), let name = docs.store(url) {
                        docs.settings.handouts.append(TemplateFile(label: url.deletingPathExtension().lastPathComponent, file: name))
                    }
                }
            }
            .padding(6)
        }
    }

    private var custom: some View {
        GroupBox("More kinds of document") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach($docs.settings.customTypes) { t in
                    CustomTypeRow(type: t) { docs.settings.customTypes.removeAll { $0.id == t.wrappedValue.id } }
                }
                Button("Add a Kind of Document") {
                    docs.settings.customTypes.append(DocumentType(id: "custom-" + UUID().uuidString, title: "New Form",
                                                                  icon: "doc.text", style: .pdfForm))
                }
                note("Each one adds a button under every visit and a box above for its PDF form. The patient's details are filled in the same way as the built-in forms.")
            }
            .padding(6)
        }
    }

    private var directory: some View {
        GroupBox("Referral directory") {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(docs.imported.count) doctors imported, plus the contacts already in the address book.")
                HStack {
                    TextField("Group for rows that name none (for example Hoag Medical Group)", text: $importGroup)
                    Button("Import a CSV List…") {
                        if let url = DocPDF.chooseFile(csv: true) { importMessage = docs.importDoctors(from: url, group: importGroup) }
                    }
                    Button("Clear the Imported List") { docs.clearImported(); importMessage = "Cleared." }
                        .disabled(docs.imported.isEmpty)
                }
                if !importMessage.isEmpty { note(importMessage) }
                note("Save the spreadsheet as CSV. The first row names the columns: Name (or First and Last), Specialty, Group, Phone, Fax, Address, City, State, Zip, in any order. A group is offered as a filter when a doctor is picked for a Referral Request. Importing again adds to the list; a doctor already there gains the new group.")
            }
            .padding(6)
        }
    }

    private func visionField(_ key: String) -> Binding<String> {
        Binding(get: { docs.settings.visionFields[key] ?? key }, set: { docs.settings.visionFields[key] = $0 })
    }

    private var wording: some View {
        GroupBox("Wording") {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    Text("Work excuse")
                    TextField("Work excuse", text: $docs.settings.workExcuse)
                    note("{patient}, {practice}, {date} (the visit) and {return} (the day after) are filled in.")
                    Text("Last line of the patient's referral letter")
                    TextField("Closing", text: $docs.settings.referralClosing)
                    Text("Request in the fax to the doctor")
                    TextField("Request", text: $docs.settings.referralRequest)
                }
                Divider()
                HStack { Text("Images to look for"); TextField("OCT Mac, OCT RNFL", text: $docs.settings.imageTerms) }
                note("The Images button shows what was filed in the chart on the day of the visit under these names. Separate them with commas; the words may be in any order.")
                Divider()
                HStack { Text("Email subject"); TextField("Subject", text: $docs.settings.emailSubject) }
                HStack { Text("Email text"); TextField("Text", text: $docs.settings.emailBody) }
                note("Keep patient details out of the subject and the text.")
                Divider()
                Text("Names of the vision, eye pressure, next-visit and surgery entries in DrChrono (Vital Flowsheet or note)")
                ForEach(FormVariables.named, id: \.self) { key in
                    HStack { Text(key).frame(width: 90, alignment: .leading); TextField(key, text: visionField(key)) }
                }
                note("Capitals, spaces and punctuation do not matter. When no entry has these names, the vision is read from the wording of the visit's note, for example \"VA OD 20/40 PH 20/30 OS 20/25\". Check the boxes on the form before it goes out.")
            }
            .padding(6)
        }
    }
}

/// One PDF form in a kind's list.
struct TemplateRow: View {
    @Binding var template: TemplateFile
    /// Offer the choice between a patient form and a physician form (surgery centers).
    var kinds = false
    let onFields: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "doc")
            TextField("Name of this form", text: $template.label)
            if kinds {
                Picker("", selection: $template.forPhysician) {
                    Text("Patient form").tag(false)
                    Text("Physician form").tag(true)
                }
                .labelsHidden()
                .frame(width: 150)
                .help("Patient forms are printed or emailed to the patient. Physician forms are shown as a second PDF and stay fillable when saved.")
            }
            Text("\(template.mapping.count) fields filled").font(.caption).foregroundColor(.secondary)
            Button("Fields…") { onFields() }
            Button("Remove") { onRemove() }
        }
    }
}

struct HandoutRow: View {
    @Binding var handout: TemplateFile
    let onRemove: () -> Void

    var body: some View {
        HStack {
            TextField("Name of the handout", text: $handout.label)
            Button("Remove") { onRemove() }
        }
    }
}

/// A kind of document added in Settings.
struct CustomTypeRow: View {
    @Binding var type: DocumentType
    let onRemove: () -> Void

    var body: some View {
        HStack {
            TextField("Name on the button", text: $type.title)
            TextField("Picker's name (optional)", text: $type.choiceLabel).frame(width: 170)
            Toggle("Save to Chart", isOn: $type.offersChart)
            Toggle("Vision", isOn: $type.usesVision)
            Button("Remove") { onRemove() }
        }
    }
}

/// One entry in a picker's list.
struct ChoiceRow: View {
    @Binding var choice: FormChoice
    /// nil for a single place that cannot be removed.
    let onRemove: (() -> Void)?

    var body: some View {
        HStack {
            TextField("Name", text: $choice.name)
            Picker("Send by", selection: $choice.delivery) {
                Text("Fax").tag(FormChoice.Delivery.fax)
                Text("Email").tag(FormChoice.Delivery.email)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 110)
            if choice.delivery == .email {
                TextField("Email address", text: $choice.email).frame(width: 200)
            } else {
                TextField("Fax number", text: $choice.fax).frame(width: 130)
            }
            TextField("Phone", text: $choice.phone).frame(width: 120)
            if let remove = onRemove { Button("Remove") { remove() } }
        }
    }
}

/// Which of the patient's details goes in each box of one PDF form.
struct FieldMappingSheet: View {
    @EnvironmentObject var docs: DocumentsModel
    let type: String
    let templateID: UUID
    let onDone: () -> Void

    private var template: TemplateFile? { (docs.settings.templates[type] ?? []).first { $0.id == templateID } }

    private func choice(_ field: String) -> Binding<String> {
        Binding(get: { template?.mapping[field] ?? "" },
                set: { key in
                    guard var list = docs.settings.templates[type], let i = list.firstIndex(where: { $0.id == templateID }) else { return }
                    list[i].mapping[field] = key.isEmpty ? nil : key
                    docs.settings.templates[type] = list
                })
    }

    var body: some View {
        let fields = template.map { docs.fieldNames($0) } ?? []
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if fields.isEmpty {
                        Text("This PDF has no fillable fields, so nothing can be filled in. Ask for the fillable version of the form, or make the boxes fillable in a PDF editor.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(fields, id: \.self) { field in
                        HStack {
                            Text(field).frame(width: 260, alignment: .leading).lineLimit(1).help(field)
                            Picker("", selection: choice(field)) {
                                Text("Leave empty").tag("")
                                ForEach(FormVariables.all) { v in Text(v.label).tag(v.key) }
                            }
                            .labelsHidden()
                        }
                    }
                }
                .padding(16)
            }
            Divider()
            HStack {
                Text("The names on the left are the form's own names for its boxes.").font(.caption).foregroundColor(.secondary)
                Spacer()
                Button("Done") { onDone() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 640, height: 620)
    }
}
