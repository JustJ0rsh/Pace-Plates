import SwiftUI
import SwiftData

/// Pure value result of a catalog pick. No live SwiftData model crosses the sheet boundary:
/// callers re-resolve `definitionID` in their own context when they need the model.
struct ExerciseCatalogSelection: Hashable, Sendable, Identifiable {
    /// Persisted `ExerciseDefinition.id`. Every pick is materialized before it is handed to the
    /// caller, so this is non-`nil` in practice; callers still treat `nil` as a failed link.
    let definitionID: UUID?
    let name: String
    let normalizedName: String
    let muscleGroup: String
    let equipment: ExerciseEquipment
    let illustration: ExerciseIllustrationKey
    let isUserDefined: Bool

    var id: String { normalizedName }
}

/// Outcome reported by the caller's commit handler.
enum ExerciseCatalogCommitOutcome {
    case committed
    case failed(String)
}

private enum CatalogPickerTab: String, CaseIterable, Identifiable {
    case catalog = "Catalog"
    case saved = "Saved"

    var id: String { rawValue }
}

private struct PickerExerciseItem: Identifiable {
    let id: String
    var normalizedName: String { searchKeys.name.normalized }
    let name: String
    /// Display group. For persisted rows stored as empty/"Other" that match a catalog entry,
    /// this is the catalog group; the stored record is never changed.
    let muscleGroup: String
    let equipment: ExerciseEquipment
    let illustration: ExerciseIllustrationKey
    let definition: ExerciseDefinition?
    let isUserDefined: Bool
    let searchKeys: ExerciseCatalogMetadata.PickerKeys

    init(
        id: String, name: String, muscleGroup: String, equipment: ExerciseEquipment,
        illustration: ExerciseIllustrationKey, definition: ExerciseDefinition?, isUserDefined: Bool
    ) {
        self.id = id
        self.name = name
        self.muscleGroup = muscleGroup
        self.equipment = equipment
        self.illustration = illustration
        self.definition = definition
        self.isUserDefined = isUserDefined
        searchKeys = .init(name: name, muscleGroup: muscleGroup, equipment: equipment)
    }
}

private struct PickerSection: Identifiable {
    let title: String
    let items: [PickerExerciseItem]
    var id: String { title }
}

/// Shared Liquid Glass exercise catalog used by Workouts and Coach.
struct ExerciseCatalogSheet: View {
    enum Mode { case single, multiple }

    enum Context {
        case workout, coach

        /// Workouts save definitions together with their new logs (one atomic commit, with rollback).
        var callerPersists: Bool { self == .workout }
    }

    static let myExercisesSectionTitle = "My Exercises"
    private static let saveHintDismissedKey = "exerciseCatalog.saveHintDismissed"

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: [SortDescriptor<ExerciseDefinition>(\.name)]) private var exerciseDefinitions: [ExerciseDefinition]

    @AppStorage("weightUnit") private var preferredWeightUnit = "lbs"
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppThemeOption.appDefault.rawValue
    @AppStorage(ExerciseCatalogSheet.saveHintDismissedKey) private var saveHintDismissed = false

    let context: Context
    let allowsMultiSelectToggle: Bool
    /// Changes whenever history the Est. 1RM projection depends on may have changed.
    let estimateRefreshKey: Int
    /// Receives the picks and the mode they were committed in (`.multiple` for an "Add (n)" batch).
    let onCommit: @MainActor ([ExerciseCatalogSelection], Mode) -> ExerciseCatalogCommitOutcome

    @State private var preferences = ExerciseCatalogPreferencesStore.shared
    @State private var isMultiSelect: Bool
    @State private var pickedItems: [PickerExerciseItem] = []
    @State private var selectedTab: CatalogPickerTab = .catalog
    @State private var pillTab: CatalogPickerTab = .catalog
    @State private var selectedEquipment: ExerciseEquipment? = nil
    @State private var searchText = ""
    @State private var cachedCatalogItems: [PickerExerciseItem] = []
    @State private var strength: ExerciseCatalogStrength?
    @State private var activeSection: String? = nil
    @State private var scrollPosition = ScrollPosition()
    @State private var isCommittingSelection = false

    @State private var showingAddCustomExercise = false
    @State private var newExerciseName = ""
    @State private var selectedMuscleGroup = "Legs"
    @State private var selectedNewEquipment: ExerciseEquipment = .barbell

    @State private var historyExerciseName: String? = nil
    @State private var previewingItem: PickerExerciseItem? = nil
    @State private var showingFormPreviewIntro = false
    @State private var editingItem: PickerExerciseItem? = nil
    @State private var editingName: String = ""
    @State private var editingMuscleGroup: String = "Legs"
    @State private var editingEquipment: ExerciseEquipment = .barbell
    @State private var editingRenameAllowed = false

    @State private var showingHiddenExercises = false
    @State private var pendingDeleteDefinition: ExerciseDefinition? = nil
    @State private var errorMessage: String? = nil
    /// Save failures while the custom/edit child sheet is presented render inline in that sheet,
    /// never as the parent's `.alert` (which cannot present over a child sheet).
    @State private var childErrorMessage: String? = nil
    /// Single-select pick from the custom-exercise sheet, committed only after that sheet has
    /// finished dismissing so the parent can commit/dismiss (or show its alert) cleanly.
    @State private var pendingChildCommit: PendingChildCommit? = nil

    private struct PendingChildCommit {
        let items: [PickerExerciseItem]
        /// Device-local equipment tag applied only if the commit inserted the new definition.
        let localEquipmentTag: (normalizedName: String, equipment: ExerciseEquipment)?
    }

    @Namespace private var tabNamespace
    @FocusState private var isSearchFocused: Bool

    private let muscleGroups = ExerciseCatalogMetadata.canonicalMuscleGroups

    init(
        mode: Mode,
        context: Context,
        allowsMultiSelectToggle: Bool = false,
        estimateRefreshKey: Int = 0,
        onCommit: @escaping @MainActor ([ExerciseCatalogSelection], Mode) -> ExerciseCatalogCommitOutcome
    ) {
        self.context = context
        self.allowsMultiSelectToggle = allowsMultiSelectToggle
        self.estimateRefreshKey = estimateRefreshKey
        self.onCommit = onCommit
        _isMultiSelect = State(initialValue: mode == .multiple)
    }

    // MARK: - Merged read-only catalog projection (zero writes on browse)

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

            // Display-only regrouping of empty/"Other" rows that match a catalog entry or alias.
            let group = ExerciseCatalogMetadata.displayMuscleGroup(name: trimmed, storedGroup: def.muscleGroup)
            let override = preferences.equipmentOverride(for: normalized)
            let resolved = ExerciseCatalogMetadata.resolve(
                name: trimmed,
                muscleGroup: group,
                equipmentOverride: override
            )

            itemsByNormalizedName[normalized] = PickerExerciseItem(
                id: "def-\(String(describing: def.persistentModelID))-\(normalized)",
                name: trimmed,
                muscleGroup: group,
                equipment: resolved.equipment,
                illustration: resolved.illustration,
                definition: def,
                isUserDefined: def.isUserDefined
            )
        }

        // Merge curated on-demand catalog entries in memory only (no SwiftData insert until selected).
        for entry in ExerciseCatalogMetadata.onDemandCatalogEntries {
            guard itemsByNormalizedName[entry.normalizedName] == nil else { continue }
            itemsByNormalizedName[entry.normalizedName] = catalogOnlyItem(for: entry)
        }

        return itemsByNormalizedName.values
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func catalogOnlyItem(for entry: CatalogExerciseEntry) -> PickerExerciseItem {
        let override = preferences.equipmentOverride(for: entry.normalizedName)
        return PickerExerciseItem(
            id: "catalog-\(entry.normalizedName)",
            name: entry.name,
            muscleGroup: entry.muscleGroup,
            equipment: override ?? entry.equipment,
            illustration: entry.illustration,
            definition: nil,
            isUserDefined: false
        )
    }

    private var allUnfilteredItems: [PickerExerciseItem] {
        cachedCatalogItems.isEmpty ? buildUnfilteredItems() : cachedCatalogItems
    }

    private var hiddenItems: [PickerExerciseItem] {
        allUnfilteredItems.filter { preferences.isHidden(normalizedName: $0.normalizedName) }
    }

    private func passesFilters(_ item: PickerExerciseItem, normalizedQuery: String, canonicalQuery: String) -> Bool {
        if let selectedEquipment, item.equipment != selectedEquipment { return false }
        return item.searchKeys.matches(normalizedQuery: normalizedQuery, canonicalQuery: canonicalQuery)
    }

    /// Catalog: every visible exercise grouped by muscle group.
    /// Saved: "My Exercises" (every user-defined exercise, including ones created before Saved
    /// existed) followed by bookmarked built-ins grouped by muscle group.
    private func sections(for items: [PickerExerciseItem]) -> [PickerSection] {
        let normalizedQuery = ExerciseCatalogMetadata.normalize(searchText)
        let canonicalQuery = ExerciseCatalogMetadata.canonicalKey(searchText)
        let visible = items.filter {
            !preferences.isHidden(normalizedName: $0.normalizedName)
                && passesFilters($0, normalizedQuery: normalizedQuery, canonicalQuery: canonicalQuery)
        }

        var result: [PickerSection] = []
        let grouped: [String: [PickerExerciseItem]]
        switch selectedTab {
        case .catalog:
            grouped = Dictionary(grouping: visible, by: \.muscleGroup)
        case .saved:
            let mine = visible.filter(\.isUserDefined)
            if !mine.isEmpty {
                result.append(PickerSection(title: Self.myExercisesSectionTitle, items: mine))
            }
            let bookmarked = visible.filter {
                !$0.isUserDefined && preferences.isSaved(normalizedName: $0.normalizedName)
            }
            grouped = Dictionary(grouping: bookmarked, by: \.muscleGroup)
        }
        for group in ExerciseCatalogMetadata.sortMuscleGroups(Array(grouped.keys))
        where group != Self.myExercisesSectionTitle {
            result.append(PickerSection(title: group, items: grouped[group] ?? []))
        }
        return result
    }

    private var hasActiveFilters: Bool {
        selectedEquipment != nil || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsSaveHint: Bool {
        selectedTab == .catalog && !saveHintDismissed && !hasActiveFilters
    }

    private var estimateTaskKey: String {
        "\(preferredWeightUnit)-\(exerciseDefinitions.count)-\(estimateRefreshKey)"
    }

    private var pickedKeys: Set<String> { Set(pickedItems.map(\.normalizedName)) }

    // MARK: - Body

    var body: some View {
        let items = allUnfilteredItems
        let sections = sections(for: items)
        let groups = sections.map(\.title)
        return exerciseListContent(sections: sections)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { sheetBackground.ignoresSafeArea() }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                topHeaderBar
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 10)

                equipmentFilterRow
                    .padding(.bottom, 4)
            }
            .frame(maxWidth: .infinity)
            .background {
                // Light progressive fade: rows stay visible and refract behind the glass header & chips.
                LinearGradient(
                    colors: [
                        topFadeColor.opacity(0.55),
                        topFadeColor.opacity(0.35),
                        topFadeColor.opacity(0.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .top)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
        }
        .preferredColorScheme(AppTheme.preferredColorScheme)
        .task(id: estimateTaskKey) {
            await loadStrengthSummaries()
        }
        .onChange(of: groups) { _, newGroups in
            if let current = activeSection, newGroups.contains(current) { return }
            activeSection = newGroups.first
        }
        .onChange(of: catalogRebuildKey) { _, _ in
            cachedCatalogItems = buildUnfilteredItems()
        }
        .onAppear {
            // Reuse the first render's rows, then refresh on subsequent appearances.
            cachedCatalogItems = cachedCatalogItems.isEmpty ? items : buildUnfilteredItems()
            if activeSection == nil {
                activeSection = groups.first
            }
        }
        .sheet(isPresented: $showingAddCustomExercise, onDismiss: runPendingChildCommit) {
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
        .sheet(item: $previewingItem) { item in
            formPreviewSheet(for: item)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingFormPreviewIntro) {
            formPreviewIntroSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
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

    private var themeOption: AppThemeOption {
        AppThemeOption(rawValue: themeRaw) ?? AppTheme.option
    }

    /// Ocean, Sunset and Forest get a subtle tint; App Default/Dark stay crisp charcoal; Light stays light.
    private var isTintedTheme: Bool {
        switch themeOption {
        case .ocean, .sunset, .forest: return true
        case .appDefault, .dark, .light: return false
        }
    }

    private var topFadeColor: Color {
        if themeOption == .light { return AppTheme.backgroundColor }
        return isTintedTheme ? AppTheme.backgroundColor : Color(white: 0.08)
    }

    private var sheetBackground: some View {
        ZStack {
            if themeOption == .light {
                AppTheme.gradientWorkouts
            } else {
                LinearGradient(
                    colors: [Color(white: 0.085), Color(white: 0.065)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                if isTintedTheme {
                    LinearGradient(
                        colors: [
                            AppTheme.accentColor.opacity(0.12),
                            AppTheme.backgroundColor.opacity(0.55),
                            AppTheme.backgroundColor.opacity(0.35)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        }
    }

    private var cardSurfaceColor: Color {
        if themeOption == .light {
            return AppTheme.secondaryBackgroundColor.opacity(0.92)
        }
        return isTintedTheme ? AppTheme.secondaryBackgroundColor.opacity(0.78) : Color(white: 0.135)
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
                    tabSegmentPill
                        .frame(maxWidth: .infinity, alignment: .center)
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
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("exercise_picker.close")
    }

    private var addCustomHeaderButton: some View {
        Button {
            newExerciseName = ""
            selectedMuscleGroup = muscleGroups.contains(activeSection ?? "") ? (activeSection ?? "Legs") : "Legs"
            selectedNewEquipment = selectedEquipment ?? .barbell
            childErrorMessage = nil
            pendingChildCommit = nil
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
                                        themeOption == .light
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
            GlassEffectContainer(spacing: 8) {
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
                                .foregroundStyle(isSelected ? .white : AppTheme.textColor.opacity(0.92))
                                .padding(.horizontal, 15)
                                .padding(.vertical, 8)
                                .background {
                                    if isSelected {
                                        Capsule().fill(AppTheme.accentColor)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .accessibilityValue(isSelected ? "Selected" : "Not selected")
                        .accessibilityIdentifier("exercise_picker.equipment.\(equipment.rawValue.lowercased())")
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .defaultScrollAnchor(.leading, for: .initialOffset)
        .defaultScrollAnchor(.center, for: .alignment)
    }

    // MARK: - Exercise List & Scrubber

    private var filterScrollIdentity: String {
        "\(selectedTab.rawValue)-\(selectedEquipment?.rawValue ?? "all")"
    }

    private func exerciseListContent(sections: [PickerSection]) -> some View {
        let groups = sections.map(\.title)
        return ScrollViewReader { proxy in
            Group {
                if sections.isEmpty {
                    emptyStateView
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if showsSaveHint {
                                saveHintBanner
                                    .geometryGroup()
                                    .padding(.bottom, 16)
                            }

                            ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                                Text(section.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondaryTextColor)
                                    .padding(.leading, 8)
                                    .padding(.top, sectionIndex == 0 ? 4 : 18)
                                    .padding(.bottom, 8)
                                    .accessibilityAddTraits(.isHeader)
                                    .id(section.title)

                                ForEach(Array(section.items.enumerated()), id: \.element.id) { rowIndex, item in
                                    groupedExerciseRow(
                                        item,
                                        isFirst: rowIndex == 0,
                                        isLast: rowIndex == section.items.count - 1
                                    )
                                    .geometryGroup()
                                    .id("\(section.title)::\(item.id)")
                                }
                            }

                            if !preferences.hiddenNames.isEmpty {
                                hiddenFooterButton
                                    .padding(.top, 20)
                            }
                        }
                        .scrollTargetLayout()
                        // The viewport sets the width before lazy rows and history badges load.
                        .padding(.horizontal, 16)
                        .containerRelativeFrame(.horizontal)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .defaultScrollAnchor(.top, for: .initialOffset)
                    .contentMargins(.top, 4, for: .scrollContent)
                    .contentMargins(.bottom, 24, for: .scrollContent)
                    .id(filterScrollIdentity)
                    .scrollPosition($scrollPosition)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .scrollDismissesKeyboard(.interactively)
                    .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.1) { visibleIDs in
                        let visibleSections = Set(visibleIDs.map { id in
                            if let range = id.range(of: "::") {
                                return String(id[..<range.lowerBound])
                            }
                            return id
                        })
                        if let firstVisible = groups.first(where: { visibleSections.contains($0) }) {
                            activeSection = firstVisible
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Keep observing while the empty state replaces the scroll view.
            .onChange(of: searchText) { _, _ in
                activeSection = groups.first
                scrollPosition.scrollTo(edge: .top)
            }
            .onChange(of: filterScrollIdentity) { _, _ in
                activeSection = groups.first
                scrollPosition = ScrollPosition()
            }
            .overlay(alignment: .trailing) {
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

    private var saveHintBanner: some View {
        HStack(spacing: 12) {
            Button {
                showingFormPreviewIntro = true
            } label: {
                HStack(spacing: 12) {
                    ExerciseThumbnailView(
                        illustration: .backSquat,
                        equipment: .barbell,
                        size: 40,
                        animated: true
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Press & hold any exercise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textColor)
                        Text("Preview animated form, save, or edit")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Press and hold any exercise to preview animated form, save, or edit. Double-tap for quick guide.")

            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    saveHintDismissed = true
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.secondaryTextColor)
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss tip")
            .accessibilityIdentifier("exercise_picker.save_hint.dismiss")
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(AppTheme.accentColor.opacity(themeOption == .light ? 0.08 : 0.13))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AppTheme.accentColor.opacity(themeOption == .light ? 0.16 : 0.22), lineWidth: 0.75)
                )
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("exercise_picker.save_hint")
    }

    private var formPreviewIntroSheet: some View {
        VStack(spacing: 14) {
            ExerciseThumbnailView(
                illustration: .backSquat,
                equipment: .barbell,
                size: 128,
                animated: true
            )
            .padding(.top, 18)

            VStack(spacing: 6) {
                Text("Preview Form Instantly")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppTheme.textColor)
                Text("Every exercise includes a clean form demo without cluttering your list.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryTextColor)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "hand.tap.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accentColor)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Press & hold any exercise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textColor)
                        Text("Watch the animated movement preview, view history, or edit tags.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "bookmark.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accentColor)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Save your go-to lifts")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textColor)
                        Text("Long-press to bookmark favorites so they live right in Saved.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(cardSurfaceColor)
            )

            Spacer(minLength: 0)

            Button {
                showingFormPreviewIntro = false
            } label: {
                Text("Got It")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .background(AppTheme.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("exercise_picker.intro.got_it")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(sheetBackground.ignoresSafeArea())
    }

    private func exerciseContextPreview(for item: PickerExerciseItem) -> some View {
        let strengthSummary = displayedStrengthSummary(for: item)
        return VStack(spacing: 12) {
            ExerciseThumbnailView(
                illustration: item.illustration,
                equipment: item.equipment,
                size: 188,
                animated: true
            )

            VStack(spacing: 4) {
                Text(item.name)
                    .font(.headline)
                    .foregroundStyle(AppTheme.textColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Text("\(item.muscleGroup) • \(item.equipment.displayName)")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryTextColor)

                if let strengthSummary {
                    strengthBadges(for: strengthSummary, alignment: .center)
                        .padding(.top, 2)
                }
            }
        }
        .padding(18)
        .frame(width: dynamicTypeSize.isAccessibilitySize ? 290 : 252)
        .background(sheetBackground)
    }

    private func formPreviewSheet(for item: PickerExerciseItem) -> some View {
        NavigationStack {
            VStack(spacing: 16) {
                ExerciseThumbnailView(
                    illustration: item.illustration,
                    equipment: item.equipment,
                    size: 204,
                    animated: true
                )
                VStack(spacing: 4) {
                    Text(item.name)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(AppTheme.textColor)
                        .multilineTextAlignment(.center)
                    Text("\(item.muscleGroup) • \(item.equipment.displayName)")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                    if let strengthSummary = displayedStrengthSummary(for: item) {
                        strengthBadges(for: strengthSummary, alignment: .center)
                            .padding(.top, 4)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(sheetBackground.ignoresSafeArea())
            .navigationTitle("Form Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { previewingItem = nil }
                }
            }
        }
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

    private func groupedExerciseRow(_ item: PickerExerciseItem, isFirst: Bool, isLast: Bool) -> some View {
        let topRadius: CGFloat = isFirst ? 24 : 0
        let bottomRadius: CGFloat = isLast ? 24 : 0
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: topRadius,
            style: .continuous
        )

        return VStack(spacing: 0) {
            exerciseRow(item)
                .padding(.top, isFirst ? 6 : 0)
                .padding(.bottom, isLast ? 6 : 0)

            if !isLast {
                Rectangle()
                    .fill(themeOption == .light ? Color.black.opacity(0.08) : Color.white.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.leading, 76)
                    .padding(.trailing, 18)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(cardSurfaceColor))
        .clipShape(shape)
    }

    /// Bodyweight-equipment movements (Push-Ups, Pull-Ups, Plank, Dips…) only show strength badges
    /// when a set recorded a recognized external load basis; otherwise the "load" is just body weight.
    private func displayedStrengthSummary(for item: PickerExerciseItem) -> ExerciseCatalogStrength.Badges? {
        strength?.badges(for: item.normalizedName, preferredUnit: preferredWeightUnit,
                         requiresExternalLoad: item.equipment == .bodyweight)
    }

    private func exerciseRow(_ item: PickerExerciseItem) -> some View {
        let strengthSummary = displayedStrengthSummary(for: item)
        let isBookmarked = preferences.isSaved(normalizedName: item.normalizedName)
        let isPicked = isMultiSelect && pickedKeys.contains(item.normalizedName)

        return Button {
            if isMultiSelect {
                togglePicked(item)
            } else {
                commit([item])
            }
        } label: {
            HStack(spacing: 14) {
                ExerciseThumbnailView(illustration: item.illustration, equipment: item.equipment, size: 48)

                VStack(alignment: .leading, spacing: 2.5) {
                    let titleLayout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                        : AnyLayout(HStackLayout(spacing: 6))
                    titleLayout {
                        Text(item.name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(AppTheme.textColor)
                            .multilineTextAlignment(.leading)

                        if isBookmarked {
                            Image(systemName: "bookmark.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(AppTheme.accentColor)
                                .accessibilityHidden(true)
                        }

                        if item.isUserDefined && selectedTab == .catalog {
                            Text("Custom")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AppTheme.secondaryTextColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(AppTheme.secondaryTextColor.opacity(0.16)))
                                .accessibilityLabel("Custom exercise")
                        }
                    }

                    Text(item.equipment.displayName)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondaryTextColor)

                    if let strengthSummary {
                        strengthBadges(for: strengthSummary, alignment: .leading)
                            .padding(.top, 2)
                    }
                }

                Spacer(minLength: 8)

                if isMultiSelect {
                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundStyle(isPicked ? AppTheme.accentColor : AppTheme.secondaryTextColor.opacity(0.6))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14)
            .padding(.trailing, 22) // Keep clear of the right-edge section scrubber
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isCommittingSelection)
        .accessibilityAddTraits(isPicked ? [.isSelected] : [])
        .accessibilityAction(named: "Preview Form") {
            previewingItem = item
        }
        .accessibilityAction(named: isBookmarked ? "Remove from Saved" : "Save Exercise") {
            preferences.toggleSaved(normalizedName: item.normalizedName)
        }
        .accessibilityAction(named: "Recent History") {
            historyExerciseName = item.name
        }
        .accessibilityAction(named: "Edit Exercise") {
            beginEditing(item)
        }
        .accessibilityAction(named: "Hide from Picker") {
            hideFromPicker(item)
        }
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
                beginEditing(item)
            } label: {
                Label(item.isUserDefined ? "Edit Exercise" : "Edit Category & Equipment", systemImage: "pencil")
            }

            Divider()

            Button {
                hideFromPicker(item)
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
        } preview: {
            exerciseContextPreview(for: item)
        }
    }

    /// Hidden rows can no longer be seen or deselected, so they also leave a multi-select batch.
    private func hideFromPicker(_ item: PickerExerciseItem) {
        preferences.setHidden(true, for: item.normalizedName)
        pickedItems.removeAll { $0.normalizedName == item.normalizedName }
    }

    private func strengthBadges(
        for summary: ExerciseCatalogStrength.Badges,
        alignment: HorizontalAlignment
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                oneRepMaxBadge(summary.estimate)
                maxWeightBadge(summary.maximum)
            }

            VStack(alignment: alignment, spacing: 4) {
                oneRepMaxBadge(summary.estimate)
                maxWeightBadge(summary.maximum)
            }
        }
    }

    private func oneRepMaxBadge(_ value: ExerciseCatalogStrength.Amount) -> some View {
        let label = Text("Est. 1RM ").foregroundStyle(AppTheme.accentColor.opacity(0.75))
        let amount = Text(verbatim: value.visible).foregroundStyle(AppTheme.accentColor)
        return Text("\(label)\(amount)")
            .font(.caption.weight(.semibold))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.75)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.accentColor.opacity(0.16))
            )
            .accessibilityLabel("Estimated one-rep max \(value.spoken)")
    }

    private func maxWeightBadge(_ value: ExerciseCatalogStrength.Amount) -> some View {
        let label = Text("Max ").foregroundStyle(AppTheme.secondaryTextColor)
        let amount = Text(verbatim: value.visible).foregroundStyle(AppTheme.textColor.opacity(0.92))
        return Text("\(label)\(amount)")
            .font(.caption.weight(.semibold))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.75)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.secondaryTextColor.opacity(themeOption == .light ? 0.12 : 0.18))
            )
            .accessibilityLabel("Max weight \(value.spoken)")
    }

    // MARK: - Empty States

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            if selectedTab == .saved && !hasActiveFilters {
                ContentUnavailableView(
                    "No Saved Exercises",
                    systemImage: "bookmark",
                    description: Text("Press and hold any exercise to save it")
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

    // MARK: - Floating Bottom Bar (search, multi-select, Add (n))

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if isMultiSelect && !pickedItems.isEmpty {
                Button {
                    commit(pickedItems)
                } label: {
                    Text("Add (\(pickedItems.count))")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .background(AppTheme.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(isCommittingSelection)
                .accessibilityIdentifier("exercise_picker.add_selected")
            }

            HStack(spacing: 10) {
                if allowsMultiSelectToggle {
                    multiSelectToggle
                }
                floatingSearchBar
            }
        }
    }

    private var multiSelectToggle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                isMultiSelect.toggle()
                if !isMultiSelect { pickedItems.removeAll() }
            }
            Haptics.playImpact(.light)
        } label: {
            Image(systemName: isMultiSelect ? "checklist.checked" : "checklist")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(isMultiSelect ? .white : AppTheme.textColor)
                .frame(width: 48, height: 48)
                .background {
                    if isMultiSelect { Circle().fill(AppTheme.accentColor) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(isMultiSelect ? "Done Selecting Multiple" : "Select Multiple")
        .accessibilityIdentifier("exercise_picker.multi_select")
    }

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
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("exercise_picker.search.clear")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, searchText.isEmpty ? 16 : 8)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .glassEffect(.regular, in: .capsule)
    }

    // MARK: - New Custom Exercise Sheet

    /// Existing catalog item the typed name is a near-duplicate of (plural/shorthand/alias aware),
    /// or a catalog entry that is not loaded as a row (e.g. a removed built-in).
    private func nearDuplicateItem(for candidate: ExerciseCatalogMetadata.NameKey) -> PickerExerciseItem? {
        guard candidate.normalized.count >= 2 else { return nil }
        // Rows are already alphabetical. An exact match wins, then the first built-in.
        var best: PickerExerciseItem?
        for item in allUnfilteredItems where item.searchKeys.name.isNearDuplicate(of: candidate) {
            if item.normalizedName == candidate.normalized { return item }
            if best == nil || (best?.isUserDefined == true && !item.isUserDefined) {
                best = item
            }
        }
        return best ?? candidate.entry.map { catalogOnlyItem(for: $0) }
    }

    /// True when the typed name is the same exercise as `item` ignoring case, punctuation and
    /// plurals (not merely an alias): submitting it must reuse `item`, never create a duplicate.
    private func isSameExercise(_ candidate: ExerciseCatalogMetadata.NameKey, as item: PickerExerciseItem) -> Bool {
        candidate.normalized == item.normalizedName || candidate.canonical == item.searchKeys.name.canonical
    }

    private var customExerciseSheet: some View {
        let trimmedName = newExerciseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = ExerciseCatalogMetadata.resolve(
            name: trimmedName.isEmpty ? "Exercise" : trimmedName,
            muscleGroup: selectedMuscleGroup,
            equipmentOverride: selectedNewEquipment
        )
        let candidate = ExerciseCatalogMetadata.NameKey(trimmedName)
        let duplicate = nearDuplicateItem(for: candidate)
        let synonymMerge = ExerciseCatalogMetadata.launchSynonymMerge(forName: trimmedName, muscleGroup: selectedMuscleGroup)
        let reusesExisting = duplicate.map { isSameExercise(candidate, as: $0) } ?? false

        return NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        ExerciseThumbnailView(illustration: preview.illustration, equipment: selectedNewEquipment, size: 60, animated: true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(trimmedName.isEmpty ? "New Exercise" : trimmedName)
                                .font(.headline)
                                .foregroundStyle(trimmedName.isEmpty ? AppTheme.secondaryTextColor : AppTheme.textColor)
                                .lineLimit(2)
                            Text("\(selectedMuscleGroup) • \(selectedNewEquipment.displayName)")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondaryTextColor)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("exercise_picker.custom.preview")
                }

                if let duplicate {
                    Section {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(duplicate.isUserDefined ? "Already in My Exercises" : "Already in catalog")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondaryTextColor)
                                Text("\(duplicate.name) (\(duplicate.equipment.displayName))")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.textColor)
                            }
                            Spacer(minLength: 8)
                            Button("Use Existing") {
                                useExisting(duplicate)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isCommittingSelection)
                            .accessibilityIdentifier("exercise_picker.custom.use_existing")
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("exercise_picker.custom.duplicate_banner")
                    }
                }

                Section("Exercise Details") {
                    TextField("Exercise Name", text: $newExerciseName)
                        .accessibilityIdentifier("exercise_picker.custom.name")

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

                if let synonymMerge {
                    Section {
                        Label {
                            Text("“\(synonymMerge.from)” in \(synonymMerge.muscleGroup) is merged into “\(synonymMerge.to)” each time the app launches. Use “\(synonymMerge.to)” or choose a different name.")
                                .font(.caption)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                        .accessibilityIdentifier("exercise_picker.custom.synonym_warning")
                    }
                }

                if let childErrorMessage {
                    Section {
                        Text(childErrorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("exercise_picker.custom.error")
                    }
                }

                Section {
                    Text(reusesExisting
                         ? "This name matches an existing exercise, so Add uses it instead of creating a duplicate."
                         : "Equipment tags are saved locally on this iPhone and do not modify synced workout history.")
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
                    .accessibilityIdentifier("exercise_picker.custom.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        addCustomExercise()
                    }
                    .disabled(!ExerciseCatalogMetadata.isUsableExerciseName(trimmedName) || isCommittingSelection)
                    .accessibilityIdentifier("exercise_picker.custom.add")
                }
            }
        }
    }

    /// "Use Existing" routes through normal selection: no custom duplicate, no equipment override.
    private func useExisting(_ item: PickerExerciseItem) {
        childErrorMessage = nil
        newExerciseName = ""
        if isMultiSelect {
            if !pickedKeys.contains(item.normalizedName) { pickedItems.append(item) }
        } else {
            pendingChildCommit = PendingChildCommit(items: [item], localEquipmentTag: nil)
        }
        showingAddCustomExercise = false
    }

    /// Runs after the custom-exercise sheet has fully dismissed.
    private func runPendingChildCommit() {
        guard let pending = pendingChildCommit else { return }
        pendingChildCommit = nil
        let tag = pending.localEquipmentTag
        commit(pending.items) { [preferences] insertedNew in
            // Device-local equipment tag only after the definition committed.
            if insertedNew, let tag {
                preferences.setHidden(false, for: tag.normalizedName)
                preferences.setEquipmentOverride(tag.equipment, for: tag.normalizedName)
            }
        }
    }

    private func addCustomExercise() {
        let trimmed = newExerciseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ExerciseCatalogMetadata.isUsableExerciseName(trimmed), !isCommittingSelection else { return }
        childErrorMessage = nil

        // A name that is the same as an existing built-in, on-demand catalog entry, or exercise is
        // reused as-is: never marked user-defined and its equipment tag is never overwritten.
        let candidate = ExerciseCatalogMetadata.NameKey(trimmed)
        if let existing = nearDuplicateItem(for: candidate), isSameExercise(candidate, as: existing) {
            useExisting(existing)
            return
        }

        let normalized = candidate.normalized
        let chosenEquipment = selectedNewEquipment
        let resolved = ExerciseCatalogMetadata.resolve(
            name: trimmed,
            muscleGroup: selectedMuscleGroup,
            equipmentOverride: chosenEquipment
        )
        let customItem = PickerExerciseItem(
            id: "custom-\(normalized)",
            name: trimmed,
            muscleGroup: selectedMuscleGroup,
            equipment: chosenEquipment,
            illustration: resolved.illustration,
            definition: nil,
            isUserDefined: true
        )
        let applyLocalPreferences = { [preferences] in
            // Device-local equipment tag only after the definition committed.
            preferences.setHidden(false, for: normalized)
            preferences.setEquipmentOverride(chosenEquipment, for: normalized)
        }

        if isMultiSelect {
            // Persist the new definition now so it can join the multi-select batch.
            isCommittingSelection = true
            let resolution = ExerciseCatalogResolver.findOrCreate(
                name: trimmed,
                muscleGroup: selectedMuscleGroup,
                isUserDefined: true,
                in: modelContext,
                fallback: exerciseDefinitions
            )
            if resolution.insertedNew {
                let saved = PersistenceSave.commit(modelContext, action: "create custom exercise") { message in
                    childErrorMessage = message
                }
                guard saved else {
                    modelContext.delete(resolution.definition)
                    isCommittingSelection = false
                    return
                }
                applyLocalPreferences()
            }
            isCommittingSelection = false
            showingAddCustomExercise = false
            newExerciseName = ""
            let item = PickerExerciseItem(
                id: "custom-\(normalized)",
                name: resolution.definition.name,
                muscleGroup: customItem.muscleGroup,
                equipment: customItem.equipment,
                illustration: customItem.illustration,
                definition: resolution.definition,
                isUserDefined: resolution.definition.isUserDefined
            )
            if !pickedKeys.contains(normalized) { pickedItems.append(item) }
            return
        }

        // Close the child sheet first; the commit runs from its onDismiss handoff.
        pendingChildCommit = PendingChildCommit(items: [customItem], localEquipmentTag: (normalized, chosenEquipment))
        newExerciseName = ""
        showingAddCustomExercise = false
    }

    // MARK: - Hidden, History & Edit Sheets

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
                        Text("Hidden status is stored locally on this iPhone and never deletes workout history. Saved exercises keep their bookmark when restored.")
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

    private func beginEditing(_ item: PickerExerciseItem) {
        editingName = item.name
        editingMuscleGroup = item.muscleGroup
        editingEquipment = item.equipment
        editingRenameAllowed = item.definition.map { def in
            def.isUserDefined && loggedSetCount(for: def) == 0
        } ?? false
        childErrorMessage = nil
        editingItem = item
    }

    /// Logged sets linked to a definition by relationship, or (only when none are linked) unlinked
    /// legacy sets whose logged name normalizes to the definition's name.
    /// Fails closed: any fetch error counts as "has history".
    private func loggedSetCount(for definition: ExerciseDefinition) -> Int {
        let definitionID = definition.id
        let targetNormalized = ExerciseCatalogMetadata.normalize(definition.name)
        do {
            let linked = try modelContext.fetchCount(
                FetchDescriptor<ExerciseLog>(predicate: #Predicate { $0.exerciseDefinition?.id == definitionID })
            )
            if linked > 0 { return linked }
            guard !targetNormalized.isEmpty else { return 0 }
            let unlinked = try modelContext.fetch(
                FetchDescriptor<ExerciseLog>(predicate: #Predicate<ExerciseLog> { $0.exerciseDefinition == nil })
            )
            return unlinked.reduce(0) { count, log in
                ExerciseCatalogMetadata.normalize(log.exerciseName ?? "") == targetNormalized ? count + 1 : count
            }
        } catch {
            return 1
        }
    }

    private func renameValidationMessage(for item: PickerExerciseItem) -> String? {
        let trimmed = editingName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != item.name else { return nil }
        if trimmed.isEmpty { return "Enter a name." }
        if !ExerciseCatalogMetadata.isUsableExerciseName(trimmed) { return "Use at least one letter or number." }
        let candidate = ExerciseCatalogMetadata.NameKey(trimmed)
        if let clash = allUnfilteredItems.first(where: {
            $0.normalizedName != item.normalizedName && $0.searchKeys.name.isNearDuplicate(of: candidate)
        }) {
            return "“\(clash.name)” already exists."
        }
        if let entry = candidate.entry,
           entry.normalizedName != item.normalizedName {
            return "“\(entry.name)” is already in the catalog."
        }
        return nil
    }

    /// Blocks a rename *or* category-only edit that would make this definition match a launch-time
    /// synonym merge (exact name + group), which would silently merge it away on the next launch.
    private func editSynonymMergeMessage(for item: PickerExerciseItem) -> String? {
        let trimmed = editingName.trimmingCharacters(in: .whitespacesAndNewlines)
        let wantsRename = editingRenameAllowed && trimmed != item.name && !trimmed.isEmpty
        let categoryChanged = editingMuscleGroup != item.muscleGroup
        guard wantsRename || categoryChanged else { return nil }
        let effectiveName = wantsRename ? trimmed : (item.definition?.name ?? item.name)
        guard let merge = ExerciseCatalogMetadata.launchSynonymMerge(forName: effectiveName, muscleGroup: editingMuscleGroup) else {
            return nil
        }
        return "“\(merge.from)” in \(merge.muscleGroup) is merged into “\(merge.to)” each time the app launches. Choose a different name or category."
    }

    private func editExerciseSheet(for item: PickerExerciseItem) -> some View {
        let renameError = editingRenameAllowed ? renameValidationMessage(for: item) : nil
        let synonymError = editSynonymMergeMessage(for: item)
        let isCustom = item.definition?.isUserDefined == true
        let previewName = editingRenameAllowed
            ? (editingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? item.name : editingName.trimmingCharacters(in: .whitespacesAndNewlines))
            : item.name
        let editPreview = ExerciseCatalogMetadata.resolve(
            name: previewName,
            muscleGroup: editingMuscleGroup,
            equipmentOverride: editingEquipment
        )

        return NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        ExerciseThumbnailView(
                            illustration: editPreview.illustration,
                            equipment: editingEquipment,
                            size: 64,
                            animated: true
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            Text(previewName)
                                .font(.headline)
                                .foregroundStyle(AppTheme.textColor)
                                .lineLimit(2)
                            Text("\(editingMuscleGroup) • \(editingEquipment.displayName)")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondaryTextColor)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Exercise Name") {
                    if editingRenameAllowed {
                        TextField("Exercise Name", text: $editingName)
                            .accessibilityIdentifier("exercise_picker.edit.name")
                        if let renameError {
                            Text(renameError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    } else {
                        Text(item.name)
                            .foregroundColor(AppTheme.textColor)
                        if isCustom {
                            Text("This exercise has logged sets, so its name stays fixed to keep your history linked.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Category") {
                    Picker("Muscle Group", selection: $editingMuscleGroup) {
                        ForEach(allEditableMuscleGroups(for: item), id: \.self) { group in
                            Text(group).tag(group)
                        }
                    }
                    .pickerStyle(.menu)
                    if let synonymError {
                        Text(synonymError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("exercise_picker.edit.synonym_error")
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

                if let childErrorMessage {
                    Section {
                        Text(childErrorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("exercise_picker.edit.error")
                    }
                }

                Section {
                    Text("Changing the category updates this exercise for past and future workouts. Equipment tags stay local to this iPhone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                    .disabled(renameError != nil || synonymError != nil)
                }
            }
        }
    }

    /// Editable groups for `item`. A catalog-matched exercise is never offered `"Other"` (its
    /// display group is already the specific catalog group); imported `"Other"` rows keep it.
    private func allEditableMuscleGroups(for item: PickerExerciseItem) -> [String] {
        let current = item.muscleGroup
        var groups = muscleGroups
        if !current.isEmpty && !groups.contains(current) { groups.append(current) }
        if current.caseInsensitiveCompare("Other") != .orderedSame,
           let entry = ExerciseCatalogMetadata.catalogEntry(matching: item.name),
           entry.muscleGroup.caseInsensitiveCompare("Other") != .orderedSame {
            groups.removeAll { $0 == "Other" }
        }
        return groups
    }

    // MARK: - Async Off-Main Read-Only Strength Summary Projection

    private func loadStrengthSummaries() async {
        let targetUnit = preferredWeightUnit
        let computed = try? await ExerciseCatalogStrength.load(
            in: modelContext.container, targetUnit: targetUnit
        )
        guard !Task.isCancelled, targetUnit == preferredWeightUnit else { return }
        strength = computed
    }

    // MARK: - Selection & Commit

    private func togglePicked(_ item: PickerExerciseItem) {
        if let index = pickedItems.firstIndex(where: { $0.normalizedName == item.normalizedName }) {
            pickedItems.remove(at: index)
        } else {
            pickedItems.append(item)
        }
        Haptics.playImpact(.light)
    }

    /// Resolves picks to pure-value selections (lazily materializing on-demand catalog entries via
    /// normalized find-or-create), hands them to the caller, and rolls back any definition this
    /// call inserted if the caller's commit fails.
    private func commit(
        _ items: [PickerExerciseItem],
        onSuccess: ((_ insertedNew: Bool) -> Void)? = nil
    ) {
        guard !items.isEmpty, !isCommittingSelection else { return }
        isCommittingSelection = true

        var inserted: [ExerciseDefinition] = []
        var selections: [ExerciseCatalogSelection] = []
        for item in items {
            var definition = item.definition
            if definition == nil {
                let resolution = ExerciseCatalogResolver.findOrCreate(
                    name: item.name,
                    muscleGroup: item.muscleGroup,
                    isUserDefined: item.isUserDefined,
                    in: modelContext,
                    fallback: exerciseDefinitions
                )
                if resolution.insertedNew { inserted.append(resolution.definition) }
                definition = resolution.definition
            }
            let name = definition?.name ?? item.name
            let resolvedMuscleGroup = definition.map {
                ExerciseCatalogMetadata.displayMuscleGroup(name: name, storedGroup: $0.muscleGroup)
            } ?? item.muscleGroup
            selections.append(ExerciseCatalogSelection(
                definitionID: definition?.id,
                name: name,
                normalizedName: ExerciseCatalogMetadata.normalize(name),
                muscleGroup: resolvedMuscleGroup,
                equipment: item.equipment,
                illustration: item.illustration,
                isUserDefined: definition?.isUserDefined ?? item.isUserDefined
            ))
        }

        // Contexts whose caller does not save (Coach) get their new definitions
        // committed here first, so a returned definitionID always refers to a persisted row.
        if !context.callerPersists && !inserted.isEmpty {
            let saved = PersistenceSave.commit(modelContext, action: "add catalog exercise") { message in
                errorMessage = message
            }
            guard saved else {
                inserted.forEach { modelContext.delete($0) }
                isCommittingSelection = false
                return
            }
        }

        switch onCommit(selections, isMultiSelect ? .multiple : .single) {
        case .committed:
            Haptics.playImpact(.light)
            onSuccess?(!inserted.isEmpty)
            dismiss()
        case .failed(let message):
            if context.callerPersists {
                // Still pending inserts (the caller's save failed): remove only what this call added.
                inserted.forEach { modelContext.delete($0) }
            }
            errorMessage = message
            isCommittingSelection = false
        }
    }

    private func saveExerciseEdit(for item: PickerExerciseItem) {
        let trimmedName = editingName.trimmingCharacters(in: .whitespacesAndNewlines)
        let wantsRename = editingRenameAllowed && trimmedName != item.name && !trimmedName.isEmpty
        if wantsRename, renameValidationMessage(for: item) != nil { return }
        if editSynonymMergeMessage(for: item) != nil { return }
        childErrorMessage = nil
        let categoryChanged = editingMuscleGroup != item.muscleGroup

        var finalNormalizedName = item.normalizedName
        var materializedDefinition: ExerciseDefinition? = item.definition

        if let exercise = item.definition {
            let previousGroup = exercise.muscleGroup
            let previousName = exercise.name
            var changed = false
            if categoryChanged {
                exercise.muscleGroup = editingMuscleGroup
                changed = true
            }
            if wantsRename, exercise.isUserDefined, loggedSetCount(for: exercise) == 0 {
                exercise.name = trimmedName
                changed = true
            }
            if changed {
                let saved = PersistenceSave.commit(modelContext, action: "edit exercise") { message in
                    childErrorMessage = message
                }
                guard saved else {
                    exercise.muscleGroup = previousGroup
                    exercise.name = previousName
                    return
                }
                if exercise.name != previousName {
                    finalNormalizedName = ExerciseCatalogMetadata.normalize(exercise.name)
                    preferences.migrateKey(from: item.normalizedName, to: finalNormalizedName)
                }
            }
        } else if categoryChanged {
            // First category edit on a catalog-only entry materializes it as a built-in.
            let resolution = ExerciseCatalogResolver.findOrCreate(
                name: item.name,
                muscleGroup: editingMuscleGroup,
                isUserDefined: false,
                in: modelContext,
                fallback: exerciseDefinitions
            )
            let previousGroup = resolution.definition.muscleGroup
            if !resolution.insertedNew {
                resolution.definition.muscleGroup = editingMuscleGroup
            }
            let saved = PersistenceSave.commit(modelContext, action: "edit exercise category") { message in
                childErrorMessage = message
            }
            guard saved else {
                if resolution.insertedNew {
                    modelContext.delete(resolution.definition)
                } else {
                    resolution.definition.muscleGroup = previousGroup
                }
                return
            }
            materializedDefinition = resolution.definition
        }

        // Only write an equipment tag when the user actually changed it, so opening and saving
        // the editor never pins a built-in's default equipment as a device-local override.
        if editingEquipment != item.equipment {
            preferences.setEquipmentOverride(editingEquipment, for: finalNormalizedName)
        }
        refreshPickedItem(item, newNormalizedName: finalNormalizedName, updatedDefinition: materializedDefinition)
        editingItem = nil
    }

    /// Rebuilds the catalog rows and swaps a queued multi-select entry for its refreshed row in
    /// place, so an "Add (n)" batch keeps its order and commits the edited name/group/equipment.
    private func refreshPickedItem(
        _ item: PickerExerciseItem,
        newNormalizedName: String,
        updatedDefinition: ExerciseDefinition?
    ) {
        cachedCatalogItems = buildUnfilteredItems()
        guard let index = pickedItems.firstIndex(where: { picked in
            if let id = item.definition?.id, picked.definition?.id == id { return true }
            return picked.normalizedName == item.normalizedName
        }) else { return }
        if let updatedDefinition {
            let name = updatedDefinition.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = ExerciseCatalogMetadata.normalize(name)
            let group = ExerciseCatalogMetadata.displayMuscleGroup(name: name, storedGroup: updatedDefinition.muscleGroup)
            let resolved = ExerciseCatalogMetadata.resolve(
                name: name,
                muscleGroup: group,
                equipmentOverride: preferences.equipmentOverride(for: normalized)
            )
            pickedItems[index] = PickerExerciseItem(
                id: "def-\(String(describing: updatedDefinition.persistentModelID))-\(normalized)",
                name: name,
                muscleGroup: group,
                equipment: resolved.equipment,
                illustration: resolved.illustration,
                definition: updatedDefinition,
                isUserDefined: updatedDefinition.isUserDefined
            )
            return
        }
        let refreshed = item.definition.flatMap { def in cachedCatalogItems.first { $0.definition?.id == def.id } }
            ?? cachedCatalogItems.first { $0.normalizedName == newNormalizedName }
        guard let refreshed else { return }
        pickedItems[index] = refreshed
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
        pickedItems.removeAll { $0.normalizedName == normalized }
        preferences.setSaved(false, for: normalized)
        preferences.setEquipmentOverride(nil, for: normalized)
    }

    // MARK: - Confirmed History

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
}
