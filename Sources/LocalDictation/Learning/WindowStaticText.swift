import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Samples text leaves inside the visible window and scroll view bounds. Unknown controls are opaque.
enum WindowStaticText {
    static let maximumNodes = 120
    static let maximumCharacters = 4_000

    private static let chromiumApplications: Set<String> = [
        "com.t3tools.t3code", "com.anthropic.claudefordesktop", "com.tinyspeck.slackmacgap",
        "com.google.chrome", "com.todesktop.230313mzl4w4u92",
    ]

    static func supports(_ identifier: String?) -> Bool {
        requiresTreeEnablement(identifier) || ["com.openai.chat", "com.apple.safari", "com.apple.notes"].contains(identifier?.lowercased())
    }

    static func requiresTreeEnablement(_ identifier: String?) -> Bool {
        identifier.map { chromiumApplications.contains($0.lowercased()) } ?? false
    }

    struct Attributes {
        let role: String
        let subrole: String?
        let identifier: String?
        let frame: CGRect?
        var hidden = false

        var excluded: Bool {
            let region = ((subrole ?? "") + " " + (identifier ?? "")).lowercased()
            return hidden || subrole == kAXSecureTextFieldSubrole || excludedRoles.contains(role) || excludedRegions.contains(where: region.contains)
        }

        var clipsContents: Bool { ["AXWindow", "AXScrollArea", "AXWebArea"].contains(role) }
    }

    private static let containers: Set<String> = [
        "AXWindow", "AXGroup", "AXSplitGroup", "AXScrollArea", "AXWebArea", "AXList", "AXRow",
        "AXLayoutArea", "AXLayoutItem", "AXTabGroup", "AXSection", "AXArticle", "AXParagraph",
    ]
    private static let excludedRoles: Set<String> = ["AXToolbar", "AXMenu", "AXMenuBar", "AXTabBar", "AXDrawer"]
    private static let excludedRegions = ["sidebar", "navigation", "toolbar", "complementary", "banner", "contentinfo", "landmarksearch", "tabbar", "tabstrip"]
    private static let textRoles: Set<String> = ["AXStaticText", "AXHeading", "AXLink"]

    static func collect<Node>(root: Node, viewport: CGRect = .infinite, nodeLimit: Int = maximumNodes,
                              mayRead: () -> Bool, attributes: (Node) -> Attributes?,
                              children: (Node, Int) -> [Node], value: (Node, String) -> String?) -> [String] {
        var pending: [(Node, CGRect)] = [(root, viewport)]
        var visited = 0
        var remaining = maximumCharacters
        var texts: [String] = []
        while let (node, viewport) = pending.popLast(), visited < nodeLimit, remaining > 0, mayRead() {
            visited += 1
            guard let attributes = attributes(node), !attributes.excluded else { continue }
            if visited > 1 && attributes.role == "AXWindow" { continue }
            var visible = viewport
            if textRoles.contains(attributes.role) {
                guard let frame = attributes.frame, !frame.isEmpty, !viewport.intersection(frame).isEmpty, mayRead() else { continue }
                if viewport.insetBy(dx: -1, dy: -1).contains(frame), let raw = value(node, attributes.role), !raw.isEmpty {
                    // Cap UTF-16 units before bridging to Swift, including strings with large combining sequences.
                    let string = raw as NSString
                    let length = min(remaining, 800, string.length)
                    texts.append(string.substring(to: length))
                    remaining -= length
                    continue
                }
                // Web links and headings can expose their label as a child static text element.
                guard attributes.role != "AXStaticText" else { continue }
            } else {
                guard containers.contains(attributes.role) else { continue }
                if attributes.clipsContents {
                    guard let frame = attributes.frame else { continue }
                    visible = viewport.intersection(frame)
                    guard !visible.isEmpty else { continue }
                } else if let frame = attributes.frame, !frame.isEmpty, !viewport.intersects(frame) { continue }
            }
            let available = nodeLimit - visited
            guard available > 0, mayRead() else { continue }
            let descendants = children(node, available).prefix(available)
            // Spend the remaining visits inside this subtree before reserving any for distant siblings.
            if pending.count + descendants.count > available { pending.removeFirst(pending.count + descendants.count - available) }
            pending.append(contentsOf: descendants.reversed().map { ($0, visible) })
        }
        return texts
    }

    /// Prefer the nearest web area, then the nearest scroll area. Prove membership by reaching
    /// this exact window and retain the clipping rectangles above the chosen subtree.
    static func readingRoot<Node: Equatable>(window: Node, field: Node, allowsScrollAreaRoot: Bool, mayRead: () -> Bool,
                                              parent: (Node) -> Node?, attributes: (Node) -> Attributes?) -> (Node, CGRect)? {
        var current = field
        var ancestors: [(node: Node, info: Attributes)] = []
        for _ in 0..<32 {
            guard mayRead(), let ancestor = parent(current), mayRead(), let info = attributes(ancestor) else { break }
            guard !info.excluded else { return nil }
            ancestors.append((ancestor, info))
            if ancestor == window {
                let nearest = ancestors.firstIndex { $0.info.role == "AXWebArea" }
                    ?? (allowsScrollAreaRoot ? ancestors.firstIndex { $0.info.role == "AXScrollArea" } : nil)
                guard let nearest else { return (window, .infinite) }
                var viewport = CGRect.infinite
                for (_, container) in ancestors[nearest...] where container.clipsContents {
                    guard let frame = container.frame else { return nil }
                    viewport = viewport.intersection(frame)
                    guard !viewport.isEmpty else { return nil }
                }
                return (ancestors[nearest].node, viewport)
            }
            if info.role == "AXWindow" || info.role == "AXApplication" { return nil }
            current = ancestor
        }
        // No verified shortcut. The normal window walk still applies its own exclusions and bounds.
        return (window, .infinite)
    }

    private static let attributeNames = [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute,
                                         kAXPositionAttribute, kAXSizeAttribute, "AXDOMIdentifier", "AXHidden", "AXVisible"]

    static func attributes(_ values: [AnyObject]) -> Attributes? {
        guard values.count == attributeNames.count, let role = values[0] as? String else { return nil }
        // With no stop-on-error option, unsupported attributes occupy their slots as AXError values.
        // A transport failure while checking a node's identity or visibility must skip the node.
        for index in [1, 2, 5, 6, 7] where CFGetTypeID(values[index]) == AXValueGetTypeID() {
            var error = AXError.success
            guard AXValueGetValue(values[index] as! AXValue, .axError, &error),
                  error == .attributeUnsupported || error == .noValue else { return nil }
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        let hasFrame = CFGetTypeID(values[3]) == AXValueGetTypeID() && CFGetTypeID(values[4]) == AXValueGetTypeID()
            && AXValueGetValue(values[3] as! AXValue, .cgPoint, &point) && AXValueGetValue(values[4] as! AXValue, .cgSize, &size)
        return Attributes(role: role, subrole: values[1] as? String,
                          identifier: [values[2], values[5]].compactMap { $0 as? String }.joined(separator: " "),
                          frame: hasFrame ? CGRect(origin: point, size: size) : nil,
                          hidden: (values[6] as? Bool) == true || (values[7] as? Bool) == false)
    }

    static func children<Node>(read: (String) -> (AXError, [Node])) -> [Node] {
        let (status, visible) = read(kAXVisibleChildrenAttribute)
        if status == .success && !visible.isEmpty { return visible }
        guard status == .success || status == .attributeUnsupported || status == .noValue else { return [] }
        let (fallback, children) = read(kAXChildrenAttribute)
        return fallback == .success ? children : []
    }

    static func label(role: String, read: (String) -> String?) -> String? {
        let names = role == "AXStaticText" ? [kAXValueAttribute, kAXTitleAttribute] : [kAXTitleAttribute, kAXValueAttribute]
        for name in names {
            if let string = read(name), !string.isEmpty { return string }
        }
        return nil
    }

    struct Sample {
        var texts: [String] = []
        #if MOON_DIAGNOSTICS
        var rootRole = "none"
        var visited = 0
        #endif
    }

    static func read(window: AXUIElement, focusedElement: AXUIElement, allowsScrollAreaRoot: Bool, deadline: TimeInterval) -> Sample {
        func mayRead() -> Bool { monotonicSeconds() < deadline && !IsSecureEventInputEnabled() }
        func bound(_ node: AXUIElement) -> Bool {
            let remaining = deadline - monotonicSeconds()
            return remaining > 0 && !IsSecureEventInputEnabled()
                && AXUIElementSetMessagingTimeout(node, min(Float(remaining), ContextVocabularyHarvester.messagingTimeout)) == .success
        }
        func inspect(_ node: AXUIElement) -> Attributes? {
            var result: CFArray?
            guard bound(node), AXUIElementCopyMultipleAttributeValues(node, attributeNames as CFArray, [], &result) == .success,
                  let result else { return nil }
            return attributes(result as [AnyObject])
        }
        var sample = Sample()
        var ancestorVisits = 0
        guard let (root, viewport) = readingRoot(window: window, field: focusedElement, allowsScrollAreaRoot: allowsScrollAreaRoot, mayRead: mayRead, parent: {
            bound($0) ? Accessibility.element($0, kAXParentAttribute) : nil
        }, attributes: { node in
            ancestorVisits += 1
            return inspect(node)
        }) else { return sample }
        sample.texts = collect(root: root, viewport: viewport, nodeLimit: maximumNodes - ancestorVisits, mayRead: mayRead, attributes: { node in
            let info = inspect(node)
            #if MOON_DIAGNOSTICS
            if sample.visited == 0 { sample.rootRole = info?.role ?? "unreadable" }
            sample.visited += 1
            #endif
            return info
        }, children: { node, limit in
            children { name in
                var result: CFArray?
                guard bound(node) else { return (.cannotComplete, []) }
                let status = AXUIElementCopyAttributeValues(node, name as CFString, 0, limit, &result)
                let nodes = (result as? [AnyObject] ?? []).compactMap { object -> AXUIElement? in
                    guard CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
                    return (object as! AXUIElement)
                }
                return (status, nodes)
            }
        }, value: { node, role in
            label(role: role) { bound(node) ? Accessibility.string(node, $0) : nil }
        })
        return sample
    }
}
