import Foundation

/// Where the app keeps its files: ~/Library/Application Support/DrChronoFrontDeskAssistant
/// (Copay/, Letters/ and ChartFiler/ inside it belong to the three parts).
enum FrontDeskPaths {
    static var library: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    static var support: URL {
        let dir = library.appendingPathComponent("DrChronoFrontDeskAssistant", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func folder(_ name: String) -> URL {
        let dir = support.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var shared: URL { support.appendingPathComponent("shared.json") }
    static var migrated: URL { support.appendingPathComponent("migrated.json") }
}

/// Settings every part of the app uses, entered once.
struct SharedSettings: Codable, Equatable {
    var redirectPort = 8765
    var googlePort = 8766
    /// Empty = every doctor's visits.
    var doctorID = ""
    /// The address faxes are emailed from (Nextiva accepts faxes only from the fax user's own address).
    var faxFrom = "admin@retinaoc.com"
    /// true when the signed-in Google account is a different address that has "Send from" as a
    /// verified "Send mail as" alias in Gmail.
    var faxFromIsAlias = false
    var faxDomain = "nextivafax.com"
    /// In test mode faxes go to this number. Empty = faxes are only simulated.
    var faxTestNumber = ""

    init() {}

    // Read each setting if present, so a file saved by an older version still loads.
    init(from decoder: Decoder) throws {
        let d = SharedSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        redirectPort = try c.decodeIfPresent(Int.self, forKey: .redirectPort) ?? d.redirectPort
        googlePort = try c.decodeIfPresent(Int.self, forKey: .googlePort) ?? d.googlePort
        doctorID = try c.decodeIfPresent(String.self, forKey: .doctorID) ?? d.doctorID
        faxFrom = try c.decodeIfPresent(String.self, forKey: .faxFrom) ?? d.faxFrom
        faxFromIsAlias = try c.decodeIfPresent(Bool.self, forKey: .faxFromIsAlias) ?? d.faxFromIsAlias
        faxDomain = try c.decodeIfPresent(String.self, forKey: .faxDomain) ?? d.faxDomain
        faxTestNumber = try c.decodeIfPresent(String.self, forKey: .faxTestNumber) ?? d.faxTestNumber
    }

    var redirectURI: String { "http://localhost:\(redirectPort)/callback" }
    var googleRedirectURI: String { "http://127.0.0.1:\(googlePort)/callback" }

    static func load(from url: URL = FrontDeskPaths.shared) -> SharedSettings {
        guard let d = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(SharedSettings.self, from: d) else { return SharedSettings() }
        return s
    }

    func save(to url: URL = FrontDeskPaths.shared) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(self) { try? d.write(to: url, options: .atomic) }
    }
}

/// First launch only: brings over what Copay Predictor, Referral Letters and ChartFiler kept on this Mac,
/// so the history behind the estimates, the address book, the record of what was already faxed and the
/// record of what was already filed all carry on. The old apps' files are copied, never changed.
/// Sign-ins are not copied: this app signs in to DrChrono and Google once, on its own.
enum Migration {
    /// The DrChrono API application's details found in Copay Predictor's (or Coding Cleanup's) settings
    /// file, offered to the sign-in screen when this app has none yet.
    private(set) static var borrowedClient: (id: String, secret: String)?

    private static let plan: [(from: String, to: String, files: [String])] = [
        ("CopayPredictor", "Copay", ["config.json", "history.json", "excluded.json"]),
        ("ReferralLetters", "Letters", ["config.json", "recipients.json", "sent.json", "fields.json", "icd_cache.json"]),
        ("ChartFiler", "ChartFiler", ["config.json", "store.json"]),
    ]

    private static func json(_ url: URL) -> [String: Any] {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        return ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]) ?? [:]
    }

    static func runOnce(library: URL = FrontDeskPaths.library) {
        let fm = FileManager.default
        let support = library.appendingPathComponent("DrChronoFrontDeskAssistant", isDirectory: true)
        let marker = support.appendingPathComponent("migrated.json")
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)

        // The client ID and secret typed into the earlier apps. Copay Predictor and Coding Cleanup kept
        // them in a settings file; this app moves them to the Keychain (see Session) and keeps no copy in a file.
        for name in ["CopayPredictor", "CodingCleanup"] {
            let old = json(library.appendingPathComponent("\(name)/config.json"))
            if let id = old["clientID"] as? String, let secret = old["clientSecret"] as? String,
               !id.isEmpty, !secret.isEmpty {
                borrowedClient = (id, secret)
                break
            }
        }
        guard !fm.fileExists(atPath: marker.path) else { return }

        var copied: [String] = []
        for part in plan {
            let source = library.appendingPathComponent(part.from, isDirectory: true)
            let target = support.appendingPathComponent(part.to, isDirectory: true)
            try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            for file in part.files {
                let from = source.appendingPathComponent(file)
                let to = target.appendingPathComponent(file)
                guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { continue }
                if (try? fm.copyItem(at: from, to: to)) != nil {
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
                    copied.append("\(part.to)/\(file)")
                }
            }
        }

        // Copay Predictor's settings file held the client secret. The copy must not.
        let copayConfig = support.appendingPathComponent("Copay/config.json")
        var copay = json(copayConfig)
        if copay["clientSecret"] != nil || copay["clientID"] != nil {
            copay["clientSecret"] = nil
            copay["clientID"] = nil
            copay["redirectURI"] = nil
            if let d = try? JSONSerialization.data(withJSONObject: copay, options: [.sortedKeys]) {
                try? d.write(to: copayConfig, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copayConfig.path)
            }
        }

        // The settings the parts share, taken from whichever earlier app had them.
        let sharedURL = support.appendingPathComponent("shared.json")
        if !fm.fileExists(atPath: sharedURL.path) {
            let letters = json(support.appendingPathComponent("Letters/config.json"))
            let filer = json(support.appendingPathComponent("ChartFiler/config.json"))
            var s = SharedSettings()
            func text(_ key: String) -> String? {
                for source in [letters, filer, copay] {
                    if let v = source[key] as? String, !v.isEmpty { return v }
                }
                return nil
            }
            func number(_ key: String) -> Int? {
                for source in [letters, filer] {
                    if let v = source[key] as? NSNumber { return v.intValue }
                }
                return nil
            }
            s.redirectPort = number("redirectPort") ?? s.redirectPort
            s.googlePort = number("googlePort") ?? s.googlePort
            s.doctorID = text("doctorID") ?? s.doctorID
            s.faxFrom = text("faxFrom") ?? s.faxFrom
            s.faxDomain = text("faxDomain") ?? s.faxDomain
            s.faxTestNumber = text("faxTestNumber") ?? s.faxTestNumber
            s.faxFromIsAlias = ((letters["faxFromIsAlias"] as? Bool) ?? false) || ((filer["faxFromIsAlias"] as? Bool) ?? false)
            s.save(to: sharedURL)
        }

        let record: [String: Any] = ["copied": copied, "at": ISO8601DateFormatter().string(from: Date())]
        if let d = try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: marker, options: .atomic)
        }
    }
}
