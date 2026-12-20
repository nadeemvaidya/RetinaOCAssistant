import ChartFilerCore
import LetterCore
import SwiftUI

/// Finds a patient who is not on the day's schedule and brings up their last visit, with the same
/// letter and document buttons a schedule row has.
struct PatientLookup: View {
    @EnvironmentObject var filer: FilerModel
    @EnvironmentObject var letters: LettersModel

    @State private var search = ""
    @State private var working = false
    @State private var message = ""
    @State private var found: [PatientRecord] = []
    @State private var patient: PatientRecord?
    @State private var visits: [VisitSummary] = []
    @State private var visitID = 0

    private var open: Bool { !found.isEmpty || patient != nil || !message.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a patient: last name, \"last, first\" or date of birth", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { run() }
                Button("Search") { run() }
                    .disabled(working || search.trimmingCharacters(in: .whitespaces).count < 2)
                if working { ProgressView().controlSize(.small) }
                if open { Button("Close") { clear() } }
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.orange) }
            if let p = patient {
                chosen(p)
            } else if !found.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(found, id: \.id) { p in
                            Button { choose(p) } label: {
                                HStack {
                                    Text("\(p.last), \(p.first)")
                                    Text(p.dob.isEmpty ? "" : "born \(Days.short(p.dob))").foregroundStyle(.secondary)
                                    Spacer()
                                    Text("ID \(String(p.id))").font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 130)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func chosen(_ p: PatientRecord) -> some View {
        HStack(spacing: 8) {
            Text("\(p.first) \(p.last)").font(.body.weight(.medium))
            Text(p.dob.isEmpty ? "" : "born \(Days.short(p.dob))").foregroundStyle(.secondary)
            Spacer()
            if found.count > 1 { Button("Back to Results") { patient = nil; visits = []; message = "" } }
        }
        if let visit = visits.first(where: { $0.id == visitID }) {
            HStack(spacing: 8) {
                if visits.count > 1 {
                    Picker("Visit", selection: $visitID) {
                        ForEach(visits) { v in Text(label(v)).tag(v.id) }
                    }
                    .frame(maxWidth: 380)
                } else {
                    Text("Last visit: \(label(visit))")
                }
                if !visit.locked {
                    Label("Note not locked", systemImage: "lock.open").foregroundStyle(.orange).font(.callout)
                        .help("The referrer letter is available once the note is locked in DrChrono")
                }
            }
            DocumentButtons(appointment: visit.id, patientID: p.id, patientName: "\(p.first) \(p.last)",
                            day: visit.day, locked: visit.locked)
        }
    }

    private func label(_ v: VisitSummary) -> String {
        Days.long(v.day) + (v.time.isEmpty ? "" : " at \(v.time)") + (v.locked ? "" : " (not locked)")
    }

    private func run() {
        guard !working else { return }
        working = true
        patient = nil; visits = []; found = []; message = ""
        Task {
            let answer = await filer.searchPatients(search)
            working = false
            found = answer.found
            message = answer.message
            if found.count == 1 { choose(found[0]) }
        }
    }

    private func choose(_ p: PatientRecord) {
        guard !working else { return }
        working = true
        patient = p; visits = []; message = ""
        Task {
            let answer = await letters.recentVisits(patient: p.id)
            working = false
            // Another patient may have been picked while this one loaded.
            guard patient?.id == p.id else { return }
            visits = answer.visits
            visitID = answer.visits.first?.id ?? 0
            message = answer.problem
        }
    }

    private func clear() {
        search = ""; found = []; patient = nil; visits = []; message = ""
    }
}
