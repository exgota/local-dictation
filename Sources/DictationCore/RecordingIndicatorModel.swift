import Foundation

/// The recording indicator's states, layout and choreography: a port of the approved playground's state and transition
/// logic (`proposals/recording_indicator_build_specification.md`, Appendix B). It holds no drawing code. Each display
/// frame the app sets the level, Reduce Motion and hover, calls `update(by:)`, and draws `frame()`.
///
/// One rule holds for every transition: what leaves goes first, the capsule never closes on anything still visible,
/// and what arrives comes in only where the capsule already has room.
public struct RecordingIndicatorModel: Sendable {
    public enum State: String, CaseIterable, Sendable {
        case appearing, listening, instruction, microphoneSilent, stopped, waiting, polishing, editing, cancelled
        case copied, pasted, clipboardNewer, passwordRefused, deliveryTimedOut, transcriptionTimedOut, hidden

        /// How long a timed state stays before it moves on by itself.
        public var duration: Double? {
            switch self {
            case .appearing: Layout.appear
            case .stopped, .cancelled: 0.24
            case .copied, .deliveryTimedOut, .transcriptionTimedOut: 5
            case .pasted: 1.2
            case .clipboardNewer: 2.72
            case .passwordRefused: 1.57
            default: nil
            }
        }

        public var holdsOnHover: Bool { self == .copied }
        /// Voice is being heard: the bars follow the level.
        public var isLive: Bool { self == .appearing || self == .listening || self == .instruction }
        /// Voice is being worked on: the bars ripple.
        public var isWorking: Bool { self == .waiting || self == .polishing || self == .editing }
        /// A dictation that did not land, or the paste that followed one.
        public var isMiss: Bool {
            switch self {
            case .copied, .pasted, .clipboardNewer, .passwordRefused, .deliveryTimedOut, .transcriptionTimedOut: true
            default: false
            }
        }

        /// What VoiceOver reads for the state. Misses keep the announcement the app speaks for their cause instead.
        public var accessibilityLabel: String {
            switch self {
            case .appearing, .listening: "Listening"
            case .instruction: "Listening for an edit instruction"
            case .microphoneSilent: "Microphone is silent. Check the microphone."
            case .stopped: "Stopped"
            case .waiting: "Waiting for the speech model"
            case .polishing: "Polishing the text"
            case .editing: "Applying the edit"
            case .cancelled: "Cancelled"
            case .pasted: "Pasted"
            case .copied, .clipboardNewer, .passwordRefused, .deliveryTimedOut, .transcriptionTimedOut, .hidden: ""
            }
        }
    }

    /// The renderer's object ids, as its `objectA` and `objectB` uniforms use them.
    public enum Icon: Int32, CaseIterable, Sendable {
        case microphone = 1, microphoneSlash, sparkle, clipboard, clipboardCrossed, check, lock, keyboard, returnKey, progressRing
    }

    /// Where an icon sits, which sets its size and the padding the capsule keeps around it.
    public enum IconPlace: Sendable, Equatable {
        case circle, beside, inline

        var padding: Double {
            switch self {
            case .circle: 13
            case .beside: Layout.labelPadding
            case .inline: 18.25
            }
        }
    }

    /// The words of a labelled state. Each part is a keycap or plain words, with its text width in points measured by
    /// the app in the indicator's font: SF Pro Text 12 pt semibold for keys, 13 pt semibold for words.
    public struct Label: Sendable, Equatable {
        public struct Part: Sendable, Equatable {
            public enum Kind: Sendable, Equatable { case key, text }
            public let kind: Kind
            public let text: String
            public let textWidth: Double

            public init(kind: Kind, text: String, textWidth: Double) {
                self.kind = kind
                self.text = text
                self.textWidth = textWidth
            }

            /// A keycap is the text's width plus 10 pt.
            public var width: Double { kind == .key ? textWidth + 10 : textWidth }
        }

        public let parts: [Part]
        public init(parts: [Part]) { self.parts = parts }

        public var width: Double { parts.enumerated().reduce(0) { $0 + ($1.offset > 0 ? 4 : 0) + $1.element.width } }
    }

    public enum Layout {
        public static let pillHeight = 50.0
        public static let circle = pillHeight
        public static let barCount = 20
        public static let barWidth = 2.0
        public static let barPitch = 4.5
        public static let barRest = 4.5
        public static let barMaximum = 28.0
        public static let barOffsets = [1.07, 0.99, 1.16, 1.12, 1.15, 0.93, 1.00, 1.06, 1.14, 0.88,
                                        0.87, 1.19, 1.16, 0.85, 0.86, 0.90, 0.86, 1.05, 0.88, 0.87]
        public static let barMiddle = Double(barCount - 1) / 2
        public static let listenWidth = 124.0
        static let instructionGlyph = 18.0, instructionGap = 8.0
        public static let instructionWidth = listenWidth + instructionGlyph + instructionGap
        public static let instructionBarsX = (instructionGlyph + instructionGap) / 2
        public static let sparkleX = -instructionWidth / 2 + 18.25 + instructionGlyph / 2
        public static let labelGlyphGap = 7.0
        public static let labelPadding = 18.0
        public static let iconBox = 22.0
        static let workingDelay = 1.2, appear = 0.15, leave = 0.12, barFold = 0.2, glyphFade = 0.2
        static let barMargin = 19.25, iconHalf = 11.0
        static let iconIn = 0.3, iconOut = 0.16, melt = 0.4, ringTurn = 1.1
        static let rippleCrest = (10 - barRest) / (barMaximum - barRest), ripplePeriod = 0.3, rippleWavelength = 9.0
        static let rippleSettle = 0.15
        /// Icon sizes in setup units: one unit is 1.3 pt in the circle, 1.2 pt beside words and 0.9 pt for the sparkle.
        public static let circleIconSize = 1.3, besideIconSize = 1.2, sparkleIconSize = 0.9
        /// The copied countdown runs this long, the copied state's duration.
        public static let copiedDuration = 5.0
    }

    // MARK: Scene

    struct BarSource: Sendable, Equatable {
        var values: [Double]
        var x: Double
        var dim = 0.0
        var sink = 0.0
        var shrink = 0.0
    }

    struct Glyph: Sendable, Equatable {
        var icon: Icon
        var x: Double
        var place: IconPlace
        var phase = 0.0
        var tone = 1.0
    }

    struct PlacedLabel: Sendable, Equatable {
        var label: Label
        var x: Double
    }

    struct Scene: Sendable {
        var width = Layout.listenWidth
        var bars: BarSource?
        var glyph: Glyph?
        var label: PlacedLabel?
        var leave = 0.0
    }

    struct LabelEntry: Sendable {
        var label: Label
        var x: Double
        var fade: Double
        var waiting: Bool
        var leaving = false
    }

    // MARK: Inputs

    /// The level pipeline's output: loudness from 0 to 1, and whether the voice gate is open.
    public var level = 0.0
    public var gateIsOpen = false
    public var reduceMotion = false
    public var hovered = false

    // MARK: State

    public private(set) var state: State = .hidden
    /// Seconds in the current state. It stops while a hover holds the state.
    public private(set) var age = 0.0
    public private(set) var width = Layout.listenWidth
    public private(set) var presence = 0.0
    private(set) var label: Label?
    private var clock = 0.0
    private var next: State?
    private var targetWidth = Layout.listenWidth
    private var widthVelocity = 0.0
    private var barsShown = 0.0
    private var barSource: BarSource?
    private var lastLiveBars: BarSource?
    private var icon: Glyph?
    private var iconFrom: Glyph?
    private var iconMix = 1.0
    private var iconPresence = 0.0
    private var iconAge = 0.0
    private var iconLeaving = false
    private var labels: [LabelEntry] = []
    private var lastScene: Scene?

    public init() {}

    /// Nothing is drawn and nothing will be until a new state.
    public var isIdle: Bool { state == .hidden && presence <= 0 }

    /// Enters a state. `next` follows `appearing` (listening or an edit instruction); `label` gives a labelled state
    /// its words.
    public mutating func setState(_ id: State, next: State? = nil, label: Label? = nil) {
        let fromHidden = state == .hidden && presence <= 0.01
        state = id
        age = 0
        self.next = next
        if let label { self.label = label }
        guard fromHidden, id != .hidden else { return }
        icon = nil
        iconFrom = nil
        iconMix = 1
        iconPresence = 0
        iconLeaving = false
        labels = []
        presence = 0
        widthVelocity = 0
        lastLiveBars = nil
        // Arrive as the 50 pt circle and open to the pill, the bars showing from the middle as room appears.
        let opening = scene(for: id, at: 0)
        let grows = id == .appearing && !reduceMotion
        width = grows ? Layout.circle : opening.width
        targetWidth = opening.width
        barsShown = opening.bars == nil ? 0 : 1
        barSource = opening.bars
        if let glyph = opening.glyph, !grows {
            icon = glyph
            iconPresence = 1
            iconAge = 0
        }
        if let placed = opening.label { labels.append(LabelEntry(label: placed.label, x: placed.x, fade: 1, waiting: false)) }
    }

    public mutating func update(by dt: Double) {
        let hold = state.holdsOnHover && hovered
        if !hold { age += dt }
        clock += dt
        if let duration = state.duration, age >= duration {
            let exiting = state == .stopped || state == .cancelled
            setState(state == .appearing ? (next ?? .listening) : .hidden)
            if exiting { presence = 0 }
        }
        if state != .hidden {
            let scene = scene(for: state, at: age)
            lastScene = scene
            if let bars = scene.bars, state.isLive { lastLiveBars = bars }
            if let bars = scene.bars { barSource = bars }
            // What leaves goes first. The playground stepped the bars before it marked words or an icon as leaving, and
            // let bars return while a leaving icon or words still showed at 20 %, so for a few frames bars grew under
            // them. Here the leaving is marked first and the bars wait until it has finished. Words and icons likewise
            // wait until every bar has folded, where the playground let them start at 10 % of the fold.
            let wordsLeaving = labels.contains { $0.leaving }
            let opening = width < scene.width - 3
            let wait = (scene.bars == nil && barsShown > 0) || wordsLeaving
            synchronizeLabels(scene.label, wait: wait || opening || (scene.glyph != nil && iconLeaving))
            updateIcon(scene.glyph, wait: wait || (opening && !(icon != nil && !iconLeaving)), dt: dt)
            let outgoing = labels.contains { $0.leaving } || (icon != nil && iconLeaving)
            let barTarget: Double = scene.bars == nil ? 0 : 1
            // The playground also stepped down whenever the target was not above the shown value, which pulsed the bars
            // by a frame at full visibility. A shown value at its target stays there.
            if !(barTarget > 0 && outgoing) {
                if barTarget > barsShown { barsShown = min(1, barsShown + dt / Layout.barFold) }
                else if barTarget < barsShown { barsShown = max(0, barsShown - dt / Layout.barFold) }
            }
            // The capsule closes only as far as what is still visible: it follows folding bars and a travelling icon in.
            targetWidth = max(scene.width, contentWidth())
            // Width follows a critically damped spring, so the capsule never overshoots into a wobble.
            if reduceMotion {
                width = targetWidth
                widthVelocity = 0
            } else {
                let omega = 24.0, x = width - targetWidth
                widthVelocity += (-omega * omega * x - 2 * omega * widthVelocity) * dt
                width += widthVelocity * dt
            }
        } else if icon != nil {
            iconAge += dt
        }
        for index in labels.indices where !labels[index].waiting {
            labels[index].fade = min(1, labels[index].fade + dt / (labels[index].leaving ? Layout.glyphFade * 0.7 : Layout.glyphFade))
        }
        labels.removeAll { $0.leaving && $0.fade >= 1 }
        // The playground stepped presence down whenever the target was not above it, the same pulse as the bars.
        if state == .hidden { presence = max(0, presence - dt / Layout.leave) }
        else { presence = min(1, presence + dt / Layout.appear) }
    }

    // MARK: Layout

    /// Everything a state shows at its age: bars, at most one icon, words, the capsule width, leaving.
    func scene(for state: State, at t: Double) -> Scene {
        var scene = Scene()
        let frozen = lastLiveBars ?? BarSource(values: Self.restValues, x: 0)
        let fromInstruction = frozen.x != 0
        if state.isLive {
            let instruction = state == .instruction || (state == .appearing && next == .instruction)
            scene.bars = BarSource(values: state == .appearing ? Self.restValues : liveBars(),
                                   x: instruction ? Layout.instructionBarsX : 0)
            if instruction { scene.glyph = Glyph(icon: .sparkle, x: Layout.sparkleX, place: .inline) }
            scene.width = instruction ? Layout.instructionWidth : Layout.listenWidth
            return scene
        }
        if state == .stopped || state == .cancelled {
            let settle = Self.easeOutCubic(t / 0.1)
            scene.width = fromInstruction ? Layout.instructionWidth : Layout.listenWidth
            var bars = BarSource(values: frozen.values.map { $0 * (1 - settle) }, x: frozen.x)
            if state == .cancelled && !reduceMotion {
                bars.shrink = 0.6 * settle
                bars.sink = 2 * settle
            }
            scene.bars = bars
            if fromInstruction { scene.glyph = Glyph(icon: .sparkle, x: Layout.sparkleX, place: .inline) }
            scene.leave = Self.clamp((t - 0.1) / Layout.leave)
            return scene
        }
        if state.isWorking {
            let dim = reduceMotion ? 1 : Self.easeOutCubic(t / 0.2)
            if state == .waiting && t >= Layout.workingDelay {
                scene.width = Layout.circle
                scene.glyph = Glyph(icon: .progressRing, x: 0, place: .circle, phase: t - Layout.workingDelay)
                return scene
            }
            scene.bars = BarSource(values: reduceMotion ? frozen.values : Self.rippleBars(t, from: frozen.values), x: frozen.x, dim: dim)
            scene.width = fromInstruction ? Layout.instructionWidth : Layout.listenWidth
            if fromInstruction {
                scene.glyph = Glyph(icon: .sparkle, x: Layout.sparkleX, place: .inline, tone: Self.lerp(1, 0.5, dim))
            }
            return scene
        }
        if let circleIcon = Self.circleIcon(for: state) {
            scene.width = Layout.circle
            scene.glyph = Glyph(icon: circleIcon, x: 0, place: .circle)
            return scene
        }
        if let labelIcon = Self.labelIcon(for: state), let label {
            let content = Layout.iconBox + Layout.labelGlyphGap + label.width
            var x = -content / 2
            scene.glyph = Glyph(icon: labelIcon, x: x + Layout.iconBox / 2, place: .beside)
            x += Layout.iconBox + Layout.labelGlyphGap
            scene.label = PlacedLabel(label: label, x: x)
            scene.width = content + 2 * Layout.labelPadding
        }
        return scene
    }

    static func circleIcon(for state: State) -> Icon? {
        switch state {
        case .microphoneSilent: .microphoneSlash
        case .pasted: .check
        case .passwordRefused: .lock
        default: nil
        }
    }

    static func labelIcon(for state: State) -> Icon? {
        switch state {
        case .copied: .clipboard
        case .clipboardNewer: .clipboardCrossed
        case .deliveryTimedOut: .keyboard
        case .transcriptionTimedOut: .microphone
        default: nil
        }
    }

    static let restValues = [Double](repeating: 0, count: Layout.barCount)

    /// One loudness for every bar, times the bar's offset, with an 8 % wobble only while the gate is open.
    func liveBars() -> [Double] {
        let level = Self.clamp(self.level * 1.15)
        return Layout.barOffsets.enumerated().map { index, offset in
            let i = Double(index)
            let wobble = gateIsOpen && !reduceMotion ? 1 + 0.08 * sin(clock * (5.3 + 0.71 * i) + 2.1 * i) : 1
            return Self.clamp(level * offset * wobble)
        }
    }

    /// Staggered reveal: at progress p the middle bars show first and the end bars last. Reversed, they fold from the ends.
    static func barReveal(_ p: Double, _ index: Int, reduceMotion: Bool) -> Double {
        if reduceMotion { return clamp(p) }
        let spread = 0.55, d = abs(Double(index) - Layout.barMiddle) / Layout.barMiddle
        return clamp(p * (1 + spread) - d * spread)
    }

    /// Working: a gentle ripple travelling left to right, about 10 pt at its crest and never flat, one crest every 300 ms.
    static func rippleBars(_ t: Double, from values: [Double]) -> [Double] {
        let settle = easeOutCubic(t / Layout.rippleSettle)
        return values.enumerated().map { index, value in
            let wave = 0.5 + 0.5 * sin(2 * Double.pi * (t / Layout.ripplePeriod - Double(index) / Layout.rippleWavelength))
            return lerp(value, Layout.rippleCrest * (0.35 + 0.65 * wave), settle)
        }
    }

    static func barX(_ index: Int, offset: Double) -> Double { offset + (Double(index) - Layout.barMiddle) * Layout.barPitch }

    /// One icon at a time: it arrives dot by dot while turning in, melts into the next icon with one more turn, and
    /// leaves dot by dot.
    private mutating func updateIcon(_ wanted: Glyph?, wait: Bool, dt: Double) {
        if let wanted {
            if let current = icon, !iconLeaving, current.icon != wanted.icon {
                iconFrom = current
                icon = wanted
                iconMix = 0
            } else if icon == nil || iconLeaving {
                if icon == nil || iconPresence <= 0 { iconAge = 0 }
                icon = wanted
                iconFrom = nil
                iconMix = 1
                iconLeaving = false
            } else {
                icon = wanted
            }
            if !(wait && iconPresence <= 0) { iconPresence = min(1, iconPresence + dt / Layout.iconIn) }
            if !wait { iconMix = min(1, iconMix + dt / Layout.melt) }
            if iconPresence > 0 { iconAge += dt }
        } else if icon != nil {
            iconLeaving = true
            iconPresence = max(0, iconPresence - dt / Layout.iconOut)
            if iconPresence <= 0 {
                icon = nil
                iconFrom = nil
                iconLeaving = false
            }
        }
    }

    /// The width the visible content needs: folding bars, fading words and the icon where it is now.
    private func contentWidth() -> Double {
        var half = 0.0
        if let barSource, barsShown > 0.001 {
            for index in 0..<Layout.barCount where Self.barReveal(barsShown, index, reduceMotion: reduceMotion) > 0.02 {
                half = max(half, abs(Self.barX(index, offset: barSource.x)) + Layout.barMargin)
            }
        }
        for entry in labels where (entry.leaving ? 1 - entry.fade : entry.fade) > 0.02 {
            half = max(half, abs(entry.x) + Layout.labelPadding, abs(entry.x + entry.label.width) + Layout.labelPadding)
        }
        if let icon, iconPresence > 0.02 {
            let now = iconNow(icon)
            half = max(half, abs(now.x) + Layout.iconHalf * now.size / Layout.besideIconSize + now.padding)
        }
        return 2 * half
    }

    /// Where the icon is now: during a change it travels, resizes and re-pads with the change's eased progress.
    private func iconNow(_ icon: Glyph) -> (x: Double, size: Double, padding: Double) {
        let to = Self.iconLayer(icon)
        guard let iconFrom, iconMix < 1 else { return (to.x, to.size, icon.place.padding) }
        let m = Self.easeInOutCubic(iconMix), from = Self.iconLayer(iconFrom)
        return (Self.lerp(from.x, to.x, m), Self.lerp(from.size, to.size, m), Self.lerp(iconFrom.place.padding, icon.place.padding, m))
    }

    /// The icon as a renderer layer, sized by where it sits.
    static func iconLayer(_ glyph: Glyph) -> Frame.IconLayer {
        let size = glyph.icon == .sparkle ? Layout.sparkleIconSize : glyph.place == .circle ? Layout.circleIconSize : Layout.besideIconSize
        return Frame.IconLayer(icon: glyph.icon, x: glyph.x, yaw: 0, size: size)
    }

    /// Keeps one live label: a new one fades in (after the bars have folded), the old one fades out.
    private mutating func synchronizeLabels(_ wanted: PlacedLabel?, wait: Bool) {
        if let live = labels.firstIndex(where: { !$0.leaving }) {
            if let wanted, labels[live].label == wanted.label {
                labels[live].x = wanted.x
                labels[live].waiting = wait && labels[live].fade == 0
                return
            }
            labels[live].leaving = true
            labels[live].fade = 1 - labels[live].fade
            labels[live].waiting = false
        }
        if let wanted { labels.append(LabelEntry(label: wanted.label, x: wanted.x, fade: 0, waiting: wait)) }
    }

    // MARK: Frame

    /// What to draw. Geometry is in points from the capsule's centre, x to the right and y down.
    public struct Frame: Sendable, Equatable {
        public struct Bars: Sendable, Equatable {
            public var values: [Double]
            public var x: Double
            public var visibility: [Double]
            public var dim: Double
            public var sink: Double
            public var shrink: Double
            public var reduceMotion: Bool
            public var alpha: Double
        }

        public struct IconLayer: Sendable, Equatable {
            public var icon: Icon
            /// The centre's x in points from the capsule's centre; the icon is always centred vertically.
            public var x: Double
            public var yaw: Double
            public var size: Double

            public init(icon: Icon, x: Double, yaw: Double, size: Double) {
                self.icon = icon
                self.x = x
                self.yaw = yaw
                self.size = size
            }
        }

        public struct Icons: Sendable, Equatable {
            public var a: IconLayer
            public var b: IconLayer
            /// The share of dots that show `b` rather than `a`.
            public var mix: Double
            public var presence: Double
            /// Where the waiting ring's lit arc has turned to, in turns clockwise from the top.
            public var spin: Double

            public init(a: IconLayer, b: IconLayer, mix: Double, presence: Double, spin: Double) {
                self.a = a
                self.b = b
                self.mix = mix
                self.presence = presence
                self.spin = spin
            }
        }

        public struct PlacedLabel: Sendable, Equatable {
            public var label: Label
            public var x: Double
            public var alpha: Double
        }

        public struct Countdown: Sendable, Equatable {
            public var remaining: Double
            public var hovered: Bool
            public var shown: Double
        }

        /// The capsule's width, at least the 50 pt circle.
        public var width: Double
        public var presence: Double
        /// The scale of arriving and leaving, from 94 % to 100 %.
        public var grow: Double
        public var bars: Bars?
        public var icons: Icons?
        public var labels: [PlacedLabel]
        public var countdown: Countdown?

        /// Equal keys draw the same picture at the given backing scale, so an unchanged key costs no frame.
        public func drawKey(scale: Double) -> [Double] {
            func round3(_ value: Double) -> Double { (value * 1000).rounded() }
            var key = [(width * scale * 4).rounded(), round3(presence)]
            if let bars {
                key += bars.values.map(round3) + bars.visibility.map(round3) + [bars.x, bars.dim, bars.sink, bars.shrink]
            } else {
                key.append(-1)
            }
            if let icons {
                for layer in [icons.a, icons.b] { key += [Double(layer.icon.rawValue), layer.x, layer.yaw, layer.size] }
                key += [icons.mix, icons.presence, icons.spin]
            } else {
                key.append(-2)
            }
            for placed in labels { key += [placed.x, round3(placed.alpha)] }
            if let countdown { key += [(countdown.remaining * Layout.copiedDuration * 30).rounded(), countdown.hovered ? 1 : 0, round3(countdown.shown)] }
            return key
        }
    }

    public func frame() -> Frame? {
        if state == .hidden && presence <= 0 { return nil }
        let width = max(Layout.circle, self.width)
        let leave = state == .hidden ? 0 : (lastScene?.leave ?? 0)
        let presence = self.presence * (1 - leave)
        let grow = reduceMotion ? 1 : Self.lerp(0.94, 1, Self.easeOutCubic(presence))
        var bars: Frame.Bars?
        if let barSource, barsShown > 0.001 {
            // A bar shows only where the capsule has room for it, so bars open outward with the capsule and are never
            // sheared by its edge.
            let visibility = (0..<Layout.barCount).map { index in
                Self.barReveal(barsShown, index, reduceMotion: reduceMotion)
                    * Self.clamp((width / 2 - abs(Self.barX(index, offset: barSource.x)) - 8) / 6)
            }
            bars = Frame.Bars(values: barSource.values, x: barSource.x, visibility: visibility, dim: barSource.dim,
                              sink: barSource.sink, shrink: barSource.shrink, reduceMotion: reduceMotion, alpha: presence)
        }
        var icons: Frame.Icons?
        if let icon, iconPresence > 0 {
            var a = Self.iconLayer(icon), b = a, mix = 0.0
            if let iconFrom, iconMix < 1 {
                // A change of icon: it travels to the new place while its dots swap one by one to the new solid, with a
                // slight tilt and back.
                let m = Self.easeInOutCubic(iconMix), from = Self.iconLayer(iconFrom)
                let x = Self.lerp(from.x, b.x, m), size = Self.lerp(from.size, b.size, m)
                let tilt = reduceMotion ? 0 : 0.55 * sin(Double.pi * m)
                a = Frame.IconLayer(icon: from.icon, x: x, yaw: from.yaw + tilt, size: size)
                b = Frame.IconLayer(icon: b.icon, x: x, yaw: b.yaw + tilt, size: size)
                mix = reduceMotion ? (m < 0.5 ? 0 : 1) : m
            } else if !reduceMotion {
                b.yaw += 0.95 * (1 - Self.easeOutCubic(iconAge / 0.75))
                a = b
            }
            // The waiting ring turns once every 1.1 s. It shows the load is alive, not how far it has got.
            let turn = icon.icon == .progressRing ? (icon.phase / Layout.ringTurn).truncatingRemainder(dividingBy: 1) : 0
            icons = Frame.Icons(a: a, b: b, mix: mix, presence: presence * icon.tone * Self.easeOutCubic(iconPresence),
                                spin: (turn * 96).rounded() / 96)
        }
        let placed = labels.map {
            Frame.PlacedLabel(label: $0.label, x: $0.x, alpha: presence * ($0.leaving ? 1 - $0.fade : $0.fade))
        }
        var countdown: Frame.Countdown?
        if state == .copied {
            // The countdown arrives with the key, never under the bars.
            let shown = max(0, labels.filter { !$0.leaving }.map(\.fade).max() ?? 0)
            countdown = Frame.Countdown(remaining: 1 - Self.clamp(age / Layout.copiedDuration), hovered: hovered, shown: shown)
        }
        return Frame(width: width, presence: presence, grow: grow, bars: bars, icons: icons, labels: placed, countdown: countdown)
    }

    // MARK: Curves

    static func clamp(_ value: Double, _ lower: Double = 0, _ upper: Double = 1) -> Double { min(upper, max(lower, value)) }
    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    public static func easeOutCubic(_ t: Double) -> Double { 1 - pow(1 - clamp(t), 3) }
    public static func easeInOutCubic(_ t: Double) -> Double {
        let t = clamp(t)
        return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }
}
