import SwiftUI
import AppKit
import Combine

/// Pet definitions can share the same motion and interaction behavior.
struct DeskPet {
    let name: String
    let imageName: String
    let sippingImageName: String
    let isFestive: Bool

#if CHRISTMAS_PET
    static let teacupHedgehog = DeskPet(
        name: "Teacup hedgehog",
        imageName: "teacup-hedgehog-christmas-3d",
        sippingImageName: "teacup-hedgehog-christmas-3d-sipping",
        isFestive: true
    )
#elseif CARNIVAL_PET
    static let teacupHedgehog = DeskPet(
        name: "Teacup hedgehog",
        imageName: "teacup-hedgehog-carnival-3d",
        sippingImageName: "teacup-hedgehog-carnival-3d-sipping",
        isFestive: false
    )
#elseif EASTER_PET
    static let teacupHedgehog = DeskPet(
        name: "Teacup hedgehog",
        imageName: "teacup-hedgehog-easter-3d",
        sippingImageName: "teacup-hedgehog-easter-3d-sipping",
        isFestive: false
    )
#else
    static let teacupHedgehog = DeskPet(
        name: "Teacup hedgehog",
        imageName: "teacup-hedgehog-3d",
        sippingImageName: "teacup-hedgehog-3d-sipping",
        isFestive: false
    )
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

struct DeskPetView: View {
    let pet: DeskPet
    let isWorking: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    private var sceneActive: Bool { scenePhase == .active }
    @State private var petImage: NSImage?
    @State private var sippingImage: NSImage?
    @State private var reactionStarted: Date?
    @State private var interaction = 0

    private static let petWidth: CGFloat = 104
    private static let petHeight: CGFloat = 104
    private static let reactionDuration: TimeInterval = 1.4

    var body: some View {
        GeometryReader { geometry in
            let travel = max(0, (geometry.size.width - Self.petWidth) / 2 - 8)
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || !sceneActive)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let elapsed = reactionStarted.map { timeline.date.timeIntervalSince($0) }
                DeskPetStage(
                    walkBlend: isWorking && !reduceMotion ? 1 : 0,
                    time: time,
                    reactionElapsed: elapsed,
                    petImage: petImage,
                    sippingImage: sippingImage,
                    isFestive: pet.isFestive,
                    reduceMotion: reduceMotion,
                    travel: travel,
                    containerWidth: geometry.size.width,
                    petName: pet.name,
                    onInteract: {
                        reactionStarted = Date()
                        interaction += 1
                    }
                )
                .animation(.easeInOut(duration: 0.5), value: isWorking)
            }
        }
        .frame(height: Self.petHeight)
        .onAppear {
            if let url = Bundle.module.url(forResource: pet.imageName, withExtension: "png") {
                petImage = NSImage(contentsOf: url)
            }
            if let url = Bundle.module.url(forResource: pet.sippingImageName, withExtension: "png") {
                sippingImage = NSImage(contentsOf: url)
            }
        }
        .task(id: interaction) {
            guard interaction > 0 else { return }
            try? await Task.sleep(for: .seconds(Self.reactionDuration))
            guard !Task.isCancelled else { return }
            reactionStarted = nil
        }
    }
}

private struct DeskPetStage: View, @MainActor Animatable {
    var walkBlend: CGFloat
    let time: TimeInterval
    let reactionElapsed: TimeInterval?
    let petImage: NSImage?
    let sippingImage: NSImage?
    let isFestive: Bool
    let reduceMotion: Bool
    let travel: CGFloat
    let containerWidth: CGFloat
    let petName: String
    let onInteract: () -> Void

    var animatableData: CGFloat {
        get { walkBlend }
        set { walkBlend = newValue }
    }

    var body: some View {
        let patrol = Self.patrolState(time: time)
        let xOffset = walkBlend * patrol.position * travel
        let activeWalk = walkBlend * patrol.speed
        let mirror = walkBlend * (patrol.facing + 1) / 2
        let facingScaleX = 1 - 2 * mirror
        let turn = patrol.turn ?? 0
        let turnWeight = walkBlend * CGFloat(sin(turn * .pi))
        let turnShuffle = walkBlend * CGFloat(sin(turn * .pi * 2)) * 1.8
        let backStep = min(1, max(0, (turn - 0.08) / 0.38))
        let frontStep = min(1, max(0, (turn - 0.50) / 0.38))
        let backLift = walkBlend * CGFloat(sin(backStep * .pi)) * 2.5
        let frontLift = walkBlend * CGFloat(sin(frontStep * .pi)) * 2.5
        let turnFrom = patrol.turnFrom
        let backFacing = patrol.turn == nil ? facingScaleX : 1 - 2 * walkBlend * (turnFrom * (1 - Self.smoothstep(backStep)) + (1 - turnFrom) * Self.smoothstep(backStep))
        let frontFacing = patrol.turn == nil ? facingScaleX : 1 - 2 * walkBlend * (turnFrom * (1 - Self.smoothstep(frontStep)) + (1 - turnFrom) * Self.smoothstep(frontStep))

        // Organic click reaction: anticipation dip -> spring arc -> cushioned landing
        let react = Self.reactionState(elapsed: reactionElapsed, reduceMotion: reduceMotion)

        // Relaxed, non-metronomic breathing
        let breath: CGFloat = reduceMotion
            ? 0
            : CGFloat(sin(time * 1.55) * 0.7 + sin(time * 0.72) * 0.3) * 0.015

        // Soft cushioned step bounce only while actually moving
        let stridePhase = time * 7.6
        let rawStep = abs(sin(stridePhase))
        let walkBob = activeWalk * CGFloat(pow(rawStep, 1.35)) * 2.8
        let walkLean = activeWalk * patrol.facing * 0.032 + activeWalk * CGFloat(sin(stridePhase)) * 0.016

        // Smooth drinking progress when settled
        let isReacting = reactionElapsed != nil && (reactionElapsed ?? 0) < 1.4
        let sip = (reduceMotion || isReacting) ? 0 : Self.sipProgress(time: time) * (1 - walkBlend)

        let totalLift = react.lift + walkBob - turnWeight * 0.65
        let scaleX = 1.0 - breath * 0.4 + react.squashX + turnWeight * 0.018
        let scaleY = 1.0 + breath + react.squashY - sip * 0.015 - turnWeight * 0.018

        // Alternating gait offsets for articulated matte-clay feet
        let f1X = activeWalk * CGFloat(cos(stridePhase)) * 6.5 * patrol.facing
        let f1Y = activeWalk * CGFloat(min(0, sin(stridePhase))) * 4.5
        let f2X = activeWalk * CGFloat(cos(stridePhase + .pi)) * 6.5 * patrol.facing
        let f2Y = activeWalk * CGFloat(min(0, sin(stridePhase + .pi))) * 4.5

        Button(action: onInteract) {
            ZStack {
                // Soft ambient contact shadow
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.black.opacity(0.42 * max(0.35, 1 - totalLift / 26)),
                                Color.black.opacity(0)
                            ],
                            center: .center,
                            startRadius: 2,
                            endRadius: 32
                        )
                    )
                    .frame(width: 64 * max(0.7, 1 - totalLift / 48), height: 10 * max(0.7, 1 - totalLift / 48))
                    .offset(y: 44)

                // Back foot (behind lower body)
                Canvas { context, size in
                    let cx = size.width / 2
                    drawFoot(
                        in: &context,
                        center: CGPoint(x: cx - 10 * backFacing + f2X, y: 92 - react.lift + f2Y - backLift),
                        facing: facingScaleX
                    )
                }
                .allowsHitTesting(false)

                ZStack {
                    petLayer(sip: sip).opacity(1 - mirror)
                    petLayer(sip: sip).scaleEffect(x: -1, y: 1).opacity(mirror)
                }
                .frame(width: 96, height: 96)
                .scaleEffect(x: scaleX, y: scaleY, anchor: .bottom)
                .rotationEffect(.radians(Double(walkLean + turnShuffle * 0.009 - sip * 0.035 * patrol.facing)), anchor: .bottom)
                .offset(x: turnShuffle, y: -totalLift)

                // Front foot + rising steam + soft light twinkle + reaction heart
                Canvas { context, size in
                    let cx = size.width / 2
                    drawFoot(
                        in: &context,
                        center: CGPoint(x: cx + 7 * frontFacing + f1X, y: 92.5 - react.lift + f1Y - frontLift),
                        facing: facingScaleX
                    )

                    let steamOrigin = CGPoint(x: cx - facingScaleX * 11, y: 57 - totalLift - sip * 9)
                    if !reduceMotion {
                        drawSteam(in: &context, origin: steamOrigin)
                        if isFestive {
                            drawFairyGlow(in: &context, cx: cx, facing: facingScaleX, yOffset: -totalLift)
                        }
                    }
                    if let elapsed = reactionElapsed, elapsed < 1.4 {
                        drawReactionHeart(in: &context, centerX: cx, elapsed: elapsed, reduceMotion: reduceMotion)
                    }
                }
                .allowsHitTesting(false)
            }
            .frame(width: 110, height: 104)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(petName)
        .accessibilityHint("Click for a surprise")
        .help("Say hello to your desk pet")
        .position(x: containerWidth / 2 + xOffset, y: 52)
    }

    @ViewBuilder
    private func petLayer(sip: CGFloat) -> some View {
        ZStack {
            if let petImage {
                Image(nsImage: petImage).resizable().interpolation(.high).antialiased(true).scaledToFit()
            }
            if let sippingImage, sip > 0.005 {
                Image(nsImage: sippingImage).resizable().interpolation(.high).antialiased(true).scaledToFit().opacity(sip)
            }
        }
    }

    private static func smoothstep(_ t: Double) -> CGFloat {
        let c = max(0, min(1, t))
        return CGFloat(c * c * (3 - 2 * c))
    }

    private static func sipProgress(time: TimeInterval) -> CGFloat {
        let cycle = time.truncatingRemainder(dividingBy: 7.5)
        switch cycle {
        case 4.2..<4.85:
            return smoothstep((cycle - 4.2) / 0.65)
        case 4.85..<5.85:
            return 1.0
        case 5.85..<6.5:
            return 1.0 - smoothstep((cycle - 5.85) / 0.65)
        default:
            return 0.0
        }
    }

    private static func patrolState(time: TimeInterval) -> (position: CGFloat, speed: CGFloat, facing: CGFloat, turn: Double?, turnFrom: CGFloat) {
        let t = time.truncatingRemainder(dividingBy: 9.6)
        if t < 3.4 {
            let u = t / 3.4
            return (-1 + 2 * smoothstep(u), CGFloat(sin(u * .pi)), 1, nil, 1)
        } else if t < 4.8 {
            let u = min(1, max(0, (t - 3.68) / 0.86))
            let facing = 1 - 2 * smoothstep((u - 0.40) / 0.20)
            return (1, 0, facing, u, 1)
        } else if t < 8.2 {
            let u = (t - 4.8) / 3.4
            return (1 - 2 * smoothstep(u), CGFloat(sin(u * .pi)), -1, nil, 0)
        } else {
            let u = min(1, max(0, (t - 8.48) / 0.86))
            let facing = -1 + 2 * smoothstep((u - 0.40) / 0.20)
            return (-1, 0, facing, u, 0)
        }
    }

    private static func reactionState(elapsed: TimeInterval?, reduceMotion: Bool) -> (lift: CGFloat, squashX: CGFloat, squashY: CGFloat) {
        guard let t = elapsed, t >= 0, t < 1.4, !reduceMotion else {
            return (0, 0, 0)
        }
        if t < 0.10 {
            let u = CGFloat(sin((t / 0.10) * .pi / 2))
            return (-1.2 * u, 0.05 * u, -0.055 * u)
        } else if t < 0.60 {
            let u = (t - 0.10) / 0.50
            let arc = CGFloat(sin(u * .pi))
            return (13.0 * arc, -0.04 * arc, 0.055 * arc)
        } else if t < 0.88 {
            let u = (t - 0.60) / 0.28
            let damp = CGFloat(sin(u * .pi) * (1.0 - u * 0.5))
            return (0, 0.045 * damp, -0.045 * damp)
        }
        return (0, 0, 0)
    }

    private func drawFoot(in context: inout GraphicsContext, center: CGPoint, facing: CGFloat) {
        let w: CGFloat = 11.5
        let h: CGFloat = 6.2
        let rect = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        let path = Path(roundedRect: rect, cornerRadius: h / 2)
        context.fill(
            path,
            with: .radialGradient(
                Gradient(colors: [
                    Color(red: 0.87, green: 0.77, blue: 0.66),
                    Color(red: 0.58, green: 0.47, blue: 0.37)
                ]),
                center: CGPoint(x: center.x - 1.5 * facing, y: center.y - 1.5),
                startRadius: 0.5,
                endRadius: 6.5
            )
        )
    }

    private func drawSteam(in context: inout GraphicsContext, origin: CGPoint) {
        for i in 0..<2 {
            let progress = CGFloat((time * 0.38 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1.0))
            let alpha = sin(progress * .pi) * 0.24
            let xBase = origin.x + (i == 0 ? -2.0 : 2.0)
            let yStart = origin.y - progress * 14.0
            let drift = sin(progress * .pi * 2 + CGFloat(i)) * 2.2
            let wisp = Path { p in
                p.move(to: CGPoint(x: xBase + drift, y: yStart))
                p.addQuadCurve(
                    to: CGPoint(x: xBase - drift, y: yStart - 7.0),
                    control: CGPoint(x: xBase + drift * 1.3, y: yStart - 3.5)
                )
            }
            context.stroke(
                wisp,
                with: .color(Color.white.opacity(alpha)),
                style: StrokeStyle(lineWidth: 1.2, lineCap: .round)
            )
        }
    }

    private func drawFairyGlow(in context: inout GraphicsContext, cx: CGFloat, facing: CGFloat, yOffset: CGFloat) {
        let spots: [(CGFloat, CGFloat)] = [(-17, 62), (0, 65), (9, 63)]
        for (idx, spot) in spots.enumerated() {
            let pulse = 0.45 + 0.55 * sin(time * 2.1 + Double(idx) * 1.7)
            let pos = CGPoint(x: cx + spot.0 * facing, y: spot.1 + yOffset)
            context.fill(
                Path(ellipseIn: CGRect(x: pos.x - 4.5, y: pos.y - 4.5, width: 9, height: 9)),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1.0, green: 0.90, blue: 0.52).opacity(0.32 * pulse),
                        Color(red: 1.0, green: 0.78, blue: 0.25).opacity(0)
                    ]),
                    center: pos,
                    startRadius: 0,
                    endRadius: 4.5
                )
            )
        }
    }

    private func drawReactionHeart(in context: inout GraphicsContext, centerX: CGFloat, elapsed: TimeInterval, reduceMotion: Bool) {
        let t = max(0, min(1, elapsed / 1.4))
        let fade = t < 0.14 ? t / 0.14 : (t > 0.70 ? (1 - t) / 0.30 : 1.0)
        let rise: CGFloat = reduceMotion ? 0 : CGFloat(1 - pow(1 - t, 2)) * 14.0
        let scale: CGFloat = reduceMotion ? 1.0 : CGFloat(0.65 + 0.35 * sin(min(1, t * 2.5) * .pi / 2))

        var heartCtx = context
        heartCtx.translateBy(x: centerX + 14, y: 18 - rise)
        heartCtx.scaleBy(x: scale, y: scale)
        let heart = Path { p in
            p.move(to: CGPoint(x: 0, y: 4.2))
            p.addCurve(to: CGPoint(x: -6.0, y: -1.4), control1: CGPoint(x: -3.6, y: 2.2), control2: CGPoint(x: -6.0, y: 0.4))
            p.addArc(center: CGPoint(x: -3.0, y: -1.6), radius: 3.0, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            p.addArc(center: CGPoint(x: 3.0, y: -1.6), radius: 3.0, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            p.addCurve(to: CGPoint(x: 0, y: 4.2), control1: CGPoint(x: 6.0, y: 0.4), control2: CGPoint(x: 3.6, y: 2.2))
            p.closeSubpath()
        }
        heartCtx.fill(
            heart,
            with: .radialGradient(
                Gradient(colors: [
                    Color(red: 1.0, green: 0.54, blue: 0.62).opacity(fade),
                    Color(red: 0.85, green: 0.28, blue: 0.38).opacity(fade)
                ]),
                center: CGPoint(x: -1.5, y: -1.5),
                startRadius: 0.5,
                endRadius: 5.5
            )
        )
    }
}
