import Foundation
import Observation
import SwiftUI

/// Tells the user when a finished activity couldn't be added to Apple Health. The recording
/// screen has already closed by then, so the notice lives above the tabs.
///
/// It appears once. After it is dismissed, later failures stay quiet until an activity
/// reaches Health again.
@MainActor
@Observable
final class HealthSaveNotice {
    static let shared = HealthSaveNotice()

    private(set) var message: String?
    @ObservationIgnored private let defaults: UserDefaults
    private static let dismissedKey = "healthSaveNoticeDismissed"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func reportFailure(_ text: String) {
        guard !defaults.bool(forKey: Self.dismissedKey) else { return }
        message = text
    }

    func reportSuccess() {
        defaults.removeObject(forKey: Self.dismissedKey)
        message = nil
    }

    func dismiss() {
        defaults.set(true, forKey: Self.dismissedKey)
        message = nil
    }
}

extension View {
    /// Applied inside each tab, so the notice sits above the tab bar instead of over it.
    func healthSaveNotice() -> some View { modifier(HealthSaveNoticeBanner()) }
}

private struct HealthSaveNoticeBanner: ViewModifier {
    private let notice = HealthSaveNotice.shared

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom) {
            if let message = notice.message {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Label(message, systemImage: "heart.slash")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Dismiss") { notice.dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("health.saveNotice.dismiss")
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("health.saveNotice")
            }
        }
    }
}
