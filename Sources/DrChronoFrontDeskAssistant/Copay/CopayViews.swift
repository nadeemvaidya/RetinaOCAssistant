import AppKit
import CopayCore
import LetterCore
import SwiftUI
import UniformTypeIdentifiers

private enum Column {
    static let icon: CGFloat = 22
    static let money: CGFloat = 104
}

/// Blue for small amounts, through green and yellow, to red for large ones.
private func heatColor(_ level: Double) -> Color {
    Color(hue: heatHue(level), saturation: 0.50 + 0.30 * level, brightness: 0.96)
}

/// A dollar amount on a heat-coloured tile. Nothing owed shows plain.
struct HeatAmount: View {
    let amount: Double?
    let hotAt: Double
    var strong = false

    var body: some View {
        let level = amount.flatMap { heatLevel($0, hotAt: hotAt) }
        Text(amount.map { money($0) } ?? "–")
            .font(.body.weight(strong ? .semibold : .regular))
            .monospacedDigit()
            .foregroundStyle(level == nil ? Color.secondary : Color.black)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(width: Column.money, alignment: .trailing)
            .background(RoundedRectangle(cornerRadius: 6).fill(level.map { heatColor($0) } ?? Color.clear))
    }
}

/// The main window: the day's schedule with each patient's estimate. The arrow opens the codes behind
/// the estimate and the buttons for the visit's documents.
struct ContentView: View {
    @EnvironmentObject var session: Session
    @EnvironmentObject var store: CopayStore
    @EnvironmentObject var letters: LettersModel
    @EnvironmentObject var docs: DocumentsModel
    @EnvironmentObject var filer: FilerModel
    @EnvironmentObject var payments: PaymentsModel
    @Environment(\.openWindow) private var openWindow
    @State private var expanded: Set<Int> = []
    @State private var confirmClear = false
    @State private var showContacts = false

    var body: some View {
        VStack(spacing: 0) {
            if !session.signedIn {
                signInView
            } else {
                PatientLookup()
                Divider()
                header
                Divider()
                if store.visits.isEmpty {
                    emptyView
                } else {
                    List(store.visits) { visit in
                        VisitRow(visit: visit, hotAt: store.config.hotAmount, isExpanded: binding(for: visit.id))
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                }
                Divider()
                footer
            }
        }
        .toolbar { toolbarContent }
        .onAppear { session.openWindow = { id in openWindow(id: id) } }
        .task { await store.reload() }
        .onChange(of: store.date) { _ in Task { await store.reload() } }
        .sheet(item: $letters.target, onDismiss: { letters.close() }) { target in
            LetterSheet(target: target).environmentObject(letters).environmentObject(docs)
        }
        .sheet(item: $docs.target, onDismiss: { docs.close() }) { target in
            DocSheet(target: target).environmentObject(docs)
        }
        .sheet(isPresented: $showContacts) {
            ContactsToEnterSheet().environmentObject(letters)
        }
        .alert("History", isPresented: Binding(get: { store.notice != nil },
                                               set: { if !$0 { store.notice = nil } })) {
            Button("OK") { store.notice = nil }
        } message: {
            Text(store.notice ?? "")
        }
        .alert("Clear all saved history?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { store.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Uploaded and downloaded history is removed from this Mac. Nothing changes in drchrono.")
        }
    }

    private func binding(for id: Int) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) },
                set: { open in
                    if open { expanded.insert(id) } else { expanded.remove(id) }
                })
    }

    private var year: Int { Calendar(identifier: .gregorian).component(.year, from: Date()) }

    private func chooseHistoryFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a billing export (CSV) with one row per billed code."
        if panel.runModal() == .OK, let url = panel.url {
            store.importHistoryFile(url)
        }
    }

    private func shiftDay(_ days: Int) {
        if let moved = Calendar.current.date(byAdding: .day, value: days, to: store.date) { store.date = moved }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if session.signedIn {
                // The arrows always move one day, whichever part of the date was last clicked.
                Button { shiftDay(-1) } label: { Image(systemName: "chevron.left") }
                    .help("The day before")
                DatePicker("Date", selection: $store.date, displayedComponents: .date)
                    .datePickerStyle(.field)
                    .labelsHidden()
                    .help("Schedule date. Use the arrows beside it to move a day at a time.")
                Button { shiftDay(1) } label: { Image(systemName: "chevron.right") }
                    .help("The day after")
                Button("Today") { store.date = Date() }
                    .help("Back to today's schedule")
                Menu {
                    Button("Upload History File…") { chooseHistoryFile() }
                    Divider()
                    if store.canResumeDownload {
                        Text("A download was interrupted. Choose the same one again to resume.")
                    }
                    Button("Download \(String(year)) from drchrono") {
                        Task { await store.downloadHistory(fromYear: year) }
                    }
                    Button("Download \(String(year - 1)) and \(String(year)) from drchrono") {
                        Task { await store.downloadHistory(fromYear: year - 1) }
                    }
                    Divider()
                    Text("\(store.historyCount) past codes on file")
                    Button("Clear History…") { confirmClear = true }
                } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .disabled(store.loading)
                .help("Upload or download the past claims that estimates are based on")
                Toggle("Auto-refresh", isOn: $store.autoRefresh)
                    .toggleStyle(.switch)
                    .help("Reload today's schedule every five minutes so codes update as notes are locked")
                Button {
                    Task { await store.reload() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store.loading)
                .help("Reload the schedule from drchrono")
                if !letters.toEnter.isEmpty {
                    Button {
                        showContacts = true
                    } label: {
                        HStack(spacing: 4) {
                            Label("To enter in DrChrono", systemImage: "person.crop.rectangle.stack")
                            CountBadge(count: letters.toEnter.count)
                        }
                    }
                    .labelStyle(.titleAndIcon)
                    .help("New referrer contacts to copy into DrChrono")
                }
            }
            // The chart filing part stays out of the way until a PDF lands in its watched folder.
            if filer.active || filer.waiting > 0 {
                Button {
                    openWindow(id: "filer")
                } label: {
                    HStack(spacing: 4) {
                        Label("Chart Filer", systemImage: "doc.text.magnifyingglass")
                        CountBadge(count: filer.waiting)
                    }
                }
                .labelStyle(.titleAndIcon)
                .help("PDFs from the watched folder: " + filer.status)
            }
            if payments.config.enabled {
                Button {
                    openWindow(id: "payments")
                } label: {
                    HStack(spacing: 4) {
                        Label("Payments", systemImage: "creditcard")
                        CountBadge(count: payments.toVerify.count)
                    }
                }
                .labelStyle(.titleAndIcon)
                .help(payments.toVerify.isEmpty ? "Square payments posted to DrChrono" : "Square payments waiting for someone to confirm whose they are")
            }
            Button {
                openWindow(id: "settings")
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Settings")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Patient").frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Column.icon + 32)
            Text("Prior balance").frame(width: Column.money, alignment: .trailing)
            Text("Today").frame(width: Column.money, alignment: .trailing)
            Text("Total").frame(width: Column.money, alignment: .trailing)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if store.loading { ProgressView().controlSize(.small) }
            if let error = store.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else {
                Text(store.busyText ?? (store.loading ? "Loading from drchrono…" : store.status))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            heatLegend
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var heatLegend: some View {
        HStack(spacing: 6) {
            Text("$0").foregroundStyle(.secondary)
            LinearGradient(colors: stride(from: 0.0, through: 1.0, by: 0.125).map { heatColor($0) },
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: 110, height: 10)
                .clipShape(Capsule())
            Text(money(store.config.hotAmount) + "+").foregroundStyle(.secondary)
        }
        .font(.caption)
        .help("Colour scale for the amount columns. Change the top of the scale in Settings.")
    }

    private var emptyView: some View {
        VStack(spacing: 8) {
            Spacer()
            if store.loading {
                ProgressView()
            } else {
                Image(systemName: "calendar").font(.largeTitle).foregroundStyle(.secondary)
                Text("No visits on the schedule for this date").foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var signInView: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("RetinaOC Assistant").font(.largeTitle.weight(.semibold))
            Text(session.hasSecret
                 ? "Sign in to DrChrono to load today's schedule."
                 : "Enter your DrChrono API client ID and secret in Settings (⌘,), then sign in.")
                .foregroundStyle(.secondary)
            if session.hasSecret && !session.clientID.isEmpty {
                Button("Sign In with DrChrono") { Task { await session.signIn(secret: "") } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(session.signingIn)
            }
            Button("Open Settings") { openWindow(id: "settings") }
            if !session.signInMessage.isEmpty {
                Text(session.signInMessage).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
            if let error = store.errorText {
                Text(error).foregroundStyle(.red).multilineTextAlignment(.center).padding(.horizontal, 40)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct VisitRow: View {
    @EnvironmentObject var store: CopayStore
    @EnvironmentObject var letters: LettersModel
    let visit: CopayVisit
    let hotAt: Double
    @Binding var isExpanded: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            detail
        } label: {
            summary
        }
        .padding(.vertical, 2)
    }

    private var summary: some View {
        HStack(alignment: .center, spacing: 12) {
            statusIcon.frame(width: Column.icon)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(visit.patient).font(.body.weight(.medium)).lineLimit(1)
                    if visit.copayAssistance { CopayAssistanceBadge() }
                    if !visit.unestimated.isEmpty {
                        Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
                            .help("No history to estimate \(visit.unestimated.joined(separator: ", ")). Today's amount leaves them out.")
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HeatAmount(amount: visit.priorBalance, hotAt: hotAt)
                .help(visit.priorBalance == nil ? "The balance could not be loaded"
                      : abs(visit.assistedPrior) > 0.004
                      ? "Patient balance on earlier visits, leaving out \(money(visit.assistedPrior)) for the drug and injection, which copay assistance pays"
                      : "Patient balance on earlier visits")
            HeatAmount(amount: visit.today, hotAt: hotAt)
                .help(todayHelp)
            HeatAmount(amount: visit.total, hotAt: hotAt, strong: true)
                .help("Prior balance plus today's estimate")
        }
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        var parts = [visit.time, visit.insurer]
        if !visit.visitType.isEmpty { parts.append(visit.visitType) }
        return parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    private var todayHelp: String {
        if visit.copayAssistance && visit.assistedAmount > 0.004 {
            return "Leaves out \(money(visit.assistedAmount)) for the drug and injection, which copay assistance pays"
        }
        switch visit.kind {
        case .unlocked: return "Estimate from the codes this visit usually carries. Updates when the note is locked."
        case .locked, .billed: return "Estimate from the codes on the locked visit"
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch visit.kind {
        case .locked:
            Image(systemName: "lock.fill").foregroundStyle(.secondary).help("Note locked: using the codes billed")
        case .unlocked:
            Image(systemName: "lock.open").foregroundStyle(.orange).help("Note not locked: using typical codes")
        case .billed:
            Image(systemName: "arrow.right.circle.fill").foregroundStyle(.green).help(visit.billingStatus)
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 14) {
            codes
            if !visit.priorLines.isEmpty { prior }
            Divider()
            DocumentButtons(appointment: visit.id, patientID: visit.patientID, patientName: visit.patient,
                            day: Days.iso(store.date), locked: visit.kind != .unlocked)
        }
        .padding(.vertical, 6)
        .padding(.leading, 4)
    }

    private var codes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Codes").font(.headline)
            if visit.lines.isEmpty {
                Text(visit.kind == .unlocked
                     ? "No codes yet, and no history for this kind of visit to predict them. Upload or download history from the History menu."
                     : "No codes are on this visit.")
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                    GridRow {
                        Text("")
                        Text("Code")
                        Text("Copay").gridColumnAlignment(.trailing)
                        Text("Deductible").gridColumnAlignment(.trailing)
                        Text("Coinsurance").gridColumnAlignment(.trailing)
                        Text("Unlabelled").gridColumnAlignment(.trailing)
                            .help("Owed by the patient, but the insurer's label has not been loaded")
                        Text("Estimate").gridColumnAlignment(.trailing)
                        Text("Based on")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    ForEach(visit.lines) { line in
                        lineRow(line)
                    }
                }
                Text(visit.kind == .unlocked
                     ? "The note is not locked. Codes marked usual or last visit are predictions and are replaced by the billed codes once it is locked."
                     : "These are the codes on the locked visit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func part(_ value: Double, _ line: CodeLine) -> some View {
        Text(value > 0.004 ? money(value) : "–")
            .strikethrough(line.excluded)
            .monospacedDigit()
            .foregroundStyle(!line.counts || value <= 0.004 ? Color.secondary : Color.primary)
            .opacity(line.assisted ? 0.55 : 1)
    }

    @ViewBuilder
    /// What the prior balance is made of, so a surprising amount can be traced to its visit and code.
    private var prior: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Prior balance").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow {
                    Text("Visit")
                    Text("Code")
                    Text("Owed").gridColumnAlignment(.trailing)
                    Text("")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                ForEach(visit.priorLines) { line in
                    GridRow {
                        Text(shortDate(line.serviceDate))
                        Text(line.code).font(.system(.body, design: .monospaced))
                        Text(money(line.amount)).monospacedDigit()
                        Text(line.assisted ? "copay assistance · left out" : "").font(.caption).foregroundStyle(.secondary)
                    }
                    .opacity(line.assisted ? 0.55 : 1)
                }
            }
            if visit.copayAssistance {
                Text("Greyed lines are the drug (J and Q codes) and the injection (67028), which copay assistance pays. They are not in the prior balance.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func lineRow(_ line: CodeLine) -> some View {
        GridRow {
            Button {
                store.toggleExcluded(visit: visit.id, line: line.id)
            } label: {
                Image(systemName: line.excluded ? "arrow.counterclockwise" : "xmark")
                    .font(.caption.weight(.bold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .help(line.excluded ? "Put this code back in the estimate" : "Leave this code out of the estimate")

            Text(line.label)
                .strikethrough(line.excluded)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(line.counts ? Color.primary : Color.secondary)
                .opacity(line.assisted ? 0.55 : 1)
            part(line.estimate.copay, line)
            part(line.estimate.deductible, line)
            part(line.estimate.coinsurance, line)
            part(line.estimate.unlabelled, line)
            Text(line.estimate.basis == .none ? "?" : money(line.estimate.total))
                .strikethrough(line.excluded)
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(!line.counts ? Color.secondary
                                 : line.estimate.basis == .none ? Color.orange : Color.primary)
                .opacity(line.assisted ? 0.55 : 1)
                .help(line.assisted ? "Paid by copay assistance: not added to today's estimate" : "")
            Text(line.assisted ? "copay assistance · " + basisText(line) : basisText(line))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func basisText(_ line: CodeLine) -> String {
        let why: String
        switch line.estimate.basis {
        case .patient(let date, let lastYear):
            why = "This patient, \(shortDate(date))" + (lastYear ? " (last year)" : "")
        case .peers(let count, let lastYear):
            why = "Same insurance, median of \(count)" + (lastYear ? " (last year)" : "")
        case .none:
            why = "No history for this code"
        }
        switch line.source {
        case .billed: return why
        case .entered: return why + "  ·  entered, not locked"
        case .lastVisit(let date): return why + "  ·  code from last visit \(shortDate(date))"
        case .typical(let percent, let visits):
            return why + "  ·  usual code (\(percent)% of \(visits) visits)"
        }
    }

    /// "2026-03-14" -> "3/14/26"
    private func shortDate(_ day: String) -> String {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return day }
        return "\(parts[1])/\(parts[2])/\(String(format: "%02d", parts[0] % 100))"
    }
}

/// Settings for the estimates (the Copay tab of the Settings window).
struct CopaySettingsTab: View {
    @EnvironmentObject var store: CopayStore
    @State private var hotAmount = ""
    @State private var ignoredCodes = ""
    @State private var keptCodes = ""

    var body: some View {
        Form {
            Section("Colours") {
                TextField("Hottest colour at ($)", text: $hotAmount)
                Text("Amounts run from blue (small) to red at this amount or more.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Codes") {
                TextField("Codes to leave out", text: $ignoredCodes)
                Text("Separate with commas. These never count toward an estimate. A star stands for the rest of a code: M* and G* leave out every code starting with M or G, and *F every code ending in F. Remove one from the list to count those codes again.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Codes that always count", text: $keptCodes)
                Text("Exact codes that count even when the list above would leave them out. G2211 is here because it is the one G code patients are charged for.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Text("History (the past claims the estimates rest on) is uploaded or downloaded from the History menu in the main window's toolbar. This part only reads from DrChrono.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Save") { save() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            hotAmount = String(Int(store.config.hotAmount))
            ignoredCodes = store.config.ignoredCodes.joined(separator: ", ")
            keptCodes = store.config.keptCodes.joined(separator: ", ")
        }
    }

    private func save() {
        let amount = hotAmount.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces)
        if let value = Double(amount), value > 0 { store.config.hotAmount = value }
        store.config.ignoredCodes = ignoredCodes.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty }
        store.config.keptCodes = keptCodes.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty }
        store.saveConfig()
        Task { await store.reload() }
    }
}

/// DrChrono's "Copay Assistance" patient flag: white lettering on the practice's red.
struct CopayAssistanceBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "flag.fill").font(.system(size: 9, weight: .bold))
            Text("Copay Assistance").font(.caption.weight(.bold)).lineLimit(1)
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color(hue: 0.992, saturation: 0.84, brightness: 0.74)))
        .fixedSize()
        .help("This patient has the Copay Assistance flag in DrChrono. The drug (J or Q code) and 67028 are left out of today's estimate and of the prior balance.")
    }
}
