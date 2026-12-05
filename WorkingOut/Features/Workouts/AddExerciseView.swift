import SwiftUI
import SwiftData

private enum CatalogPickerTab: String, CaseIterable, Identifiable {
    case catalog = "Catalog"
    case saved = "Saved"

    var id: String { rawValue }
}

private struct PickerExerciseItem: Identifiable {
    let id: String
    let normalizedName: String
    let name: String
    let muscleGroup: String
    let equipment: ExerciseEquipment
    let illustration: ExerciseIllustrationKey
    let definition: ExerciseDefinition?
    let isUserDefined: Bool
    let isSaved: Bool
}

struct AddExerciseView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: [SortDescriptor<ExerciseDefinition>(\.name)]) private var exerciseDefinitions: [ExerciseDefinition]

    @AppStorage("weightUnit") private var preferredWeightUnit = "lbs"

    let workoutSession: WorkoutSession
    let onAdd: ((ExerciseLog) -> Void)?

    @State private var preferences = ExerciseCatalogPreferencesStore.shared
    @State private var selectedTab: CatalogPickerTab = .catalog
    @State private var pillTab: CatalogPickerTab = .catalog
    @State private var selectedEquipment: ExerciseEquipment? = nil
    @State private var searchText = ""
    @State private var cachedCatalogItems: [PickerExerciseItem] = []
    @State private var estimated1RMByName: [String: Double] = [:]
    @State private var activeSection: String? = nil
    @State private var isCommittingSelection = false

    @State private var showingAddCustomExercise = false
    @State private var newExerciseName = ""
    @State private var selectedMuscleGroup = "Legs"
    @State private var selectedNewEquipment: ExerciseEquipment = .barbell

    @State private var historyExerciseName: String? = nil
    @State private var editingItem: PickerExerciseItem? = nil
    @State private var editingMuscleGroup: String = "Legs"
    @State private var editingEquipment: ExerciseEquipment = .barbell

    @State private var showingHiddenExercises = false
    @State private var pendingDeleteDefinition: ExerciseDefinition? = nil
    @State private var errorMessage: String? = nil

    @Namespace private var tabNamespace
    @FocusState private var isSearchFocused: Bool

    private let muscleGroups = ExerciseCatalogMetadata.canonicalMuscleGroups
    private let topScrollAnchorID = "exercise_picker_scroll_top"

    init(workoutSession: WorkoutSession, onAdd: ((ExerciseLog) -> Void)? = nil) {
        self.workoutSession = workoutSession
        self.onAdd = onAdd
    }

    // MARK: - Merged read-only catalog projection (zero writes on browse)

    private static func normalizedMuscleGroup(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Other" }
        if let canonical = ExerciseCatalogMetadata.canonicalMuscleGroups.first(
            where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        ) {
            return canonical
        }
        return trimmed
    }

    private var catalogRebuildKey: Int {
        var hasher = Hasher()
        hasher.combine(exerciseDefinitions.count)
        for def in exerciseDefinitions {
            hasher.combine(def.persistentModelID)
            hasher.combine(def.name)
            hasher.combine(def.muscleGroup)
            hasher.combine(def.isUserDefined)
        }
        for (key, value) in preferences.customEquipment.sorted(by: { $0.key < $1.key }) {
            hasher.combine(key)
            hasher.combine(value)
        }
        return hasher.finalize()
    }

    private func buildUnfilteredItems() -> [PickerExerciseItem] {
        var itemsByNormalizedName: [String: PickerExerciseItem] = [:]

        // Persisted ExerciseDefinition rows always win (preserving user-edited muscle groups and history links).
        for def in exerciseDefinitions {
            let trimmed = def.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let normalized = ExerciseCatalogMetadata.normalize(trimmed)
            guard !normalized.isEmpty else { continue }

            // Deterministic tie-break if duplicate normalized names exist locally: prefer non-user-defined, then lowest UUID.
            if let existing = itemsByNormalizedName[normalized], let existingDef = existing.definition {
                let keepNew: Bool
                if existingDef.isUserDefined != def.isUserDefined {
                    keepNew = !def.isUserDefined
                } else {
                    keepNew = def.id.uuidString < existingDef.id.uuidString
                }
                if !keepNew { continue }
            }

            let group = Self.normalizedMuscleGroup(def.muscleGroup)
            let override = preferences.equipmentOverride(for: normalized)
            let resolved = ExerciseCatalogMetadata.resolve(
                name: trimmed,
                muscleGroup: group,
                equipmentOverride: override
            )

            itemsByNormalizedName[normalized] = PickerExerciseItem(
                id: "def-\(String(describing: def.persistentModelID))-\(normalized)",
                normalizedName: normalized,
                name: trimmed,
                muscleGroup: group,
                equipment: resolved.equipment,
                illustration: resolved.illustration,
                definition: def,
                isUserDefined: def.isUserDefined,
                isSaved: false
            )
        }

        // Merge curated on-demand catalog entries in memory only (no SwiftData insert until selected).
        for entry in ExerciseCatalogMetadata.onDemandCatalogEntries {
            guard itemsByNormalizedName[entry.normalizedName] == nil else { continue }
            let override = preferences.equipmentOverride(for: entry.normalizedName)
            itemsByNormalizedName[entry.normalizedName] = PickerExerciseItem(
                id: "catalog-\(entry.normalizedName)",
                normalizedName: entry.normalizedName,
                name: entry.name,
                muscleGroup: entry.muscleGroup,
                equipment: override ?? entry.equipment,
                illustration: entry.illustration,
                definition: nil,
                isUserDefined: false,
                isSaved: false
            )
        }

        return itemsByNormalizedName.values
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var allUnfilteredItems: [PickerExerciseItem] {
        cachedCatalogItems.isEmpty ? buildUnfilteredItems() : cachedCatalogItems
    }

    private var allDisplayItems: [PickerExerciseItem] {
        allUnfilteredItems.filter { !preferences.isHidden(normalizedName: $0.normalizedName) }
    }

    private var hiddenItems: [PickerExerciseItem] {
        allUnfilteredItems.filter { preferences.isHidden(normalizedName: $0.normalizedName) }
    }

    private var filteredItems: [PickerExerciseItem] {
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return allDisplayItems.filter { item in
            if selectedTab == .saved && !preferences.isSaved(normalizedName: item.normalizedName) {
                return false
            }
            if let selectedEquipment, item.equipment != selectedEquipment {
                return false
            }
            if !trimmedSearch.isEmpty {
                let matchesName = item.name.localizedCaseInsensitiveContains(trimmedSearch)
                let matchesGroup = item.muscleGroup.localizedCaseInsensitiveContains(trimmedSearch)
                let matchesEquipment = item.equipment.displayName.localizedCaseInsensitiveContains(trimmedSearch)
                if !matchesName && !matchesGroup && !matchesEquipment {
                    return false
                }
            }
            return true
        }
    }

    private var hasActiveFilters: Bool {
        selectedEquipment != nil || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var estimateTaskKey: String {
        let currentSessionCount = workoutSession.exerciseLogs?.count ?? 0
        return "\(preferredWeightUnit)-\(exerciseDefinitions.count)-\(currentSessionCount)"
    }

    // MARK: - Body

    var body: some View {
        let itemsByGroup = Dictionary(grouping: filteredItems, by: \.muscleGroup)
        let groups = ExerciseCatalogMetadata.sortMuscleGroups(Array(itemsByGroup.keys))
        return ZStack {
            sheetBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                topHeaderBar
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 12)

                equipmentFilterRow
                    .padding(.bottom, 10)

                exerciseListContent(groups: groups, itemsByGroup: itemsByGroup)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            floatingSearchBar
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
        }
        .preferredColorScheme(AppTheme.preferredColorScheme)
        .task(id: estimateTaskKey) {
            await loadEstimatedOneRepMaxes()
        }
        .onChange(of: groups) { _, newGroups in
            if let current = activeSection, newGroups.contains(current) { return }
            activeSection = newGroups.first
        }
        .onChange(of: catalogRebuildKey) { _, _ in
            cachedCatalogItems = buildUnfilteredItems()
        }
        .onAppear {
            cachedCatalogItems = buildUnfilteredItems()
            if activeSection == nil {
                activeSection = groups.first
            }
        }
        .sheet(isPresented: $showingAddCustomExercise) {
            customExerciseSheet
        }
        .sheet(isPresented: $showingHiddenExercises) {
            hiddenExercisesSheet
        }
        .sheet(isPresented: Binding(get: { historyExerciseName != nil }, set: { if !$0 { historyExerciseName = nil } })) {
            if let name = historyExerciseName {
                exerciseHistorySheet(for: name)
            }
        }
        .sheet(item: $editingItem) { item in
            editExerciseSheet(for: item)
        }
        .alert(
            "Delete Custom Exercise?",
            isPresented: Binding(
                get: { pendingDeleteDefinition != nil },
                set: { if !$0 { pendingDeleteDefinition = nil } }
            ),
            presenting: pendingDeleteDefinition
        ) { exercise in
            Button("Delete", role: .destructive) {
                deleteExerciseDefinition(exercise)
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteDefinition = nil
            }
        } message: { exercise in
            Text("Past workout sets for \"\(exercise.name)\" will keep their logged name, but the exercise will be removed from your catalog.")
        }
        .alert(
            "Unable to Update Exercise",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Surface Tokens

    private var sheetBackground: some View {
        Group {
            if AppTheme.option == .light {
                AppTheme.gradientWorkouts
            } else {
                LinearGradient(
                    colors: [
                        Color(white: 0.08),
                        Color(white: 0.05)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    private var cardSurfaceColor: Color {
        AppTheme.option == .light
            ? AppTheme.secondaryBackgroundColor.opacity(0.92)
            : Color.white.opacity(0.06)
    }

    private var cardBorderColor: Color {
        AppTheme.option == .light
            ? Color.black.opacity(0.07)
            : Color.white.opacity(0.08)
    }

    // MARK: - Top Header Bar

    @ViewBuilder
    private var topHeaderBar: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                GlassEffectContainer(spacing: 12) {
                    HStack {
                        closeHeaderButton
                        Spacer()
                        addCustomHeaderButton
                    }
                }
                tabSegmentPill
            }
        } else {
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    closeHeaderButton
                    Spacer(minLength: 4)
                    tabSegmentPill
                    Spacer(minLength: 4)
                    addCustomHeaderButton
                }
            }
        }
    }

    private var closeHeaderButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(AppTheme.textColor)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("exercise_picker.close")
    }

    private var addCustomHeaderButton: some View {
        Button {
            newExerciseName = ""
            selectedMuscleGroup = activeSection ?? "Legs"
            selectedNewEquipment = selectedEquipment ?? .barbell
            showingAddCustomExercise = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(AppTheme.accentColor, in: Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Add Custom Exercise")
        .accessibilityIdentifier("exercise_picker.add_custom")
    }

    private var tabSegmentPill: some View {
        HStack(spacing: 2) {
            ForEach(CatalogPickerTab.allCases) { tab in
                let isSelected = pillTab == tab
                Button {
                    guard selectedTab != tab else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        pillTab = tab
                    }
                    selectedTab = tab
                    Haptics.playImpact(.light)
                } label: {
                    Text(tab.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(isSelected ? AppTheme.textColor : AppTheme.secondaryTextColor)
                        .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 14 : 18)
                        .padding(.vertical, 9)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(
                                        AppTheme.option == .light
                                            ? Color.black.opacity(0.10)
                                            : Color.white.opacity(0.16)
                                    )
                                    .matchedGeometryEffect(id: "catalog_tab_pill", in: tabNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("exercise_picker.tab.\(tab.rawValue.lowercased())")
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
    }

    // MARK: - Equipment Filter Chips

    private var equipmentFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ExerciseEquipment.filterChips) { equipment in
                    let isSelected = selectedEquipment == equipment
                    Button {
                        selectedEquipment = isSelected ? nil : equipment
                        Haptics.playImpact(.light)
                    } label: {
                        Text(equipment.displayName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .foregroundStyle(isSelected ? .white : AppTheme.textColor.opacity(0.9))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background {
                                Capsule()
                                    .fill(
                                        isSelected
                                            ? AppTheme.accentColor
                                            : (AppTheme.option == .light
                                                ? AppTheme.secondaryBackgroundColor
                                                : Color.white.opacity(0.09))
                                    )
                            }
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        isSelected
                                            ? AppTheme.accentColor.opacity(0.7)
                                            : Color.white.opacity(AppTheme.option == .light ? 0.0 : 0.08),
                                        lineWidth: 1
                                    )
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isSelected ? "Selected" : "Not selected")
                    .accessibilityIdentifier("exercise_picker.equipment.\(equipment.rawValue.lowercased())")
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Exercise List & Scrubber

    private func exerciseListContent(groups: [String], itemsByGroup: [String: [PickerExerciseItem]]) -> some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .trailing) {
                if groups.isEmpty {
                    emptyStateView
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            Color.clear
                                .frame(height: 0.5)
                                .id(topScrollAnchorID)

                            ForEach(groups, id: \.self) { group in
                                sectionBlock(for: group, items: itemsByGroup[group] ?? [])
                                    .id(group)
                            }

                            if !preferences.hiddenNames.isEmpty {
                                hiddenFooterButton
                                    .padding(.top, 4)
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 24)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.1) { visibleIDs in
                        if let firstVisible = groups.first(where: { visibleIDs.contains($0) }) {
                            activeSection = firstVisible
                        }
                    }
                    .onChange(of: searchText) { _, _ in
                        resetScrollToTop(proxy: proxy, firstGroup: groups.first)
                    }
                    .onChange(of: selectedEquipment) { _, _ in
                        resetScrollToTop(proxy: proxy, firstGroup: groups.first)
                    }
                    .onChange(of: selectedTab) { _, _ in
                        resetScrollToTop(proxy: proxy, firstGroup: groups.first)
                    }
                }

                ExerciseSectionScrubber(
                    sections: groups,
                    activeSection: activeSection
                ) { targetSection in
                    activeSection = targetSection
                    proxy.scrollTo(targetSection, anchor: .top)
                }
                .padding(.trailing, 4)
            }
        }
    }

    private func resetScrollToTop(proxy: ScrollViewProxy, firstGroup: String?) {
        activeSection = firstGroup
        proxy.scrollTo(topScrollAnchorID, anchor: .top)
    }

    private var hiddenFooterButton: some View {
        Button {
            showingHiddenExercises = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "eye.slash")
                Text("Hidden Exercises (\(preferences.hiddenNames.count))")
                Spacer()
                Text("Manage")
                    .foregroundStyle(AppTheme.accentColor)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(AppTheme.secondaryTextColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(cardSurfaceColor)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("exercise_picker.manage_hidden")
    }

    private func sectionBlock(for group: String, items: [PickerExerciseItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(group)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.secondaryTextColor)
                .padding(.leading, 8)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    exerciseRow(item)

                    if index < items.count - 1 {
                        Divider()
                            .overlay(Color.white.opacity(AppTheme.option == .light ? 0.0 : 0.06))
                            .padding(.leading, 78)
                            .padding(.trailing, 16)
                    }
                }
            }
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(cardSurfaceColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(cardBorderColor, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    private func exerciseRow(_ item: PickerExerciseItem) -> some View {
        let est1RM = estimated1RMByName[item.normalizedName]
        let isBookmarked = preferences.isSaved(normalizedName: item.normalizedName)

        return HStack(spacing: 14) {
            Button {
                selectItem(item)
            } label: {
                HStack(spacing: 14) {
                    ExerciseThumbnailView(illustration: item.illustration, equipment: item.equipment, size: 52)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(AppTheme.textColor)
                            .multilineTextAlignment(.leading)

                        Text(item.equipment.displayName)
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondaryTextColor)

                        if let est1RM, est1RM.isFinite, est1RM > 0, est1RM <= WorkoutStatistics.maxDisplayableEstimate {
                            oneRepMaxBadge(value: est1RM)
                                .padding(.top, 2)
                        }
                    }

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isCommittingSelection)
            .accessibilityAction(named: isBookmarked ? "Remove from Saved" : "Save Exercise") {
                preferences.toggleSaved(normalizedName: item.normalizedName)
            }
            .accessibilityAction(named: "Recent History") {
                historyExerciseName = item.name
            }
            .accessibilityAction(named: "Edit Category & Equipment") {
                editingItem = item
                editingMuscleGroup = item.muscleGroup
                editingEquipment = item.equipment
            }
            .accessibilityAction(named: "Hide from Picker") {
                preferences.setHidden(true, for: item.normalizedName)
            }

            Button {
                Haptics.playImpact(.light)
                preferences.toggleSaved(normalizedName: item.normalizedName)
            } label: {
                Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(
                        isBookmarked
                            ? AppTheme.accentColor
                            : AppTheme.secondaryTextColor.opacity(0.45)
                    )
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Exposed as a named accessibility action on the primary row button to avoid duplicate row buttons in VoiceOver.
            .accessibilityHidden(true)
        }
        .padding(.leading, 14)
        .padding(.trailing, 20) // Keep clear of the right-edge section scrubber
        .padding(.vertical, 10)
        .contextMenu {
            Button {
                preferences.toggleSaved(normalizedName: item.normalizedName)
            } label: {
                Label(
                    isBookmarked ? "Remove from Saved" : "Save Exercise",
                    systemImage: isBookmarked ? "bookmark.slash" : "bookmark"
                )
            }

            Button {
                historyExerciseName = item.name
            } label: {
                Label("Recent History", systemImage: "clock.arrow.circlepath")
            }

            Button {
                editingItem = item
                editingMuscleGroup = item.muscleGroup
                editingEquipment = item.equipment
            } label: {
                Label("Edit Category & Equipment", systemImage: "pencil")
            }

            Divider()

            Button {
                preferences.setHidden(true, for: item.normalizedName)
            } label: {
                Label("Hide from Picker", systemImage: "eye.slash")
            }

            if let def = item.definition, def.isUserDefined {
                Button(role: .destructive) {
                    pendingDeleteDefinition = def
                } label: {
                    Label("Delete Custom Exercise", systemImage: "trash")
                }
            }
        }
    }

    private func oneRepMaxBadge(value: Double) -> some View {
        let unitLabel = UnitConverter.canonicalWeightUnit(preferredWeightUnit)
        let formattedValue = value.rounded().formatted(.number.precision(.fractionLength(0)))
        return Text("Est. 1RM \(formattedValue) \(unitLabel)")
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.accentColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(AppTheme.accentColor.opacity(0.18))
            )
    }

    // MARK: - Empty States

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            if selectedTab == .saved && !hasActiveFilters {
                ContentUnavailableView(
                    "No Saved Exercises",
                    systemImage: "bookmark",
                    description: Text("Bookmark exercises from Catalog or add a custom exercise. Saved bookmarks and custom equipment tags are stored on this iPhone.")
                )
                Button("Browse Catalog") {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        pillTab = .catalog
                    }
                    selectedTab = .catalog
                }
                .buttonStyle(.borderedProminent)
            } else {
                ContentUnavailableView(
                    "No Matching Exercises",
                    systemImage: "magnifyingglass",
                    description: Text("Try a different search or clear your active equipment filter.")
                )
                if hasActiveFilters {
                    Button("Clear Filters") {
                        selectedEquipment = nil
                        searchText = ""
                    }
                    .buttonStyle(.bordered)
                }
            }

            if !preferences.hiddenNames.isEmpty {
                Button("Manage Hidden Exercises (\(preferences.hiddenNames.count))") {
                    showingHiddenExercises = true
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppTheme.accentColor)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    // MARK: - Floating Bottom Glass Search Bar

    private var floatingSearchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(AppTheme.secondaryTextColor)
                .accessibilityHidden(true)

            TextField("Search exercises", text: $searchText)
                .focused($isSearchFocused)
                .foregroundStyle(AppTheme.textColor)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityAddTraits(.isSearchField)
                .accessibilityIdentifier("exercise_picker.search")

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(AppTheme.secondaryTextColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 48)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    // MARK: - Nested Sheets (Custom Exercise, Hidden Exercises, History, Edit)

    private var customExerciseSheet: some View {
        NavigationStack {
            Form {
                Section("Exercise Details") {
                    TextField("Exercise Name", text: $newExerciseName)

                    Picker("Muscle Group", selection: $selectedMuscleGroup) {
                        ForEach(muscleGroups, id: \.self) { group in
                            Text(group).tag(group)
                        }
                    }

                    Picker("Equipment", selection: $selectedNewEquipment) {
                        ForEach(ExerciseEquipment.allCases) { eq in
                            Text(eq.displayName).tag(eq)
                        }
                    }
                }

                Section {
                    Text("Equipment tags are saved locally on this iPhone and do not modify synced workout history.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .appBackground(AppTheme.gradientWorkouts)
            .scrollContentBackground(.hidden)
            .navigationTitle("New Custom Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        showingAddCustomExercise = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        addCustomExercise()
                    }
                    .disabled(newExerciseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var hiddenExercisesSheet: some View {
        NavigationStack {
            List {
                if hiddenItems.isEmpty && preferences.hiddenNames.isEmpty {
                    ContentUnavailableView(
                        "No Hidden Exercises",
                        systemImage: "eye",
                        description: Text("Exercises you hide from the picker will appear here so you can restore them anytime.")
                    )
                } else {
                    Section {
                        ForEach(hiddenItems) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.headline)
                                    Text("\(item.muscleGroup) • \(item.equipment.displayName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Restore") {
                                    preferences.setHidden(false, for: item.normalizedName)
                                }
                                .buttonStyle(.bordered)
                            }
                        }

                        // Include any hidden keys whose catalog rows are not currently loaded.
                        let visibleHiddenKeys = Set(hiddenItems.map(\.normalizedName))
                        let orphanedKeys = preferences.hiddenNames.subtracting(visibleHiddenKeys).sorted()
                        ForEach(orphanedKeys, id: \.self) { key in
                            HStack {
                                Text(key.capitalized)
                                    .font(.headline)
                                Spacer()
                                Button("Restore") {
                                    preferences.setHidden(false, for: key)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    } footer: {
                        Text("Hidden status is stored locally on this iPhone and never deletes workout history.")
                    }
                }
            }
            .appBackground(AppTheme.gradientWorkouts)
            .scrollContentBackground(.hidden)
            .navigationTitle("Hidden Exercises")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        showingHiddenExercises = false
                    }
                }
                if !preferences.hiddenNames.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Restore All") {
                            for key in Array(preferences.hiddenNames) {
                                preferences.setHidden(false, for: key)
                            }
                        }
                    }
                }
            }
        }
    }

    private func exerciseHistorySheet(for name: String) -> some View {
        ZStack {
            AppTheme.gradientWorkouts.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 12) {
                Text("Recent Workouts for \(name)")
                    .font(.headline)
                    .padding(.top, 16)

                let recent = lastThreeWorkouts(forExerciseName: name)
                if recent.isEmpty {
                    ContentUnavailableView(
                        "No History",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("You haven't logged this exercise yet.")
                    )
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(Array(recent.enumerated()), id: \.offset) { _, item in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(item.date.formatted(date: .abbreviated, time: .omitted))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)

                                    ForEach(item.sets) { set in
                                        HStack {
                                            Text("Set \(set.setNumber)")
                                                .fontWeight(.medium)
                                            Spacer()
                                            Text(set.summaryText)
                                        }
                                        .font(.callout)
                                        .padding(.vertical, 2)
                                    }
                                }
                                .padding()
                                .background(AppTheme.secondaryBackgroundColor)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                        .padding(.bottom, 16)
                    }
                }
            }
            .padding(.horizontal)
        }
        .presentationDetents([.fraction(0.45), .medium, .large])
        .presentationDragIndicator(.visible)
        .foregroundColor(AppTheme.textColor)
    }

    private func editExerciseSheet(for item: PickerExerciseItem) -> some View {
        NavigationStack {
            Form {
                Section("Exercise Name") {
                    Text(item.name)
                        .foregroundColor(AppTheme.textColor)
                }

                if item.definition != nil {
                    Section("Category") {
                        Picker("Muscle Group", selection: $editingMuscleGroup) {
                            ForEach(allEditableMuscleGroups(including: item.muscleGroup), id: \.self) { group in
                                Text(group).tag(group)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                }

                Section("Equipment (This iPhone)") {
                    Picker("Equipment", selection: $editingEquipment) {
                        ForEach(ExerciseEquipment.allCases) { eq in
                            Text(eq.displayName).tag(eq)
                        }
                    }
                    .pickerStyle(.menu)
                }

                if item.definition != nil {
                    Section {
                        Text("Changing the category updates this exercise for past and future workouts. Equipment tags stay local to this iPhone.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .appBackground(AppTheme.gradientWorkouts)
            .scrollContentBackground(.hidden)
            .navigationTitle("Edit Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        editingItem = nil
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveExerciseEdit(for: item)
                    }
                }
            }
        }
    }

    private func allEditableMuscleGroups(including current: String) -> [String] {
        if muscleGroups.contains(current) || current.isEmpty {
            return muscleGroups
        }
        return muscleGroups + [current]
    }

    // MARK: - Async Off-Main Read-Only Est. 1RM Projection

    private func loadEstimatedOneRepMaxes() async {
        // Run the SwiftData scan and Epley aggregation off the MainActor on a dedicated
        // read-only context from the same ModelContainer (zero writes, never opens a second container).
        let container = modelContext.container
        let targetUnit = preferredWeightUnit
        let computed: [String: Double] = await Task.detached(priority: .userInitiated) {
            let backgroundContext = ModelContext(container)
            backgroundContext.autosaveEnabled = false
            let sessions = (try? backgroundContext.fetch(FetchDescriptor<WorkoutSession>())) ?? []
            var confirmedSets: [WorkoutStatistics.ConfirmedStrengthSet] = []
            confirmedSets.reserveCapacity(sessions.count * 6)
            for session in sessions {
                if Task.isCancelled { return [:] }
                confirmedSets.append(contentsOf: WorkoutStatistics.confirmedStrengthSets(in: session))
            }
            if Task.isCancelled { return [:] }
            return WorkoutStatistics.estimatedOneRepMaxByExercise(from: confirmedSets, targetUnit: targetUnit)
        }.value
        guard !Task.isCancelled else { return }
        estimated1RMByName = computed
    }

    // MARK: - Selection, Creation, Edit & Isolated Safe Delete

    private func selectItem(_ item: PickerExerciseItem) {
        guard !isCommittingSelection else { return }
        isCommittingSelection = true

        if let existingDef = item.definition {
            addExercise(existingDef, newlyInsertedDefinition: nil)
            return
        }

        // Lazy materialization for on-demand catalog entries via normalized find-or-create.
        let (definition, insertedNew) = findOrCreateDefinition(
            name: item.name,
            muscleGroup: item.muscleGroup,
            isUserDefined: false
        )
        addExercise(definition, newlyInsertedDefinition: insertedNew ? definition : nil)
    }

    private func findOrCreateDefinition(
        name: String,
        muscleGroup: String,
        isUserDefined: Bool
    ) -> (definition: ExerciseDefinition, insertedNew: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTarget = ExerciseCatalogMetadata.normalize(trimmed)
        let liveDefs = (try? modelContext.fetch(FetchDescriptor<ExerciseDefinition>())) ?? exerciseDefinitions
        let matches = liveDefs.filter { ExerciseCatalogMetadata.normalize($0.name) == normalizedTarget }

        if let existing = matches.sorted(by: { lhs, rhs in
            if lhs.isUserDefined != rhs.isUserDefined { return !lhs.isUserDefined }
            return lhs.id.uuidString < rhs.id.uuidString
        }).first {
            return (existing, false)
        }

        let created = ExerciseDefinition(
            name: trimmed,
            muscleGroup: muscleGroup,
            isUserDefined: isUserDefined
        )
        modelContext.insert(created)
        return (created, true)
    }

    private func addExercise(_ exercise: ExerciseDefinition, newlyInsertedDefinition: ExerciseDefinition?) {
        let allLogs = workoutSession.exerciseLogs ?? []

        let nextSetNumber = (allLogs
            .filter { ($0.exerciseName ?? "") == exercise.name }
            .map(\.setNumber)
            .max() ?? 0) + 1

        let exerciseOrder: Int
        if let existingLog = allLogs.first(where: { ($0.exerciseName ?? "") == exercise.name }) {
            exerciseOrder = existingLog.exerciseOrder
        } else {
            exerciseOrder = (allLogs.map(\.exerciseOrder).max() ?? -1) + 1
        }

        var defaultWeight: Double = 0
        if isCalisthenics(exercise.name), let bw = latestBodyWeight(preferredUnit: preferredWeightUnit) {
            defaultWeight = bw
        }

        let log = ExerciseLog(
            reps: 0,
            weight: defaultWeight,
            weightUnit: preferredWeightUnit,
            setNumber: nextSetNumber,
            exerciseName: exercise.name,
            exerciseOrder: exerciseOrder
        )
        log.exerciseDefinition = exercise
        log.workoutSession = workoutSession
        if var arr = workoutSession.exerciseLogs {
            arr.append(log)
            workoutSession.exerciseLogs = arr
        } else {
            workoutSession.exerciseLogs = [log]
        }

        let saved = PersistenceSave.commit(modelContext, action: "add exercise to workout") { message in
            errorMessage = message
        }

        guard saved else {
            // Roll back only this picker's pending insertions without disturbing unrelated session edits.
            if var arr = workoutSession.exerciseLogs {
                arr.removeAll { $0.id == log.id }
                workoutSession.exerciseLogs = arr
            }
            log.workoutSession = nil
            modelContext.delete(log)
            if let newlyInsertedDefinition {
                modelContext.delete(newlyInsertedDefinition)
            }
            isCommittingSelection = false
            return
        }

        Haptics.playImpact(.light)
        onAdd?(log)
        dismiss()
    }

    private func addCustomExercise() {
        let trimmed = newExerciseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCommittingSelection else { return }
        isCommittingSelection = true

        let (definition, insertedNew) = findOrCreateDefinition(
            name: trimmed,
            muscleGroup: selectedMuscleGroup,
            isUserDefined: true
        )
        let normalized = ExerciseCatalogMetadata.normalize(definition.name)
        let chosenEquipment = selectedNewEquipment

        let allLogs = workoutSession.exerciseLogs ?? []
        let nextSetNumber = (allLogs.filter { ($0.exerciseName ?? "") == definition.name }.map(\.setNumber).max() ?? 0) + 1
        let exerciseOrder: Int = allLogs.first(where: { ($0.exerciseName ?? "") == definition.name })?.exerciseOrder
            ?? ((allLogs.map(\.exerciseOrder).max() ?? -1) + 1)

        var defaultWeight: Double = 0
        if isCalisthenics(definition.name), let bw = latestBodyWeight(preferredUnit: preferredWeightUnit) {
            defaultWeight = bw
        }

        let log = ExerciseLog(
            reps: 0,
            weight: defaultWeight,
            weightUnit: preferredWeightUnit,
            setNumber: nextSetNumber,
            exerciseName: definition.name,
            exerciseOrder: exerciseOrder
        )
        log.exerciseDefinition = definition
        log.workoutSession = workoutSession
        if var arr = workoutSession.exerciseLogs {
            arr.append(log)
            workoutSession.exerciseLogs = arr
        } else {
            workoutSession.exerciseLogs = [log]
        }

        let saved = PersistenceSave.commit(modelContext, action: "create custom exercise") { message in
            errorMessage = message
        }

        guard saved else {
            if var arr = workoutSession.exerciseLogs {
                arr.removeAll { $0.id == log.id }
                workoutSession.exerciseLogs = arr
            }
            log.workoutSession = nil
            modelContext.delete(log)
            if insertedNew {
                modelContext.delete(definition)
            }
            isCommittingSelection = false
            return
        }

        // Persist device-local equipment & bookmark only after history commit succeeded.
        preferences.setHidden(false, for: normalized)
        preferences.setEquipmentOverride(chosenEquipment, for: normalized)
        preferences.setSaved(true, for: normalized)

        newExerciseName = ""
        showingAddCustomExercise = false
        Haptics.playImpact(.light)
        onAdd?(log)
        dismiss()
    }

    private func saveExerciseEdit(for item: PickerExerciseItem) {
        if let exercise = item.definition {
            let previousGroup = exercise.muscleGroup
            if previousGroup != editingMuscleGroup {
                exercise.muscleGroup = editingMuscleGroup
                let saved = PersistenceSave.commit(modelContext, action: "edit exercise category") { message in
                    errorMessage = message
                }
                guard saved else {
                    exercise.muscleGroup = previousGroup
                    return
                }
            }
        }

        preferences.setEquipmentOverride(editingEquipment, for: item.normalizedName)
        editingItem = nil
    }

    private func deleteExerciseDefinition(_ exercise: ExerciseDefinition) {
        pendingDeleteDefinition = nil

        // Capture metadata up front before any deletion so we never touch an invalidated model.
        let exerciseName = exercise.name
        let targetPersistentID = exercise.persistentModelID
        let exerciseId = exercise.id

        // Perform deletion in a dedicated isolated ModelContext so a save failure rolls back cleanly
        // without leaving a pending delete queued in the shared workout context.
        let isolated = ModelContext(modelContext.container)
        isolated.autosaveEnabled = false

        // Guard Coach references (fail-closed if stored mapping data cannot be decoded).
        if CoachPersistence.isLocal(isolated) {
            do {
                let revisions = try isolated.fetch(FetchDescriptor<CoachPlanRevision>())
                for rev in revisions {
                    guard let data = rev.exerciseMappingsData else { continue }
                    let mappings = try JSONDecoder().decode([String: UUID].self, from: data)
                    if mappings.values.contains(exerciseId) {
                        errorMessage = "\"\(exerciseName)\" is linked to a saved Coach program and cannot be deleted. You can use \"Hide from Picker\" instead."
                        return
                    }
                }
            } catch {
                errorMessage = "Couldn't verify Coach program links before deleting \"\(exerciseName)\". Nothing was deleted — you can use \"Hide from Picker\" instead."
                return
            }
        }

        guard let target = isolated.model(for: targetPersistentID) as? ExerciseDefinition else {
            errorMessage = "Couldn't locate \"\(exerciseName)\" for deletion. Nothing was changed."
            return
        }

        let predicate = #Predicate<ExerciseLog> { $0.exerciseDefinition?.id == exerciseId }
        let matchingLogs: [ExerciseLog]
        do {
            matchingLogs = try isolated.fetch(FetchDescriptor<ExerciseLog>(predicate: predicate))
                .filter { $0.exerciseDefinition?.persistentModelID == targetPersistentID }
        } catch {
            errorMessage = "Couldn't verify workout history for \"\(exerciseName)\". Nothing was deleted."
            return
        }

        for log in matchingLogs {
            if (log.exerciseName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                log.exerciseName = exerciseName
            }
            log.exerciseDefinition = nil
        }

        isolated.delete(target)
        let saved = PersistenceSave.commit(isolated, action: "delete custom exercise") { message in
            errorMessage = message
        }

        guard saved else {
            isolated.rollback()
            return
        }

        if historyExerciseName == exerciseName {
            historyExerciseName = nil
        }

        let normalized = ExerciseCatalogMetadata.normalize(exerciseName)
        preferences.setSaved(false, for: normalized)
        preferences.setEquipmentOverride(nil, for: normalized)
    }

    // MARK: - Confirmed History & Bodyweight Helpers

    private func lastThreeWorkouts(forExerciseName name: String) -> [(date: Date, sets: [WorkoutStatistics.ConfirmedHistorySet])] {
        let normalizedTarget = ExerciseCatalogMetadata.normalize(name)
        let descriptor = FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        let sessions = (try? modelContext.fetch(descriptor)) ?? []
        var result: [(Date, [WorkoutStatistics.ConfirmedHistorySet])] = []
        for s in sessions {
            let sets = WorkoutStatistics.confirmedHistorySets(in: s, normalizedExerciseName: normalizedTarget)
            if !sets.isEmpty {
                result.append((s.date, sets))
            }
            if result.count >= 3 { break }
        }
        return result
    }

    private func latestBodyWeight(preferredUnit: String) -> Double? {
        var fd = FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        fd.fetchLimit = 1
        if let entry = try? modelContext.fetch(fd).first {
            return UnitConverter.weight(entry.weight, from: entry.weightUnit, to: preferredUnit)
        }
        return nil
    }

    private func isCalisthenics(_ name: String) -> Bool {
        let lower = name.lowercased()
        // Never prefill bodyweight on assistance movements (weight entered is counterweight).
        if lower.contains("assisted") { return false }
        let keywords = ["push-up", "push ups", "push-ups", "pull-up", "pull ups", "pull-ups", "chin-up", "chin ups", "dips", "plank", "bodyweight", "sit-up", "crunch", "burpee", "mountain climber", "pushups", "pullups"]
        if keywords.contains(where: { lower.contains($0) }) { return true }
        let direct = Set(["Push-Ups", "Knee Push-Ups", "Wall Push-Ups", "Pull-Ups", "Plank", "Bodyweight Squats"])
        return direct.contains(name)
    }
}
