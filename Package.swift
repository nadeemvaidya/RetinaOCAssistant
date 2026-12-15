// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DrChronoFrontDeskAssistant",
    platforms: [.macOS(.v13)],
    targets: [
        // The one DrChrono sign-in (token manager, Keychain) and the Gmail sender, shared by every part.
        .target(name: "DrChronoKit", path: "Sources/DrChronoKit"),
        // Copay Predictor: the estimating rules and the history file reader. No UI, no network.
        .target(name: "CopayCore", path: "Sources/CopayCore"),
        // Referral Letters: DrChrono reads, letter wording, recipients, fax address. No UI.
        .target(name: "LetterCore", dependencies: ["DrChronoKit"], path: "Sources/LetterCore"),
        // ChartFiler: parsing, matching rules and its DrChrono calls. No UI, no PDFKit.
        .target(name: "ChartFilerCore", dependencies: ["DrChronoKit"], path: "Sources/ChartFilerCore"),
        // The Mac app (SwiftUI, PDFKit, Vision).
        .executableTarget(name: "DrChronoFrontDeskAssistant",
                          dependencies: ["DrChronoKit", "CopayCore", "LetterCore", "ChartFilerCore"],
                          path: "Sources/DrChronoFrontDeskAssistant"),
        // `swift run LetterSelfTest` / `swift run FilerSelfTest`: the rules, with made-up data. No network.
        .executableTarget(name: "LetterSelfTest", dependencies: ["LetterCore"], path: "Sources/LetterSelfTest"),
        .executableTarget(name: "FilerSelfTest", dependencies: ["ChartFilerCore", "DrChronoKit"], path: "Sources/FilerSelfTest"),
        .testTarget(name: "CopayCoreTests", dependencies: ["CopayCore"], path: "Tests/CopayCoreTests"),
    ]
)
