// MARK: - FloatingTile
import SwiftUI

// MARK: - Modifier
struct FloatingTile: ViewModifier {
    var cornerRadius: CGFloat = 16
    var shadowOpacity: Double = 0.15
    var shadowRadius: CGFloat = 10
    var shadowY: CGFloat = 6
    var strokeOpacity: Double = 0.35
    var showsShadow: Bool = true

    func body(content: Content) -> some View {
        let base = content
            .padding()
            .background(AppTheme.secondaryBackgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder((AppTheme.option == .light ? AppTheme.textColor : AppTheme.secondaryBackgroundColor).opacity(strokeOpacity))
            )
        if showsShadow {
            base.shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius, x: 0, y: shadowY)
        } else {
            base
        }
    }
}

// MARK: - View Helpers
extension View {
    func floatingTile(cornerRadius: CGFloat = 16, showsShadow: Bool = true) -> some View {
        modifier(FloatingTile(cornerRadius: cornerRadius, showsShadow: showsShadow))
    }
}
