import Foundation

/// A place the surgical forms can be sent, such as a surgery center: by fax or by email.
public struct FaxRecipient: Codable, Equatable, Identifiable {
    public enum Delivery: String, Codable, CaseIterable {
        case fax, email
    }

    public var id = UUID()
    /// The name as it is printed on the forms, e.g. "Barranca Surgery Center".
    public var name = ""
    public var fax = ""
    /// Where the forms go when `delivery` is `.email`.
    public var email = ""
    public var delivery: Delivery = .fax
    /// What a form sent here is filed in the chart as ("Low Vision Referral"). Empty = the usual name.
    public var fileAs = ""

    public init() {}

    public init(name: String, fax: String) {
        self.name = name; self.fax = fax
    }

    public init(name: String, email: String) {
        self.name = name; self.email = email; self.delivery = .email
    }

    // Every key is optional, so a list saved before email delivery existed still loads (as fax).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        fax = try c.decodeIfPresent(String.self, forKey: .fax) ?? ""
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        delivery = (try? c.decodeIfPresent(Delivery.self, forKey: .delivery)) ?? .fax
        fileAs = try c.decodeIfPresent(String.self, forKey: .fileAs) ?? ""
    }
}

/// Settings that are not secret. Client secrets and tokens live in the Keychain, never here.
public struct Config: Codable, Equatable {
    public var watchFolder = ""
    public var redirectPort = 8765
    /// While on, the app writes to DrChrono only for the test patient and simulates everything else.
    public var testMode = true
    public var testPatientID: Int?
    public var createTasks = true
    /// The DrChrono user group that gets the task for every EOB and prior authorization.
    public var taskGroupName = "Front Office"
    /// The title of the task made when a person files a PDF from Not Filed into a chart by hand.
    public var manualTaskTitle = "File, Process and Notate"
    public var generalTags = ["scanned"]

    /// A folder both Macs can reach. Filed PDFs and PDFs that could not be filed are moved into it.
    /// Empty = they stay with this Mac's watched folder.
    public var sharedFolder = ""

    /// PDFs saved here are faxed to the surgery center they name, and filed in the chart as well.
    public var faxFolder = ""
    public var faxRecipients: [FaxRecipient] = []
    public var faxFrom = "admin@retinaoc.com"
    /// true when the signed-in Google account is a different address that has "Send from" as a
    /// verified "Send mail as" alias in Gmail.
    public var faxFromIsAlias = false
    public var faxSubject = "Surgical Forms"
    /// The text of an email sent straight to a surgery center. Never put patient details here.
    public var emailBody = "Please find the surgical forms attached."
    public var faxDomain = "nextivafax.com"
    public var faxTags = ["surgical forms"]
    /// In test mode faxes go to this number instead of the surgery center. Empty = faxes are only simulated.
    public var faxTestNumber = ""
    public var googlePort = 8766
    /// Make a chart for a referral whose patient is not in DrChrono, when it gives a name, date of birth and sex.
    public var createNewPatients = true
    /// Several PDFs arriving together (or left over when the app starts) are held and filed after hours,
    /// slowly, so a big upload does not use up DrChrono's call allowance during clinic.
    public var holdBatches = true
    /// More files than this waiting at once count as a batch. One or two are filed straight away.
    public var batchOver = 2
    /// Batches are filed from this hour (24-hour clock) until `batchUntil` the next morning.
    public var batchFrom = 18
    public var batchUntil = 6
    /// Seconds to rest between the files of a batch.
    public var batchGap = 45
    /// Email the new patient how to book, when the document gives their email and nobody could be a duplicate.
    public var emailNewPatients = true
    /// Neither names the patient.
    public var newPatientSubject = "Your referral to Retina Orange County"
    public var newPatientBody = "You were referred to us for retina care. To schedule your appointment, please call our office at (949) 732-0201 or visit RetinaOC.com/appointment.\n\nRetina Orange County"
    /// The doctor a new chart belongs to (from the app's shared settings; not saved here).
    public var doctorID: Int?

    public init() {}

    public init(from decoder: Decoder) throws {
        // Every key is optional, so a settings file from an older version still loads.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        watchFolder = try c.decodeIfPresent(String.self, forKey: .watchFolder) ?? ""
        redirectPort = try c.decodeIfPresent(Int.self, forKey: .redirectPort) ?? 8765
        testMode = try c.decodeIfPresent(Bool.self, forKey: .testMode) ?? true
        testPatientID = try c.decodeIfPresent(Int.self, forKey: .testPatientID)
        createTasks = try c.decodeIfPresent(Bool.self, forKey: .createTasks) ?? true
        taskGroupName = try c.decodeIfPresent(String.self, forKey: .taskGroupName) ?? "Front Office"
        manualTaskTitle = try c.decodeIfPresent(String.self, forKey: .manualTaskTitle) ?? "File, Process and Notate"
        generalTags = try c.decodeIfPresent([String].self, forKey: .generalTags) ?? ["scanned"]
        sharedFolder = try c.decodeIfPresent(String.self, forKey: .sharedFolder) ?? ""
        faxFolder = try c.decodeIfPresent(String.self, forKey: .faxFolder) ?? ""
        faxRecipients = try c.decodeIfPresent([FaxRecipient].self, forKey: .faxRecipients) ?? []
        faxFrom = try c.decodeIfPresent(String.self, forKey: .faxFrom) ?? "admin@retinaoc.com"
        faxFromIsAlias = try c.decodeIfPresent(Bool.self, forKey: .faxFromIsAlias) ?? false
        faxSubject = try c.decodeIfPresent(String.self, forKey: .faxSubject) ?? "Surgical Forms"
        emailBody = try c.decodeIfPresent(String.self, forKey: .emailBody) ?? "Please find the surgical forms attached."
        faxDomain = try c.decodeIfPresent(String.self, forKey: .faxDomain) ?? "nextivafax.com"
        faxTags = try c.decodeIfPresent([String].self, forKey: .faxTags) ?? ["surgical forms"]
        faxTestNumber = try c.decodeIfPresent(String.self, forKey: .faxTestNumber) ?? ""
        googlePort = try c.decodeIfPresent(Int.self, forKey: .googlePort) ?? 8766
        createNewPatients = try c.decodeIfPresent(Bool.self, forKey: .createNewPatients) ?? true
        holdBatches = try c.decodeIfPresent(Bool.self, forKey: .holdBatches) ?? true
        batchOver = try c.decodeIfPresent(Int.self, forKey: .batchOver) ?? 2
        batchFrom = try c.decodeIfPresent(Int.self, forKey: .batchFrom) ?? 18
        batchUntil = try c.decodeIfPresent(Int.self, forKey: .batchUntil) ?? 6
        batchGap = try c.decodeIfPresent(Int.self, forKey: .batchGap) ?? 45
        emailNewPatients = try c.decodeIfPresent(Bool.self, forKey: .emailNewPatients) ?? true
        newPatientSubject = try c.decodeIfPresent(String.self, forKey: .newPatientSubject) ?? "Your referral to Retina Orange County"
        newPatientBody = try c.decodeIfPresent(String.self, forKey: .newPatientBody) ?? Config().newPatientBody
        doctorID = try c.decodeIfPresent(Int.self, forKey: .doctorID)
    }

    public var redirectURI: String { "http://localhost:\(redirectPort)/callback" }
    public var googleRedirectURI: String { "http://127.0.0.1:\(googlePort)/callback" }

    public static func load(from url: URL) -> Config {
        guard let d = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(Config.self, from: d) else {
            return Config()
        }
        return c
    }

    public func save(to url: URL) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(self) { try? d.write(to: url, options: .atomic) }
    }
}

/// Something a person has to deal with: a PDF (or one patient's part of it) that could not be filed,
/// one that could not be faxed, or a filed one whose DrChrono task could not be created.
public struct ReviewItem: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var date = Date()
    public var filePath: String
    public var originalName: String
    public var kind: String
    public var reason: String
    public var patientID: Int?
    public var taskID: Int?
    public var resolved = false
    /// Fingerprint of the file, so "Try again" can let it be processed once more.
    public var sha: String?
    /// true when nothing was uploaded for it
    public var unfiled: Bool?
    /// true when it came from the fax folder
    public var fromFax: Bool?
    /// Which patient on the document this is about (0 = the first, or the whole document), when a person
    /// can settle it by choosing the chart. nil for anything else (a failed upload, a fax not sent).
    public var block: Int?
    /// true when the document gives enough (name, date of birth, sex) to make a new chart, if a person says so.
    public var canCreate: Bool?
    /// The patient as printed on the document, to show beside the choice.
    public var who: String?

    public init(filePath: String, originalName: String, kind: String, reason: String, patientID: Int?, taskID: Int?,
                sha: String? = nil, unfiled: Bool = true, fromFax: Bool = false,
                block: Int? = nil, canCreate: Bool = false, who: String? = nil) {
        self.filePath = filePath; self.originalName = originalName; self.kind = kind
        self.reason = reason; self.patientID = patientID; self.taskID = taskID
        self.sha = sha; self.unfiled = unfiled; self.fromFax = fromFax
        self.block = block; self.canCreate = canCreate ? true : nil; self.who = who
    }
}

/// A prior authorization that was read and filed, waiting to be typed into DrChrono's Authorizations section.
public struct AuthItem: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var date = Date()
    public var patientID: Int
    public var patientName: String
    public var auth: PriorAuth
    public var documentID: Int?
    public var filePath: String
    /// The authorization number was already in DrChrono when the letter was filed.
    public var alreadyInDrChrono: Bool
    public var entered = false

    public init(patientID: Int, patientName: String, auth: PriorAuth, documentID: Int?, filePath: String, alreadyInDrChrono: Bool) {
        self.patientID = patientID; self.patientName = patientName; self.auth = auth
        self.documentID = documentID; self.filePath = filePath; self.alreadyInDrChrono = alreadyInDrChrono
    }
}

/// An insurance card that was read and is waiting for a person to confirm it before anything is written.
public struct CardItem: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var date = Date()
    public var filePath: String
    public var originalName: String
    public var sha: String
    public var card: InsuranceCard
    /// The patient the app thinks it is, when it found one.
    public var patientID: Int?
    public var patientName: String
    /// How the patient was matched, or why not.
    public var matchNote: String
    public var done = false

    public init(filePath: String, originalName: String, sha: String, card: InsuranceCard,
                patientID: Int?, patientName: String, matchNote: String) {
        self.filePath = filePath; self.originalName = originalName; self.sha = sha; self.card = card
        self.patientID = patientID; self.patientName = patientName; self.matchNote = matchNote
    }
}

private struct StoreData: Codable {
    var done: [String: String] = [:]
    var reviews: [ReviewItem] = []
    var auths: [AuthItem] = []
    var cards: [CardItem]?
}

/// What this Mac remembers between runs: which steps are finished for which file (so nothing is
/// uploaded twice after an interruption), its Not Filed list and its prior-authorization list.
/// The lists belong to the Mac whose folder picked the PDF up; they are not shared.
public final class LocalStore {
    private let url: URL
    private var data: StoreData
    private let lock = NSLock()

    public init(url: URL) {
        self.url = url
        if let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(StoreData.self, from: d) {
            data = s
        } else {
            data = StoreData()
        }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(data) { try? d.write(to: url, options: .atomic) }
    }

    public func done(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return data.done[key]
    }

    public func markDone(_ key: String, _ value: String) {
        lock.lock(); defer { lock.unlock() }
        data.done[key] = value
        persist()
    }

    public func clear(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        data.done[key] = nil
        persist()
    }

    public var reviews: [ReviewItem] {
        lock.lock(); defer { lock.unlock() }
        return data.reviews
    }

    public var auths: [AuthItem] {
        lock.lock(); defer { lock.unlock() }
        return data.auths
    }

    public func add(_ item: ReviewItem) {
        lock.lock(); defer { lock.unlock() }
        data.reviews.insert(item, at: 0)
        persist()
    }

    public var cards: [CardItem] {
        lock.lock(); defer { lock.unlock() }
        return data.cards ?? []
    }

    public func add(_ item: CardItem) {
        lock.lock(); defer { lock.unlock() }
        data.cards = [item] + (data.cards ?? [])
        persist()
    }

    /// Replaces the stored card that has the same id.
    public func update(_ item: CardItem) {
        lock.lock(); defer { lock.unlock() }
        var all = data.cards ?? []
        if let i = all.firstIndex(where: { $0.id == item.id }) { all[i] = item }
        data.cards = all
        persist()
    }

    public func add(_ item: AuthItem) {
        lock.lock(); defer { lock.unlock() }
        data.auths.insert(item, at: 0)
        persist()
    }

    public func setResolved(_ id: UUID, _ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        if let i = data.reviews.firstIndex(where: { $0.id == id }) { data.reviews[i].resolved = value }
        persist()
    }

    /// Where a file ended up after "Try again" moved it.
    public func setPath(_ id: UUID, _ path: String) {
        lock.lock(); defer { lock.unlock() }
        if let i = data.reviews.firstIndex(where: { $0.id == id }) { data.reviews[i].filePath = path }
        persist()
    }

    public func setEntered(_ id: UUID, _ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        if let i = data.auths.firstIndex(where: { $0.id == id }) { data.auths[i].entered = value }
        persist()
    }
}

public enum AppPaths {
    public static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("DrChronoFrontDeskAssistant/ChartFiler", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    public static var config: URL { support.appendingPathComponent("config.json") }
    public static var store: URL { support.appendingPathComponent("store.json") }
    public static var log: URL { support.appendingPathComponent("activity.log") }

    /// PDFs being worked on. Always on this Mac, never in a shared folder.
    public static var processing: URL {
        let dir = support.appendingPathComponent("Processing", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

// MARK: - Holding big uploads until after hours

/// Decides whether waiting PDFs are filed now or held for the evening.
public struct BatchPolicy: Equatable, Sendable {
    public var enabled: Bool
    public var over: Int
    public var from: Int
    public var until: Int
    public var gap: Int

    public init(_ cfg: Config) {
        enabled = cfg.holdBatches
        over = max(1, cfg.batchOver)
        from = min(max(cfg.batchFrom, 0), 23)
        until = min(max(cfg.batchUntil, 0), 23)
        gap = min(max(cfg.batchGap, 5), 600)
    }

    /// `waiting` files in the ordinary queue plus `fresh` ones that just arrived: are they a batch?
    public func isBatch(waiting: Int, fresh: Int) -> Bool {
        enabled && waiting + fresh > over
    }

    /// Whether held files may be filed at this hour (0-23). The window may run past midnight (18 to 6);
    /// the same hour for both ends means any time.
    public func open(hour: Int) -> Bool {
        if !enabled || from == until { return true }
        return from < until ? (hour >= from && hour < until) : (hour >= from || hour < until)
    }

    /// "6:00 PM" - when held files start.
    public var startText: String {
        let h = from % 12 == 0 ? 12 : from % 12
        return "\(h):00 \(from < 12 ? "AM" : "PM")"
    }
}
