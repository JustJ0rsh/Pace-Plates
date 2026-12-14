import SwiftUI

/// Vertical tick-mark section index overlaid on the trailing edge of the Exercise Catalog Picker.
/// Syncs with the active visible muscle group and derives drag selection from actual rendered tick geometry.
struct ExerciseSectionScrubber: View {
    let sections: [String]
    let activeSection: String?
    let onSelectSection: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDragging = false
    @State private var draggedSection: String?
    @State private var tickFrames: [String: CGRect] = [:]

    private let tickSpacing: CGFloat = 11
    private let coordinateSpaceName = "exercise_section_scrubber_track"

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
                    let currentSection = draggedSection ?? activeSection
                    let activeIndex = currentSection.flatMap { sections.firstIndex(of: $0) }
                    ForEach(Array(sections.enumerated()), id: \.element) { index, section in
                        let isActive = currentSection == section
                        let isNeighbor = activeIndex.map { abs($0 - index) == 1 } ?? false
                        Capsule()
                            .fill(isActive ? AppTheme.accentColor : AppTheme.secondaryTextColor.opacity(isNeighbor ? 0.55 : 0.35))
                            .frame(width: isActive ? 16 : (isNeighbor ? 9 : 7), height: isActive ? 3 : 2)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isActive)
                            .frame(width: 16, height: 3, alignment: .trailing)
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .named(coordinateSpaceName))
                            } action: { frame in
                                tickFrames[section] = frame
                            }
                    }
                }
                .padding(.vertical, 12)
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .coordinateSpace(name: coordinateSpaceName)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
                        .onChanged { value in
                            if !isDragging {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                                    isDragging = true
                                }
                            }
                            guard let section = nearestSection(forY: value.location.y) else { return }
                            if draggedSection != section {
                                draggedSection = section
                                Haptics.playImpact(.light)
                                onSelectSection(section)
                            }
                        }
                        .onEnded { _ in
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                                isDragging = false
                                draggedSection = nil
                            }
                        }
                )
            }
            .onChange(of: sections) { _, newSections in
                let valid = Set(newSections)
                tickFrames = tickFrames.filter { valid.contains($0.key) }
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

    private func nearestSection(forY y: CGFloat) -> String? {
        guard !sections.isEmpty else { return nil }
        var bestSection: String?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for section in sections {
            guard let frame = tickFrames[section] else { continue }
            let dist = abs(y - frame.midY)
            if dist < bestDistance {
                bestDistance = dist
                bestSection = section
            }
        }
        return bestSection ?? sections.first
    }
}
