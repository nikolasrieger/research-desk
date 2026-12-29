import SwiftUI
import AppKit
import CoreImage
import SwiftTerm

/// A single luminance-to-ink transform for the entire native view hierarchy.
/// Keeping this below SwiftUI's drawing boundary also includes WKWebView, PDFKit,
/// video layers, and SwiftTerm, without raster snapshots or document mutations.
enum PaperPreset: String, CaseIterable, Identifiable {
    case white, paper, warm, amber, ember, red
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var temperature: Double {
        switch self {
        case .white: 0
        case .paper: 0.18
        case .warm: 0.40
        case .amber: 0.60
        case .ember: 0.82
        case .red: 1
        }
    }
    var chroma: SIMD3<Double> {
        switch self {
        case .white: SIMD3(1, 1, 1)
        case .paper: SIMD3(1, 0.985, 0.93)
        case .warm: SIMD3(1, 0.83, 0.62)
        case .amber: SIMD3(1, 0.64, 0.24)
        case .ember: SIMD3(1, 0.32, 0.045)
        case .red: SIMD3(1, 0, 0)
        }
    }
    static func title(at temperature: Double) -> String {
        allCases.min(by: { abs($0.temperature - temperature) < abs($1.temperature - temperature) })?.title ?? "Paper"
    }
}

/// Maps luminance to a fixed chromatic axis. Red uses zero blue and green
/// for paper AND ink, rather than leaving a blue pedestal in dark pixels.
struct PaperTone {
    var dimming: Double = 0.55
    var warmth: Double = 0.18
    var brightness: Double = 1
    static func unit(_ value: Double, fallback: Double = 0) -> Double {
        value.isFinite ? min(1, max(0, value)) : fallback
    }
    var chroma: SIMD3<Double> {
        let temperature = Self.unit(warmth, fallback: 0.18)
        let stops = PaperPreset.allCases
        for index in 1..<stops.count where temperature <= stops[index].temperature {
            let first = stops[index - 1], second = stops[index]
            let fraction = (temperature - first.temperature) / (second.temperature - first.temperature)
            return first.chroma + (second.chroma - first.chroma) * fraction
        }
        return PaperPreset.red.chroma
    }
    var white: SIMD3<Double> {
        let level = (0.98 - Self.unit(dimming, fallback: 0.55) * 0.28) * Self.unit(brightness, fallback: 1)
        return chroma * level
    }
    var ink: SIMD3<Double> { white * 0.06 }

    func map(red: Double, green: Double, blue: Double, alpha: Double = 1) -> SIMD3<Double> {
        let luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722
        return (white - ink) * luminance + ink * alpha
    }

    func filter() -> CIFilter {
        let filter = CIFilter(name: "CIColorMatrix")!
        // Core Animation evaluates this matrix in linear light. Convert the
        // intended paper/ink endpoints from sRGB so blacks stay ink-dark rather
        // than being lifted to gray by the compositor's output transfer curve.
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let paper = SIMD3(linear(white.x), linear(white.y), linear(white.z))
        let black = SIMD3(linear(ink.x), linear(ink.y), linear(ink.z))
        let span = paper - black
        for (index, key) in ["inputRVector", "inputGVector", "inputBVector"].enumerated() {
            filter.setValue(CIVector(x: span[index] * 0.2126, y: span[index] * 0.7152,
                                     z: span[index] * 0.0722, w: black[index]), forKey: key)
        }
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")
        return filter
    }
}

/// Clock times are local wall-clock minutes, so scheduling follows travel,
/// daylight saving changes, sleep, and wake without accumulating timer drift.
struct PaperDaySchedule {
    var day = 7 * 60
    var evening = 18 * 60
    var night = 22 * 60
    var transition = 30
    var isValid: Bool {
        let times = [day, evening, night]
        return times.allSatisfy { (0..<1440).contains($0) } && Set(times).count == 3
    }
    func temperature(at date: Date, calendar: Calendar = .current, fallback: Double = 0.18) -> Double {
        guard isValid else { return fallback }
        let components = calendar.dateComponents([.hour, .minute, .second], from: date)
        let minute = Double((components.hour ?? 0) * 60 + (components.minute ?? 0)) + Double(components.second ?? 0) / 60
        let stops = [(day, PaperPreset.paper.temperature), (evening, PaperPreset.amber.temperature), (night, PaperPreset.red.temperature)]
            .sorted { $0.0 < $1.0 }
        let index = stops.lastIndex(where: { Double($0.0) <= minute }) ?? 2
        let previous = stops[(index + 2) % 3]
        let current = stops[index]
        let next = stops[(index + 1) % 3]
        let elapsed = (minute - Double(current.0) + 1440).truncatingRemainder(dividingBy: 1440)
        let gap = (next.0 - current.0 + 1440) % 1440
        let duration = Double(max(1, min(max(1, transition), gap)))
        let fraction = min(1, elapsed / duration)
        return previous.1 + (current.1 - previous.1) * fraction
    }
}

/// Shared preference bindings keep all Research Desk and preview windows in sync.
/// The former narrow warmth slider is intentionally a separate preference:
/// its midpoint meant a slight tint, not the amber midpoint of the new range.
@propertyWrapper struct PaperPreferences: DynamicProperty {
    @AppStorage("paperTemperature", store: UserDefaults(suiteName: WorkspaceStorage.domain)) var temperature = 0.18
    @AppStorage("paperDimming", store: UserDefaults(suiteName: WorkspaceStorage.domain)) var dimming = 0.55
    @AppStorage("paperBrightness", store: UserDefaults(suiteName: WorkspaceStorage.domain)) var brightness = 1.0
    @AppStorage("paperGrain", store: UserDefaults(suiteName: WorkspaceStorage.domain)) var grain = 0.35
    @AppStorage("paperAutomatic", store: UserDefaults(suiteName: WorkspaceStorage.domain)) var automatic = false
    @AppStorage("paperDayMinute", store: UserDefaults(suiteName: WorkspaceStorage.domain)) var day = 7 * 60
    @AppStorage("paperEveningMinute", store: UserDefaults(suiteName: WorkspaceStorage.domain)) var evening = 18 * 60
    @AppStorage("paperNightMinute", store: UserDefaults(suiteName: WorkspaceStorage.domain)) var night = 22 * 60
    var wrappedValue: Self { get { self } set { self = newValue } }
    var projectedValue: Self { get { self } set { self = newValue } }
    var schedule: PaperDaySchedule { PaperDaySchedule(day: day, evening: evening, night: night) }
    func tone(at date: Date) -> PaperTone {
        PaperTone(dimming: dimming, warmth: automatic ? schedule.temperature(at: date, fallback: temperature) : temperature, brightness: brightness)
    }
    func reset() {
        temperature = 0.18; dimming = 0.55; brightness = 1; grain = 0.35
        automatic = false; day = 7 * 60; evening = 18 * 60; night = 22 * 60
    }
}

private struct PaperScreenModifier: ViewModifier {
    @AppStorage("paperAppearance", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var enabled = false
    @PaperPreferences private var preferences
    func body(content: Content) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content.background(PaperWindowTreatment(enabled: enabled, tone: preferences.tone(at: context.date), grain: preferences.grain)
                .frame(width: 0, height: 0).accessibilityHidden(true))
        }
    }
}
private struct DeskAppearanceModifier: ViewModifier {
    @AppStorage("paperAppearance", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var enabled = false
    func body(content: Content) -> some View { content.preferredColorScheme(enabled ? .light : .dark) }
}

extension View {
    func deskAppearance() -> some View { modifier(DeskAppearanceModifier()) }
    func paperScreen() -> some View { modifier(PaperScreenModifier()) }
}

private struct PaperWindowTreatment: NSViewRepresentable {
    let enabled: Bool
    let tone: PaperTone
    let grain: Double

    final class Anchor: NSView {
        var enabled = false
        var tone = PaperTone()
        var grain = 0.35
        private weak var target: NSView?
        private weak var styledWindow: NSWindow?
        private var originalWindowBackground: NSColor?
        private var originalFilters: [CIFilter] = []
        private var previous: [Double] = []
        private let texture = PaperGrainView()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        func apply() {
            guard let root = window?.contentView else { return }
            if target !== root {
                detach()
                target = root
                styledWindow = window
                originalWindowBackground = window?.backgroundColor
                root.wantsLayer = true
                originalFilters = root.contentFilters
            }
            let settings = [enabled ? 1.0 : 0.0, tone.dimming, tone.warmth, tone.brightness, grain]
            guard settings != previous else { return }
            previous = settings
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            root.contentFilters = enabled ? originalFilters + [tone.filter()] : originalFilters
            if enabled {
                styledWindow?.backgroundColor = NSColor(srgbRed: tone.white.x, green: tone.white.y, blue: tone.white.z, alpha: 1)
            } else {
                if let originalWindowBackground { styledWindow?.backgroundColor = originalWindowBackground }
            }
            if enabled && grain > 0 {
                texture.frame = root.bounds
                texture.autoresizingMask = [.width, .height]
                texture.alphaValue = PaperTone.unit(grain) * 0.18
                if texture.superview !== root { root.addSubview(texture, positioned: .above, relativeTo: nil) }
            } else { texture.removeFromSuperview() }
            CATransaction.commit()
        }
        func detach() {
            target?.contentFilters = originalFilters
            if let originalWindowBackground { styledWindow?.backgroundColor = originalWindowBackground }
            styledWindow = nil
            texture.removeFromSuperview()
            target = nil
            previous = []
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.enabled = enabled; view.tone = tone; view.grain = grain
        view.apply()
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }
}

/// A cached, seamless cotton-paper stock. It stays still as content scrolls,
/// requires no capture or animation, and lets all input pass to the content.
private final class PaperGrainView: NSView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityIsIgnored() -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(patternImage: PaperStockTexture.tile).setFill()
        dirtyRect.fill()
    }
}

struct PaperDisplaySettings: View {
    @PaperPreferences private var preferences
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paper-style").font(.system(size: 17, design: .serif))
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Color")
                        Spacer()
                        Text(PaperPreset.title(at: preferences.tone(at: context.date).warmth))
                            .foregroundStyle(DeskStyle.muted)
                    }.font(DeskTypography.control)
                    Slider(value: Binding(
                        get: { preferences.tone(at: context.date).warmth },
                        set: { preferences.temperature = $0; preferences.automatic = false }), in: 0...1)
                        .accessibilityLabel("Paper color from white to red")
                        .help("Move continuously from white through warm amber to red. Moving the slider selects manual color.")
                    HStack { Text("White"); Spacer(); Text("Warm"); Spacer(); Text("Red") }
                        .font(DeskTypography.small).foregroundStyle(DeskStyle.muted)
                }
            }
            adjustment("Brightness", value: preferences.$brightness, range: 0.15...1)
            adjustment("Matte", value: preferences.$dimming)
            adjustment("Texture", value: preferences.$grain)
            Divider()
            Toggle("Schedule", isOn: preferences.$automatic)
                .font(DeskTypography.control)
            if preferences.automatic {
                HStack(spacing: 12) {
                    clock("Day", minutes: preferences.$day)
                    clock("Evening", minutes: preferences.$evening)
                    clock("Night", minutes: preferences.$night)
                    Spacer(minLength: 0)
                }
                if !preferences.schedule.isValid {
                    Text("Use different times.").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                }
            }
            Button("Reset") { preferences.reset() }.font(DeskTypography.caption)
        }
        .foregroundStyle(DeskStyle.controlText)
    }
    private func adjustment(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = 0...1) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(value.wrappedValue, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    .foregroundStyle(DeskStyle.muted)
            }.font(DeskTypography.control)
            Slider(value: value, in: range).accessibilityLabel(title)
        }
    }
    private func clock(_ title: String, minutes: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(DeskTypography.small).foregroundStyle(DeskStyle.muted)
            DatePicker(title, selection: Binding(
                get: { Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
                set: { date in
                    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                    minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                }), displayedComponents: .hourAndMinute).labelsHidden().datePickerStyle(.field)
        }
    }
}

/// Restores the actual session's colors when paper is turned off, without
/// restarting its process, clearing scrollback, or changing terminal contents.
@MainActor final class PaperTerminalPalette {
    private var applied = false
    private var foreground: NSColor?
    private var background: NSColor?
    private var caret: NSColor?
    private var caretText: NSColor?
    private var selection: NSColor?
    private var originalInkOnPaper = false
    func apply(to terminal: LocalProcessTerminalView, paper: Bool) {
        guard applied != paper else { return }
        applied = paper
        if paper {
            foreground = terminal.nativeForegroundColor; background = terminal.nativeBackgroundColor
            caret = terminal.caretColor; caretText = terminal.caretTextColor
            selection = terminal.selectedTextBackgroundColor
            originalInkOnPaper = terminal.inkOnPaper
            terminal.inkOnPaper = true
            terminal.nativeForegroundColor = NSColor(white: 0.12, alpha: 1)
            terminal.nativeBackgroundColor = NSColor(white: 0.91, alpha: 1)
            terminal.caretColor = NSColor(white: 0.20, alpha: 1)
            terminal.caretTextColor = NSColor(white: 0.91, alpha: 1)
            terminal.selectedTextBackgroundColor = NSColor(white: 0.68, alpha: 1)
        } else {
            terminal.inkOnPaper = originalInkOnPaper
            if let foreground { terminal.nativeForegroundColor = foreground }
            if let background { terminal.nativeBackgroundColor = background }
            if let caret { terminal.caretColor = caret }
            terminal.caretTextColor = caretText
            if let selection { terminal.selectedTextBackgroundColor = selection }
        }
        terminal.needsDisplay = true
    }
}
