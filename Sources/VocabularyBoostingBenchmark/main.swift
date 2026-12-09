import AVFoundation
import DictationCore
import DictationEngine
import Foundation
import TextProcessing

// Runs a term-annotated speech set through dictation with names on screen: `StreamingTranscription` with
// `VocabularyBooster`, after the filter the app applies to names read from the screen. The supplied names stand in for
// the screen, so the rules that read names out of window text are not exercised.
//
// Arguments:
//   1. the model folder that holds the pinned speech model revision and silero-vad
//   2. the parakeet-ctc-110m vocabulary model folder
//   3. a manifest of JSON lines with "clip_id", "reference", "target_terms" and "distractor_terms"
//   4. a folder of <clip_id>.wav files, 16 kHz mono
//   5. an output folder outside the repository, which receives <condition>.jsonl for each condition
//
// A condition's names are its clip's targets, unless withheld, then its distractors in manifest order, up to the cap.
// Score the output with Tools/score_vocabulary_boosting.py.

struct Clip: Decodable {
    let identifier: String
    let targetTerms: [String]
    let distractorTerms: [String]

    enum CodingKeys: String, CodingKey {
        case identifier = "clip_id"
        case targetTerms = "target_terms"
        case distractorTerms = "distractor_terms"
    }
}

struct Condition {
    let name: String
    /// Nil for dictation without boosting.
    let maximumTerms: Int?
    var suppliesTargets = false
    var filtersOrdinaryCompounds = true
}

let cap = ContextVocabularyExtractor.defaultMaxTerms
let conditions = [
    Condition(name: "raw", maximumTerms: nil),
    Condition(name: "targets_supplied", maximumTerms: cap, suppliesTargets: true),
    Condition(name: "targets_supplied_unfiltered", maximumTerms: cap, suppliesTargets: true, filtersOrdinaryCompounds: false),
    Condition(name: "targets_withheld", maximumTerms: cap),
    Condition(name: "targets_withheld_40", maximumTerms: 40),
    Condition(name: "targets_withheld_40_unfiltered", maximumTerms: 40, filtersOrdinaryCompounds: false),
]

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 5 else {
    FileHandle.standardError.write(Data("""
        usage: VocabularyBoostingBenchmark <model folder> <vocabulary model folder> <manifest.jsonl> <audio folder> <output folder>

        """.utf8))
    exit(2)
}
let store = ModelStore(rootDirectory: URL(fileURLWithPath: arguments[0], isDirectory: true))
let vocabularyModel = URL(fileURLWithPath: arguments[1], isDirectory: true)
let clips = try String(contentsOfFile: arguments[2], encoding: .utf8).split(separator: "\n")
    .map { try JSONDecoder().decode(Clip.self, from: Data($0.utf8)) }
let audioDirectory = URL(fileURLWithPath: arguments[3], isDirectory: true)
let outputDirectory = URL(fileURLWithPath: arguments[4], isDirectory: true)

try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
var outputs: [String: FileHandle] = [:]
for condition in conditions {
    let url = outputDirectory.appendingPathComponent(condition.name + ".jsonl")
    try Data().write(to: url)
    outputs[condition.name] = try FileHandle(forWritingTo: url)
}

let transcriber = SpeechTranscriber(compiledDirectory: store.revisionDirectory, vocabularyURL: store.vocabularyURL,
                                    computeTarget: .neuralEngine)
try await transcriber.load()
let detector = try VoiceActivityDetector(compiledModelURL: store.voiceActivityModelURL)
var boosters: [Int: VocabularyBooster] = [:]
for maximumTerms in Set(conditions.compactMap(\.maximumTerms)) {
    boosters[maximumTerms] = try await VocabularyBooster.loadLocal(from: vocabularyModel, configuration: .init(maxTerms: maximumTerms))
}
try await transcriber.warmUpIfIdle()

func samples(of clip: Clip) throws -> [Float] {
    let file = try AVAudioFile(forReading: audioDirectory.appendingPathComponent(clip.identifier + ".wav"))
    guard file.processingFormat.sampleRate == Double(SpeechAudioFormat.sampleRate), file.processingFormat.channelCount == 1,
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

for (index, clip) in clips.enumerated() {
    let audio = try samples(of: clip)
    for condition in conditions {
        var targets: [String] = []
        var distractors: [String] = []
        var boosted: [String] = []
        if let maximumTerms = condition.maximumTerms {
            if condition.suppliesTargets { targets = Array(clip.targetTerms.prefix(maximumTerms)) }
            distractors = Array(clip.distractorTerms.prefix(maximumTerms - targets.count))
            var candidates = ContextVocabularyRanker.Candidates(screen: targets + distractors)
            if condition.filtersOrdinaryCompounds {
                candidates = await ContextVocabularyRanker.removingOrdinaryCompounds(
                    from: candidates, isOrdinaryWord: { WordLexicon.system.isOrdinaryWord($0) },
                    unrecognizedWords: {
                        await WordLexicon.unrecognizedScreenWords($0, before: ProcessInfo.processInfo.systemUptime + 10)
                    })
            }
            boosted = ContextVocabularyRanker.rank(candidates, budget: .init(total: maximumTerms))
        }

        let started = ProcessInfo.processInfo.systemUptime
        let session = StreamingTranscription(
            transcriber: transcriber, voiceActivity: detector,
            vocabularyBooster: condition.maximumTerms.flatMap { boosters[$0] }, vocabularyTerms: boosted)
        session.append(audio)
        let result = try await session.finish()
        let seconds = ProcessInfo.processInfo.systemUptime - started

        let kept = Set(boosted.map { $0.lowercased() })
        let record: [String: Any] = [
            "clip_id": clip.identifier,
            "context_targets": targets,
            "context_distractors": distractors,
            "dropped_terms": (targets + distractors).filter { !kept.contains($0.lowercased()) },
            "transcript": result.text,
            "replacements": result.boostedReplacements.map { ["original": $0.original, "replacement": $0.term] },
            "processing_seconds": seconds,
        ]
        var line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        line.append(UInt8(ascii: "\n"))
        try outputs[condition.name]?.write(contentsOf: line)
    }
    if (index + 1).isMultiple(of: 50) || index + 1 == clips.count { print("\(index + 1) of \(clips.count) clips") }
}
