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
    #if MOON_DIAGNOSTICS
    var observeWindowReading: (@Sendable (String) -> Void)?
    #endif
}

/// Gathers the ranked boosting terms for one dictation, at most 25.
///
/// Tier 1 reads the focused window's title and up to 1,000 characters of the focused field around the insertion
/// point, plus a bounded sample of visible static text in supported apps. Tier 2 resolves the developer repository the window belongs to, in this process only: the window's
/// `AXDocument` and title, and the working directories of the application's descendant processes read with `sysctl`
/// and `proc_pidinfo`. It starts no process, sends no Apple event and reads no other application's files; it reads
/// only `.git/HEAD` and file names inside the resolved repository, never in a folder macOS guards with a privacy
/// prompt. Tier 3 is the user's own vocabulary.
///
/// Tiers 1 and 2 never offer a compound of ordinary words, such as a file named `StatusMenu`, unless the user's own
/// vocabulary holds it.
///
/// Every Accessibility element answers within 50 ms or is skipped, and the whole harvest stops adding work after
/// `harvestBudget`. The terms live only in memory for the one dictation: they are never logged, written to disk, or
/// added to a repair request.
enum ContextVocabularyHarvester {
    static let messagingTimeout: Float = 0.05
    static let harvestBudget: TimeInterval = 0.4
    static let maximumDescendantProcesses = 64
    static let maximumRecentFiles = 12

    /// Electron debounces manual accessibility for two seconds. Request the tree when the
    /// application becomes active. No window, field or text is read until dictation starts.
    @MainActor static func prepareAccessibility(processIdentifier: pid_t, bundleIdentifier: String?,
                                                configuration: DictationConfiguration) {
        guard configuration.vocabularyBoostingEnabled, !configuration.modelProcessingRestricted,
              WindowStaticText.requiresTreeEnablement(bundleIdentifier), !IsSecureEventInputEnabled(),
              TranscriptRepairContext(bundleIdentifier: bundleIdentifier,
                                      profile: configuration.profiles.profile(forBundleIdentifier: bundleIdentifier),
                                      wasSecure: false, secureInput: false,
                                      excludedApplications: configuration.textRepair.excludedApplications).permitsRepair else { return }
        DispatchQueue.global(qos: .utility).async {
            guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier else { return }
            let application = AXUIElementCreateApplication(processIdentifier)
            guard AXUIElementSetMessagingTimeout(application, messagingTimeout) == .success else { return }
            Accessibility.enableTree(of: application, processIdentifier: processIdentifier)
        }
    }

    /// The request for a dictation into `target`. Without a target, or where the target fails a protection, no
    /// vocabulary is offered.
    @MainActor static func request(
        for target: InsertionTarget?, configuration: DictationConfiguration, learned: LearnedCorrections,
        manualTerms: [String], secureInput: Bool = IsSecureEventInputEnabled()
    ) -> ContextVocabularyRequest {
        let excluded = Set(learned.blockedBoosts.filter { $0.original.isEmpty }.map(\.term))
        guard configuration.vocabularyBoostingEnabled, let target, target.setupTextTarget == nil, !target.wasSecure, !secureInput,
              TranscriptRepairPermission.context(for: target, configuration: configuration).permitsRepair else {
            return ContextVocabularyRequest(
                processIdentifier: target?.processIdentifier ?? 0, bundleIdentifier: target?.bundleIdentifier, focusedElement: nil,
                harvestsScreen: false, harvestsDeveloper: false, personalTerms: [], excludedTerms: excluded)
        }
        let personal = learned.boostingTerms(preferringApplication: target.bundleIdentifier) + manualTerms
        let profile = configuration.profiles.profile(forBundleIdentifier: target.bundleIdentifier)
        return ContextVocabularyRequest(
            processIdentifier: target.processIdentifier, bundleIdentifier: target.bundleIdentifier,
            focusedElement: target.focusedElement, harvestsScreen: true,
            harvestsDeveloper: profile == .code || profile == .terminal, personalTerms: personal, excludedTerms: excluded)
    }

    /// Blocking AX and file reads run on a global queue. Only the short spell-check pass requires AppKit’s main thread.
    static func provider(for request: ContextVocabularyRequest) -> @Sendable () async -> [String] {
        {
            // Use the existing local deadline race so even an unresponsive AX or spelling service cannot delay dictation.
            (try? await TranscriptRepairCoordinator.withDeadline(.seconds(harvestBudget)) { await harvest(request) }) ?? []
        }
    }

    static func harvest(_ request: ContextVocabularyRequest) async -> [String] {
        guard request.harvestsScreen, request.processIdentifier > 0, !IsSecureEventInputEnabled() else { return [] }
        let deadline = monotonicSeconds() + harvestBudget
        let reading: (ContextVocabularyRanker.Candidates, [String])? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let window = WindowReading(request, deadline: deadline) else {
                    continuation.resume(returning: nil)
                    return
                }
                let ordinary = WordLexicon.system.isOrdinaryWord
                var candidates = ContextVocabularyRanker.Candidates(personal: request.personalTerms)
                let screen = ContextVocabularyExtractor.screenCandidates(
                    in: window.texts, isOrdinaryWord: ordinary, userTerms: request.personalTerms)
                candidates.screen = screen.map(\.term)
                let checkSpelling = screen.filter(\.needsSpellCheck).map(\.term)
                if request.harvestsDeveloper, monotonicSeconds() < deadline {
                    let developer = DeveloperContext.read(processIdentifier: request.processIdentifier, documentPaths: window.documentPaths,
                                                          titles: window.titles, deadline: deadline)
                    candidates.developer = ContextVocabularyExtractor.developerTerms(
                        repositoryName: developer.repositoryName, branch: developer.branch, fileNames: developer.recentFileNames,
                        isOrdinaryWord: ordinary, userTerms: request.personalTerms)
                }
                continuation.resume(returning: (candidates, checkSpelling))
            }
        }
        guard let (sample, checkSpelling) = reading, !Task.isCancelled, !IsSecureEventInputEnabled() else { return [] }
        var candidates = sample
        if !checkSpelling.isEmpty {
            let words = checkSpelling.map { $0.lowercased() }
            let unknown = await WordLexicon.unrecognizedScreenWords(words, before: deadline)
            candidates.screen.removeAll { checkSpelling.contains($0) && !unknown.contains($0.lowercased()) }
        }
        candidates = await ContextVocabularyRanker.removingOrdinaryCompounds(
            from: candidates, isOrdinaryWord: { WordLexicon.system.isOrdinaryWord($0) },
            unrecognizedWords: { await WordLexicon.unrecognizedScreenWords($0, before: deadline) })
        guard !IsSecureEventInputEnabled() else { return [] }
        return ContextVocabularyRanker.rank(candidates, excludedTerms: request.excludedTerms)
    }
}

/// Reads only from the window that owns the current input. An unreadable or changed focus fails closed.
private struct WindowReading {
    var titles: [String] = []
    var documentPaths: [String] = []
    var texts: [String] = []

    init?(_ request: ContextVocabularyRequest, deadline: TimeInterval) {
        #if MOON_DIAGNOSTICS
        var details = "Focus or editor validation failed before reading."
        defer { request.observeWindowReading?(details) }
        #endif
        let application = AXUIElementCreateApplication(request.processIdentifier)
        func mayRead() -> Bool {
            monotonicSeconds() < deadline && !IsSecureEventInputEnabled()
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == request.processIdentifier
        }
        guard mayRead(), AXUIElementSetMessagingTimeout(application, ContextVocabularyHarvester.messagingTimeout) == .success else { return nil }
        if WindowStaticText.requiresTreeEnablement(request.bundleIdentifier) {
            Accessibility.enableTree(of: application, processIdentifier: request.processIdentifier)
        }
        guard mayRead(), let element = Accessibility.element(application, kAXFocusedUIElementAttribute),
              request.focusedElement.map({ CFEqual($0, element) }) ?? true,
              AXUIElementSetMessagingTimeout(element, ContextVocabularyHarvester.messagingTimeout) == .success,
              Accessibility.isUnprotectedEditor(element), mayRead(),
              let window = Accessibility.element(application, kAXFocusedWindowAttribute),
              AXUIElementSetMessagingTimeout(window, ContextVocabularyHarvester.messagingTimeout) == .success else { return nil }
        if let title = Accessibility.string(window, kAXTitleAttribute), !title.isEmpty { titles.append(String(title.prefix(512))) }
        if mayRead(), let document = Accessibility.string(window, kAXDocumentAttribute), let url = URL(string: document), url.isFileURL {
            documentPaths.append(url.path)
        }
        texts = titles
        if mayRead(), let text = Self.textAroundInsertionPoint(of: element, readsTail: ContextTextWindow.readsTail(bundleIdentifier: request.bundleIdentifier)) {
            texts.append(text)
        }
        #if MOON_DIAGNOSTICS
        details = "Focused-field samples \(texts.count - titles.count)."
        #endif
        // Leave time to confirm focus and rank the sample even if the application has a very large AX tree.
        if mayRead(), WindowStaticText.supports(request.bundleIdentifier) {
            let sample = WindowStaticText.read(window: window, focusedElement: element,
                                               allowsScrollAreaRoot: !WindowStaticText.requiresTreeEnablement(request.bundleIdentifier),
                                               deadline: deadline - 0.1)
            texts += sample.texts
            #if MOON_DIAGNOSTICS
            details = "Root \(sample.rootRole), visited \(sample.visited), static labels \(sample.texts.count)."
            #endif
        }
        guard mayRead(), let currentWindow = Accessibility.element(application, kAXFocusedWindowAttribute), CFEqual(window, currentWindow),
              mayRead(), let current = Accessibility.element(application, kAXFocusedUIElementAttribute), CFEqual(element, current),
              mayRead(), Accessibility.isUnprotectedEditor(current), mayRead() else {
            #if MOON_DIAGNOSTICS
            details += " Final focus, editor or deadline check failed."
            #endif
            return nil
        }
    }

    /// Reads only the window of text the screen tier uses. Where the field cannot return a range of its text, its
    /// value is read whole and sliced, up to 200,000 characters.
    private static func textAroundInsertionPoint(of element: AXUIElement, readsTail: Bool) -> String? {
        let selection = Accessibility.selectedRange(element).flatMap { range -> Range<Int>? in
            guard range.location >= 0, range.length >= 0, range.length <= Int.max - range.location else { return nil }
            return range.location..<(range.location + range.length)
        }
        if let characterCount = Accessibility.integer(element, kAXNumberOfCharactersAttribute) {
            guard let window = ContextTextWindow.range(characterCount: characterCount, selection: selection, readsTail: readsTail)
            else { return nil }
            let length = min(window.count, ContextTextWindow.charactersBefore + ContextTextWindow.charactersAfter)
            if let text = Accessibility.string(element, forRange: CFRange(location: window.lowerBound, length: length)) {
                return text
            }
        }
        guard let value = Accessibility.string(element, kAXValueAttribute), value.utf16.count <= 200_000,
              let window = ContextTextWindow.range(characterCount: value.utf16.count, selection: selection, readsTail: readsTail)
        else { return nil }
        let utf16 = value.utf16
        let start = utf16.index(utf16.startIndex, offsetBy: window.lowerBound)
        let end = utf16.index(utf16.startIndex, offsetBy: min(window.upperBound, window.lowerBound + ContextTextWindow.charactersBefore + ContextTextWindow.charactersAfter))
        return String(utf16[start..<end]) ?? String(decoding: Array(utf16[start..<end]), as: UTF16.self)
    }
}

/// Tier 2: the repository the window belongs to, and what its `.git/HEAD` and recently changed file names say.
struct DeveloperContext {
    var repositoryName: String?
    var branch: String?
    var recentFileNames: [String] = []

    private static let skippedDirectories: Set<String> = [
        "node_modules", ".build", "build", "DerivedData", "Pods", "dist", "vendor", "target", "out", "coverage",
    ]

    static func read(processIdentifier: pid_t, documentPaths: [String], titles: [String], deadline: TimeInterval) -> DeveloperContext {
        let home = NSHomeDirectory()
        let resolver = DeveloperContextResolver(homeDirectory: home) { directory in
            guard monotonicSeconds() < deadline,
                  let kind = fileType(at: directory + "/.git", homeDirectory: home) else { return false }
            return kind == S_IFREG || kind == S_IFDIR
        }
        let directories = ProcessTable.workingDirectories(
            ofDescendantsOf: processIdentifier, limit: ContextVocabularyHarvester.maximumDescendantProcesses)
        let resolution = resolver.resolve(documentPaths: documentPaths, titles: titles, processDirectories: directories)
        guard monotonicSeconds() < deadline else { return DeveloperContext() }
        switch resolution {
        case .ambiguous, .unresolved: return DeveloperContext()
        case .resolved(let root):
            var context = DeveloperContext(repositoryName: (root as NSString).lastPathComponent)
            context.branch = branch(repositoryRoot: root, homeDirectory: home)
            if monotonicSeconds() < deadline { context.recentFileNames = recentFileNames(in: root, deadline: deadline) }
            return context
        }
    }

    private static func branch(repositoryRoot root: String, homeDirectory: String) -> String? {
        let dotGit = root + "/.git"
        var gitDirectory = dotGit
        if fileType(at: dotGit, homeDirectory: homeDirectory) == S_IFREG {
            guard let contents = readReference(at: dotGit, homeDirectory: homeDirectory),
                  let resolved = DeveloperContextResolver.gitDirectory(fromWorktreeFile: contents, repositoryRoot: root) else { return nil }
            gitDirectory = resolved
        }
        guard let head = readReference(at: gitDirectory + "/HEAD", homeDirectory: homeDirectory) else { return nil }
        return DeveloperContextResolver.branchName(fromHead: head)
    }

    /// Reject symlinks component by component. Resolving one could probe a protected target before we know its path.
    static func fileType(at path: String, homeDirectory: String) -> mode_t? {
        guard path.hasPrefix("/"), !DeveloperContextResolver.isProtectedLocation(path, homeDirectory: homeDirectory) else { return nil }
        var prefix = ""
        var information = stat()
        for component in path.split(separator: "/") {
            guard component != ".." else { return nil }
            prefix += "/" + component
            guard lstat(prefix, &information) == 0, (information.st_mode & S_IFMT) != S_IFLNK else { return nil }
        }
        return information.st_mode & S_IFMT
    }

    private static func readReference(at path: String, homeDirectory: String) -> String? {
        guard fileType(at: path, homeDirectory: homeDirectory) == S_IFREG,
              let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 4097), data.count <= 4096 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The names of the most recently modified files, at most four levels deep and 3,000 entries in, skipping hidden
    /// files and build output.
    private static func recentFileNames(in root: String, deadline: TimeInterval) -> [String] {
        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [(name: String, modified: Date)] = []
        var visited = 0
        while let url = enumerator.nextObject() as? URL {
            visited += 1
            if visited > 3_000 || monotonicSeconds() >= deadline { break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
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
