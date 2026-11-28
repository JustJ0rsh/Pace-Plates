import SwiftUI

/// Minimalist dark-mode athletic figure + accent-colored equipment thumbnail matching
/// the Exercise Catalog Picker aesthetic. Pure vector Canvas drawing — crisp at every
/// scale, zero image bloat, and automatically adapts to `AppTheme`.
struct ExerciseThumbnailView: View {
    let illustration: ExerciseIllustrationKey
    var size: CGFloat = 52

    private var tileBackground: Color {
        AppTheme.option == .light
            ? AppTheme.secondaryBackgroundColor
            : Color.white.opacity(0.08)
    }

    private var tileBorder: Color {
        AppTheme.option == .light
            ? Color.black.opacity(0.08)
            : Color.white.opacity(0.10)
    }

    private var figureColor: Color {
        AppTheme.option == .light
            ? Color(white: 0.30)
            : Color(white: 0.78)
    }

    private var figureSecondary: Color {
        AppTheme.option == .light
            ? Color(white: 0.45)
            : Color(white: 0.52)
    }

    private var accentColor: Color {
        AppTheme.accentColor
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(tileBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .strokeBorder(tileBorder, lineWidth: 1)
                )

            Canvas { context, canvasSize in
                let w = canvasSize.width
                let h = canvasSize.height
                drawIllustration(in: &context, w: w, h: h)
            }
            .padding(size * 0.13)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    // MARK: - Drawing helpers

    private func strokeLine(
        _ ctx: inout GraphicsContext,
        from: CGPoint,
        to: CGPoint,
        color: Color,
        width: CGFloat
    ) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func fillCircle(
        _ ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        color: Color
    ) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.fill(Path(ellipseIn: rect), with: .color(color))
    }

    private func fillRoundedRect(
        _ ctx: inout GraphicsContext,
        rect: CGRect,
        radius: CGFloat,
        color: Color
    ) {
        ctx.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
    }

    private func drawIllustration(in ctx: inout GraphicsContext, w: CGFloat, h: CGFloat) {
        let limb = max(2.2, w * 0.085)
        let torso = max(3.0, w * 0.12)
        let headR = w * 0.095
        let barW = max(1.8, w * 0.065)

        switch illustration {
        case .backSquat, .frontSquat:
            // Standing/squatting figure with barbell on shoulders
            let isFront = illustration == .frontSquat
            let headX = w * 0.52
            fillCircle(&ctx, center: CGPoint(x: headX, y: h * 0.22), radius: headR, color: figureColor)
            // Torso
            strokeLine(&ctx, from: CGPoint(x: headX, y: h * 0.34), to: CGPoint(x: w * 0.48, y: h * 0.58), color: figureColor, width: torso)
            // Legs (slight squat bend)
            strokeLine(&ctx, from: CGPoint(x: w * 0.48, y: h * 0.58), to: CGPoint(x: w * 0.57, y: h * 0.75), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.57, y: h * 0.75), to: CGPoint(x: w * 0.50, y: h * 0.90), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.48, y: h * 0.58), to: CGPoint(x: w * 0.42, y: h * 0.76), color: figureSecondary, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.42, y: h * 0.76), to: CGPoint(x: w * 0.40, y: h * 0.90), color: figureSecondary, width: limb)
            // Barbell + accent plates
            let barY = isFront ? h * 0.36 : h * 0.30
            strokeLine(&ctx, from: CGPoint(x: w * 0.24, y: barY + h * 0.04), to: CGPoint(x: w * 0.76, y: barY - h * 0.04), color: accentColor, width: barW)
            fillCircle(&ctx, center: CGPoint(x: w * 0.26, y: barY + h * 0.04), radius: w * 0.105, color: accentColor)
            fillCircle(&ctx, center: CGPoint(x: w * 0.74, y: barY - h * 0.04), radius: w * 0.085, color: accentColor.opacity(0.85))
            // Arm holding bar
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.38), to: CGPoint(x: w * 0.62, y: barY), color: figureColor, width: limb * 0.85)

        case .splitSquat, .lunge:
            // Split stance figure with accent dumbbells at sides
            fillCircle(&ctx, center: CGPoint(x: w * 0.52, y: h * 0.20), radius: headR, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.52, y: h * 0.32), to: CGPoint(x: w * 0.50, y: h * 0.56), color: figureColor, width: torso)
            // Front leg
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.56), to: CGPoint(x: w * 0.64, y: h * 0.70), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.64, y: h * 0.70), to: CGPoint(x: w * 0.64, y: h * 0.90), color: figureColor, width: limb)
            // Rear leg
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.56), to: CGPoint(x: w * 0.34, y: h * 0.74), color: figureSecondary, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.34, y: h * 0.74), to: CGPoint(x: w * 0.24, y: h * 0.86), color: figureSecondary, width: limb)
            // Arms + dumbbells
            strokeLine(&ctx, from: CGPoint(x: w * 0.52, y: h * 0.36), to: CGPoint(x: w * 0.48, y: h * 0.64), color: figureColor, width: limb * 0.85)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.36, y: h * 0.62, width: w * 0.13, height: h * 0.08), radius: 2, color: accentColor)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.54, y: h * 0.62, width: w * 0.13, height: h * 0.08), radius: 2, color: accentColor)

        case .deadlift:
            // Hinged figure gripping low barbell with large accent plates
            fillCircle(&ctx, center: CGPoint(x: w * 0.66, y: h * 0.30), radius: headR, color: figureColor)
            // Hinged torso
            strokeLine(&ctx, from: CGPoint(x: w * 0.58, y: h * 0.38), to: CGPoint(x: w * 0.34, y: h * 0.54), color: figureColor, width: torso)
            // Legs
            strokeLine(&ctx, from: CGPoint(x: w * 0.34, y: h * 0.54), to: CGPoint(x: w * 0.44, y: h * 0.72), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.72), to: CGPoint(x: w * 0.38, y: h * 0.88), color: figureColor, width: limb)
            // Arms straight down to bar
            strokeLine(&ctx, from: CGPoint(x: w * 0.56, y: h * 0.40), to: CGPoint(x: w * 0.56, y: h * 0.76), color: figureColor, width: limb * 0.85)
            // Low barbell + big plates
            strokeLine(&ctx, from: CGPoint(x: w * 0.24, y: h * 0.78), to: CGPoint(x: w * 0.78, y: h * 0.78), color: accentColor, width: barW)
            fillCircle(&ctx, center: CGPoint(x: w * 0.28, y: h * 0.78), radius: w * 0.13, color: accentColor)
            fillCircle(&ctx, center: CGPoint(x: w * 0.74, y: h * 0.78), radius: w * 0.11, color: accentColor.opacity(0.85))

        case .gobletSquat:
            // Upright figure cradling accent weight at chest
            fillCircle(&ctx, center: CGPoint(x: w * 0.50, y: h * 0.18), radius: headR, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.30), to: CGPoint(x: w * 0.48, y: h * 0.56), color: figureColor, width: torso)
            strokeLine(&ctx, from: CGPoint(x: w * 0.48, y: h * 0.56), to: CGPoint(x: w * 0.58, y: h * 0.74), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.58, y: h * 0.74), to: CGPoint(x: w * 0.52, y: h * 0.90), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.48, y: h * 0.56), to: CGPoint(x: w * 0.42, y: h * 0.74), color: figureSecondary, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.42, y: h * 0.74), to: CGPoint(x: w * 0.40, y: h * 0.90), color: figureSecondary, width: limb)
            // Arms holding goblet weight in front of chest
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.36), to: CGPoint(x: w * 0.62, y: h * 0.44), color: figureColor, width: limb * 0.85)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.57, y: h * 0.36, width: w * 0.13, height: h * 0.17), radius: 3, color: accentColor)

        case .hackSquat, .legPress:
            // Angled sled + seated/reclined figure
            strokeLine(&ctx, from: CGPoint(x: w * 0.24, y: h * 0.22), to: CGPoint(x: w * 0.54, y: h * 0.86), color: figureSecondary, width: barW * 1.1)
            strokeLine(&ctx, from: CGPoint(x: w * 0.22, y: h * 0.88), to: CGPoint(x: w * 0.82, y: h * 0.88), color: figureSecondary, width: barW)
            // Accent weight plate on sled
            fillCircle(&ctx, center: CGPoint(x: w * 0.32, y: h * 0.62), radius: w * 0.11, color: accentColor)
            // Figure reclining on sled
            fillCircle(&ctx, center: CGPoint(x: w * 0.38, y: h * 0.26), radius: headR * 0.9, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.42, y: h * 0.36), to: CGPoint(x: w * 0.52, y: h * 0.58), color: figureColor, width: torso * 0.95)
            strokeLine(&ctx, from: CGPoint(x: w * 0.52, y: h * 0.58), to: CGPoint(x: w * 0.72, y: h * 0.68), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.72, y: h * 0.68), to: CGPoint(x: w * 0.72, y: h * 0.84), color: figureColor, width: limb)

        case .hipAdduction, .legCurl, .legExtension:
            // Seated machine silhouette with accent roller/stack
            // Seat & backrest
            strokeLine(&ctx, from: CGPoint(x: w * 0.32, y: h * 0.42), to: CGPoint(x: w * 0.32, y: h * 0.66), color: figureSecondary, width: barW)
            strokeLine(&ctx, from: CGPoint(x: w * 0.32, y: h * 0.66), to: CGPoint(x: w * 0.60, y: h * 0.66), color: figureSecondary, width: barW)
            strokeLine(&ctx, from: CGPoint(x: w * 0.36, y: h * 0.66), to: CGPoint(x: w * 0.36, y: h * 0.88), color: figureSecondary, width: barW)
            // Seated figure
            fillCircle(&ctx, center: CGPoint(x: w * 0.42, y: h * 0.26), radius: headR * 0.92, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.42, y: h * 0.38), to: CGPoint(x: w * 0.44, y: h * 0.60), color: figureColor, width: torso * 0.92)
            // Leg position
            if illustration == .legExtension {
                strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.60), to: CGPoint(x: w * 0.76, y: h * 0.56), color: figureColor, width: limb)
                fillCircle(&ctx, center: CGPoint(x: w * 0.74, y: h * 0.62), radius: w * 0.085, color: accentColor)
            } else if illustration == .legCurl {
                strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.60), to: CGPoint(x: w * 0.66, y: h * 0.62), color: figureColor, width: limb)
                strokeLine(&ctx, from: CGPoint(x: w * 0.66, y: h * 0.62), to: CGPoint(x: w * 0.58, y: h * 0.84), color: figureColor, width: limb)
                fillCircle(&ctx, center: CGPoint(x: w * 0.66, y: h * 0.80), radius: w * 0.085, color: accentColor)
            } else {
                strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.60), to: CGPoint(x: w * 0.66, y: h * 0.66), color: figureColor, width: limb)
                strokeLine(&ctx, from: CGPoint(x: w * 0.66, y: h * 0.66), to: CGPoint(x: w * 0.66, y: h * 0.86), color: figureColor, width: limb)
                fillRoundedRect(&ctx, rect: CGRect(x: w * 0.56, y: h * 0.62, width: w * 0.16, height: h * 0.12), radius: 3, color: accentColor)
            }

        case .benchPress, .inclinePress, .chestFly:
            let incline = illustration == .inclinePress
            // Bench
            strokeLine(&ctx, from: CGPoint(x: w * 0.20, y: incline ? h * 0.56 : h * 0.70), to: CGPoint(x: w * 0.78, y: h * 0.70), color: figureSecondary, width: barW)
            strokeLine(&ctx, from: CGPoint(x: w * 0.30, y: h * 0.70), to: CGPoint(x: w * 0.30, y: h * 0.88), color: figureSecondary, width: barW)
            strokeLine(&ctx, from: CGPoint(x: w * 0.70, y: h * 0.70), to: CGPoint(x: w * 0.70, y: h * 0.88), color: figureSecondary, width: barW)
            // Lifter
            fillCircle(&ctx, center: CGPoint(x: w * 0.26, y: incline ? h * 0.42 : h * 0.58), radius: headR * 0.9, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.34, y: incline ? h * 0.50 : h * 0.60), to: CGPoint(x: w * 0.66, y: h * 0.60), color: figureColor, width: torso * 0.9)
            // Arms pressing up
            strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.58), to: CGPoint(x: w * 0.44, y: h * 0.30), color: figureColor, width: limb * 0.85)
            // Accent bar/weights
            if illustration == .chestFly {
                strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.58), to: CGPoint(x: w * 0.28, y: h * 0.32), color: figureColor, width: limb * 0.85)
                strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.58), to: CGPoint(x: w * 0.62, y: h * 0.32), color: figureColor, width: limb * 0.85)
                fillCircle(&ctx, center: CGPoint(x: w * 0.28, y: h * 0.30), radius: w * 0.085, color: accentColor)
                fillCircle(&ctx, center: CGPoint(x: w * 0.62, y: h * 0.30), radius: w * 0.085, color: accentColor)
            } else {
                strokeLine(&ctx, from: CGPoint(x: w * 0.22, y: h * 0.28), to: CGPoint(x: w * 0.68, y: h * 0.28), color: accentColor, width: barW)
                fillCircle(&ctx, center: CGPoint(x: w * 0.24, y: h * 0.28), radius: w * 0.10, color: accentColor)
                fillCircle(&ctx, center: CGPoint(x: w * 0.66, y: h * 0.28), radius: w * 0.10, color: accentColor)
            }

        case .pullUp, .latPulldown:
            // Overhead bar in accent
            strokeLine(&ctx, from: CGPoint(x: w * 0.18, y: h * 0.22), to: CGPoint(x: w * 0.82, y: h * 0.22), color: accentColor, width: barW * 1.1)
            // Arms gripping bar
            strokeLine(&ctx, from: CGPoint(x: w * 0.32, y: h * 0.22), to: CGPoint(x: w * 0.42, y: h * 0.44), color: figureColor, width: limb * 0.85)
            strokeLine(&ctx, from: CGPoint(x: w * 0.68, y: h * 0.22), to: CGPoint(x: w * 0.58, y: h * 0.44), color: figureColor, width: limb * 0.85)
            fillCircle(&ctx, center: CGPoint(x: w * 0.50, y: h * 0.36), radius: headR * 0.9, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.46), to: CGPoint(x: w * 0.50, y: h * 0.70), color: figureColor, width: torso * 0.95)
            strokeLine(&ctx, from: CGPoint(x: w * 0.46, y: h * 0.70), to: CGPoint(x: w * 0.44, y: h * 0.88), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.54, y: h * 0.70), to: CGPoint(x: w * 0.56, y: h * 0.88), color: figureColor, width: limb)

        case .row:
            // Bent-over / cable row
            fillCircle(&ctx, center: CGPoint(x: w * 0.64, y: h * 0.32), radius: headR * 0.92, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.56, y: h * 0.40), to: CGPoint(x: w * 0.34, y: h * 0.56), color: figureColor, width: torso)
            strokeLine(&ctx, from: CGPoint(x: w * 0.34, y: h * 0.56), to: CGPoint(x: w * 0.38, y: h * 0.88), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.56, y: h * 0.42), to: CGPoint(x: w * 0.64, y: h * 0.66), color: figureColor, width: limb * 0.85)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.52, y: h * 0.64, width: w * 0.24, height: h * 0.12), radius: 3, color: accentColor)

        case .shoulderPress, .lateralRaise, .shrug:
            fillCircle(&ctx, center: CGPoint(x: w * 0.50, y: h * 0.32), radius: headR * 0.9, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.44), to: CGPoint(x: w * 0.50, y: h * 0.70), color: figureColor, width: torso)
            strokeLine(&ctx, from: CGPoint(x: w * 0.46, y: h * 0.70), to: CGPoint(x: w * 0.42, y: h * 0.90), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.54, y: h * 0.70), to: CGPoint(x: w * 0.58, y: h * 0.90), color: figureColor, width: limb)
            if illustration == .shoulderPress {
                strokeLine(&ctx, from: CGPoint(x: w * 0.42, y: h * 0.46), to: CGPoint(x: w * 0.32, y: h * 0.20), color: figureColor, width: limb * 0.85)
                strokeLine(&ctx, from: CGPoint(x: w * 0.58, y: h * 0.46), to: CGPoint(x: w * 0.68, y: h * 0.20), color: figureColor, width: limb * 0.85)
                strokeLine(&ctx, from: CGPoint(x: w * 0.18, y: h * 0.18), to: CGPoint(x: w * 0.82, y: h * 0.18), color: accentColor, width: barW)
                fillCircle(&ctx, center: CGPoint(x: w * 0.22, y: h * 0.18), radius: w * 0.085, color: accentColor)
                fillCircle(&ctx, center: CGPoint(x: w * 0.78, y: h * 0.18), radius: w * 0.085, color: accentColor)
            } else if illustration == .lateralRaise {
                strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.46), to: CGPoint(x: w * 0.20, y: h * 0.46), color: figureColor, width: limb * 0.85)
                strokeLine(&ctx, from: CGPoint(x: w * 0.56, y: h * 0.46), to: CGPoint(x: w * 0.80, y: h * 0.46), color: figureColor, width: limb * 0.85)
                fillCircle(&ctx, center: CGPoint(x: w * 0.18, y: h * 0.46), radius: w * 0.085, color: accentColor)
                fillCircle(&ctx, center: CGPoint(x: w * 0.82, y: h * 0.46), radius: w * 0.085, color: accentColor)
            } else {
                strokeLine(&ctx, from: CGPoint(x: w * 0.42, y: h * 0.46), to: CGPoint(x: w * 0.34, y: h * 0.68), color: figureColor, width: limb * 0.85)
                strokeLine(&ctx, from: CGPoint(x: w * 0.58, y: h * 0.46), to: CGPoint(x: w * 0.66, y: h * 0.68), color: figureColor, width: limb * 0.85)
                fillRoundedRect(&ctx, rect: CGRect(x: w * 0.24, y: h * 0.66, width: w * 0.14, height: h * 0.09), radius: 2, color: accentColor)
                fillRoundedRect(&ctx, rect: CGRect(x: w * 0.62, y: h * 0.66, width: w * 0.14, height: h * 0.09), radius: 2, color: accentColor)
            }

        case .bicepCurl, .tricepPushdown, .tricepExtension, .dip:
            fillCircle(&ctx, center: CGPoint(x: w * 0.48, y: h * 0.22), radius: headR * 0.92, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.48, y: h * 0.34), to: CGPoint(x: w * 0.48, y: h * 0.62), color: figureColor, width: torso)
            strokeLine(&ctx, from: CGPoint(x: w * 0.48, y: h * 0.62), to: CGPoint(x: w * 0.44, y: h * 0.90), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.48, y: h * 0.62), to: CGPoint(x: w * 0.56, y: h * 0.90), color: figureSecondary, width: limb)
            if illustration == .tricepPushdown {
                strokeLine(&ctx, from: CGPoint(x: w * 0.74, y: h * 0.14), to: CGPoint(x: w * 0.74, y: h * 0.52), color: accentColor.opacity(0.65), width: barW * 0.8)
                strokeLine(&ctx, from: CGPoint(x: w * 0.52, y: h * 0.38), to: CGPoint(x: w * 0.56, y: h * 0.54), color: figureColor, width: limb * 0.85)
                strokeLine(&ctx, from: CGPoint(x: w * 0.56, y: h * 0.54), to: CGPoint(x: w * 0.74, y: h * 0.54), color: figureColor, width: limb * 0.85)
                fillRoundedRect(&ctx, rect: CGRect(x: w * 0.66, y: h * 0.50, width: w * 0.16, height: h * 0.09), radius: 2, color: accentColor)
            } else if illustration == .tricepExtension {
                strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.36), to: CGPoint(x: w * 0.62, y: h * 0.20), color: figureColor, width: limb * 0.85)
                fillCircle(&ctx, center: CGPoint(x: w * 0.68, y: h * 0.18), radius: w * 0.095, color: accentColor)
            } else if illustration == .dip {
                strokeLine(&ctx, from: CGPoint(x: w * 0.22, y: h * 0.58), to: CGPoint(x: w * 0.78, y: h * 0.58), color: accentColor, width: barW * 1.1)
                strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.38), to: CGPoint(x: w * 0.34, y: h * 0.58), color: figureColor, width: limb * 0.85)
                strokeLine(&ctx, from: CGPoint(x: w * 0.52, y: h * 0.38), to: CGPoint(x: w * 0.64, y: h * 0.58), color: figureColor, width: limb * 0.85)
            } else {
                // Bicep curl
                strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.38), to: CGPoint(x: w * 0.52, y: h * 0.54), color: figureColor, width: limb * 0.85)
                strokeLine(&ctx, from: CGPoint(x: w * 0.52, y: h * 0.54), to: CGPoint(x: w * 0.66, y: h * 0.44), color: figureColor, width: limb * 0.85)
                fillCircle(&ctx, center: CGPoint(x: w * 0.69, y: h * 0.42), radius: w * 0.095, color: accentColor)
            }

        case .kettlebellSwing, .genericKettlebell:
            // Kettlebell silhouette in accent + figure
            fillCircle(&ctx, center: CGPoint(x: w * 0.38, y: h * 0.26), radius: headR * 0.9, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.38, y: h * 0.38), to: CGPoint(x: w * 0.34, y: h * 0.62), color: figureColor, width: torso)
            strokeLine(&ctx, from: CGPoint(x: w * 0.34, y: h * 0.62), to: CGPoint(x: w * 0.38, y: h * 0.88), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.40, y: h * 0.42), to: CGPoint(x: w * 0.64, y: h * 0.46), color: figureColor, width: limb * 0.85)
            // Kettlebell handle + bell
            let bellCenter = CGPoint(x: w * 0.72, y: h * 0.52)
            ctx.stroke(
                Path(ellipseIn: CGRect(x: bellCenter.x - w * 0.08, y: bellCenter.y - w * 0.18, width: w * 0.16, height: w * 0.16)),
                with: .color(accentColor),
                lineWidth: barW * 0.9
            )
            fillCircle(&ctx, center: bellCenter, radius: w * 0.125, color: accentColor)

        case .pushUp, .plank:
            fillCircle(&ctx, center: CGPoint(x: w * 0.76, y: h * 0.44), radius: headR * 0.85, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.68, y: h * 0.52), to: CGPoint(x: w * 0.22, y: h * 0.72), color: figureColor, width: torso * 0.9)
            strokeLine(&ctx, from: CGPoint(x: w * 0.64, y: h * 0.54), to: CGPoint(x: w * 0.66, y: h * 0.78), color: figureColor, width: limb * 0.85)
            // Ground line accent
            strokeLine(&ctx, from: CGPoint(x: w * 0.16, y: h * 0.80), to: CGPoint(x: w * 0.84, y: h * 0.80), color: accentColor, width: barW)

        case .crunch, .hipThrust:
            fillCircle(&ctx, center: CGPoint(x: w * 0.28, y: h * 0.48), radius: headR * 0.85, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.36, y: h * 0.56), to: CGPoint(x: w * 0.56, y: h * 0.68), color: figureColor, width: torso * 0.9)
            strokeLine(&ctx, from: CGPoint(x: w * 0.56, y: h * 0.68), to: CGPoint(x: w * 0.70, y: h * 0.52), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.70, y: h * 0.52), to: CGPoint(x: w * 0.78, y: h * 0.78), color: figureColor, width: limb)
            if illustration == .hipThrust {
                fillCircle(&ctx, center: CGPoint(x: w * 0.54, y: h * 0.64), radius: w * 0.11, color: accentColor)
            } else {
                strokeLine(&ctx, from: CGPoint(x: w * 0.16, y: h * 0.80), to: CGPoint(x: w * 0.84, y: h * 0.80), color: accentColor, width: barW)
            }

        case .calfRaise:
            fillCircle(&ctx, center: CGPoint(x: w * 0.50, y: h * 0.20), radius: headR * 0.9, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.32), to: CGPoint(x: w * 0.50, y: h * 0.58), color: figureColor, width: torso)
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.58), to: CGPoint(x: w * 0.50, y: h * 0.80), color: figureColor, width: limb)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.28, y: h * 0.80, width: w * 0.44, height: h * 0.10), radius: 2.5, color: accentColor)

        case .cardioRun, .cardioBike, .cardioRow:
            fillCircle(&ctx, center: CGPoint(x: w * 0.58, y: h * 0.22), radius: headR * 0.9, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.54, y: h * 0.34), to: CGPoint(x: w * 0.44, y: h * 0.58), color: figureColor, width: torso * 0.92)
            strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.58), to: CGPoint(x: w * 0.66, y: h * 0.72), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.44, y: h * 0.58), to: CGPoint(x: w * 0.28, y: h * 0.78), color: figureSecondary, width: limb)
            if illustration == .cardioBike {
                ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.18, y: h * 0.64, width: w * 0.26, height: w * 0.26)), with: .color(accentColor), lineWidth: barW)
                ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.58, y: h * 0.64, width: w * 0.26, height: w * 0.26)), with: .color(accentColor), lineWidth: barW)
            } else {
                strokeLine(&ctx, from: CGPoint(x: w * 0.20, y: h * 0.86), to: CGPoint(x: w * 0.82, y: h * 0.86), color: accentColor, width: barW)
            }

        case .genericBarbell:
            strokeLine(&ctx, from: CGPoint(x: w * 0.16, y: h * 0.50), to: CGPoint(x: w * 0.84, y: h * 0.50), color: figureColor, width: barW)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.18, y: h * 0.28, width: w * 0.12, height: h * 0.44), radius: 3, color: accentColor)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.70, y: h * 0.28, width: w * 0.12, height: h * 0.44), radius: 3, color: accentColor)

        case .genericDumbbell:
            strokeLine(&ctx, from: CGPoint(x: w * 0.28, y: h * 0.50), to: CGPoint(x: w * 0.72, y: h * 0.50), color: figureColor, width: barW * 1.1)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.20, y: h * 0.34, width: w * 0.16, height: h * 0.32), radius: 3, color: accentColor)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.64, y: h * 0.34, width: w * 0.16, height: h * 0.32), radius: 3, color: accentColor)

        case .genericCable:
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.14), to: CGPoint(x: w * 0.50, y: h * 0.60), color: figureColor, width: barW)
            strokeLine(&ctx, from: CGPoint(x: w * 0.26, y: h * 0.62), to: CGPoint(x: w * 0.74, y: h * 0.62), color: accentColor, width: barW * 1.4)
            fillCircle(&ctx, center: CGPoint(x: w * 0.50, y: h * 0.26), radius: w * 0.10, color: accentColor)

        case .genericMachine:
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.24, y: h * 0.22, width: w * 0.52, height: h * 0.14), radius: 3, color: accentColor)
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.24, y: h * 0.42, width: w * 0.52, height: h * 0.14), radius: 3, color: accentColor.opacity(0.75))
            fillRoundedRect(&ctx, rect: CGRect(x: w * 0.24, y: h * 0.62, width: w * 0.52, height: h * 0.14), radius: 3, color: figureSecondary)

        case .genericBodyweight, .genericOther:
            fillCircle(&ctx, center: CGPoint(x: w * 0.50, y: h * 0.22), radius: headR, color: figureColor)
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.34), to: CGPoint(x: w * 0.50, y: h * 0.62), color: figureColor, width: torso)
            strokeLine(&ctx, from: CGPoint(x: w * 0.28, y: h * 0.44), to: CGPoint(x: w * 0.72, y: h * 0.44), color: accentColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.62), to: CGPoint(x: w * 0.38, y: h * 0.88), color: figureColor, width: limb)
            strokeLine(&ctx, from: CGPoint(x: w * 0.50, y: h * 0.62), to: CGPoint(x: w * 0.62, y: h * 0.88), color: figureColor, width: limb)
        }
    }
}
