import SwiftUI
import AppKit
import Combine

/// Pet definitions can share the same motion and interaction behavior.
struct DeskPet {
    let name: String
    let sheetName: String
    let sippingSheetName: String?

#if CHRISTMAS_PET
    static let teacupHedgehog = DeskPet(name: "Teacup hedgehog", sheetName: "teacup-hedgehog-christmas-sheet", sippingSheetName: "teacup-hedgehog-christmas-sipping")
#else
    static let teacupHedgehog = DeskPet(name: "Teacup hedgehog", sheetName: "teacup-hedgehog-sheet", sippingSheetName: "teacup-hedgehog-sipping")
#endif
}

/// Watches every workspace, including conversations that are not currently visible.
struct DeskPetActivityView: View {
    let pet: DeskPet
    @ObservedObject var model: DeskModel
    @ObservedObject private var agents = BriefAgentStore.shared
    @State private var legacyRevision = 0

    var body: some View {
        let _ = legacyRevision
        let isWorking = model.projects.contains { agents.activity(for: $0) == .running }
            || model.sessions.values.contains { $0.started && !$0.ended }
        DeskPetView(pet: pet, isWorking: isWorking)
            .onReceive(Publishers.MergeMany(model.sessions.values.map { $0.objectWillChange })) { _ in
                // ObservableObject emits before the property changes; evaluate on the next turn.
                DispatchQueue.main.async { legacyRevision += 1 }
            }
    }
}

/// Sprite sheets have four walking poses on top and four reaction poses below.
/// The magenta key is removed once on load; frames are cached for the view lifetime.
enum DeskPetSprites {
    static func load(_ name: String, rows: Int = 2) -> [NSImage] {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png"),
              let source = NSImage(contentsOf: url),
              let image = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return [] }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let data = bytes.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: data.count, by: 4) {
                if data[i] > 220 && data[i + 1] < 35 && data[i + 2] > 220 {
                    data[i] = 0; data[i + 1] = 0; data[i + 2] = 0; data[i + 3] = 0
                }
            }
            guard let keyed = context.makeImage() else { return [] }
            return (0..<(4 * rows)).compactMap { index in
                let column = index % 4, row = index / 4
                let left = column * width / 4, right = (column + 1) * width / 4
                let cellTop = row * height / rows, cellBottom = (row + 1) * height / rows
                // Center tall cells in a square so idle and action sprites stay the same size.
                let cellHeight = cellBottom - cellTop
                let frameHeight = min(cellHeight, right - left)
                let top = cellTop + (cellHeight - frameHeight) / 2
                guard let frame = keyed.cropping(to: CGRect(x: left, y: top, width: right - left, height: frameHeight)) else { return nil }
                return NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
            }
        }
    }
}

struct DeskPetView: View {
    let pet: DeskPet
    let isWorking: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames: [NSImage] = []
    @State private var sippingFrames: [NSImage] = []
    @State private var reactionStarted: Date?
    @State private var interaction = 0

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: isWorking || reactionStarted != nil ? 1.0 / 24.0 : 0.25, paused: reduceMotion)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let travel = max(0, (geometry.size.width - 118) / 2 - 5)
                let phase = time * 0.7
                let walking = isWorking && !reduceMotion
                let x = walking ? CGFloat(sin(phase)) * travel : 0
                let facingLeft = walking && cos(phase) < 0
                let elapsed = reactionStarted.map { timeline.date.timeIntervalSince($0) }
                let useSipping = !walking && elapsed == nil && !reduceMotion && sippingFrames.count == 4
                let images = useSipping ? sippingFrames : frames
                let frame = useSipping ? Self.sippingFrame(time: time) : frameIndex(time: time, reactionElapsed: elapsed, walking: walking)
                Button {
                    reactionStarted = Date()
                    interaction += 1
                } label: {
                    if images.indices.contains(frame) {
                        Image(nsImage: images[frame])
                            .resizable().interpolation(.none).scaledToFit()
                            .frame(width: 118, height: 100)
                            .scaleEffect(x: facingLeft ? -1 : 1, y: 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(pet.name)
                .accessibilityHint("Click for a surprise")
                .help("Say hello to your desk pet")
                .position(x: geometry.size.width / 2 + x, y: 50)
            }
        }
        .frame(height: 100)
        .onAppear {
            frames = DeskPetSprites.load(pet.sheetName)
            if let name = pet.sippingSheetName { sippingFrames = DeskPetSprites.load(name, rows: 1) }
        }
        .task(id: interaction) {
            guard interaction > 0 else { return }
            try? await Task.sleep(for: .seconds(1.25))
            guard !Task.isCancelled else { return }
            reactionStarted = nil
        }
    }

    // A long rest between small, slow sips keeps the idle pet unobtrusive.
    static func sippingFrame(time: TimeInterval) -> Int {
        let phase = time.truncatingRemainder(dividingBy: 8)
        switch phase {
        case 5..<5.4: return 1
        case 5.4..<6.2: return 2
        case 6.2..<6.6: return 1
        default: return 0
        }
    }

    private func frameIndex(time: TimeInterval, reactionElapsed: TimeInterval?, walking: Bool) -> Int {
        if let elapsed = reactionElapsed {
            if reduceMotion { return 7 }
            switch elapsed {
            case ..<0.18: return 5
            case ..<0.55: return 6
            case ..<1.05: return 7
            default: return 4
            }
        }
        return walking ? Int(time * 5) % 4 : 4
    }
}
