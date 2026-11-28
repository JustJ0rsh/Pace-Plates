import SwiftUI

/// Vertical tick-mark section index overlaid on the trailing edge of the Exercise Catalog Picker.
/// Syncs with the active visible muscle group and supports tap/drag scrubbing with haptic ticks.
struct ExerciseSectionScrubber: View {
    let sections: [String]
    let activeSection: String?
    let onSelectSection: (String) -> Void

    @State private var isDragging = false
    @State private var draggedSection: String?

    private let tickSpacing: CGFloat = 11

    var body: some View {
        if sections.count > 1 {
            HStack(alignment: .center, spacing: 10) {
                if isDragging, let label = draggedSection ?? activeSection {
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                VStack(alignment: .trailing, spacing: tickSpacing) {
                    ForEach(sections, id: \.self) { section in
                        let isActive = (draggedSection ?? activeSection) == section
                        Capsule()
                            .fill(isActive ? AppTheme.accentColor : AppTheme.secondaryTextColor.opacity(0.45))
                            .frame(width: isActive ? 16 : 7, height: isActive ? 3 : 2)
                            .animation(.snappy(duration: 0.16), value: isActive)
                    }
                }
                .padding(.vertical, 12)
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDragging {
                                withAnimation(.snappy(duration: 0.15)) {
                                    isDragging = true
                                }
                            }
                            let totalHeight = max(1, CGFloat(sections.count) * (tickSpacing + 2) + 12)
                            let clampedY = min(max(value.location.y - 6, 0), totalHeight)
                            let fraction = clampedY / totalHeight
                            let index = min(sections.count - 1, max(0, Int(fraction * CGFloat(sections.count))))
                            let section = sections[index]
                            if draggedSection != section {
                                draggedSection = section
                                Haptics.playImpact(.light)
                                onSelectSection(section)
                            }
                        }
                        .onEnded { _ in
                            withAnimation(.snappy(duration: 0.2)) {
                                isDragging = false
                                draggedSection = nil
                            }
                        }
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Muscle group section index")
            .accessibilityValue(activeSection ?? sections.first ?? "")
            .accessibilityAdjustableAction { direction in
                guard let current = activeSection, let idx = sections.firstIndex(of: current) else {
                    if let first = sections.first { onSelectSection(first) }
                    return
                }
                switch direction {
                case .increment:
                    let next = min(sections.count - 1, idx + 1)
                    onSelectSection(sections[next])
                case .decrement:
                    let prev = max(0, idx - 1)
                    onSelectSection(sections[prev])
                @unknown default:
                    break
                }
            }
        }
    }
}
