import AppKit
import SwiftUI

/// One task's choice of model as a native pop-up menu: the on-device choices, each provider's models under its name,
/// then Add Provider…. A model chosen from a submenu, or one no longer listed, shows in the closed button through a
/// hidden item, so the button always names what the task uses.
struct AIRoutePopUpButton: NSViewRepresentable {
    struct Section: Equatable {
        let endpoint: RepairEndpoint
        let menu: AIModelMenu
        /// A disabled line under the provider's name when its models cannot be listed yet.
        let note: String?
        let acceptsModelIdentifier: Bool
    }

    struct Contents: Equatable {
        let purpose: TextModelPurpose
        let route: AIRoute
        /// The model the route resolves to, so the recommended item and an explicit choice of the same model match.
        let selectedModel: String?
        let availability: AppleIntelligenceAvailability
        let sections: [Section]
    }

    let contents: Contents
    let choose: (AIRoute) -> Void
    let addProvider: () -> Void
    let enterModelIdentifier: (RepairEndpoint) -> Void

    static let maximumWidth: CGFloat = 280

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.autoenablesItems = false
        button.lineBreakMode = .byTruncatingTail
        button.setAccessibilityLabel(contents.purpose == .repair ? "Repair" : "Edit selection")
        context.coordinator.button = button
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.contents != contents {
            context.coordinator.contents = contents
            button.menu = context.coordinator.makeMenu()
        }
        context.coordinator.showSelection(in: button)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        let natural = nsView.intrinsicContentSize
        return CGSize(width: min(max(natural.width, 160), Self.maximumWidth), height: natural.height)
    }

    @MainActor final class Coordinator: NSObject {
        var parent: AIRoutePopUpButton
        var contents: Contents?
        weak var button: NSPopUpButton?

        init(parent: AIRoutePopUpButton) { self.parent = parent }

        private final class Choice: NSObject {
            enum Kind { case route(AIRoute), addProvider, enterModelIdentifier(RepairEndpoint) }
            let kind: Kind
            /// The concrete model a route item stands for, for matching the current selection.
            let modelID: String?
            init(_ kind: Kind, modelID: String? = nil) { self.kind = kind; self.modelID = modelID }
        }

        func makeMenu() -> NSMenu {
            let contents = self.contents ?? parent.contents
            let menu = NSMenu()
            menu.autoenablesItems = false
            if contents.purpose == .selectionEdit {
                menu.addItem(item("Same as Repair", symbol: "equal.circle", .route(.followRepair)))
            } else {
                menu.addItem(item("Off", symbol: "circle.slash", .route(.off)))
            }
            if contents.purpose == .repair && (contents.availability == .unsupported || contents.availability == .disabledInSystemSettings) {
                menu.addItem(item("On-device cleanup", symbol: "text.badge.checkmark", .route(.appleIntelligence)))
            } else if contents.availability != .unsupported || contents.route == .appleIntelligence {
                let intelligence = item("Apple Intelligence", symbol: "apple.intelligence", .route(.appleIntelligence))
                intelligence.isEnabled = contents.availability != .disabledInSystemSettings
                menu.addItem(intelligence)
            }
            for section in contents.sections {
                menu.addItem(.separator())
                menu.addItem(NSMenuItem.sectionHeader(title: section.endpoint.displayName))
                let endpoint = section.endpoint, image = ProviderMark.templateImage(for: endpoint.provider)
                if let recommended = section.menu.recommended {
                    let choice = item(recommended.title, image: image, .route(.model(endpoint, "")), modelID: recommended.id)
                    choice.subtitle = "Recommended"
                    menu.addItem(choice)
                }
                for model in section.menu.inline {
                    menu.addItem(item(model.title, image: image, .route(.model(endpoint, model.id)), modelID: model.id))
                }
                if let note = section.note {
                    let line = NSMenuItem(title: note, action: nil, keyEquivalent: "")
                    line.isEnabled = false
                    menu.addItem(line)
                }
                if !section.menu.more.isEmpty {
                    let more = NSMenuItem(title: "More Models", action: nil, keyEquivalent: "")
                    let submenu = NSMenu()
                    submenu.autoenablesItems = false
                    for group in section.menu.more {
                        let items = group.models.map { item($0.title, image: nil, .route(.model(endpoint, $0.id)), modelID: $0.id) }
                        if group.title.isEmpty { items.forEach(submenu.addItem) }
                        else {
                            let vendor = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
                            vendor.submenu = NSMenu()
                            items.forEach(vendor.submenu!.addItem)
                            submenu.addItem(vendor)
                        }
                    }
                    submenu.addItem(.separator())
                    submenu.addItem(item("Other Model…", .enterModelIdentifier(endpoint)))
                    more.submenu = submenu
                    menu.addItem(more)
                } else if section.acceptsModelIdentifier {
                    menu.addItem(item("Other Model…", .enterModelIdentifier(endpoint)))
                }
            }
            menu.addItem(.separator())
            menu.addItem(item("Add Provider…", .addProvider))
            return menu
        }

        private func item(_ title: String, symbol: String? = nil, image: NSImage? = nil, _ kind: Choice.Kind,
                          modelID: String? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = Choice(kind, modelID: modelID)
            if let symbol {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                    ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
            } else { item.image = image }
            return item
        }

        /// Selects the item for the current route, adding a hidden item when the route has none at the top level.
        func showSelection(in button: NSPopUpButton) {
            guard let menu = button.menu, let contents else { return }
            if let hidden = menu.items.first, hidden.isHidden { menu.removeItem(hidden) }
            let match = menu.items.first { item in
                guard let choice = item.representedObject as? Choice, case .route(let route) = choice.kind else { return false }
                switch (route, contents.route) {
                case (.model(let endpoint, _), .model(let current, _)):
                    return endpoint == current && choice.modelID != nil && choice.modelID == contents.selectedModel
                default: return route == contents.route
                }
            }
            if let match { button.select(match); return }
            let placeholder = NSMenuItem(title: placeholderTitle(contents), action: nil, keyEquivalent: "")
            if case .model(let endpoint, _) = contents.route { placeholder.image = ProviderMark.templateImage(for: endpoint.provider) }
            placeholder.isHidden = true
            menu.insertItem(placeholder, at: 0)
            button.select(placeholder)
        }

        private func placeholderTitle(_ contents: Contents) -> String {
            guard case .model(let endpoint, _) = contents.route else { return "Server URL Needed" }
            guard let selected = contents.selectedModel else { return "Choose a Model" }
            for section in contents.sections where section.endpoint == endpoint {
                for model in section.menu.more.flatMap(\.models) where model.id == selected { return model.title }
            }
            return selected
        }

        @objc func choose(_ sender: NSMenuItem) {
            guard sender.isEnabled, let choice = sender.representedObject as? Choice else { return }
            switch choice.kind {
            case .route(let route): parent.choose(route)
            case .addProvider: parent.addProvider()
            case .enterModelIdentifier(let endpoint): parent.enterModelIdentifier(endpoint)
            }
            // Add Provider… and Other Model… are commands, not choices; the button goes back to the current route after
            // AppKit has selected the command's item.
            DispatchQueue.main.async { [weak self] in
                if let self, let button { showSelection(in: button) }
            }
        }
    }
}
