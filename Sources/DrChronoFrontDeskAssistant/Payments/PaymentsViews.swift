import CopayCore
import SwiftUI

/// Square payments: the ones waiting for a person, and what has been posted.
struct PaymentsWindow: View {
    @EnvironmentObject var payments: PaymentsModel
    @State private var assigning: PaymentEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Square Payments").font(.title3.weight(.semibold))
                if payments.syncing { ProgressView().controlSize(.small) }
                Text(payments.status).font(.caption).foregroundColor(.secondary)
                Spacer()
                Button("Check Square Now") { Task { await payments.sync() } }
                    .disabled(payments.syncing || !payments.config.enabled)
            }
            .padding(12)
            Divider()
            if let gone = payments.lastSetAside {
                HStack {
                    Image(systemName: "arrow.uturn.backward.circle")
                    Text("Set aside the \(gone.dollars) payment from \(paymentTime(gone.createdAt)). Nothing was changed in DrChrono.")
                    Spacer()
                    Button("Undo") { payments.undoSetAside() }.keyboardShortcut("z", modifiers: .command)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.orange.opacity(0.15))
            }
            if !payments.config.enabled {
                Text("Square payments are turned off. Turn them on in Settings > Payments.")
                    .foregroundColor(.secondary).padding(12)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("To verify (\(payments.toVerify.count))").font(.headline)
                    if payments.toVerify.isEmpty {
                        Text("Nothing is waiting.").foregroundColor(.secondary)
                    }
                    ForEach(payments.toVerify) { entry in
                        VerifyRow(entry: entry, onAssign: { assigning = entry })
                    }
                    Divider()
                    Text("Posted and set aside").font(.headline)
                    ForEach(Array(payments.done.prefix(100))) { entry in
                        DoneRow(entry: entry)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .sheet(item: $assigning) { entry in
            AssignSheet(entry: entry) { assigning = nil }.environmentObject(payments)
        }
    }
}

private func paymentTime(_ createdAt: String) -> String {
    let withFraction = ISO8601DateFormatter()
    withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = withFraction.date(from: createdAt) ?? ISO8601DateFormatter().date(from: createdAt) else { return "" }
    let f = DateFormatter()
    f.dateFormat = "MMM d, h:mm a"
    return f.string(from: date)
}

struct VerifyRow: View {
    @EnvironmentObject var payments: PaymentsModel
    let entry: PaymentEntry
    let onAssign: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(entry.dollars).font(.title3.weight(.semibold))
                    Text(paymentTime(entry.createdAt))
                    Text(entry.paidWith).foregroundColor(.secondary)
                    Spacer()
                    if entry.state == .waiting {
                        Button("Post Without a Code") { postNow() }
                            .help("Posts it on the visit now, without a billing line. DrChrono will show it as unallocated on that visit.")
                        Button("Change…") { onAssign() }
                    } else {
                        Button(entry.suggestedName.isEmpty ? "Choose Patient…" : "Review and Post…") { onAssign() }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Not a Patient Payment") { payments.dismiss(entry.id) }
                        .help("Sets it aside. Use this too when the payment was already entered in DrChrono by hand. It can be undone.")
                }
                Text("Square says: " + (entry.payer.isEmpty ? "no name or email" : entry.payer)
                     + (entry.note.isEmpty ? "" : "  ·  Note: \(entry.note)"))
                    .font(.callout)
                if !entry.suggestedName.isEmpty {
                    Text("Likely patient: \(entry.suggestedName)").font(.callout)
                }
                Text(entry.reason).font(.caption).foregroundColor(entry.state == .waiting ? .secondary : .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(4)
        }
    }

    /// A waiting payment, posted on its visit straight away with no billing line.
    private func postNow() {
        guard let pid = entry.patient, let visit = entry.appointment else { return }
        Task {
            guard let patient = await payments.patientByID(pid) else { return }
            await payments.post(entry.id, patient: patient, appointment: visit, auto: false, withoutLine: true)
        }
    }
}

struct DoneRow: View {
    @EnvironmentObject var payments: PaymentsModel
    let entry: PaymentEntry

    var body: some View {
        HStack {
            Text(entry.dollars).frame(width: 80, alignment: .leading)
            Text(paymentTime(entry.createdAt)).frame(width: 130, alignment: .leading)
            if entry.state == .posted {
                Text(entry.patientName)
                Text(entry.appointment == nil ? "on account" : entry.lineCode.map { "on \($0)" } ?? "on a visit, no code")
                    .foregroundColor(.secondary)
                Text(entry.auto ? "posted automatically" : "posted by hand").font(.caption).foregroundColor(.secondary)
            } else {
                Text("Set aside").foregroundColor(.secondary)
                Button("Bring Back") { payments.restore(entry.id) }
            }
            Spacer()
            Text(entry.id).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                .help("Square's payment ID. It is the trace number of the payment in DrChrono.")
        }
    }
}

/// A person confirms whose payment it is and what it pays for.
struct AssignSheet: View {
    @EnvironmentObject var payments: PaymentsModel
    let entry: PaymentEntry
    let onDone: () -> Void

    @State private var search = ""
    @State private var people: [PaymentPatient] = []
    @State private var loading = false
    @State private var chosen: PaymentPatient?
    @State private var balances: [AppointmentBalance] = []
    /// The appointment the payment goes on; nil = on the patient's account, tied to no visit.
    @State private var target: Int?
    @State private var posting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(entry.dollars) on \(paymentTime(entry.createdAt)), \(entry.paidWith)").font(.title3.weight(.semibold))
            Text("Square says: " + (entry.payer.isEmpty ? "no name or email" : entry.payer)).font(.callout)
            Divider()
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Whose payment is it?").font(.headline)
                    HStack {
                        TextField("First and last name", text: $search).onSubmit { find() }
                        Button("Search") { find() }
                        Button("That Day's Schedule") { showSchedule() }
                    }
                    if loading { ProgressView().controlSize(.small) }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(people) { p in
                                Button { choose(p) } label: {
                                    HStack {
                                        Text(p.name).fontWeight(chosen?.id == p.id ? .bold : .regular)
                                        if p.visit != nil { Text("seen that day").font(.caption).foregroundColor(.secondary) }
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 2)
                            }
                            if people.isEmpty && !loading {
                                Text("Nobody listed. Search by name, or show that day's schedule.").font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .frame(width: 330)
                VStack(alignment: .leading, spacing: 6) {
                    Text("What does it pay for?").font(.headline)
                    if let p = chosen {
                        Text(p.name).font(.callout.weight(.semibold))
                        Picker("", selection: $target) {
                            if let visit = p.visit { Text("The visit on \(entry.day)").tag(Int?.some(visit)) }
                            ForEach(balances.filter { $0.appointment != p.visit }) { b in
                                Text("Visit on \(b.day): owes \(String(format: "$%d.%02d", b.cents / 100, b.cents % 100))").tag(Int?.some(b.appointment))
                            }
                            Text("No visit: on the patient's account").tag(Int?.none)
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                    } else {
                        Text("Choose the patient first.").foregroundColor(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Text("It is entered in DrChrono's patient payments with Square's ID as the trace number. A payment cannot be deleted through the app; a mistake is corrected in DrChrono.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if posting { ProgressView().controlSize(.small) }
                Button("Cancel") { onDone() }.keyboardShortcut(.cancelAction)
                Button("Post to DrChrono") {
                    guard let p = chosen else { return }
                    posting = true
                    Task {
                        await payments.post(entry.id, patient: p, appointment: target, auto: false)
                        posting = false
                        onDone()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(chosen == nil || posting)
            }
        }
        .padding(16)
        .frame(width: 760, height: 520)
        .onAppear { start() }
    }

    private func start() {
        loading = true
        Task {
            let day = await payments.schedule(day: entry.day)
            people = day
            loading = false
            if let id = entry.suggested {
                if let hit = day.first(where: { $0.id == id }) {
                    choose(hit)
                } else if !entry.suggestedName.isEmpty {
                    let found = await payments.search(entry.suggestedName)
                    if let hit = found.first(where: { $0.id == id }) {
                        people = [hit] + day
                        choose(hit)
                    }
                }
            }
        }
    }

    private func showSchedule() {
        loading = true
        Task {
            people = await payments.schedule(day: entry.day)
            loading = false
        }
    }

    private func find() {
        guard !search.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        loading = true
        Task {
            people = await payments.search(search)
            loading = false
        }
    }

    private func choose(_ p: PaymentPatient) {
        var picked = p
        chosen = picked
        balances = []
        target = picked.visit
        Task {
            if picked.visit == nil { picked.visit = try? await payments.visit(patient: p.id, day: entry.day) }
            let owing = (try? await payments.balances(patient: p.id)) ?? []
            guard chosen?.id == p.id else { return }
            chosen = picked
            balances = owing
            // The day's visit by default; with no visit that day, the one earlier balance when there is exactly one.
            target = picked.visit ?? (owing.count == 1 ? owing[0].appointment : nil)
        }
    }
}

/// Settings > Payments.
struct PaymentsSettingsTab: View {
    @EnvironmentObject var payments: PaymentsModel
    @State private var token = ""
    @State private var message = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Square") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(payments.hasToken ? "An access token is saved in this Mac's Keychain." : "No access token is saved.")
                        HStack {
                            SecureField("Square access token", text: $token)
                            Button("Save") { payments.setToken(token); token = ""; message = "Saved." }
                                .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
                            Button("Test") { Task { message = await payments.testToken() } }.disabled(!payments.hasToken)
                            Button("Remove") { payments.setToken(""); message = "Removed." }.disabled(!payments.hasToken)
                        }
                        if !message.isEmpty { Text(message).font(.caption).foregroundColor(.secondary) }
                        Text("Make the token in Square's Developer Dashboard (an application of your own, production access token). It only needs to read payments and customers; the app never writes to Square.")
                            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(6)
                }
                GroupBox("Posting to DrChrono") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Bring Square payments into DrChrono on this Mac", isOn: $payments.config.enabled)
                        Text("Turn this on on ONE Mac only. Only payments taken after it is turned on are looked at; earlier ones are left to however they were entered before.")
                            .font(.caption).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                        Toggle("Post without asking when the match is certain", isOn: $payments.config.autoPost)
                        Text("Certain means: Square's name for the payer is exactly one patient who has a visit that day (the payment goes on that visit); or the name and Square's email or phone match one patient, and exactly one earlier visit has a patient balance of exactly that amount. Everything else waits in the Payments window.")
                            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                        Stepper("Check Square every \(payments.config.minutes) minutes", value: $payments.config.minutes, in: 2...120)
                        Text("Refunds made in Square are not brought in.").font(.caption).foregroundColor(.secondary)
                    }
                    .padding(6)
                }
            }
            .padding(12)
        }
        // Only the switches a person sets are watched here: the time of the last check changes by itself.
        .onChange(of: payments.config.enabled) { _ in payments.saveConfig() }
        .onChange(of: payments.config.autoPost) { _ in payments.saveConfig() }
        .onChange(of: payments.config.minutes) { _ in payments.saveConfig() }
    }
}
