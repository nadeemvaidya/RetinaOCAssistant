import CopayCore
import Foundation

/// The insurer and visit type of an appointment, kept so billed codes can be tied to them.
struct ApptInfo: Codable, Equatable {
    var payer: String                     // normalised primary insurer name
    var profile: String                   // normalised visit type
}

private struct HistoryFile: Codable {
    var records: [HistoryRecord] = []
    var appts: [String: ApptInfo] = [:]
    var apptMonths: [String] = []         // "yyyy-MM" months whose appointments are loaded
    var downloadedFrom: String?           // history from drchrono covers this day onward
    var lastSync: String?                 // day of the last update from drchrono
    var resumeURL: String?                // where an interrupted download stopped
    var resumeFrom: String?
}

/// Past billed codes, kept in the app's Copay folder as history.json.
/// Holds patient ids, codes, dates, insurer names and amounts. No patient names.
@MainActor
final class HistoryStore {
    private(set) var records: [String: HistoryRecord] = [:]
    private(set) var appts: [Int: ApptInfo] = [:]
    var apptMonths: Set<String> = []
    var downloadedFrom: String?
    var lastSync: String?
    var resumeURL: String?
    var resumeFrom: String?
    private var dirty = false

    init() {
        guard let data = try? Data(contentsOf: AppFiles.url("history.json")),
              let file = try? JSONDecoder().decode(HistoryFile.self, from: data) else { return }
        for r in file.records { records[r.id] = r }
        for (key, value) in file.appts { if let id = Int(key) { appts[id] = value } }
        apptMonths = Set(file.apptMonths)
        downloadedFrom = file.downloadedFrom
        lastSync = file.lastSync
        resumeURL = file.resumeURL
        resumeFrom = file.resumeFrom
    }

    var count: Int { records.count }

    func markDirty() { dirty = true }

    func save() {
        guard dirty else { return }
        var file = HistoryFile()
        file.records = Array(records.values)
        for (id, info) in appts { file.appts[String(id)] = info }
        file.apptMonths = apptMonths.sorted()
        file.downloadedFrom = downloadedFrom
        file.lastSync = lastSync
        file.resumeURL = resumeURL
        file.resumeFrom = resumeFrom
        if let data = try? JSONEncoder().encode(file) {
            AppFiles.writePrivate(data, to: "history.json")
            dirty = false
        }
    }

    func clear() {
        records = [:]
        appts = [:]
        apptMonths = []
        downloadedFrom = nil
        lastSync = nil
        resumeURL = nil
        resumeFrom = nil
        dirty = true
        save()
    }

    func setAppt(_ id: Int, _ info: ApptInfo) {
        if appts[id] != info {
            appts[id] = info
            dirty = true
        }
    }

    /// Add or replace records. A label already worked out for a claim is kept
    /// as long as the amount the patient owed has not changed.
    func merge(_ incoming: [HistoryRecord]) {
        for var r in incoming {
            if let info = r.appointment.flatMap({ appts[$0] }) {
                if r.payer.isEmpty { r.payer = info.payer }
                if r.profile.isEmpty { r.profile = info.profile }
            }
            if let old = records[r.id] {
                if r.split == nil, old.split != nil, abs(old.patientTotal - r.patientTotal) < 0.005 {
                    r.split = old.split
                }
                if r.payer.isEmpty { r.payer = old.payer }
                if r.profile.isEmpty { r.profile = old.profile }
                if old == r { continue }
            }
            records[r.id] = r
            dirty = true
        }
    }

    /// Fill in insurer and visit type on records loaded before their appointment was known.
    func fillApptInfo() {
        for (id, r) in records where r.payer.isEmpty || r.profile.isEmpty {
            guard let info = r.appointment.flatMap({ appts[$0] }) else { continue }
            var updated = r
            if updated.payer.isEmpty { updated.payer = info.payer }
            if updated.profile.isEmpty { updated.profile = info.profile }
            if updated != r {
                records[id] = updated
                dirty = true
            }
        }
    }

    func setSplit(_ id: String, _ split: Split) {
        guard var r = records[id], r.split != split else { return }
        r.split = split
        records[id] = r
        dirty = true
    }

    func records(forAppointment appointment: Int) -> [HistoryRecord] {
        records.values.filter { $0.appointment == appointment }
    }
}
