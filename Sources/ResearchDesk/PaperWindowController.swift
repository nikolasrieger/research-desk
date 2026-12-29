import AppKit
import CoreImage

/// AppKit gives sheets and popovers their own native windows, often after the
/// SwiftUI view's first update. Style those windows centrally instead of relying
/// on each presentation to contain a correctly timed representable anchor.
@MainActor final class PaperWindowController {
    static let shared = PaperWindowController()
    static let filterName = "ResearchDeskPaperStyle"
    static let textureIdentifier = NSUserInterfaceItemIdentifier("ResearchDeskPaperTexture")

    private struct Settings: Equatable {
        var enabled: Bool
        var tone: PaperTone
        var grain: Double
    }
    private var settings = Settings(enabled: false, tone: PaperTone(), grain: 0.35)
    private let windows: @MainActor () -> [NSWindow]
    private let observedWindows = NSHashTable<NSWindow>.weakObjects()
    private var treatments: [ObjectIdentifier: WindowTreatment] = [:]
    private var observers: [NSObjectProtocol] = []
    private var pendingRefresh = false
    private var running = false

    init(windows: @escaping @MainActor () -> [NSWindow] = { NSApplication.shared.windows }) {
        self.windows = windows
    }

    func configure(enabled: Bool, tone: PaperTone, grain: Double) {
        settings = Settings(enabled: enabled, tone: PaperTone(
            dimming: PaperTone.unit(tone.dimming, fallback: 0.55),
            warmth: PaperTone.unit(tone.warmth, fallback: 0.18),
            brightness: PaperTone.unit(tone.brightness, fallback: 1)), grain: PaperTone.unit(grain))
        start()
        refresh()
    }

    private func start() {
        guard !running else { return }
        running = true
        let names: [Notification.Name] = [
            NSApplication.didUpdateNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
            NSWindow.didUpdateNotification, NSWindow.didResizeNotification,
            NSWindow.didDeminiaturizeNotification, NSWindow.willBeginSheetNotification,
            NSWindow.didEndSheetNotification, NSWindow.willCloseNotification,
            NSPopover.willShowNotification, NSPopover.didShowNotification, NSPopover.didCloseNotification
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let nativeWindow = notification.object as? NSWindow
                let nativePopover = notification.object as? NSPopover
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let nativeWindow { self.observedWindows.add(nativeWindow) }
                    if let nativePopover,
                       let window = nativePopover.contentViewController?.view.window { self.observedWindows.add(window) }
                    self.scheduleRefresh()
                }
            })
        }
    }

    private func scheduleRefresh() {
        guard running, !pendingRefresh else { return }
        pendingRefresh = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingRefresh = false
            if self.running { self.refresh() }
        }
    }

    /// Called after native presentation/layout, and when saved settings change.
    /// A named filter prevents both duplicate tinting and stale "already applied"
    /// caches when SwiftUI replaces the host view or its backing layer.
    func refresh() {
        var candidates: [ObjectIdentifier: NSWindow] = [:]
        func collect(_ window: NSWindow) {
            let id = ObjectIdentifier(window)
            guard candidates[id] == nil else { return }
            candidates[id] = window
            for child in window.childWindows ?? [] { collect(child) }
            for sheet in window.sheets { collect(sheet) }
        }
        for window in windows() + observedWindows.allObjects { collect(window) }
        let visible = candidates.filter { $0.value.isVisible && $0.value.contentView != nil }
        for id in Array(treatments.keys) where visible[id] == nil {
            treatments.removeValue(forKey: id)?.restore()
        }
        for (id, window) in visible {
            let treatment = treatments[id] ?? WindowTreatment(window: window)
            treatments[id] = treatment
            treatment.apply(settings)
        }
    }

    func stop() {
        running = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        for treatment in treatments.values { treatment.restore() }
        treatments.removeAll()
        observedWindows.removeAllObjects()
    }

    @MainActor private final class WindowTreatment {
        weak var window: NSWindow?
        private weak var root: NSView?
        private let originalBackground: NSColor
        private let originalAppearance: NSAppearance?
        private var previous: Settings?
        private let texture = PaperGrainView()

        init(window: NSWindow) {
            self.window = window
            originalBackground = window.backgroundColor
            originalAppearance = window.appearance
            texture.identifier = PaperWindowController.textureIdentifier
            texture.wantsLayer = true
        }

        func apply(_ settings: Settings) {
            guard let window, let content = window.contentView else { return }
            if root !== content {
                removeFilter()
                texture.removeFromSuperview()
                root = content
                previous = nil
            }
            let desiredAppearance: NSAppearance.Name = settings.enabled ? .aqua : .darkAqua
            if window.appearance?.name != desiredAppearance { window.appearance = NSAppearance(named: desiredAppearance) }
            let installed = content.contentFilters.filter { $0.name == PaperWindowController.filterName }
            let filterIsCorrect = settings.enabled ? installed.count == 1 : installed.isEmpty
            let textureIsCorrect = settings.enabled && settings.grain > 0
                ? textureIsPlaced(over: content) && texture.contentFilters.count == 1 && texture.contentFilters.first?.name == PaperWindowController.filterName
                : texture.superview == nil
            guard previous != settings || !filterIsCorrect || !textureIsCorrect else { return }
            let changed = previous != settings
            previous = settings
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if changed || !filterIsCorrect {
                var filters = content.contentFilters.filter { $0.name != PaperWindowController.filterName }
                if settings.enabled {
                    content.wantsLayer = true
                    let filter = settings.tone.filter()
                    filter.name = PaperWindowController.filterName
                    filters.append(filter)
                }
                content.contentFilters = filters
            }
            window.backgroundColor = settings.enabled
                ? NSColor(srgbRed: settings.tone.white.x, green: settings.tone.white.y, blue: settings.tone.white.z, alpha: 1)
                : originalBackground
            if settings.enabled && settings.grain > 0, let container = content.superview {
                // NSHostingView owns its subviews. Use its common native parent,
                // as AppKit requires, and tint the sibling texture separately.
                texture.frame = container.convert(content.bounds, from: content)
                texture.autoresizingMask = [.width, .height]
                texture.alphaValue = settings.grain * 0.18
                if changed || texture.contentFilters.isEmpty {
                    let filter = settings.tone.filter()
                    filter.name = PaperWindowController.filterName
                    texture.contentFilters = [filter]
                }
                if !textureIsPlaced(over: content) {
                    container.addSubview(texture, positioned: .above, relativeTo: content)
                }
            } else {
                texture.removeFromSuperview()
                texture.contentFilters = []
            }
            CATransaction.commit()
        }

        private func textureIsPlaced(over content: NSView) -> Bool {
            guard let container = content.superview, texture.superview === container,
                  texture.frame == container.convert(content.bounds, from: content),
                  let contentIndex = container.subviews.firstIndex(of: content),
                  let textureIndex = container.subviews.firstIndex(of: texture) else { return false }
            return textureIndex > contentIndex
        }

        private func removeFilter() {
            guard let root else { return }
            let filters = root.contentFilters
            if filters.contains(where: { $0.name == PaperWindowController.filterName }) {
                root.contentFilters = filters.filter { $0.name != PaperWindowController.filterName }
            }
        }
        func restore() {
            removeFilter()
            texture.removeFromSuperview()
            texture.contentFilters = []
            window?.backgroundColor = originalBackground
            window?.appearance = originalAppearance
            root = nil
            previous = nil
        }
    }
}

/// Shared paper stock, drawn once per layout change with no input interception.
@MainActor private final class PaperGrainView: NSView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityIsIgnored() -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(patternImage: PaperStockTexture.tile).setFill()
        dirtyRect.fill()
    }
}
