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
    }

    private static let containers: Set<String> = [
        "AXWindow", "AXGroup", "AXSplitGroup", "AXScrollArea", "AXWebArea", "AXList", "AXRow",
        "AXLayoutArea", "AXLayoutItem", "AXTabGroup", "AXSection", "AXArticle",
    ]
    private static let excludedRegions = ["sidebar", "navigation", "toolbar", "complementary", "banner", "contentinfo", "landmarksearch", "tabbar", "tabstrip"]
    private static let textRoles: Set<String> = ["AXStaticText", "AXHeading", "AXLink"]

    static func collect<Node>(root: Node, mayRead: () -> Bool, attributes: (Node) -> Attributes?,
                              children: (Node, Int) -> [Node], value: (Node) -> String?) -> [String] {
        var pending: [(Node, CGRect)] = [(root, .infinite)]
        var visited = 0
        var remaining = maximumCharacters
        var texts: [String] = []
        while let (node, viewport) = pending.popLast(), visited < maximumNodes, remaining > 0, mayRead() {
            visited += 1
            guard let attributes = attributes(node), !attributes.hidden else { continue }
            let region = ((attributes.subrole ?? "") + " " + (attributes.identifier ?? "")).lowercased()
            guard !excludedRegions.contains(where: region.contains) else { continue }
            var visible = viewport
            if textRoles.contains(attributes.role) {
                guard let frame = attributes.frame, !frame.isEmpty, viewport.intersects(frame), mayRead() else { continue }
                if viewport.contains(frame), let raw = value(node), !raw.isEmpty {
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
                if ["AXWindow", "AXScrollArea", "AXWebArea"].contains(attributes.role) {
                    guard let frame = attributes.frame else { continue }
                    visible = viewport.intersection(frame)
                    guard !visible.isEmpty else { continue }
                } else if let frame = attributes.frame, !frame.isEmpty, !viewport.intersects(frame) { continue }
            }
            let available = maximumNodes - visited
            guard available > 0, mayRead() else { continue }
            let descendants = children(node, available).prefix(available)
            // Spend the remaining visits inside this subtree before reserving any for distant siblings.
            if pending.count + descendants.count > available { pending.removeFirst(pending.count + descendants.count - available) }
            pending.append(contentsOf: descendants.reversed().map { ($0, visible) })
        }
        return texts
    }

    static func read(window: AXUIElement, deadline: TimeInterval) -> [String] {
        func mayRead() -> Bool { monotonicSeconds() < deadline && !IsSecureEventInputEnabled() }
        func bound(_ node: AXUIElement) -> Bool {
            let remaining = deadline - monotonicSeconds()
            return remaining > 0 && AXUIElementSetMessagingTimeout(node, min(Float(remaining), ContextVocabularyHarvester.messagingTimeout)) == .success
        }
        return collect(root: window, mayRead: mayRead, attributes: { node in
            guard bound(node) else { return nil }
            let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXPositionAttribute, kAXSizeAttribute,
                         "AXDOMIdentifier", "AXHidden", "AXVisible"]
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node, names as CFArray, [], &result) == .success,
                  let values = result as? [AnyObject], values.count == names.count, let role = values[0] as? String else { return nil }
            var point = CGPoint.zero
            var size = CGSize.zero
            let hasFrame = CFGetTypeID(values[3]) == AXValueGetTypeID() && CFGetTypeID(values[4]) == AXValueGetTypeID()
                && AXValueGetValue(values[3] as! AXValue, .cgPoint, &point) && AXValueGetValue(values[4] as! AXValue, .cgSize, &size)
            return Attributes(role: role, subrole: values[1] as? String, identifier: [values[2], values[5]].compactMap { $0 as? String }.joined(separator: " "),
                              frame: hasFrame ? CGRect(origin: point, size: size) : nil,
                              hidden: (values[6] as? Bool) == true || (values[7] as? Bool) == false)
        }, children: { node, limit in
            for name in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
                guard mayRead(), bound(node) else { break }
                var result: CFArray?
                let status = AXUIElementCopyAttributeValues(node, name as CFString, 0, limit, &result)
                if status == .attributeUnsupported || status == .noValue { continue }
                guard status == .success, let result else { break }
                return (result as [AnyObject]).filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map { $0 as! AXUIElement }
            }
            return []
        }, value: { node in bound(node) ? Accessibility.string(node, kAXValueAttribute) : nil })
    }
}
