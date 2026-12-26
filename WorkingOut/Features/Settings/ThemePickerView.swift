import SwiftUI

struct ThemePickerView: View {
    @Binding var appTheme: AppThemeOption
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(AppThemeOption.allCases) { option in
                    Button {
                        var transaction = Transaction()
                        transaction.animation = nil
                        withTransaction(transaction) {
                            appTheme = option
                        }
                    AppTheme.applyGlobalTheme()
                    } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(AppTheme.accentColor(for: option))
                                .frame(width: 14, height: 14)
                                .overlay(Circle().stroke(AppTheme.textColor.opacity(0.2), lineWidth: 1))

                            Text(option.displayName)
                                .foregroundStyle(AppTheme.textColor)

                            Spacer()

                            if option == appTheme {
                                Image(systemName: "checkmark")
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("Theme applies immediately across the app.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(AppTheme.backgroundColor, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(AppTheme.preferredColorScheme, for: .navigationBar)
        .appBackground(AppTheme.gradientSettings)
        .tint(AppTheme.accentColor)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}

#Preview {
    @Previewable @State var theme: AppThemeOption = .appDefault
    return NavigationStack { ThemePickerView(appTheme: $theme) }
}
