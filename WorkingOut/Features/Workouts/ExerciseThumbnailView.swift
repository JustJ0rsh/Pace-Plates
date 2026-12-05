import ImageIO
import QuartzCore
import SwiftUI
import UIKit

struct ExerciseThumbnailView: View {
    let illustration: ExerciseIllustrationKey
    let equipment: ExerciseEquipment
    var size: CGFloat = 52
    var animated: Bool = false

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    private var thumbnail: UIImage {
        let pixels = targetPixels
        let key = "gif-v1/\(illustration.rawValue)/\(equipment.rawValue)/\(theme)/\(pixels)" as NSString
        if let image = Self.cache.object(forKey: key) { return image }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let extent = CGSize(width: pixels, height: pixels)

        let gifFrame = ExerciseGIFAssetStore.staticFrame(for: illustration, maxPixels: min(pixels, 256))
        let image = UIGraphicsImageRenderer(size: extent, format: format).image { renderer in
            let context = renderer.cgContext
            context.scaleBy(x: extent.width / 100, y: extent.height / 100)
            let artwork = ExerciseArtwork(
                context: context,
                light: isLightTheme,
                accent: UIColor(AppTheme.accentColor).cgColor
            )
            if let gifFrame {
                artwork.drawTileBackdrop {
                    let inset: CGFloat = 4
                    let drawRect = CGRect(x: inset, y: inset, width: 100 - inset * 2, height: 100 - inset * 2)
                    context.interpolationQuality = .high
                    context.saveGState()
                    context.translateBy(x: 0, y: 100)
                    context.scaleBy(x: 1, y: -1)
                    context.draw(gifFrame, in: drawRect)
                    context.restoreGState()
                }
            } else {
                artwork.draw(illustration, equipment)
            }
        }
        Self.cache.setObject(image, forKey: key, cost: pixels * pixels * 4)
        return image
    }

    var body: some View {
        Group {
            if animated, !reduceMotion,
               let decoded = ExerciseGIFAssetStore.animation(for: illustration, maxPixels: min(targetPixels, 256)) {
                ZStack {
                    ExerciseTileBackdropView(size: size, isLight: isLightTheme)
                    AnimatedExerciseGIFLayerView(
                        animation: decoded,
                        cacheKey: "\(illustration.rawValue)/\(min(targetPixels, 256))",
                        scale: displayScale
                    )
                    .padding(size * 0.04)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.20, style: .continuous))
                }
                .frame(width: size, height: size)
            } else {
                Image(uiImage: thumbnail)
                    .renderingMode(.original)
                    .resizable()
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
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

private final class DecodedExerciseGIF: NSObject {
    let frames: [CGImage]
    let keyTimes: [NSNumber]
    let totalDuration: CFTimeInterval

    init(frames: [CGImage], keyTimes: [NSNumber], totalDuration: CFTimeInterval) {
        self.frames = frames
        self.keyTimes = keyTimes
        self.totalDuration = totalDuration
    }
}

private enum ExerciseGIFAssetStore {
    private static let animationCache: NSCache<NSString, DecodedExerciseGIF> = {
        let cache = NSCache<NSString, DecodedExerciseGIF>()
        cache.countLimit = 10
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func resourceURL(for key: ExerciseIllustrationKey) -> URL? {
        Bundle.main.url(forResource: key.rawValue, withExtension: "gif", subdirectory: "ExerciseGIFs")
            ?? Bundle.main.url(forResource: key.rawValue, withExtension: "gif")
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

    static func animation(for key: ExerciseIllustrationKey, maxPixels: Int) -> DecodedExerciseGIF? {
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
        guard count > 0 else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]

        var frames: [CGImage] = []
        var durations: [CFTimeInterval] = []
        frames.reserveCapacity(count)
        durations.reserveCapacity(count)

        for index in 0..<count {
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                continue
            }
            frames.append(frame)
            durations.append(frameDelay(at: index, in: source))
        }
        guard !frames.isEmpty else { return nil }

        let total = max(0.2, durations.reduce(0, +))
        var keyTimes: [NSNumber] = [0]
        var elapsed: CFTimeInterval = 0
        for duration in durations {
            elapsed += duration
            keyTimes.append(NSNumber(value: min(1.0, elapsed / total)))
        }

        let decoded = DecodedExerciseGIF(frames: frames, keyTimes: keyTimes, totalDuration: total)
        let bytesPerFrame = clampedPixels * clampedPixels * 4
        animationCache.setObject(decoded, forKey: cacheKey, cost: bytesPerFrame * frames.count)
        return decoded
    }

    private static func frameDelay(at index: Int, in source: CGImageSource) -> CFTimeInterval {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let gifProps = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
            return 0.15
        }
        let raw = (gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gifProps[kCGImagePropertyGIFDelayTime] as? Double)
            ?? 0.15
        return raw < 0.02 ? 0.12 : raw
    }
}

/// Plays a decoded GIF frame sequence on CoreAnimation's render server (`CAKeyframeAnimation`
/// on `CALayer.contents`), preserving exact per-frame GIF timing with zero main-thread frame work.
private struct AnimatedExerciseGIFLayerView: UIViewRepresentable {
    let animation: DecodedExerciseGIF
    let cacheKey: String
    let scale: CGFloat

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

        func configure(animation: DecodedExerciseGIF, key: String, scale: CGFloat) {
            imageLayer.contentsScale = scale
            guard currentKey != key || imageLayer.animation(forKey: "exerciseGIF") == nil else {
                return
            }
            currentKey = key
            imageLayer.removeAnimation(forKey: "exerciseGIF")
            imageLayer.contents = animation.frames.first

            guard animation.frames.count > 1 else { return }
            let keyframe = CAKeyframeAnimation(keyPath: "contents")
            keyframe.values = animation.frames
            keyframe.keyTimes = animation.keyTimes
            keyframe.duration = animation.totalDuration
            keyframe.calculationMode = .discrete
            keyframe.repeatCount = .infinity
            keyframe.isRemovedOnCompletion = false
            imageLayer.add(keyframe, forKey: "exerciseGIF")
        }

        func stop() {
            imageLayer.removeAllAnimations()
            imageLayer.contents = nil
            currentKey = nil
        }
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.configure(animation: animation, key: cacheKey, scale: scale)
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        uiView.configure(animation: animation, key: cacheKey, scale: scale)
    }

    static func dismantleUIView(_ uiView: HostView, coordinator: ()) {
        uiView.stop()
    }
}

/// Read-only artwork lookup for rows outside the picker (workout headers, template rows).
/// Applies this iPhone's equipment tag; never writes to SwiftData or preferences.
@MainActor
enum ExerciseCatalogArtwork {
    static func resolve(name: String, storedMuscleGroup: String) -> (equipment: ExerciseEquipment, illustration: ExerciseIllustrationKey) {
        let group = ExerciseCatalogMetadata.displayMuscleGroup(name: name, storedGroup: storedMuscleGroup)
        let override = ExerciseCatalogPreferencesStore.shared.equipmentOverride(for: ExerciseCatalogMetadata.normalize(name))
        return ExerciseCatalogMetadata.resolve(name: name, muscleGroup: group, equipmentOverride: override)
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

    private func bench(_ top: Landmark, _ bottom: Landmark, footY: CGFloat = 84) {
        for end in [top, bottom] {
            rail(offset(end, 1, 0), (end.x-2, footY), 3.8)
            rail((end.x-6, footY+1), (end.x+4, footY-1), 3.1)
        }
        rail(offset(top, 0, 2), offset(bottom, 0, 2), 5)
        rail(top, bottom, 6.4, .pad)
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

    private func handle(_ hand: Landmark, equipment: ExerciseEquipment) {
        switch equipment {
        case .barbell: barbell(at: hand)
        case .dumbbell: dumbbell(hand)
        case .kettlebell: kettlebell(hand)
        case .machine, .cable: rail(offset(hand, -4, 1), offset(hand, 5, -1), 3.4, .weight)
        case .bodyweight, .other: break
        }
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

    func draw(_ key: ExerciseIllustrationKey, _ equipment: ExerciseEquipment) {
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
        // Center prone and supine poses by their silhouette rather than their feet.
        switch key {
        case .gluteBridge: context.translateBy(x: 0, y: -16)
        case .pushUp, .plank, .kneePushUp, .crunch: context.translateBy(x: 0, y: -8)
        case .hipThrust: context.translateBy(x: 0, y: -9)
        default: break
        }
        switch key {
        case .bodyweightSquat, .backSquat, .frontSquat, .smithSquat, .gobletSquat, .wallSit,
             .splitSquat, .lunge, .stepUp, .calfRaise, .gluteBridge, .hipThrust, .kettlebellSwing:
            lowerBody(key, equipment)
        case .hackSquat, .legPress, .hipAbduction, .hipAdduction, .legCurl, .legExtension:
            legMachine(key)
        case .benchPress, .inclinePress, .declinePress, .smithPress, .smithInclinePress, .smithDeclinePress,
             .chestFly, .inclineFly, .declineFly, .skullCrusher:
            press(key, equipment)
        case .deadlift, .romanianDeadlift, .goodMorning, .backExtension, .row, .tBarRow, .chestSupportedRow,
             .facePull, .pullUp, .latPulldown, .reverseFly:
            back(key, equipment)
        case .bicepCurl, .preacherCurl, .concentrationCurl, .wristCurl, .tricepPushdown, .tricepExtension,
             .dip, .shoulderPress, .lateralRaise, .frontRaise, .shrug, .uprightRow:
            arms(key, equipment)
        case .pushUp, .wallPushUp, .kneePushUp, .plank, .crunch, .cardioRun, .cardioBike, .cardioRow:
            conditioning(key, equipment)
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
        case .genericBodyweight, .genericOther:
            athlete(shoulder: (50, 30), hip: (49, 53), leg: ((41, 70), (37, 87)),
                    arm: ((37, 40), (33, 53)), farLeg: ((57, 69), (61, 85)),
                    farArm: ((64, 39), (68, 49)), front: true)
        }
        context.restoreGState()
    }

    private func lowerBody(_ key: ExerciseIllustrationKey, _ equipment: ExerciseEquipment) {
        switch key {
        case .gluteBridge, .hipThrust:
            let loaded = key == .hipThrust
            let shoulder: Landmark = loaded ? (29, 53) : (29, 67)
            let hip: Landmark = loaded ? (53, 52) : (52, 57)
            if loaded { bench((15, 60), (34, 59), footY: 79) }
            athlete(shoulder: shoulder, hip: hip, leg: ((72, 54), (74, 78)),
                    arm: loaded ? ((37, 57), hip) : ((36, 75), (49, 78)), headTilt: 0.25)
            if loaded { barbell(at: hip, span: 27, radius: 7.6) }
        case .wallSit:
            rail((28, 13), (28, 87), 4.5, .pad)
            athlete(shoulder: (36, 35), hip: (36, 58), leg: ((61, 59), (60, 81)),
                    arm: ((44, 48), (55, 54)))
        case .splitSquat, .lunge, .stepUp:
            let stepping = key == .stepUp
            let elevated = key == .splitSquat
            if elevated { bench((12, 66), (28, 65), footY: 85) }
            if stepping { bench((51, 67), (85, 67), footY: 85) }
            athlete(shoulder: (50, 31), hip: (45, 54), leg: ((66, 58), (63, stepping ? 63 : 82)),
                    arm: ((48, 44), (48, 58)), farLeg: ((34, 72), (elevated ? 20 : 23, elevated ? 61 : 81)),
                    farArm: ((56, 43), (58, 54)))
            dumbbell((58, 54), scale: 0.74)
            dumbbell((48, 58))
        case .calfRaise:
            rail((66, 17), (69, 84), 3.6)
            rail((28, 87), (72, 85), 3.5)
            rail((47, 82), (59, 81), 6, .pad)
            rail((66, 34), (52, 30), 5, .pad)
            plate((65, 44), radius: 7, width: 5)
            athlete(shoulder: (44, 28), hip: (45, 50), leg: ((45, 65), (43, 76)),
                    arm: ((53, 40), (61, 30)), farLeg: ((51, 64), (50, 75)))
        case .kettlebellSwing:
            athlete(shoulder: (46, 33), hip: (37, 55), leg: ((50, 68), (46, 85)),
                    arm: ((60, 36), (75, 34)), farLeg: ((32, 70), (27, 83)))
            kettlebell((75, 34))
        case .bodyweightSquat, .backSquat, .frontSquat, .gobletSquat, .smithSquat:
            let bodyweight = key == .bodyweightSquat
            let goblet = key == .gobletSquat
            let front = key == .frontSquat
            let smith = key == .smithSquat
            let shoulder: Landmark = bodyweight ? (48, 40) : (50, 33)
            let hip: Landmark = bodyweight ? (36, 61) : (42, 54)
            let hand: Landmark = bodyweight ? (75, 39) : (front || goblet ? 58 : 44, front || goblet ? 35 : 32)
            if smith {
                rail((23, 18), (23, 86))
                rail((75, 13), (75, 81))
                rail((23, 18), (75, 13))
            }
            athlete(shoulder: shoulder, hip: hip, leg: (bodyweight ? (61, 62) : (59, 65), (51, 84)),
                    arm: (bodyweight ? (62, 40) : (front ? 65 : 51, goblet ? 49 : 42), hand),
                    farLeg: ((43, 65), (34, 80)))
            if goblet {
                if equipment == .kettlebell { kettlebell(hand) }
                else {
                    rail((59, 33), (59, 43), 2.8)
                    rail((55, 33), (63, 33), 5.2, .weight)
                    rail((55, 43), (63, 43), 5.2, .weight)
                }
            } else if !bodyweight { barbell(at: hand, span: 41) }
        default: break
        }
    }

    private func legMachine(_ key: ExerciseIllustrationKey) {
        switch key {
        case .hackSquat:
            rail((21, 19), (65, 85), 4.3)
            rail((31, 15), (75, 81), 2.8)
            rail((18, 86), (78, 83), 3.9)
            rail((23, 25), (43, 56), 7, .pad)
            rail((60, 84), (79, 77), 5.4, .pad)
            athlete(shoulder: (32, 32), hip: (45, 53), leg: ((68, 52), (68, 77)),
                    arm: ((45, 40), (41, 31)))
            rail((26, 32), (40, 29), 4, .pad)
            plate((30, 48), radius: 8, width: 6.4)
        case .legPress:
            rail((34, 84), (79, 23), 3.1)
            rail((45, 85), (87, 26), 3)
            rail((17, 84), (77, 84), 3.7)
            seat(back: (19, 41), hip: (34, 72), edge: (51, 69))
            athlete(shoulder: (27, 46), hip: (39, 65), leg: ((60, 58), (67, 39)),
                    arm: ((34, 57), (39, 63)))
            rail((61, 32), (76, 44), 6.1, .pad)
            plate((77, 46), radius: 7.5, width: 5.8)
        case .legCurl, .legExtension:
            let extended = key == .legExtension
            seat(back: (25, 31), hip: (31, 60), edge: (55, 59))
            let ankle: Landmark = extended ? (78, 52) : (48, 80)
            rail((54, 60), offset(ankle, 1, -3), 3.3)
            oval((54, 60), 4.2, 4.2, .steel)
            athlete(shoulder: (31, 33), hip: (36, 54), leg: ((58, 57), ankle),
                    arm: ((42, 44), (45, 53)))
            rail(offset(ankle, -4, -2), offset(ankle, 3, -4), 6.6, .weight)
            if !extended { rail((47, 53), (57, 51), 4.4, .pad) }
        case .hipAbduction, .hipAdduction:
            let spread = key == .hipAbduction
            seat(back: (53, 24), hip: (51, 60), edge: (57, 63))
            let nearKnee: Landmark = spread ? (28, 60) : (43, 63)
            let farKnee: Landmark = spread ? (71, 57) : (59, 60)
            rail((50, 72), offset(nearKnee, 0, 4))
            rail((50, 72), offset(farKnee, 0, 4))
            oval((50, 72), 3.3, 3.3, .steel)
            athlete(shoulder: (48, 31), hip: (48, 54),
                    leg: (nearKnee, offset(nearKnee, -2, 22)), arm: ((35, 44), (36, 54)),
                    farLeg: (farKnee, offset(farKnee, 1, 20)), farArm: ((61, 43), (62, 51)), front: true)
            let padOffset: CGFloat = spread ? -4 : 3.4
            rail(offset(nearKnee, padOffset-0.8, -4), offset(nearKnee, padOffset+0.5, 4), 4.3, .weight)
            rail(offset(farKnee, -padOffset+0.8, -4), offset(farKnee, -padOffset-0.5, 4), 4.3, .weight)
        default: break
        }
    }

    private func press(_ key: ExerciseIllustrationKey, _ equipment: ExerciseEquipment) {
        let incline = [.inclinePress, .inclineFly, .smithInclinePress].contains(key)
        let decline = [.declinePress, .declineFly, .smithDeclinePress].contains(key)
        let smith = [.smithPress, .smithInclinePress, .smithDeclinePress].contains(key)
        let fly = [.chestFly, .inclineFly, .declineFly].contains(key)
        if fly && equipment == .cable {
            stack(x: 19, top: 24)
            stack(x: 82, top: 19)
            rail((19, 27), (42, 48), 1.4)
            rail((82, 22), (57, 46), 1.4)
            athlete(shoulder: (49, 32), hip: (47, 55), leg: ((40, 69), (36, 84)),
                    arm: ((30, 40), (42, 48)), farLeg: ((56, 68), (60, 83)), farArm: ((70, 37), (57, 46)), front: true)
            return
        }
        let shoulder: Landmark = incline ? (34, 42) : decline ? (37, 64) : (35, 54)
        let hip: Landmark = incline ? (51, 61) : decline ? (58, 54) : (59, 54)
        let elbow: Landmark = key == .skullCrusher ? (33, 37) : offset(shoulder, fly ? -9 : 3, -14)
        let hand: Landmark = key == .skullCrusher ? (19, 40) : offset(shoulder, fly ? -18 : 6, fly ? -19 : -29)
        let secondHand = offset(hand, fly ? 45 : 12, -3)
        if smith {
            rail((17, 20), (17, 83))
            rail((62, 13), (62, 77))
            rail((17, 20), (62, 13))
        }
        let top = offset(shoulder, incline ? -9 : -12, incline ? -3 : 5)
        let seatEnd = offset(hip, 7, 6)
        bench(top, seatEnd, footY: 85)
        if decline { rail((70, 64), (78, 61), 5, .pad) }
        if equipment == .machine && !smith {
            rail((20, 79), (20, 39), 4)
            oval((20, 39), 4, 4, .steel)
            rail((20, 39), offset(hand, -4, 0), 3.2)
            plate((21, 53), radius: 6, width: 4.7)
        }
        athlete(shoulder: shoulder, hip: hip, leg: ((76, 61), (74, decline ? 71 : 82)),
                arm: (elbow, hand), farArm: (offset(elbow, fly ? 27 : 11, -3), secondHand))
        if equipment == .dumbbell {
            dumbbell(secondHand, scale: 0.78)
            dumbbell(hand)
        } else if smith || equipment == .barbell { barbell(at: hand, span: key == .skullCrusher ? 22 : 30, radius: 6.7) }
        else { handle(hand, equipment: equipment) }
    }

    private func back(_ key: ExerciseIllustrationKey, _ equipment: ExerciseEquipment) {
        switch key {
        case .pullUp, .latPulldown:
            let seated = key == .latPulldown
            let assisted = !seated && equipment == .machine
            let hands: JointPair = ((32, seated ? 29 : 16), (68, seated ? 26 : 13))
            if seated || assisted {
                stack(x: 78, top: 12)
                rail((78, 13), (49, 15), 3.6)
                rail((49, 16), (49, seated ? 24 : 16), 1.3)
                if seated { bench((36, 67), (56, 66)) }
                if assisted { rail((49, 70), (73, 68), 5.6, .pad) }
            } else {
                rail((23, 12), (24, 19), 3.4)
                rail((74, 10), (75, 15), 3.4)
            }
            rail(offset(hands.bend, -5, 1), (49, seated ? 23 : 14), 3, .steel)
            rail((49, seated ? 23 : 14), offset(hands.end, 5, -1), 3, .steel)
            let shoulder: Landmark = seated ? (45, 40) : (48, 36)
            let hip: Landmark = seated ? (43, 62) : (48, 60)
            athlete(shoulder: shoulder, hip: hip, leg: seated ? ((62, 64), (61, 83)) : ((48, 73), (37, 83)),
                    arm: ((30, seated ? 41 : 29), hands.bend),
                    farLeg: seated ? ((66, 60), (66, 79)) : ((54, 71), (45, 79)),
                    farArm: ((64, seated ? 37 : 27), hands.end), front: true)
        case .facePull:
            stack(x: 76)
            rail((76, 25), (50, 31), 1.6)
            athlete(shoulder: (38, 34), hip: (37, 57), leg: ((46, 70), (48, 85)),
                    arm: ((29, 39), (46, 32)), farLeg: ((31, 70), (26, 82)), farArm: ((49, 41), (51, 31)))
            rail((45, 32), (52, 30), 2.8, .weight)
        case .backExtension:
            rail((31, 80), (66, 58), 4)
            rail((28, 83), (75, 83), 4)
            rail((62, 59), (67, 83), 3.5)
            rail((53, 57), (61, 53), 7, .pad)
            athlete(shoulder: (68, 43), hip: (51, 57), leg: ((38, 68), (24, 78)),
                    arm: ((68, 54), (70, 43)), headTilt: -0.28)
            rail((24, 74), (33, 72), 5, .pad)
        case .row where equipment == .cable || equipment == .machine:
            stack(x: 80, top: 28)
            bench((20, 65), (39, 65), footY: 82)
            rail((69, 71), (75, 63), 5, .pad)
            rail((80, 52), (47, 49), equipment == .cable ? 1.4 : 3)
            athlete(shoulder: (32, 36), hip: (32, 60), leg: ((54, 59), (68, 69)),
                    arm: ((26, 51), (47, 49)))
            handle((47, 49), equipment: equipment)
        case .deadlift, .romanianDeadlift, .goodMorning, .row, .tBarRow, .chestSupportedRow, .reverseFly:
            let low = key == .deadlift
            let supported = key == .chestSupportedRow
            let pulling = [.row, .tBarRow, .chestSupportedRow].contains(key)
            let goodMorning = key == .goodMorning
            let shoulder: Landmark = low ? (56, 47) : (57, 40)
            let hip: Landmark = low ? (39, 59) : (37, 51)
            let hand: Landmark = goodMorning ? (53, 40) : key == .reverseFly ? (33, 35) :
                pulling ? (51, 58) : low ? (56, 76) : (56, 66)
            if supported {
                bench((62, 43), (39, 60), footY: 85)
            } else if key == .row && equipment == .dumbbell {
                bench((61, 62), (81, 60))
            }
            if key == .tBarRow { rail((24, 85), (59, 55), 3.5) }
            let farArm: JointPair? = key == .row && equipment == .dumbbell ? ((62, 49), (68, 58)) :
                key == .reverseFly ? ((69, 36), (76, 30)) : nil
            athlete(shoulder: shoulder, hip: hip, leg: (low ? (53, 68) : (44, 68), (40, 85)),
                    arm: (goodMorning ? (62, 48) : pulling ? (42, 49) : key == .reverseFly ? (43, 38) : (56, 54), hand),
                    farLeg: (low ? (47, 67) : (38, 67), (32, 81)), farArm: farArm, headTilt: -0.32)
            if key == .tBarRow { plate((60, 55), radius: 7, width: 5.7) }
            else if key == .chestSupportedRow {
                rail((64, 74), hand, 3)
                handle(hand, equipment: equipment)
            }
            else {
                handle(hand, equipment: equipment)
                if key == .reverseFly { dumbbell((76, 30), scale: 0.8) }
            }
        default: break
        }
    }

    private func arms(_ key: ExerciseIllustrationKey, _ equipment: ExerciseEquipment) {
        if key == .dip {
            rail((29, 51), (29, 84), 4)
            rail((67, 47), (67, 80), 4)
            rail((22, 54), (36, 50), 4, .pad)
            rail((60, 50), (72, 46), 4, .pad)
            athlete(shoulder: (47, 29), hip: (46, 54), leg: ((50, 68), (36, 79)),
                    arm: ((31, 37), (32, 51)), farArm: ((63, 35), (63, 48)), front: true)
            return
        }
        let seated = [.preacherCurl, .concentrationCurl, .wristCurl].contains(key) ||
            (equipment == .machine && [.bicepCurl, .shoulderPress].contains(key))
        let cable = equipment == .cable
        let shoulder: Landmark = seated ? (42, 36) : (46, 32)
        let hip: Landmark = seated ? (38, 59) : (45, 55)
        var armPose: JointPair = (offset(shoulder, 1, 16), offset(shoulder, 14, 8))
        var farArm: JointPair = (offset(shoulder, 12, 13), offset(shoulder, 16, 25))
        var frontal = false
        switch key {
        case .tricepPushdown: armPose = ((49, 47), (58, 59))
        case .tricepExtension: armPose = ((41, 17), (33, 24))
        case .shoulderPress:
            armPose = ((29, 37), (30, 19))
            farArm = ((65, 34), (64, 17))
            frontal = true
        case .lateralRaise:
            armPose = ((29, 35), (17, 32))
            farArm = ((66, 29), (79, 24))
            frontal = true
        case .frontRaise: armPose = ((59, 31), (73, 29))
        case .shrug:
            armPose = ((37, 45), (34, 58))
            farArm = ((59, 41), (62, 53))
            frontal = true
        case .uprightRow:
            armPose = ((26, 30), (38, 37))
            farArm = ((65, 29), (55, 35))
            frontal = true
        case .preacherCurl: armPose = ((55, 54), (65, 39))
        case .concentrationCurl: armPose = ((45, 56), (59, 49))
        case .wristCurl: armPose = ((41, 55), (65, 57))
        default: break
        }
        if equipment == .barbell && !frontal {
            farArm = (offset(armPose.bend, 7, -2), offset(armPose.end, 9, -2))
        }
        if seated {
            seat(back: (33, 42), hip: (34, 65), edge: (56, 64))
            if key == .preacherCurl || (key == .bicepCurl && equipment == .machine) {
                rail((52, 53), (50, 82), 3.8)
                rail((44, 47), (57, 56), 6.8, .pad)
            }
        }
        if cable {
            stack(x: 78)
            rail((78, key == .tricepPushdown ? 19 : 76), armPose.end, 1.5)
        } else if equipment == .machine {
            rail((72, 80), (70, 37), 3.8)
            rail((70, 37), armPose.end, 3.2)
            plate((69, 58), radius: 6.8, width: 5.3)
        }
        athlete(shoulder: shoulder, hip: hip, leg: seated ? ((58, 62), (56, 82)) : ((41, 70), (38, 86)),
                arm: armPose, farLeg: seated ? ((66, 59), (65, 78)) : ((52, 69), (54, 83)),
                farArm: farArm, front: frontal)
        if frontal && equipment == .dumbbell { dumbbell(farArm.end, scale: 0.85) }
        if equipment == .barbell {
            let middle: Landmark = ((armPose.end.x + farArm.end.x) / 2, (armPose.end.y + farArm.end.y) / 2)
            barbell(at: middle, span: max(31, farArm.end.x - armPose.end.x + 14))
        } else {
            handle(armPose.end, equipment: equipment)
        }
    }

    private func conditioning(_ key: ExerciseIllustrationKey, _ equipment: ExerciseEquipment) {
        switch key {
        case .pushUp, .plank, .kneePushUp:
            let straight = key != .plank
            athlete(shoulder: (65, straight ? 44 : 54), hip: (43, straight ? 54 : 59),
                    leg: ((29, key == .kneePushUp ? 69 : 62), (16, key == .kneePushUp ? 58 : 69)),
                    arm: straight ? ((63, 57), (63, 70)) : ((62, 68), (76, 68)), headTilt: -0.28)
        case .wallPushUp:
            rail((80, 19), (80, 85), 3.5, .pad)
            athlete(shoulder: (60, 35), hip: (48, 56), leg: ((39, 70), (30, 82)),
                    arm: ((69, 44), (78, 34)))
        case .crunch:
            if equipment == .cable {
                stack(x: 75)
                rail((75, 18), (49, 38), 1.6)
                athlete(shoulder: (49, 43), hip: (36, 59), leg: ((52, 73), (30, 75)),
                        arm: ((56, 49), (49, 38)), headTilt: 0.2)
            } else {
                athlete(shoulder: (32, 52), hip: (47, 67), leg: ((65, 51), (74, 72)),
                        arm: ((39, 47), (27, 44)), headTilt: 0.5)
            }
        case .cardioBike:
            for wheel: Landmark in [(23, 70), (75, 69)] {
                let rim = CGPath(ellipseIn: CGRect(x: wheel.x-11, y: wheel.y-11, width: 22, height: 22), transform: nil)
                surface(rim.copy(strokingWithWidth: 2.8, lineCap: .round, lineJoin: .round, miterLimit: 1), .steel)
            }
            rail((23, 70), (40, 51))
            rail((23, 70), (48, 70))
            rail((48, 70), (65, 51))
            rail((65, 48), (75, 69))
            rail((33, 52), (44, 51), 4, .pad)
            oval((48, 70), 4.2, 4.2, .weight)
            athlete(shoulder: (52, 32), hip: (38, 48), leg: ((56, 51), (48, 68)),
                    arm: ((59, 43), (66, 46)), farLeg: ((43, 63), (53, 73)))
        case .cardioRow:
            rail((16, 79), (80, 74), 4)
            rail((24, 69), (38, 68), 5, .pad)
            oval((79, 61), 10, 10, .steel)
            oval((79, 61), 6.8, 6.8, .weight)
            rail((79, 60), (46, 53), 1.4)
            athlete(shoulder: (26, 41), hip: (33, 63), leg: ((51, 61), (67, 71)),
                    arm: ((27, 53), (46, 53)))
        case .cardioRun:
            athlete(shoulder: (51, 34), hip: (44, 55), leg: ((62, 56), (55, 77)),
                    arm: ((40, 47), (30, 44)), farLeg: ((35, 69), (19, 63)),
                    farArm: ((62, 40), (68, 29)))
        default: break
        }
    }
}
