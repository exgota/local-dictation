import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
import Darwin
import TextProcessing

/// What one dictation may harvest, captured on the main thread when the recording starts.
struct ContextVocabularyRequest: @unchecked Sendable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    /// The element focused when the recording started. An `AXUIElement` may be used from any thread.
    let focusedElement: AXUIElement?
    /// Tier 1 may run: the target passes every protection text repair observes.
    let harvestsScreen: Bool
    /// Tier 2 may run: Tier 1 may, and the target is a code editor or a terminal.
    let harvestsDeveloper: Bool
    /// Tier 3, learned terms first, then manual vocabulary.
    let personalTerms: [String]
    /// Terms the user undid wherever the booster put them.
    let excludedTerms: Set<String>
}

/// Gathers the ranked boosting terms for one dictation, at most 25.
///
/// Tier 1 reads the focused window's title and up to 1,000 characters of the focused field around the insertion
/// point. Tier 2 resolves the developer repository the window belongs to, in this process only: the window's
/// `AXDocument` and title, and the working directories of the application's descendant processes read with `sysctl`
/// and `proc_pidinfo`. It starts no process, sends no Apple event and reads no other application's files; it reads
/// only `.git/HEAD` and file names inside the resolved repository, never in a folder macOS guards with a privacy
/// prompt. Tier 3 is the user's own vocabulary.
///
/// Every Accessibility element answers within 50 ms or is skipped, and the whole harvest stops adding work after
/// `harvestBudget`. The terms live only in memory for the one dictation: they are never logged, written to disk, or
/// added to a repair request.
enum ContextVocabularyHarvester {
    static let messagingTimeout: Float = 0.05
    static let harvestBudget: TimeInterval = 0.4
    static let maximumDescendantProcesses = 64
    static let maximumRecentFiles = 12

    /// The request for a dictation into `target`. Without a target, or where the target fails a protection, only the
    /// user's own vocabulary is offered.
    @MainActor static func request(
        for target: InsertionTarget?, configuration: DictationConfiguration, learned: LearnedCorrections,
        manualTerms: [String]
    ) -> ContextVocabularyRequest {
        let personal = learned.boostingTerms(preferringApplication: target?.bundleIdentifier) + manualTerms
        let excluded = Set(learned.blockedBoosts.filter { $0.original.isEmpty }.map(\.term))
        guard let target, target.setupTextTarget == nil, !target.wasSecure, !IsSecureEventInputEnabled(),
              TranscriptRepairPermission.context(for: target, configuration: configuration).permitsRepair else {
            return ContextVocabularyRequest(
                processIdentifier: target?.processIdentifier ?? 0, bundleIdentifier: target?.bundleIdentifier, focusedElement: nil,
                harvestsScreen: false, harvestsDeveloper: false, personalTerms: personal, excludedTerms: excluded)
        }
        let profile = configuration.profiles.profile(forBundleIdentifier: target.bundleIdentifier)
        return ContextVocabularyRequest(
            processIdentifier: target.processIdentifier, bundleIdentifier: target.bundleIdentifier,
            focusedElement: target.focusedElement, harvestsScreen: true,
            harvestsDeveloper: profile == .code || profile == .terminal, personalTerms: personal, excludedTerms: excluded)
    }

    /// A provider for `StreamingTranscription`. The harvest runs on a global queue, never on the main thread or the
    /// concurrency pool, because Accessibility calls block until the application answers.
    static func provider(for request: ContextVocabularyRequest) -> @Sendable () async -> [String] {
        {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: harvest(request)) }
            }
        }
    }

    static func harvest(_ request: ContextVocabularyRequest) -> [String] {
        let deadline = monotonicSeconds() + harvestBudget
        let isOrdinaryWord = WordLexicon.system.isOrdinaryWord
        var candidates = ContextVocabularyRanker.Candidates(personal: request.personalTerms)
        var developerState = "off"
        if request.harvestsScreen, request.processIdentifier > 0, !IsSecureEventInputEnabled() {
            let window = WindowReading(request, deadline: deadline)
            if !window.isSecure {
                candidates.screen = ContextVocabularyExtractor.screenTerms(in: window.texts, isOrdinaryWord: isOrdinaryWord)
                if request.harvestsDeveloper, monotonicSeconds() < deadline {
                    let developer = DeveloperContext.read(
                        processIdentifier: request.processIdentifier, documentPaths: window.documentPaths,
                        titles: window.titles, deadline: deadline)
                    developerState = developer.state
                    candidates.developer = ContextVocabularyExtractor.developerTerms(
                        repositoryName: developer.repositoryName, branch: developer.branch, fileNames: developer.recentFileNames,
                        isOrdinaryWord: isOrdinaryWord)
                }
            }
        }
        let ranked = ContextVocabularyRanker.rank(candidates, excludedTerms: request.excludedTerms)
        // Counts only. The terms themselves never reach the log.
        dictationLog.notice("context vocabulary: \(ranked.count) terms from \(candidates.screen.count) screen, \(candidates.developer.count) developer (\(developerState)), \(candidates.personal.count) personal")
        return ranked
    }
}

/// Tier 1: the focused window's title and document, and the text around the focused field's insertion point.
private struct WindowReading {
    var titles: [String] = []
    var documentPaths: [String] = []
    var texts: [String] = []
    var isSecure = false

    init(_ request: ContextVocabularyRequest, deadline: TimeInterval) {
        let application = AXUIElementCreateApplication(request.processIdentifier)
        AXUIElementSetMessagingTimeout(application, ContextVocabularyHarvester.messagingTimeout)
        if let window = Accessibility.element(application, kAXFocusedWindowAttribute) {
            AXUIElementSetMessagingTimeout(window, ContextVocabularyHarvester.messagingTimeout)
            if let title = Accessibility.string(window, kAXTitleAttribute), !title.isEmpty { titles.append(title) }
            if let document = Accessibility.string(window, kAXDocumentAttribute), let url = URL(string: document), url.isFileURL {
                documentPaths.append(url.path)
            }
        }
        guard monotonicSeconds() < deadline,
              let element = request.focusedElement ?? Accessibility.element(application, kAXFocusedUIElementAttribute) else {
            texts = titles
            return
        }
        AXUIElementSetMessagingTimeout(element, ContextVocabularyHarvester.messagingTimeout)
        guard Accessibility.string(element, kAXSubroleAttribute) != kAXSecureTextFieldSubrole else {
            isSecure = true
            return
        }
        if let title = Accessibility.string(element, kAXTitleAttribute), !title.isEmpty { titles.append(title) }
        texts = titles
        guard monotonicSeconds() < deadline else { return }
        if let text = Self.textAroundInsertionPoint(of: element, readsTail: ContextTextWindow.readsTail(bundleIdentifier: request.bundleIdentifier)) {
            texts.append(text)
        }
    }

    /// Reads only the window of text the screen tier uses. Where the field cannot return a range of its text, its
    /// value is read whole and sliced, up to 200,000 characters.
    private static func textAroundInsertionPoint(of element: AXUIElement, readsTail: Bool) -> String? {
        let selection = Accessibility.selectedRange(element).flatMap { range -> Range<Int>? in
            range.location >= 0 && range.length >= 0 ? range.location..<(range.location + range.length) : nil
        }
        if let characterCount = Accessibility.integer(element, kAXNumberOfCharactersAttribute) {
            guard let window = ContextTextWindow.range(characterCount: characterCount, selection: selection, readsTail: readsTail)
            else { return nil }
            if let text = Accessibility.string(element, forRange: CFRange(location: window.lowerBound, length: window.count)) {
                return text
            }
        }
        guard let value = Accessibility.string(element, kAXValueAttribute), value.utf16.count <= 200_000,
              let window = ContextTextWindow.range(characterCount: value.utf16.count, selection: selection, readsTail: readsTail)
        else { return nil }
        let utf16 = value.utf16
        let start = utf16.index(utf16.startIndex, offsetBy: window.lowerBound)
        let end = utf16.index(utf16.startIndex, offsetBy: window.upperBound)
        return String(utf16[start..<end]) ?? String(decoding: Array(utf16[start..<end]), as: UTF16.self)
    }
}

/// Tier 2: the repository the window belongs to, and what its `.git/HEAD` and recently changed file names say.
private struct DeveloperContext {
    var state: String
    var repositoryName: String?
    var branch: String?
    var recentFileNames: [String] = []

    private static let skippedDirectories: Set<String> = [
        "node_modules", ".build", "build", "DerivedData", "Pods", "dist", "vendor", "target", "out", "coverage",
    ]

    static func read(processIdentifier: pid_t, documentPaths: [String], titles: [String], deadline: TimeInterval) -> DeveloperContext {
        let home = NSHomeDirectory()
        let resolver = DeveloperContextResolver(homeDirectory: home) { directory in
            FileManager.default.fileExists(atPath: directory + "/.git")
        }
        let directories = ProcessTable.workingDirectories(
            ofDescendantsOf: processIdentifier, limit: ContextVocabularyHarvester.maximumDescendantProcesses)
        switch resolver.resolve(documentPaths: documentPaths, titles: titles, processDirectories: directories) {
        case .ambiguous: return DeveloperContext(state: "ambiguous")
        case .unresolved: return DeveloperContext(state: "unresolved")
        case .resolved(let root):
            var context = DeveloperContext(state: "resolved", repositoryName: (root as NSString).lastPathComponent)
            context.branch = branch(repositoryRoot: root, homeDirectory: home)
            if monotonicSeconds() < deadline { context.recentFileNames = recentFileNames(in: root, deadline: deadline) }
            return context
        }
    }

    private static func branch(repositoryRoot root: String, homeDirectory: String) -> String? {
        let dotGit = root + "/.git"
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDirectory) else { return nil }
        var gitDirectory = dotGit
        if !isDirectory.boolValue {
            guard let contents = try? String(contentsOfFile: dotGit, encoding: .utf8),
                  let resolved = DeveloperContextResolver.gitDirectory(fromWorktreeFile: contents, repositoryRoot: root) else { return nil }
            gitDirectory = resolved
        }
        guard !DeveloperContextResolver.isProtectedLocation(gitDirectory, homeDirectory: homeDirectory),
              let head = try? String(contentsOfFile: gitDirectory + "/HEAD", encoding: .utf8) else { return nil }
        return DeveloperContextResolver.branchName(fromHead: head)
    }

    /// The names of the most recently modified files, at most four levels deep and 3,000 entries in, skipping hidden
    /// files and build output.
    private static func recentFileNames(in root: String, deadline: TimeInterval) -> [String] {
        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [(name: String, modified: Date)] = []
        var visited = 0
        while let url = enumerator.nextObject() as? URL {
            visited += 1
            if visited > 3_000 || (visited % 100 == 0 && monotonicSeconds() >= deadline) { break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isDirectory == true {
                if skippedDirectories.contains(url.lastPathComponent) || enumerator.level >= 4 { enumerator.skipDescendants() }
                continue
            }
            if let modified = values.contentModificationDate { files.append((url.lastPathComponent, modified)) }
        }
        return files.sorted { $0.modified > $1.modified }.prefix(ContextVocabularyHarvester.maximumRecentFiles).map(\.name)
    }
}

/// Reads this user's process table in process, with `sysctl` and `proc_pidinfo`.
enum ProcessTable {
    /// The working directories of the processes descended from `processIdentifier`, nearest first, at most `limit`.
    static func workingDirectories(ofDescendantsOf processIdentifier: pid_t, limit: Int) -> [String] {
        let children = childrenByParent()
        var queue = children[processIdentifier] ?? []
        var directories: [String] = []
        var index = 0
        while index < queue.count, index < limit {
            let child = queue[index]
            index += 1
            if let directory = workingDirectory(of: child) { directories.append(directory) }
            queue.append(contentsOf: children[child] ?? [])
        }
        return directories
    }

    private static func childrenByParent() -> [pid_t: [pid_t]] {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        var size = 0
        guard sysctl(&name, UInt32(name.count), nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 16)
        size = processes.count * stride
        guard sysctl(&name, UInt32(name.count), &processes, &size, nil, 0) == 0 else { return [:] }
        var children: [pid_t: [pid_t]] = [:]
        for process in processes.prefix(size / stride) {
            children[process.kp_eproc.e_ppid, default: []].append(process.kp_proc.p_pid)
        }
        return children
    }

    private static func workingDirectory(of processIdentifier: pid_t) -> String? {
        var information = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(processIdentifier, PROC_PIDVNODEPATHINFO, 0, &information, size) == size else { return nil }
        let path = withUnsafeBytes(of: &information.pvi_cdir.vip_path) { buffer in
            String(cString: buffer.bindMemory(to: CChar.self).baseAddress!)
        }
        return path.isEmpty ? nil : path
    }
}
