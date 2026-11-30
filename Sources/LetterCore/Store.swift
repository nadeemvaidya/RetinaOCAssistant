import Foundation

/// Settings that are not secret. Client secrets and tokens live in the Keychain, never here.
public struct Config: Codable, Equatable, Sendable {
    public var redirectPort = 8765
    public var googlePort = 8766
    /// Empty = every doctor's visits.
    public var doctorID = ""
    /// How many days back the worklist looks for locked notes (today counts as 1).
    public var daysBack = 3
    /// Check DrChrono every five minutes while the app is open.
    public var autoCheck = true

    /// While on, nothing is faxed to a real recipient: letters go to the test fax number, or nowhere when it is empty.
    public var testMode = true
    public var faxTestNumber = ""
    public var faxFrom = "admin@retinaoc.com"
    /// true when the signed-in Google account is a different address that has "Send from" as a
    /// verified "Send mail as" alias in Gmail.
    public var faxFromIsAlias = false
    public var faxDomain = "nextivafax.com"
    /// Never holds a patient's name.
    public var faxSubject = "Letter"

    /// Fill in an empty Referring Doctor section in DrChrono from a contact, when asked. Needs the
    /// "patients:write" permission, so DrChrono must be signed in to again after switching it on.
    public var writeReferringDoctor = false
    /// The state the NPI lookup starts with.
    public var lookupState = "CA"

    public var letter = LetterSettings()
    public var fields = FieldRules()

    public init() {}

    // Read each setting if present, so a config saved by an older version still loads.
    public init(from decoder: Decoder) throws {
        let d = Config()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        redirectPort = try c.decodeIfPresent(Int.self, forKey: .redirectPort) ?? d.redirectPort
        googlePort = try c.decodeIfPresent(Int.self, forKey: .googlePort) ?? d.googlePort
        doctorID = try c.decodeIfPresent(String.self, forKey: .doctorID) ?? d.doctorID
        daysBack = try c.decodeIfPresent(Int.self, forKey: .daysBack) ?? d.daysBack
        autoCheck = try c.decodeIfPresent(Bool.self, forKey: .autoCheck) ?? d.autoCheck
        testMode = try c.decodeIfPresent(Bool.self, forKey: .testMode) ?? d.testMode
        faxTestNumber = try c.decodeIfPresent(String.self, forKey: .faxTestNumber) ?? d.faxTestNumber
        faxFrom = try c.decodeIfPresent(String.self, forKey: .faxFrom) ?? d.faxFrom
        faxFromIsAlias = try c.decodeIfPresent(Bool.self, forKey: .faxFromIsAlias) ?? d.faxFromIsAlias
        faxDomain = try c.decodeIfPresent(String.self, forKey: .faxDomain) ?? d.faxDomain
        faxSubject = try c.decodeIfPresent(String.self, forKey: .faxSubject) ?? d.faxSubject
        writeReferringDoctor = try c.decodeIfPresent(Bool.self, forKey: .writeReferringDoctor) ?? d.writeReferringDoctor
        lookupState = try c.decodeIfPresent(String.self, forKey: .lookupState) ?? d.lookupState
        letter = try c.decodeIfPresent(LetterSettings.self, forKey: .letter) ?? d.letter
        fields = try c.decodeIfPresent(FieldRules.self, forKey: .fields) ?? d.fields
    }

    public var redirectURI: String { "http://localhost:\(redirectPort)/callback" }
    public var googleRedirectURI: String { "http://127.0.0.1:\(googlePort)/callback" }

    public static func load(from url: URL) -> Config {
        guard let d = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(Config.self, from: d) else { return Config() }
        return c
    }

    public func save(to url: URL) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(self) { try? d.write(to: url, options: .atomic) }
    }
}

/// One fax handed to Gmail.
public struct SentFax: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var appointment: Int
    public var patient: Int
    public var recipient: String
    /// The ten digits the letter was meant for.
    public var fax: String
    public var at: Date
    public var gmailID: String
    /// true when it went to the test fax number instead.
    public var test: Bool

    public init(appointment: Int, patient: Int, recipient: String, fax: String, at: Date, gmailID: String, test: Bool) {
        self.appointment = appointment; self.patient = patient; self.recipient = recipient
        self.fax = fax; self.at = at; self.gmailID = gmailID; self.test = test
    }
}

public enum LetterState: String, Sendable {
    case ready = "Ready"
    case sent = "Faxed"
    case skipped = "No letter"
    /// Gmail did not answer for at least one recipient; a person has to look at the Sent folder.
    case check = "Check Sent folder"
}

/// What was faxed and what was set aside. Kept in sent.json: DrChrono IDs, recipients and times; no patient names
/// and nothing from the note.
public final class SentLog: @unchecked Sendable {
    private struct Saved: Codable {
        var sent: [SentFax] = []
        var skipped: [Int] = []
        /// "appointment|fax digits" of sends whose outcome is unknown.
        var unknown: [String] = []
    }

    private let file: URL?
    private var saved = Saved()
    private let lock = NSLock()

    public init(file: URL?) {
        self.file = file
        if let file = file, let d = try? Data(contentsOf: file) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            if let s = try? dec.decode(Saved.self, from: d) { saved = s }
        }
    }

    private func persist() {
        guard let file = file else { return }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let d = try? e.encode(saved) else { return }
        try? d.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func key(_ appointment: Int, _ fax: String) -> String { "\(appointment)|\(FaxNumber.ten(fax) ?? FaxNumber.digits(fax))" }

    public func faxes(appointment: Int) -> [SentFax] {
        lock.lock(); defer { lock.unlock() }
        return saved.sent.filter { $0.appointment == appointment }
    }

    /// A real (not test) fax of this visit's letter already went to this number.
    public func alreadySent(appointment: Int, fax: String) -> Bool {
        let wanted = FaxNumber.ten(fax) ?? FaxNumber.digits(fax)
        return faxes(appointment: appointment).contains { !$0.test && $0.fax == wanted }
    }

    public func outcomeUnknown(appointment: Int, fax: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return saved.unknown.contains(Self.key(appointment, fax))
    }

    public func record(_ fax: SentFax) {
        lock.lock(); defer { lock.unlock() }
        var f = fax
        f.fax = FaxNumber.ten(fax.fax) ?? FaxNumber.digits(fax.fax)
        saved.sent.append(f)
        saved.unknown.removeAll { $0 == Self.key(fax.appointment, fax.fax) }
        persist()
    }

    public func recordUnknown(appointment: Int, fax: String) {
        lock.lock(); defer { lock.unlock() }
        let k = Self.key(appointment, fax)
        if !saved.unknown.contains(k) { saved.unknown.append(k) }
        persist()
    }

    /// After a person looked at the Sent folder: the fax did not go, so it may be sent again.
    public func clearUnknown(appointment: Int) {
        lock.lock(); defer { lock.unlock() }
        saved.unknown.removeAll { $0.hasPrefix("\(appointment)|") }
        persist()
    }

    public func setSkipped(_ appointment: Int, _ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        saved.skipped.removeAll { $0 == appointment }
        if value { saved.skipped.append(appointment) }
        persist()
    }

    public func state(appointment: Int) -> LetterState {
        lock.lock(); defer { lock.unlock() }
        if saved.unknown.contains(where: { $0.hasPrefix("\(appointment)|") }) { return .check }
        if saved.sent.contains(where: { $0.appointment == appointment && !$0.test }) { return .sent }
        if saved.skipped.contains(appointment) { return .skipped }
        return .ready
    }
}

public enum AppPaths {
    public static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("DrChronoFrontDeskAssistant/Letters", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    public static var config: URL { support.appendingPathComponent("config.json") }
    public static var recipients: URL { support.appendingPathComponent("recipients.json") }
    public static var sent: URL { support.appendingPathComponent("sent.json") }
    public static var fields: URL { support.appendingPathComponent("fields.json") }
    public static var icd: URL { support.appendingPathComponent("icd_cache.json") }
}
