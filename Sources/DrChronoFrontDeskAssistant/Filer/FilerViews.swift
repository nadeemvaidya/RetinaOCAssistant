import ChartFilerCore
import SwiftUI

/// The Chart Filer window. It opens by itself when a PDF lands in the watched folder; its settings are
/// in the app's Settings window.
struct FilerWindow: View {
    @EnvironmentObject var session: Session
    @EnvironmentObject var model: FilerModel
    @Environment(\.openWindow) private var openWindow

    @State private var tab = 0

    var body: some View {
        let counts = [0, model.reviews.filter { !$0.resolved }.count, model.auths.filter { !$0.entered }.count,
                      model.cards.filter { !$0.done }.count]
        let names = ["Activity", "Not Filed", "Prior Auths", "Insurance Cards"]
        VStack(spacing: 10) {
            // Drawn here and not with a TabView: a macOS tab cannot carry a badge on its corner.
            HStack(spacing: 14) {
                ForEach(0..<names.count, id: \.self) { i in
                    Button { tab = i } label: {
                        Text(names[i])
                            .fontWeight(tab == i ? .semibold : .regular)
                            .foregroundColor(tab == i ? .white : .primary)
                            .padding(.horizontal, 14).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6)
                                .fill(tab == i ? Color.accentColor : Color.secondary.opacity(0.15)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .topTrailing) { CountBadge(count: counts[i]).offset(x: 9, y: -8) }
                    .accessibilityLabel(counts[i] > 0 ? "\(names[i]), \(counts[i]) waiting" : names[i])
                }
            }
            .padding(.top, 8)
            Group {
                switch tab {
                case 1: ReviewView()
                case 2: AuthsView()
                case 3: CardsView()
                default: ActivityView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(10)
        .frame(minWidth: 860, minHeight: 560)
        .onAppear { session.openWindow = { id in openWindow(id: id) } }
    }
}

/// How many things are waiting, as a white number in a red circle. Nothing is drawn for zero.
struct CountBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : String(count))
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(Capsule().fill(Color.red))
                .fixedSize()
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Activity

struct ActivityView: View {
    @State private var confirmClear = false
    @EnvironmentObject var session: Session
    @EnvironmentObject var model: FilerModel
    @Environment(\.openWindow) private var openWindow

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func color(_ kind: LogKind) -> Color {
        switch kind {
        case .ok: return .green
        case .review: return .orange
        case .error: return .red
        case .simulated: return .purple
        case .info: return .primary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if model.watching {
                    Button("Stop") { model.stop() }
                } else {
                    Button("Start") { model.start() }
                }
                Text(model.status).foregroundColor(.secondary)
                if model.queued > 0 {
                    Button("Clear Queue") { confirmClear = true }
                        .help("Take every waiting PDF out of the queue without calling DrChrono. They move to Not Filed, where each can be filed later.")
                }
                if model.heldCount > 0 {
                    if model.releasedNow {
                        Button("Hold Until Evening") { model.holdAgain() }
                            .help("Stop filing the held files now and wait for the evening after all")
                    } else {
                        Button("File \(model.heldCount) Held Now") { model.fileHeldNow() }
                            .help("File the held files now, one at a time with a rest between them, instead of waiting for the evening")
                    }
                }
                Spacer()
                if model.cfg.testMode {
                    Text("TEST MODE: only the test patient is written to")
                        .font(.caption)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.orange.opacity(0.25))
                        .cornerRadius(5)
                }
            }
            if !session.signedIn {
                HStack {
                    Text("Not signed in to DrChrono.").foregroundColor(.red)
                    Button("Open Settings") { openWindow(id: "settings") }
                }
            } else if model.cfg.watchFolder.isEmpty {
                HStack {
                    Text("No folder is being watched yet.").foregroundColor(.orange)
                    Button("Open Settings") { openWindow(id: "settings") }
                }
            }
            ScrollViewReader { proxy in
                List(model.logLines) { line in
                    HStack(alignment: .top, spacing: 8) {
                        Text(Self.clock.string(from: line.time))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                        Text(line.text)
                            .font(.callout)
                            .foregroundColor(color(line.kind))
                            .textSelection(.enabled)
                    }
                    .id(line.id)
                }
                .onChange(of: model.logLines.count) { _ in
                    if let last = model.logLines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Text("This list and the log file show DrChrono IDs, codes and amounts only - never names or dates of birth.")
                .font(.caption).foregroundColor(.secondary)
            if !model.callsText.isEmpty {
                Text(model.callsText + ". The count starts again at the top of each hour.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .alert("Take \(model.queued) waiting PDF(s) out of the queue?", isPresented: $confirmClear) {
            Button("Clear Queue", role: .destructive) { model.clearQueue() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nothing is deleted and DrChrono is not called. The PDFs move to the Not Filed folder and are listed on the Not Filed tab, where each can be filed later with Try again or Save to a Chart.")
        }
    }
}

// MARK: - Needs review

struct ReviewView: View {
    @EnvironmentObject var model: FilerModel
    @State private var choosing: ReviewItem?
    @State private var entering: ReviewItem?

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        let open = model.reviews.filter { !$0.resolved }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(open.isEmpty ? "Everything was filed."
                     : "\(open.count) item(s) from this Mac need you: upload, process or send them by hand.")
                Spacer()
                Button("Open Filed Successfully") { model.openFiledFolder() }
            }
            List(open) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.unfiled != false ? "NOT FILED" : (item.kind == "Fax" ? "NOT SENT" : "FILED - TASK MISSING"))
                            .font(.caption).bold()
                            .foregroundColor(item.unfiled != false ? .red : .orange)
                        Text(item.kind).bold()
                        Text(item.originalName)
                        Spacer()
                        Text(Self.day.string(from: item.date)).font(.caption).foregroundColor(.secondary)
                    }
                    Text(item.reason).foregroundColor(.orange).textSelection(.enabled)
                    HStack {
                        if let p = item.patientID { Text("Likely DrChrono patient ID \(String(p))").font(.caption) }
                        if let t = item.taskID { Text("DrChrono task \(String(t))").font(.caption) }
                        Spacer()
                        Button("Open PDF") { model.open(item.filePath) }
                        Button("Show in Finder") { model.reveal(item.filePath) }
                        if item.unfiled != false { Button("Try again") { model.tryAgain(item) } }
                        Button("Done") { model.resolve(item) }
                    }
                    if item.unfiled != false && item.block != nil && item.sha != nil {
                        HStack {
                            if let who = item.who { Text("On the document: \(who)").font(.caption).foregroundColor(.secondary) }
                            Spacer()
                            Button("Save to a Chart…") { choosing = item }
                                .buttonStyle(.borderedProminent)
                                .help("Search for the patient and file this document in their chart")
                            if item.canCreate == true {
                                Button("Create a New Chart") { model.createChart(for: item) }
                                    .help("Makes a chart from the name, date of birth and sex on the document, files it there, and creates the task to contact the patient")
                            } else if item.kind == DocKind.general.label {
                                Button("New Patient…") { entering = item }
                                    .help("Type the patient's details to make a new chart, file this document in it, email the patient how to book, and create the task to call them")
                            }
                            Button("Not a Clinical Document") { model.notClinical(item) }
                                .help("Moves it to the Not Filed folder and takes it off this list")
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .sheet(item: $choosing) { item in
            ChartPickSheet(item: item) { choosing = nil }.environmentObject(model)
        }
        .sheet(item: $entering) { item in
            NewPatientSheet(item: item) { entering = nil }.environmentObject(model)
        }
    }
}

// MARK: - Prior authorizations

/// A person finds the chart a document belongs in.
struct ChartPickSheet: View {
    @EnvironmentObject var model: FilerModel
    let item: ReviewItem
    let onDone: () -> Void

    @State private var search = ""
    @State private var found: [PatientRecord] = []
    @State private var message = ""
    @State private var searching = false
    @State private var picked: PatientRecord?
    /// Make the Front Office task once it is filed. On to start with, except for an insurance card.
    @State private var wantsTask = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save to a chart").font(.title3.weight(.semibold))
            Text(item.originalName).font(.callout)
            if let who = item.who { Text("On the document: \(who)").font(.callout).foregroundColor(.secondary) }
            HStack {
                TextField("Last name, \"last, first\", or a date of birth", text: $search).onSubmit { run() }
                Button("Search") { run() }.disabled(searching)
                Button("Open PDF") { model.open(item.filePath) }
            }
            if searching { ProgressView().controlSize(.small) }
            if !message.isEmpty { Text(message).font(.caption).foregroundColor(.orange) }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(found, id: \.id) { p in
                        Button { picked = p } label: {
                            HStack {
                                Text("\(p.last), \(p.first)").fontWeight(picked?.id == p.id ? .bold : .regular)
                                Text(p.dob.isEmpty ? "" : "born \(p.dob)").foregroundColor(.secondary)
                                Spacer()
                                Text("ID \(String(p.id))").font(.caption).foregroundColor(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Text(item.reason.hasPrefix("patient ")
                 ? "This document names more than one patient. This choice is for the one shown above; each of the others has its own line in the list. Every chart gets its own copy with the other patients' parts blacked out, as usual."
                 : "The whole document is filed in the chart you pick, with the usual label and task.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Create a DrChrono task for \(model.cfg.taskGroupName): \(model.cfg.manualTaskTitle)", isOn: $wantsTask)
                .help("Made once the document is in the chart, and linked to the patient and the document. EOBs and prior authorizations get their usual task instead.")
            HStack {
                Spacer()
                Button("Cancel") { onDone() }.keyboardShortcut(.cancelAction)
                Button(picked.map { "Save to \($0.first) \($0.last)'s Chart" } ?? "Save to Chart") {
                    if let p = picked { model.file(item, to: p, task: wantsTask) }
                    onDone()
                }
                .buttonStyle(.borderedProminent)
                .disabled(picked == nil)
            }
        }
        .padding(16)
        .frame(width: 620, height: 550)
        .onAppear { wantsTask = item.kind != DocKind.insuranceCard.label }
        .onAppear {
            // Start from the name printed on the document, when there is one.
            if let who = item.who, let name = who.components(separatedBy: ", born").first, !name.isEmpty {
                let words = name.split(separator: " ").map(String.init)
                if let last = words.last { search = words.count > 1 ? "\(last), \(words[0])" : last }
            }
        }
    }

    private func run() {
        guard !searching else { return }
        searching = true
        picked = nil
        Task {
            let answer = await model.searchPatients(search)
            found = answer.found
            message = answer.message
            searching = false
        }
    }
}

/// A person types a new patient's details for a scan the app could not make a chart from by itself.
struct NewPatientSheet: View {
    @EnvironmentObject var model: FilerModel
    let item: ReviewItem
    let onDone: () -> Void

    @State private var first = ""
    @State private var last = ""
    @State private var dob = ""
    @State private var sex = ""
    @State private var email = ""
    @State private var phone = ""
    @State private var message = ""
    @State private var checking = false
    /// Already in DrChrono under this name and date of birth.
    @State private var same: [PatientRecord] = []
    /// Might be this person under another spelling or date.
    @State private var close: [PatientRecord] = []
    /// The details the last check was for; Create Anyway is only offered for these.
    @State private var checked: NewPatientDetails?

    private var entry: (details: NewPatientDetails?, problem: String) {
        HandEntry.details(first: first, last: last, dob: dob, sex: sex, email: email, phone: phone)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New patient").font(.title3.weight(.semibold))
            HStack {
                Text(item.originalName).font(.callout)
                Spacer()
                Button("Open PDF") { model.open(item.filePath) }
            }
            HStack {
                TextField("First name", text: $first)
                TextField("Last name", text: $last)
            }
            HStack {
                TextField("Date of birth (MM/DD/YYYY)", text: $dob)
                Picker("Sex", selection: $sex) {
                    Text("Choose").tag("")
                    Text("Female").tag("Female")
                    Text("Male").tag("Male")
                }
                .frame(width: 180)
            }
            HStack {
                TextField("Email (optional)", text: $email)
                TextField("Cell phone (optional)", text: $phone)
            }
            Text(model.cfg.emailNewPatients
                 ? "Creating the chart files this document in it, emails the patient how to book when an email is entered, and creates the task for \(model.cfg.taskGroupName) to call them."
                 : "Creating the chart files this document in it and creates the task for \(model.cfg.taskGroupName) to call the patient. The booking email is turned off in Settings.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if checking { ProgressView().controlSize(.small) }
            if !message.isEmpty { Text(message).font(.caption).foregroundColor(.orange) }
            if !(same + close).isEmpty, checked == entry.details {
                Text(same.isEmpty ? "This may be someone who already has a chart:" : "This patient already has a chart:")
                    .font(.callout.weight(.semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(same + close, id: \.id) { p in
                            HStack {
                                Text("\(p.last), \(p.first)")
                                Text(p.dob.isEmpty ? "" : "born \(p.dob)").foregroundColor(.secondary)
                                Text("ID \(String(p.id))").font(.caption).foregroundColor(.secondary)
                                Spacer()
                                Button("File in This Chart") {
                                    model.file(item, to: p, task: true)
                                    onDone()
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Cancel") { onDone() }.keyboardShortcut(.cancelAction)
                if !close.isEmpty, same.isEmpty, let d = checked, d == entry.details {
                    Button("Create Anyway") {
                        model.createChart(for: item, details: d)
                        onDone()
                    }
                } else {
                    Button("Create Chart and File") { create() }
                        .buttonStyle(.borderedProminent)
                        .disabled(checking || (!same.isEmpty && checked == entry.details))
                }
            }
        }
        .padding(16)
        .frame(width: 620, height: 430)
        .onAppear {
            let start = HandEntry.start(from: item.who)
            first = start.first; last = start.last; dob = start.dob
        }
    }

    /// Checks DrChrono for this person first. With nobody like them the chart is made straight away;
    /// otherwise the person sees who was found and decides.
    private func create() {
        let e = entry
        guard let d = e.details else { message = e.problem; return }
        message = ""
        checking = true
        Task {
            let answer = await model.existing(like: d)
            checking = false
            guard answer.problem.isEmpty else { message = answer.problem; return }
            same = answer.same; close = answer.close; checked = d
            if same.isEmpty && close.isEmpty {
                model.createChart(for: item, details: d)
                onDone()
            }
        }
    }
}

struct CopyRow: View {
    @EnvironmentObject var model: FilerModel
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundColor(.secondary).frame(width: 130, alignment: .leading)
            Text(value.isEmpty ? "not read" : value)
                .foregroundColor(value.isEmpty ? .orange : .primary)
                .textSelection(.enabled)
            Spacer()
            Button("Copy") { model.copy(value) }.disabled(value.isEmpty)
        }
    }
}

struct AuthsView: View {
    @EnvironmentObject var model: FilerModel
    @State private var showEntered = false

    var body: some View {
        let items = model.auths.filter { showEntered || !$0.entered }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Filed in the chart. DrChrono cannot take authorizations from an app, so paste these into the patient's Authorizations section.")
                    .font(.callout)
                Spacer()
                Toggle("Show entered", isOn: $showEntered)
            }
            List(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.patientName).bold()
                        Text("DrChrono patient ID \(String(item.patientID))").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        if item.alreadyInDrChrono {
                            Text("This number is already in DrChrono").font(.caption).foregroundColor(.green)
                        }
                    }
                    CopyRow(label: "Authorization #", value: item.auth.authNumber ?? "")
                    if let r = item.auth.referenceNumber { CopyRow(label: "Reference #", value: r) }
                    CopyRow(label: "Start date", value: item.auth.startDate?.us ?? "")
                    CopyRow(label: "End date", value: item.auth.endDate?.us ?? "")
                    CopyRow(label: "Visits", value: item.auth.visits.map { String($0) } ?? "")
                    CopyRow(label: "Units", value: item.auth.units.map { String($0) } ?? "")
                    CopyRow(label: "Procedure codes", value: item.auth.codes.joined(separator: ", "))
                    CopyRow(label: "Status", value: item.auth.status ?? "")
                    CopyRow(label: "Payer", value: item.auth.payer ?? "")
                    HStack {
                        if let d = item.documentID { Text("DrChrono document \(String(d))").font(.caption).foregroundColor(.secondary) }
                        Spacer()
                        Button("Open PDF") { model.open(item.filePath) }
                        Button(item.entered ? "Mark as not entered" : "Entered in DrChrono") { model.setEntered(item, !item.entered) }
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }
}

// MARK: - Insurance cards

/// Finds a patient in DrChrono by name or date of birth, for an insurance card whose name could not be read.
struct PatientFindSheet: View {
    @EnvironmentObject var model: FilerModel
    /// The name printed on the card, to start the search from.
    let startWith: String
    let pdf: String
    /// The patient picked, or nil when cancelled.
    let onDone: (PatientRecord?) -> Void

    @State private var search = ""
    @State private var found: [PatientRecord] = []
    @State private var message = ""
    @State private var searching = false
    @State private var picked: PatientRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Find the patient").font(.title3.weight(.semibold))
            HStack {
                TextField("Last name, \"last, first\", or a date of birth", text: $search).onSubmit { run() }
                Button("Search") { run() }.disabled(searching)
                Button("Open PDF") { model.open(pdf) }
            }
            if searching { ProgressView().controlSize(.small) }
            if !message.isEmpty { Text(message).font(.caption).foregroundColor(.orange) }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(found, id: \.id) { p in
                        Button { picked = p } label: {
                            HStack {
                                Text("\(p.last), \(p.first)").fontWeight(picked?.id == p.id ? .bold : .regular)
                                Text(p.dob.isEmpty ? "" : "born \(p.dob)").foregroundColor(.secondary)
                                Spacer()
                                Text("ID \(String(p.id))").font(.caption).foregroundColor(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Text("Nothing is written yet. Picking a patient fills in the ID on the card; check the card's details, then Save to DrChrono.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { onDone(nil) }.keyboardShortcut(.cancelAction)
                Button(picked.map { "Use \($0.first) \($0.last)" } ?? "Use This Patient") { onDone(picked) }
                    .buttonStyle(.borderedProminent)
                    .disabled(picked == nil)
            }
        }
        .padding(16)
        .frame(width: 600, height: 460)
        .onAppear {
            // Start from the name printed on the card, when one was read.
            let name = startWith.trimmingCharacters(in: .whitespaces)
            if search.isEmpty, !name.isEmpty {
                search = name
                run()
            }
        }
    }

    private func run() {
        let text = search.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !searching else { return }
        searching = true
        picked = nil
        Task {
            let result = await model.searchPatients(text)
            found = result.found
            message = result.message
            searching = false
        }
    }
}

struct CardRow: View {
    @EnvironmentObject var model: FilerModel
    let item: CardItem

    @State private var card = InsuranceCard()
    @State private var patientID = ""
    @State private var slot = InsuranceSlot.primary
    @State private var attach = true
    @State private var onFile = ""
    @State private var message = ""
    @State private var payers: [PayerChoice] = []
    @State private var busy = false
    @State private var loaded = false
    /// Looking a patient up by name, and the one picked.
    @State private var finding = false
    @State private var chosen: PatientRecord?

    private func field(_ label: String, _ value: Binding<String>) -> some View {
        HStack {
            Text(label).foregroundColor(.secondary).frame(width: 160, alignment: .leading)
            TextField(label, text: value)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.originalName).bold()
                Spacer()
                Button("Open PDF") { model.open(item.filePath) }
            }
            Text(item.matchNote).font(.callout).foregroundColor(.orange)
            HStack {
                Text("Chart ID or DrChrono ID").foregroundColor(.secondary).frame(width: 160, alignment: .leading)
                TextField("ID", text: $patientID).frame(width: 140)
                    .help("The chart ID shown on the patient's chart in DrChrono (letters and digits), or DrChrono's own number for the patient")
                    .onChange(of: patientID) { typed in
                        // Typing a different ID drops the name of the patient found before.
                        if let p = chosen, typed != String(p.id) { chosen = nil }
                    }
                Button("Find Patient…") { finding = true }
                    .help("Search DrChrono by last name, \"last, first\", or date of birth")
                if let p = chosen {
                    Text("\(p.last), \(p.first)").bold()
                    if !p.dob.isEmpty { Text("born \(p.dob)").font(.caption).foregroundColor(.secondary) }
                } else {
                    Text(item.patientName)
                }
                if !card.memberName.isEmpty { Text("Name on the card: \(card.memberName)").font(.caption).foregroundColor(.secondary) }
            }
            field("Insurance company", $card.company)
            field("Member ID", $card.memberID)
            field("Group number", $card.groupNumber)
            field("Plan name", $card.planName)
            field("Payer ID", $card.payerID)
            Picker("Save as", selection: $slot) {
                ForEach(InsuranceSlot.allCases) { s in
                    Text(s.label).tag(s)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 420)
            Toggle("Attach the card pictures (page 1 = front, page 2 = back)", isOn: $attach)
            HStack {
                Button("Show what is on file") {
                    Task {
                        let who = await model.patientNumber(from: patientID)
                        guard let id = who.id else { message = who.problem; return }
                        message = ""
                        onFile = await model.onFile(patientID: id, slot: slot, card: card)
                    }
                }
                .disabled(patientID.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Look up payer ID") {
                    Task { payers = await model.lookupPayers(card.company) }
                }
                .disabled(card.company.isEmpty)
                Spacer()
                Button("Discard") { model.discardCard(item) }
                Button("Save to DrChrono") {
                    busy = true
                    Task {
                        let who = await model.patientNumber(from: patientID)
                        if let id = who.id {
                            message = await model.saveCard(item, card: card, patientID: id, slot: slot, attachImages: attach)
                        } else {
                            message = who.problem
                        }
                        busy = false
                    }
                }
                .disabled(busy || patientID.trimmingCharacters(in: .whitespaces).isEmpty || card.memberID.isEmpty)
            }
            if !onFile.isEmpty { Text(onFile).font(.callout).textSelection(.enabled) }
            ForEach(payers) { p in
                Button("\(p.name)  -  \(p.payerID)") {
                    card.payerID = p.payerID
                    payers = []
                }
            }
            if !message.isEmpty { Text(message).foregroundColor(.red).textSelection(.enabled) }
        }
        .padding(.vertical, 6)
        .sheet(isPresented: $finding) {
            PatientFindSheet(startWith: card.memberName, pdf: item.filePath) { p in
                finding = false
                if let p {
                    chosen = p
                    patientID = String(p.id)
                    message = ""
                }
            }
            .environmentObject(model)
        }
        .onAppear {
            if !loaded {
                card = item.card
                patientID = item.patientID.map { String($0) } ?? ""
                loaded = true
            }
        }
    }
}

struct CardsView: View {
    @EnvironmentObject var model: FilerModel

    var body: some View {
        let waiting = model.cards.filter { !$0.done }
        VStack(alignment: .leading, spacing: 8) {
            Text(waiting.isEmpty
                 ? "No insurance cards are waiting."
                 : "Nothing has been written for these cards yet. Check the patient and each field, choose primary, secondary or tertiary, then save.")
                .font(.callout)
            List(waiting) { item in
                CardRow(item: item)
            }
        }
    }
}

