import ImageIO
import QuartzCore
import SwiftUI
import UIKit

struct ExerciseThumbnailView: View {
    let illustration: ExerciseIllustrationKey
    let equipment: ExerciseEquipment
    var size: CGFloat = 52
    var animated: Bool = false
    /// A finite count lets the screen stop redrawing once the demo has played.
    var loops: Float = .infinity
    // Nil follows the system settings until someone explicitly plays or pauses a demo.
    var playbackOverride: Bool? = nil

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var autoPlayImages
    @AppStorage(AppTheme.storageKey) private var theme = AppThemeOption.appDefault.rawValue

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    private var isLightTheme: Bool {
        theme == AppThemeOption.light.rawValue
    }

    private var targetPixels: Int {
        max(1, Int((size * displayScale).rounded(.up)))
    }

    @State private var poster: (key: String, image: UIImage)?

    @concurrent
    private static func renderPoster(illustration: ExerciseIllustrationKey, equipment: ExerciseEquipment,
                                     pixels: Int, isLightTheme: Bool, accent: CGColor) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let extent = CGSize(width: pixels, height: pixels)

        let firstFrame = ExerciseAnimationStore.staticFrame(for: illustration, maxPixels: min(pixels, 256))
        let image = UIGraphicsImageRenderer(size: extent, format: format).image { renderer in
            let context = renderer.cgContext
            context.scaleBy(x: extent.width / 100, y: extent.height / 100)
            let artwork = ExerciseArtwork(
                context: context,
                light: isLightTheme,
                accent: accent
            )
            if let firstFrame {
                artwork.drawTileBackdrop {
                    let inset: CGFloat = 4
                    let drawRect = CGRect(x: inset, y: inset, width: 100 - inset * 2, height: 100 - inset * 2)
                    context.interpolationQuality = .high
                    context.saveGState()
                    context.translateBy(x: 0, y: 100)
                    context.scaleBy(x: 1, y: -1)
                    context.draw(firstFrame, in: drawRect)
                    context.restoreGState()
                }
            } else {
                artwork.drawPlaceholder(illustration.hasFormPreview ? .placeholder(for: equipment) : illustration)
            }
        }
        return image
    }

    var body: some View {
        let pixels = targetPixels
        let key = "poster/\(illustration.rawValue)/\(equipment.rawValue)/\(theme)/\(pixels)"
        let image = poster?.key == key ? poster?.image : Self.cache.object(forKey: key as NSString)
        Group {
            if let image {
                if animated, illustration.hasFormPreview, playbackOverride != nil || (!reduceMotion && autoPlayImages) {
                    ExercisePlayback(
                        illustration: illustration, size: size, pixels: min(pixels, 256),
                        isLight: isLightTheme, poster: image, paused: playbackOverride == false, loops: loops
                    )
                    .id(illustration)
                } else {
                    Image(uiImage: image).renderingMode(.original).resizable()
                }
            } else {
                ExerciseTileBackdropView(size: size, isLight: isLightTheme)
            }
        }
        .task(id: key) {
            if let image {
                if poster?.key != key { poster = (key, image) }
                return
            }
            guard let rendered = await Self.renderPoster(
                illustration: illustration, equipment: equipment, pixels: pixels,
                isLightTheme: isLightTheme, accent: UIColor(AppTheme.accentColor).cgColor
            ), !Task.isCancelled else { return }
            Self.cache.setObject(rendered, forKey: key as NSString, cost: pixels * pixels * 4)
            poster = (key, rendered)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Keep list rows still. Only a visible preview owns a cancellable decode task.
private struct ExercisePlayback: View {
    let illustration: ExerciseIllustrationKey
    let size: CGFloat
    let pixels: Int
    let isLight: Bool
    let poster: UIImage
    let paused: Bool
    let loops: Float
    @Environment(\.displayScale) private var displayScale
    @State private var decoded: DecodedExerciseAnimation?

    var body: some View {
        ZStack {
            if let decoded {
                ExerciseTileBackdropView(size: size, isLight: isLight)
                ExerciseAnimationLayer(
                    animation: decoded,
                    cacheKey: "\(illustration.rawValue)/\(pixels)",
                    scale: displayScale, paused: paused, loops: loops
                )
                .padding(size * 0.04)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.20, style: .continuous))
            } else {
                Image(uiImage: poster).renderingMode(.original).resizable()
            }
        }
        .task(id: pixels) {
            let animation = await ExerciseAnimationStore.animation(for: illustration, maxPixels: pixels)
            guard !Task.isCancelled else { return }
            decoded = animation
        }
    }
}

private struct ExerciseTileBackdropView: View {
    let size: CGFloat
    let isLight: Bool

    var body: some View {
        let radius = size * 0.22
        let colors: [Color] = isLight
            ? [Color(white: 0.98), Color(white: 0.94), Color(white: 0.89)]
            : [Color(white: 0.22), Color(white: 0.19), Color(white: 0.17)]
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: UnitPoint(x: 0.18, y: 0.01), endPoint: UnitPoint(x: 0.78, y: 0.99)))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color(white: isLight ? 0.79 : 0.34), lineWidth: max(0.75, size * 0.011))
            )
            .padding(size * 0.01)
    }
}

private final class DecodedExerciseAnimation: Sendable {
    let frames: [CGImage]
    let keyTimes: [NSNumber]
    let totalDuration: CFTimeInterval

    init(frames: [CGImage], keyTimes: [NSNumber], totalDuration: CFTimeInterval) {
        self.frames = frames
        self.keyTimes = keyTimes
        self.totalDuration = totalDuration
    }
}

private enum ExerciseAnimationStore {
    private static let byteBudget = 8 * 1024 * 1024
    private static let animationCache: NSCache<NSString, DecodedExerciseAnimation> = {
        let cache = NSCache<NSString, DecodedExerciseAnimation>()
        cache.countLimit = 10
        cache.totalCostLimit = byteBudget
        return cache
    }()

    static func resourceURL(for key: ExerciseIllustrationKey) -> URL? {
        guard key.hasFormPreview else { return nil }
        return Bundle.main.url(forResource: key.rawValue, withExtension: "webp", subdirectory: "ExerciseAnimations")
            ?? Bundle.main.url(forResource: key.rawValue, withExtension: "webp")
    }

    static func staticFrame(for key: ExerciseIllustrationKey, maxPixels: Int) -> CGImage? {
        guard let url = resourceURL(for: key),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixels),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @concurrent
    static func animation(for key: ExerciseIllustrationKey, maxPixels: Int) async -> DecodedExerciseAnimation? {
        let clampedPixels = max(64, min(maxPixels, 256))
        let cacheKey = "\(key.rawValue)/\(clampedPixels)" as NSString
        if let cached = animationCache.object(forKey: cacheKey) {
            return cached
        }
        guard let url = resourceURL(for: key),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let count = CGImageSourceGetCount(source)
        guard count > 1, !Task.isCancelled else { return nil }
        // Bound each full sequence, including the longer compound and alternating movements.
        let frameLimit = Int(sqrt(Double(byteBudget / (4 * count)))) / 16 * 16

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: min(clampedPixels, frameLimit),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]

        var frames: [CGImage] = []
        var durations: [CFTimeInterval] = []
        frames.reserveCapacity(count)
        durations.reserveCapacity(count)

        for index in 0..<count {
            guard !Task.isCancelled,
                  let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                return nil
            }
            frames.append(frame)
            durations.append(frameDelay(at: index, in: source))
        }
        guard !Task.isCancelled else { return nil }

        let total = max(0.2, durations.reduce(0, +))
        var keyTimes: [NSNumber] = [0]
        var elapsed: CFTimeInterval = 0
        for duration in durations {
            elapsed += duration
            keyTimes.append(NSNumber(value: min(1.0, elapsed / total)))
        }

        let decoded = DecodedExerciseAnimation(frames: frames, keyTimes: keyTimes, totalDuration: total)
        let cost = frames.reduce(0) { $0 + $1.bytesPerRow * $1.height }
        animationCache.setObject(decoded, forKey: cacheKey, cost: cost)
        return decoded
    }

    private static func frameDelay(at index: Int, in source: CGImageSource) -> CFTimeInterval {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let webPProps = properties[kCGImagePropertyWebPDictionary] as? [CFString: Any] else {
            return 0.15
        }
        let raw = (webPProps[kCGImagePropertyWebPUnclampedDelayTime] as? Double)
            ?? (webPProps[kCGImagePropertyWebPDelayTime] as? Double)
            ?? 0.15
        return raw < 0.02 ? 0.12 : raw
    }
}

/// Core Animation handles frame timing, including holds between movements.
private struct ExerciseAnimationLayer: UIViewRepresentable {
    let animation: DecodedExerciseAnimation
    let cacheKey: String
    let scale: CGFloat
    let paused: Bool
    let loops: Float

    final class HostView: UIView {
        let imageLayer = CALayer()
        var currentKey: String?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            imageLayer.contentsGravity = .resizeAspect
            layer.addSublayer(imageLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.frame = bounds
            CATransaction.commit()
        }

        func configure(animation: DecodedExerciseAnimation, key: String, scale: CGFloat, loops: Float) {
            imageLayer.contentsScale = scale
            guard currentKey != key || imageLayer.animation(forKey: "exerciseAnimation") == nil else {
                return
            }
            currentKey = key
            imageLayer.removeAnimation(forKey: "exerciseAnimation")
            imageLayer.contents = animation.frames.first

            guard animation.frames.count > 1 else { return }
            let keyframe = CAKeyframeAnimation(keyPath: "contents")
            keyframe.values = animation.frames
            keyframe.keyTimes = animation.keyTimes
            keyframe.duration = animation.totalDuration
            keyframe.calculationMode = .discrete
            keyframe.repeatCount = loops
            keyframe.isRemovedOnCompletion = false
            imageLayer.add(keyframe, forKey: "exerciseAnimation")
        }

        // Freeze the layer's local clock so resume continues at the inspected frame.
        func setPaused(_ paused: Bool) {
            guard paused != (imageLayer.speed == 0) else { return }
            if paused {
                let position = imageLayer.convertTime(CACurrentMediaTime(), from: nil)
                imageLayer.speed = 0
                imageLayer.timeOffset = position
            } else {
                let position = imageLayer.timeOffset
                imageLayer.speed = 1
                imageLayer.timeOffset = 0
                imageLayer.beginTime = 0
                imageLayer.beginTime = imageLayer.convertTime(CACurrentMediaTime(), from: nil) - position
            }
        }

        func stop() {
            imageLayer.removeAllAnimations()
            imageLayer.contents = nil
            currentKey = nil
        }
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.configure(animation: animation, key: cacheKey, scale: scale, loops: loops)
        view.setPaused(paused)
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        uiView.configure(animation: animation, key: cacheKey, scale: scale, loops: loops)
        uiView.setPaused(paused)
    }

    static func dismantleUIView(_ uiView: HostView, coordinator: ()) {
        uiView.stop()
    }
}

struct ExerciseFormPreview<Background: View, Details: View>: View {
    let name: String
    let illustration: ExerciseIllustrationKey
    let equipment: ExerciseEquipment
    let background: Background
    @ViewBuilder let details: () -> Details
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var autoPlayImages
    @State private var playbackOverride: Bool?

    private var autoPlay: Bool { !reduceMotion && autoPlayImages }
    private var playing: Bool { playbackOverride ?? autoPlay }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ExerciseThumbnailView(
                        illustration: illustration, equipment: equipment, size: 204,
                        animated: true, playbackOverride: playbackOverride
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(name)
                    .accessibilityIdentifier("exercise.preview.\(illustration.rawValue)")
                    VStack(spacing: 4) {
                        Text(name)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(AppTheme.textColor)
                        details()
                        if !illustration.hasFormPreview {
                            Text("No form demo available")
                                .font(.footnote)
                                .foregroundStyle(AppTheme.secondaryTextColor)
                        }
                    }
                    .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(background.ignoresSafeArea())
            .navigationTitle(illustration.hasFormPreview ? "Form Preview" : "Exercise Details")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: autoPlay) { _, _ in playbackOverride = nil }
            .toolbar {
                if illustration.hasFormPreview {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            playbackOverride = !playing
                        } label: {
                            Label(playing ? "Pause animation" : "Play animation",
                                  systemImage: playing ? "pause.fill" : "play.fill")
                        }
                        .accessibilityIdentifier("exercise.preview.playback")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(436), .large])
        .presentationDragIndicator(.visible)
    }
}

struct WorkoutExerciseThumbnail: View {
    let name: String
    let art: (equipment: ExerciseEquipment, illustration: ExerciseIllustrationKey)
    @State private var showingPreview = false

    private var tile: some View {
        ExerciseThumbnailView(illustration: art.illustration, equipment: art.equipment, size: 34)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    var body: some View {
        if art.illustration.hasFormPreview {
            Button { showingPreview = true } label: {
                tile
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-5)
            .accessibilityLabel("Preview form for \(name)")
            .sheet(isPresented: $showingPreview) {
                ExerciseFormPreview(
                    name: name, illustration: art.illustration, equipment: art.equipment,
                    background: AppTheme.gradientWorkouts
                ) { EmptyView() }
            }
        } else {
            tile
        }
    }
}

/// Read-only artwork lookup for rows outside the picker (workout headers, template rows).
/// Applies this iPhone's equipment tag; never writes to SwiftData or preferences.
@MainActor
enum ExerciseCatalogArtwork {
    static func resolve(
        name: String, storedMuscleGroup: String, workoutEquipment: [String] = []
    ) -> (equipment: ExerciseEquipment, illustration: ExerciseIllustrationKey) {
        let group = ExerciseCatalogMetadata.displayMuscleGroup(name: name, storedGroup: storedMuscleGroup)
        let override = ExerciseCatalogPreferencesStore.shared.equipmentOverride(for: ExerciseCatalogMetadata.normalize(name))
        return ExerciseCatalogMetadata.resolve(
            name: name, muscleGroup: group, equipmentOverride: override, workoutEquipment: workoutEquipment
        )
    }
}

// The artwork is composed on a 100-unit tile. The endpoints are anatomical
// landmarks, so the same cut of shirt, shorts and shoes follows each pose.
private typealias Landmark = (x: CGFloat, y: CGFloat)
private typealias JointPair = (bend: Landmark, end: Landmark)

private struct ExerciseArtwork {
    let context: CGContext
    let light: Bool
    let accent: CGColor

    private enum Finish: CaseIterable { case skin, farSkin, jersey, shorts, shoe, steel, pad, weight }

    private static func grey(_ value: CGFloat) -> CGColor {
        CGColor(srgbRed: value, green: value, blue: value, alpha: 1)
    }

    private func point(_ p: Landmark) -> CGPoint { CGPoint(x: p.x, y: p.y) }

    private func offset(_ p: Landmark, _ x: CGFloat, _ y: CGFloat) -> Landmark { (p.x + x, p.y + y) }

    private static func shading(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    }

    private func gradient(_ path: CGPath, _ gradient: CGGradient, from: CGPoint, to: CGPoint) {
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(gradient, start: from, end: to,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    private static let darkFinishes = Dictionary(uniqueKeysWithValues: Finish.allCases.map { ($0, material($0, light: false)) })
    private static let lightFinishes = Dictionary(uniqueKeysWithValues: Finish.allCases.map { ($0, material($0, light: true)) })
    private static let darkTile = shading([0.22, 0.19, 0.17].map(grey))
    private static let lightTile = shading([0.98, 0.94, 0.89].map(grey))

    private static func material(_ finish: Finish, light: Bool) -> CGGradient {
        let tones: [CGFloat]
        switch finish {
        case .skin: tones = light ? [0.82, 0.62, 0.44] : [0.95, 0.84, 0.64]
        case .farSkin: tones = light ? [0.62, 0.48, 0.32] : [0.72, 0.60, 0.46]
        case .jersey: tones = light ? [0.65, 0.44, 0.24] : [0.94, 0.82, 0.56]
        case .shorts: tones = light ? [0.38, 0.24, 0.14] : [0.46, 0.34, 0.24]
        case .shoe: tones = [0.85, 0.62, 0.36]
        case .steel: tones = light ? [0.52, 0.37, 0.20] : [0.54, 0.40, 0.26]
        case .pad: tones = light ? [0.40, 0.26, 0.16] : [0.44, 0.31, 0.21]
        case .weight:
            return shading([grey(1).copy(alpha: 0.34)!, grey(1).copy(alpha: 0)!, grey(0).copy(alpha: 0.36)!])
        }
        return shading(tones.map(grey))
    }

    private func surface(_ path: CGPath, _ finish: Finish) {
        let bounds = path.boundingBoxOfPath
        if finish == .weight {
            context.setFillColor(accent)
            context.addPath(path)
            context.fillPath()
        }
        let material = (light ? Self.lightFinishes : Self.darkFinishes)[finish]!
        gradient(path, material, from: CGPoint(x: bounds.minX, y: bounds.minY),
                 to: CGPoint(x: bounds.maxX, y: bounds.midY + bounds.height * 0.25))
    }

    private func oval(_ p: Landmark, _ rx: CGFloat, _ ry: CGFloat, _ finish: Finish) {
        surface(CGPath(ellipseIn: CGRect(x: p.x-rx, y: p.y-ry, width: 2*rx, height: 2*ry), transform: nil), finish)
    }

    private func rail(_ a: Landmark, _ b: Landmark, _ width: CGFloat = 3, _ finish: Finish = .steel) {
        let path = CGMutablePath()
        path.move(to: point(a))
        path.addLine(to: point(b))
        surface(path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1), finish)
    }

    /// Local y follows the bone or bench pad. Local x is transverse to it.
    private func aligned(_ a: Landmark, _ b: Landmark, _ draw: (CGFloat) -> Void) {
        let dx = b.x-a.x, dy = b.y-a.y
        context.saveGState()
        context.translateBy(x: a.x, y: a.y)
        context.rotate(by: atan2(-dx, dy))
        draw(hypot(dx, dy))
        context.restoreGState()
    }

    private func muscle(_ a: Landmark, _ b: Landmark, root: CGFloat, belly: CGFloat,
                        tip: CGFloat, _ finish: Finish) {
        aligned(a, b) { length in
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -root, y: 0))
            path.addQuadCurve(to: CGPoint(x: root, y: 0), control: CGPoint(x: 0, y: -root * 1.6))
            path.addCurve(to: CGPoint(x: tip, y: length),
                          control1: CGPoint(x: belly * 1.5, y: length * 0.25),
                          control2: CGPoint(x: tip * 0.9, y: length * 0.76))
            path.addQuadCurve(to: CGPoint(x: -tip, y: length), control: CGPoint(x: 0, y: length + tip * 1.5))
            path.addCurve(to: CGPoint(x: -root, y: 0),
                          control1: CGPoint(x: -tip * 1.1, y: length * 0.72),
                          control2: CGPoint(x: -belly * 1.3, y: length * 0.42))
            path.closeSubpath()
            surface(path, finish)
        }
    }

    private func leg(_ hip: Landmark, _ leg: JointPair, near: Bool, toe: CGFloat = 1) {
        let skin: Finish = near ? .skin : .farSkin
        muscle(hip, leg.bend, root: 4.8, belly: 4.9, tip: 2.8, skin)
        muscle(leg.bend, leg.end, root: 2.7, belly: 3.4, tip: 1.65, skin)
        let hem = (hip.x + (leg.bend.x-hip.x)*0.47, hip.y + (leg.bend.y-hip.y)*0.47)
        aligned(hip, hem) { length in
            let shorts = CGMutablePath()
            shorts.move(to: CGPoint(x: -5.4, y: -2.1))
            shorts.addQuadCurve(to: CGPoint(x: 4.8, y: -2.3), control: CGPoint(x: 0, y: -5))
            shorts.addQuadCurve(to: CGPoint(x: 4.6, y: length), control: CGPoint(x: 5.7, y: length * 0.65))
            shorts.addLine(to: CGPoint(x: -4.3, y: length + 0.6))
            shorts.addQuadCurve(to: CGPoint(x: -5.4, y: -2.1), control: CGPoint(x: -6.6, y: length * 0.27))
            shorts.closeSubpath()
            surface(shorts, .shorts)
            rail((-4.1, 1), (-3.4, length-1), 0.8, .steel)
        }
        let ankle = leg.end
        aligned(ankle, offset(ankle, 0, 5)) { _ in
            context.scaleBy(x: toe, y: 1)
            let shoe = CGMutablePath()
            shoe.move(to: CGPoint(x: -2.6, y: -1.4))
            shoe.addQuadCurve(to: CGPoint(x: 2, y: -1.1), control: CGPoint(x: 0, y: 0.5))
            shoe.addQuadCurve(to: CGPoint(x: 7.5, y: 2.1), control: CGPoint(x: 4.2, y: 1.3))
            shoe.addQuadCurve(to: CGPoint(x: 6, y: 4), control: CGPoint(x: 9.2, y: 3.8))
            shoe.addLine(to: CGPoint(x: -2.8, y: 3.5))
            shoe.closeSubpath()
            surface(shoe, near ? .shoe : .steel)
            rail((-2.3, 3.3), (6.7, 3.7), 1.1, .pad)
            rail((1.3, 0.2), (3.4, 0.8), 0.75, .shoe)
        }
    }

    private func arm(_ shoulder: Landmark, _ arm: JointPair, near: Bool) {
        let finish: Finish = near ? .skin : .farSkin
        muscle(shoulder, arm.bend, root: 3.5, belly: 3.4, tip: 2.05, finish)
        muscle(arm.bend, arm.end, root: 2.2, belly: 2.8, tip: 1.4, finish)
        oval(arm.end, 2, 2.5, finish)
    }

    private func athlete(shoulder: Landmark, hip: Landmark, leg nearLeg: JointPair, arm nearArm: JointPair,
                         farLeg: JointPair? = nil, farArm: JointPair? = nil, front: Bool = false,
                         headTilt: CGFloat = 0, toe: CGFloat = 1) {
        let farHip = offset(hip, front ? 4 : 3, -1)
        let farShoulder = offset(shoulder, front ? 6 : 3, -1)
        leg(farHip, farLeg ?? (offset(nearLeg.bend, 6, -2), offset(nearLeg.end, 7, -2)), near: false)
        arm(farShoulder, farArm ?? (offset(nearArm.bend, 6, -2), offset(nearArm.end, 6, -2)), near: false)
        leg(offset(hip, -1.8, 0), nearLeg, near: true, toe: toe)
        aligned(shoulder, hip) { length in
            context.scaleBy(x: front ? 1.23 : 1, y: 1)
            let shirt = CGMutablePath()
            shirt.move(to: CGPoint(x: -7.8, y: 0))
            shirt.addQuadCurve(to: CGPoint(x: 5.7, y: -2), control: CGPoint(x: -2, y: -5))
            shirt.addQuadCurve(to: CGPoint(x: 6.7, y: length * 0.38), control: CGPoint(x: 10, y: 4))
            shirt.addQuadCurve(to: CGPoint(x: 4.8, y: length-1), control: CGPoint(x: 3.9, y: length * 0.68))
            shirt.addQuadCurve(to: CGPoint(x: -6.4, y: length-1), control: CGPoint(x: -1, y: length+2.5))
            shirt.addCurve(to: CGPoint(x: -7.8, y: 0), control1: CGPoint(x: -4.8, y: length * 0.52),
                           control2: CGPoint(x: -10.3, y: 6))
            shirt.closeSubpath()
            surface(shirt, .jersey)
            // A side panel and a low waistband give the kit a visible waist even in a seated pose.
            rail((-5.7, length*0.42), (-4.9, length-3), 1.5, .shorts)
            rail((-5.3, length-0.3), (4.4, length-0.8), 2.4, .shorts)
            context.translateBy(x: 0.7, y: -2.2)
            context.rotate(by: headTilt)
            muscle((0, -5), (0, 0.3), root: 2.1, belly: 2.8, tip: 2.8, .farSkin)
            let face = CGMutablePath()
            face.move(to: CGPoint(x: -4.7, y: -9))
            face.addCurve(to: CGPoint(x: 4.2, y: -11.3), control1: CGPoint(x: -5.6, y: -16), control2: CGPoint(x: 2.8, y: -17))
            face.addQuadCurve(to: CGPoint(x: 5.7, y: -8.2), control: CGPoint(x: 4.3, y: -9.8))
            face.addLine(to: CGPoint(x: 4.3, y: -7.7))
            face.addQuadCurve(to: CGPoint(x: 2, y: -4.1), control: CGPoint(x: 4.6, y: -4.4))
            face.addQuadCurve(to: CGPoint(x: -4.7, y: -9), control: CGPoint(x: -3.9, y: -3.9))
            face.closeSubpath()
            surface(face, .skin)
            let hair = CGMutablePath()
            hair.move(to: CGPoint(x: -4.4, y: -8))
            hair.addCurve(to: CGPoint(x: 4.2, y: -12.2), control1: CGPoint(x: -8, y: -16.6), control2: CGPoint(x: 2.9, y: -17.6))
            hair.addQuadCurve(to: CGPoint(x: -1.3, y: -11), control: CGPoint(x: 2.4, y: -11.8))
            hair.closeSubpath()
            surface(hair, .shorts)
            oval((-1.8, -8.1), 0.9, 1.25, .farSkin)
        }
        let nearShoulder = offset(shoulder, front ? -6 : -2.2, 0.7)
        arm(nearShoulder, nearArm, near: true)
        aligned(nearShoulder, nearArm.bend) { length in
            let sleeve = CGMutablePath()
            sleeve.move(to: CGPoint(x: -3.9, y: 1))
            sleeve.addCurve(to: CGPoint(x: 3.8, y: 0.3), control1: CGPoint(x: -4, y: -5.8),
                            control2: CGPoint(x: 3.1, y: -5))
            sleeve.addLine(to: CGPoint(x: 3.6, y: length * 0.36))
            sleeve.addQuadCurve(to: CGPoint(x: -3.8, y: length * 0.35), control: CGPoint(x: 0, y: length * 0.46))
            sleeve.closeSubpath()
            surface(sleeve, .jersey)
        }
    }

    // MARK: - Equipment

    private func plate(_ center: Landmark, radius: CGFloat, width: CGFloat) {
        oval(offset(center, 2, -0.7), width, radius, .pad)
        oval(center, width, radius, .weight)
        oval(center, width * 0.32, radius * 0.29, .steel)
        oval(offset(center, -0.5, 0), width * 0.15, radius * 0.13, .pad)
    }

    private func barbell(at grip: Landmark, span: CGFloat = 40, radius: CGFloat = 7) {
        let near = offset(grip, -span * 0.48, 4)
        let far = offset(grip, span * 0.52, -4)
        plate(far, radius: radius*0.82, width: radius*0.58)
        rail(offset(near, -3, 0.5), offset(far, 3, -0.5), 2.5)
        plate(offset(near, 3, -0.6), radius: radius, width: radius * 0.69)
        plate(near, radius: radius*0.85, width: radius*0.59)
        rail(offset(near, -2.6, 0.4), near, 1.7)
    }

    private func dumbbell(_ hand: Landmark, scale: CGFloat = 1) {
        context.saveGState()
        context.translateBy(x: hand.x, y: hand.y)
        context.scaleBy(x: scale, y: scale)
        rail((-6, 2), (6, -2), 2)
        plate((5, -1.7), radius: 3.4, width: 2.6)
        plate((-5, 1.7), radius: 4, width: 3)
        context.restoreGState()
    }

    private func kettlebell(_ handle: Landmark, scale: CGFloat = 1) {
        context.saveGState()
        context.translateBy(x: handle.x, y: handle.y)
        context.scaleBy(x: scale, y: scale)
        let loop = CGMutablePath()
        loop.move(to: CGPoint(x: -3.7, y: 6))
        loop.addCurve(to: CGPoint(x: 3.7, y: 6), control1: CGPoint(x: -8.8, y: -3.7),
                      control2: CGPoint(x: 8.8, y: -3.7))
        surface(loop.copy(strokingWithWidth: 2.1, lineCap: .round, lineJoin: .round, miterLimit: 1), .steel)
        oval((0, 9), 6.6, 6.1, .weight)
        context.restoreGState()
    }

    private func seat(back: Landmark = (30, 29), hip: Landmark = (34, 60), edge: Landmark = (54, 61)) {
        rail((hip.x-1, hip.y+2), (hip.x-4, 87), 4)
        rail((hip.x-14, 87), (edge.x+2, 87), 3.4)
        rail(back, hip, 6.8, .pad)
        rail(hip, edge, 6.4, .pad)
    }

    private func stack(x: CGFloat, top: CGFloat = 16, bottom: CGFloat = 85) {
        rail((x-5, bottom), (x-5, top), 2.4)
        rail((x+5, bottom), (x+5, top), 2.4)
        rail((x-6, top+1), (x+6, top-1), 3.3)
        for y in stride(from: bottom-6, through: bottom-24, by: -4) {
            rail((x-5, y), (x+5, y-1), 3.5, y == bottom-24 ? .weight : .pad)
        }
        oval((x, top+3), 3.2, 3.2, .steel)
        oval((x, top+3), 1.3, 1.3, .pad)
    }

    func drawTileBackdrop(_ drawContent: () -> Void) {
        let tile = CGPath(roundedRect: CGRect(x: 1, y: 1, width: 98, height: 98),
                          cornerWidth: 22, cornerHeight: 22, transform: nil)
        gradient(tile, light ? Self.lightTile : Self.darkTile,
                 from: CGPoint(x: 18, y: 1), to: CGPoint(x: 78, y: 99))
        context.addPath(tile)
        context.setStrokeColor(Self.grey(light ? 0.79 : 0.34))
        context.setLineWidth(1.1)
        context.strokePath()
        context.saveGState()
        context.addPath(tile)
        context.clip()
        drawContent()
        context.restoreGState()
    }

    func drawPlaceholder(_ key: ExerciseIllustrationKey) {
        drawTileBackdrop {
            switch key {
            case .genericBarbell: barbell(at: (50, 50), span: 59, radius: 16)
            case .genericDumbbell: dumbbell((50, 50), scale: 3.5)
            case .genericKettlebell: kettlebell((50, 36), scale: 2.7)
            case .genericCable:
                stack(x: 63, top: 20)
                rail((63, 22), (39, 25))
                rail((39, 25), (39, 51), 1.4)
                rail((29, 55), (39, 51), 3.8, .weight)
                rail((39, 51), (48, 54), 3.8, .weight)
            case .genericMachine:
                stack(x: 68)
                seat()
                rail((65, 25), (53, 44))
                rail((53, 44), (41, 44), 4, .weight)
            default:
                athlete(shoulder: (50, 30), hip: (49, 53), leg: ((41, 70), (37, 87)),
                        arm: ((37, 40), (33, 53)), farLeg: ((57, 69), (61, 85)),
                        farArm: ((64, 39), (68, 49)), front: true)
            }
        }
    }
}
