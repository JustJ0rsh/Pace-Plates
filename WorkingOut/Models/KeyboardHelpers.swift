import Combine
import SwiftUI

extension View {
    /// Install at the app root so sheets and UIKit-backed fields behave alike.
    func selectTextOnFocus() -> some View {
        // A tap in a multiline editor should place the caret, even on first focus.
        onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { notification in
            guard let input = notification.object as? UITextField, input.hasText, !input.isSecureTextEntry else { return }

            // Let the first tap finish placing the caret. Later taps can move it normally.
            DispatchQueue.main.async { [weak input] in
                guard let input, input.isFirstResponder, input.markedTextRange == nil else { return }
                input.selectedTextRange = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument)
            }
        }
    }
}

extension View {
    /// The keyboard's top corners are rounded, so a bar resting on it must continue behind them.
    func keyboardBarBackground<S: ShapeStyle>(_ style: S) -> some View {
        background { Rectangle().fill(style).ignoresSafeArea(edges: .bottom) }
    }

    /// SwiftUI's keyboard toolbar can lay out an invalid accessory frame during presentation.
    /// Reserve space above the keyboard only while a field in this form has focus.
    func keyboardBar<Controls: View>(isFocused: Bool, @ViewBuilder controls: () -> Controls) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if isFocused {
                HStack(spacing: 12) { controls() }
                    .buttonStyle(.borderless)
                    .padding(.horizontal)
                    .frame(minHeight: 44)
                    .keyboardBarBackground(.bar)
            }
        }
    }

    func keyboardToolbar(isFocused: Bool, onPrimary: @escaping () -> Void) -> some View {
        keyboardBar(isFocused: isFocused) {
            Spacer()
            Button(action: onPrimary) {
                Text("Done").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("keyboard.dismiss")
        }
    }

    // Programmatically dismisses the keyboard (resigns first responder)
    func dismissKeyboard() {
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }
}
