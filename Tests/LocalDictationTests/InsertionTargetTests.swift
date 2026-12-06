import AppKit
import ApplicationServices
import DictationCore
import XCTest

@testable import LocalDictation

final class InsertionTargetTests: XCTestCase {
    @MainActor private final class FieldTree {
        let original = AXUIElementCreateApplication(101)
        let replacement = AXUIElementCreateApplication(102)
        let sibling = AXUIElementCreateApplication(103)
        var parent = AXUIElementCreateApplication(104)
        var window = AXUIElementCreateApplication(105)
        var processIdentifier: pid_t = 106
        var focused: AXUIElement?
        var selectedRange: CFRange?
        var value: String?
        var children: [AXUIElement]?
        var identities: [AXUIElement: FocusedFieldIdentity] = [:]
        var identityReads: [AXUIElement] = []
        var containerReads: [String] = []
        var childListReads = 0
        var onReadChildren: (() -> Void)?

        init() {
            let composer = FocusedFieldIdentity(role: kAXTextAreaRole, subrole: nil, identifier: nil, domIdentifier: "composer",
                                               placeholder: "Message", frame: CGRect(x: 20, y: 30, width: 200, height: 80))
            var search = composer
            search.domIdentifier = "search"
            identities = [original: composer, replacement: composer, sibling: search]
            focused = original
            children = [original]
        }

        func capture() -> InsertionTarget {
            let accessibility = InsertionTargetAccessibility(
                frontmostProcessIdentifier: { self.processIdentifier }, focusedElement: { _ in self.focused },
                element: { _, attribute in
                    self.containerReads.append(attribute)
                    return attribute == kAXWindowAttribute ? self.window : self.parent
                }, fieldSnapshot: { element in
                    self.identityReads.append(element)
                    let identity = self.identities[element]
                    return (identity, identity?.subrole == kAXSecureTextFieldSubrole)
                }, selectedRange: { _ in self.selectedRange }, textInRange: { _, _ in nil },
                fieldValue: { _ in self.value }, isUnprotectedEditor: { _ in true }, children: { parent, maximumCount in
                    XCTAssertEqual(parent, self.parent)
                    guard let children = self.children, children.count <= maximumCount else { return nil }
                    if maximumCount == 1 { return children }
                    self.childListReads += 1
                    self.onReadChildren?()
                    return children
                })
            return InsertionTarget(processIdentifier: processIdentifier, applicationName: "Test editor", bundleIdentifier: nil,
                                   focusedElement: focused, accessibility: accessibility)
        }
    }

    @MainActor func testSubmissionRequiresTheExactOriginalFieldWindowAndProcess() {
        let tree = FieldTree()
        let target = tree.capture()
        XCTAssertEqual(target.submissionElement(), tree.original)
        tree.focused = tree.replacement
        XCTAssertNil(target.submissionElement())
        tree.focused = tree.original
        tree.processIdentifier += 1
        XCTAssertNil(target.submissionElement())
        tree.processIdentifier -= 1
        tree.window = AXUIElementCreateApplication(107)
        XCTAssertNil(target.submissionElement())
    }

    @MainActor func testSubmissionRequiresInsertedTextEvenWhenAnotherProcessReadTheClipboard() {
        let tree = FieldTree()
        tree.selectedRange = CFRange(location: 2, length: 0)
        tree.value = "a b"
        let target = tree.capture()
        let anchor = target.submissionAnchor()
        XCTAssertFalse(target.confirmsInsertion("🌙", at: anchor))
        tree.value = "a 🌙b"
        tree.selectedRange = CFRange(location: 4, length: 0)
        XCTAssertTrue(target.confirmsInsertion("🌙", at: anchor))
        tree.focused = tree.sibling
        XCTAssertFalse(target.confirmsInsertion("🌙", at: anchor))
    }

    @MainActor func testEditorWithoutCaretMustShowAnExactAppend() {
        let tree = FieldTree()
        tree.value = "Draft"
        let target = tree.capture()
        let anchor = target.submissionAnchor()
        XCTAssertFalse(target.confirmsInsertion(" text", at: anchor))
        tree.value = "Other text"
        XCTAssertFalse(target.confirmsInsertion(" text", at: anchor))
        tree.value = "Draft text"
        XCTAssertTrue(target.confirmsInsertion(" text", at: anchor))
    }

    @MainActor func testControllerChecksFocusAfterSettlingAndRequiresNonemptyConfirmedInsertion() async {
        let tree = FieldTree()
        tree.value = ""
        let target = tree.capture()
        let anchor = target.submissionAnchor()
        tree.value = "Hello"
        var posted = 0
        func replay(_ text: String, _ outcome: InjectionOutcome, settle: Duration = .zero) async -> Bool {
            await DictationController.replaySubmission(after: outcome, text: text, chord: .commandReturn,
                target: target, anchor: anchor, settle: settle, post: { chord, pid in
                    XCTAssertEqual(chord, .commandReturn)
                    XCTAssertEqual(pid, tree.processIdentifier)
                    posted += 1
                    return true
                }, isPending: { true })
        }
        let result = Task { @MainActor in await replay("Hello", .inserted(.paste), settle: .milliseconds(50)) }
        await Task.yield()
        tree.focused = tree.sibling
        let moved = await result.value
        XCTAssertFalse(moved)
        tree.focused = tree.original
        let empty = await replay("  ", .inserted(.paste))
        XCTAssertFalse(empty)
        let unconfirmed = await replay("Hello", .unconfirmed(clipboard: .preserve))
        XCTAssertFalse(unconfirmed)
        XCTAssertEqual(posted, 0)
        let confirmed = await replay("Hello", .inserted(.paste))
        XCTAssertTrue(confirmed)
        XCTAssertEqual(posted, 1)
    }

    @MainActor func testControllerAbortsReplayWhenEscapeCancelsDeliveryDuringSettle() async {
        let tree = FieldTree()
        tree.value = ""
        let target = tree.capture()
        let anchor = target.submissionAnchor()
        tree.value = "Hello"
        let replay = Task { @MainActor in
            await DictationController.replaySubmission(after: .inserted(.paste), text: "Hello", chord: .commandReturn,
                target: target, anchor: anchor, settle: .seconds(5),
                post: { _, _ in XCTFail("Cancelled delivery submitted"); return true }, isPending: { true })
        }
        await Task.yield()
        replay.cancel()
        let posted = await replay.value
        XCTAssertFalse(posted)
    }

    @MainActor func testCaptureAndUnchangedReferenceNeverEnumerateSiblings() {
        let tree = FieldTree()
        tree.children = [tree.original, tree.sibling]
        let target = tree.capture()
        XCTAssertEqual(tree.identityReads, [tree.original])
        XCTAssertEqual(tree.containerReads, [kAXWindowAttribute, kAXParentAttribute])
        XCTAssertEqual(tree.childListReads, 0)

        tree.children = nil
        tree.containerReads.removeAll()
        XCTAssertEqual(target.resolvedFocusedElement(), tree.original)
        XCTAssertEqual(tree.identityReads, [tree.original])
        XCTAssertEqual(tree.containerReads, [kAXWindowAttribute])
        XCTAssertEqual(tree.childListReads, 0)
        tree.window = AXUIElementCreateApplication(107)
        XCTAssertNil(target.resolvedFocusedElement())
    }

    @MainActor func testReplacementResolvesOnlyTheUniqueFocusedChild() {
        let tree = FieldTree()
        let target = tree.capture()
        tree.focused = tree.replacement
        tree.children = [tree.replacement, tree.sibling]
        XCTAssertEqual(target.resolvedFocusedElement(), tree.replacement)
        XCTAssertEqual(tree.identityReads, [tree.original, tree.replacement, tree.sibling])
        XCTAssertEqual(tree.childListReads, 1)

        tree.identities[tree.sibling] = tree.identities[tree.replacement]
        for children in [[tree.sibling, tree.replacement], [tree.replacement, tree.sibling],
                         [tree.sibling], [tree.replacement, tree.replacement]] {
            tree.children = children
            XCTAssertNil(target.resolvedFocusedElement())
        }
    }

    @MainActor func testSurvivingIndistinguishableSiblingIsParkedAfterOriginalDisappears() async {
        let tree = FieldTree()
        tree.identities[tree.sibling] = tree.identities[tree.original]
        tree.children = [tree.original, tree.sibling]
        let target = tree.capture()
        tree.focused = tree.sibling
        tree.children = [tree.sibling]
        guard target.resolvedFocusedElement() == nil else {
            return XCTFail("Accepted the surviving sibling as the original field")
        }
        let outcome = await TextInserter.insert("test", into: target, clipboardChangeCount: 0) {
            XCTFail("A changed target must park the transcript before insertion")
        }
        XCTAssertEqual(outcome, .targetChanged)
    }

    @MainActor func testIncompleteEnumerationOrFocusChangeDuringScanRefusesReplacement() {
        let tree = FieldTree()
        let target = tree.capture()
        tree.focused = tree.replacement
        tree.children = nil
        XCTAssertNil(target.resolvedFocusedElement())
        tree.children = [tree.sibling]
        XCTAssertNil(target.resolvedFocusedElement())
        tree.children = [tree.replacement, tree.sibling]
        tree.identities[tree.sibling] = nil
        XCTAssertNil(target.resolvedFocusedElement())
        tree.children = [tree.replacement]
        defer { tree.onReadChildren = nil }
        tree.onReadChildren = { tree.focused = tree.sibling }
        XCTAssertNil(target.resolvedFocusedElement())
        tree.focused = tree.replacement
        tree.onReadChildren = { tree.parent = tree.sibling }
        XCTAssertNil(target.resolvedFocusedElement())
    }

    @MainActor func testChangedProcessWindowOrParentRefusesReplacementBeforeEnumeration() {
        let tree = FieldTree()
        let target = tree.capture()
        tree.focused = tree.replacement
        tree.children = [tree.replacement]
        tree.processIdentifier += 1
        XCTAssertNil(target.resolvedFocusedElement())
        tree.processIdentifier -= 1
        let window = tree.window
        tree.window = tree.sibling
        XCTAssertNil(target.resolvedFocusedElement())
        tree.window = window
        tree.parent = tree.sibling
        XCTAssertNil(target.resolvedFocusedElement())
        XCTAssertEqual(tree.childListReads, 0)
    }

    func testChildEnumerationRejectsIncompleteGrowingAndMalformedLists() {
        let child = AXUIElementCreateApplication(101)
        XCTAssertNil(Accessibility.childElements(expectedCount: 2, maximumCount: 1) { _ in
            XCTFail("Capture must skip the child list when the parent reports multiple children")
            return nil
        })
        XCTAssertNil(Accessibility.childElements(expectedCount: 1, maximumCount: 1) { limit in
            XCTAssertEqual(limit, 2)
            return [child, child] as CFArray
        })
        let complete = Accessibility.childElements(expectedCount: 256) { limit in
            XCTAssertEqual(limit, 257)
            return Array(repeating: child, count: 256) as CFArray
        }
        XCTAssertEqual(complete?.count, 256)
        XCTAssertNil(Accessibility.childElements(expectedCount: 257) { _ in XCTFail("Oversize child list was fetched"); return nil })
        XCTAssertNil(Accessibility.childElements(expectedCount: 256) { _ in Array(repeating: child, count: 257) as CFArray })
        XCTAssertNil(Accessibility.childElements(expectedCount: 2) { _ in [child] as CFArray })
        XCTAssertNil(Accessibility.childElements(expectedCount: 2) { _ in [child, NSNull()] as CFArray })
    }

    func testSnapshotDistinguishesUnsupportedOptionalAttributesFromAccessFailuresAndPreservesSecurity() throws {
        var position = CGPoint.zero
        var size = CGSize(width: 200, height: 80)
        var status = AXError.attributeUnsupported
        var values: [AnyObject] = [
            kAXTextAreaRole as NSString, NSNull(), try XCTUnwrap(AXValueCreate(.axError, &status)), "composer" as NSString,
            NSNull(), try XCTUnwrap(AXValueCreate(.cgPoint, &position)), try XCTUnwrap(AXValueCreate(.cgSize, &size)),
        ]
        let identity = try XCTUnwrap(Accessibility.fieldSnapshot(values: values).identity)
        XCTAssertNil(identity.identifier)
        XCTAssertEqual(identity.domIdentifier, "composer")
        values[1] = kAXSecureTextFieldSubrole as NSString
        status = .cannotComplete
        values[2] = try XCTUnwrap(AXValueCreate(.axError, &status))
        let partial = Accessibility.fieldSnapshot(values: values)
        XCTAssertNil(partial.identity)
        XCTAssertTrue(partial.isSecure)
    }
}
