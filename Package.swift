// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LocalDictation",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "LocalDictation", targets: ["LocalDictation"]),
        .executable(name: "TranscriptionBenchmark", targets: ["TranscriptionBenchmark"]),
        .executable(name: "CorrectionLearningBenchmark", targets: ["CorrectionLearningBenchmark"]),
        .executable(name: "VocabularyBoostingBenchmark", targets: ["VocabularyBoostingBenchmark"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.10.1"),
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            revision: "5be40c5efd544dfa8dcc6feea22c8068e5a10763", traits: []),
    ],
    targets: [
        .target(
            name: "DictationEngine",
            dependencies: ["DictationCore", .product(name: "FluidAudio", package: "FluidAudio")]),
        .executableTarget(
            name: "TranscriptionBenchmark",
            dependencies: ["DictationEngine"]),
        // Platform-independent decision logic: hotkey state machine, injection chain, clipboard restoration.
        .target(name: "DictationCore"),
        .target(name: "MoonRendering", dependencies: ["DictationCore"], resources: [.copy("Resources")]),
        // Deterministic transcript post-processing: corrections, spoken punctuation, profiles.
        .target(name: "TextProcessing"),
        // Replays recognizer output and human references through correction learning and counts fixes and harm.
        .executableTarget(name: "CorrectionLearningBenchmark", dependencies: ["TextProcessing"]),
        // Runs a term-annotated speech set through dictation with names on screen and writes one JSON line per clip.
        .executableTarget(name: "VocabularyBoostingBenchmark", dependencies: ["DictationEngine", "DictationCore", "TextProcessing"]),
        // Opt-in transcript history in SQLite.
        .target(name: "TranscriptHistory", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(
            name: "LocalDictation",
            dependencies: ["DictationEngine", "DictationCore", "TextProcessing", "TranscriptHistory", "MoonRendering",
                           .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "LocalDictationTests", dependencies: ["LocalDictation"]),
        .testTarget(name: "MoonRenderingTests", dependencies: ["MoonRendering", "DictationCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "DictationCoreTests", dependencies: ["DictationCore"]),
        .testTarget(name: "DictationEngineTests", dependencies: ["DictationEngine", "DictationCore"]),
        .testTarget(name: "TextProcessingTests", dependencies: ["TextProcessing"]),
        .testTarget(name: "TranscriptHistoryTests", dependencies: ["TranscriptHistory"]),
    ],
    swiftLanguageModes: [.v6]
)
