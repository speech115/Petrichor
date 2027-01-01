import SwiftUI

// MARK: - Smart Playlist Editor Sheet

struct SmartPlaylistEditorSheet: View {
    @EnvironmentObject var playlistManager: PlaylistManager
    @Binding var isPresented: Bool

    let editingPlaylistID: UUID?

    @State var name: String
    @State var matchType: SmartPlaylistCriteria.MatchType
    @State var rules: [EditableRule]
    @State var limitEnabled: Bool
    @State var limitValue: Int
    @State var sortField: SmartField
    @State var sortAscending: Bool
    @State var autoUpdate: Bool

    // Live "Matches N songs" count. nil while a count is in flight (debounced).
    @State var matchCount: Int?
    @State var countTask: Task<Void, Never>?

    init(isPresented: Binding<Bool>, editingPlaylist: Playlist?) {
        self._isPresented = isPresented
        self.editingPlaylistID = editingPlaylist?.id

        if let playlist = editingPlaylist, let criteria = playlist.smartCriteria {
            _name = State(initialValue: playlist.name)
            _matchType = State(initialValue: criteria.matchType)
            let mapped = criteria.rules.map { rule -> EditableRule in
                let field = SmartField(rawValue: rule.field) ?? .artist
                // Duration is stored as seconds but edited as H:MM:SS.
                var value = rule.value
                if field.valueKind == .duration, let seconds = Double(rule.value) {
                    value = SmartPlaylistDuration.text(fromSeconds: seconds)
                }
                return EditableRule(field: field, condition: rule.condition, value: value)
            }
            _rules = State(initialValue: mapped.isEmpty ? [EditableRule()] : mapped)
            _limitEnabled = State(initialValue: criteria.limit != nil)
            _limitValue = State(initialValue: criteria.limit ?? 25)
            // Fall back to a sortable field so the "selected by" Picker selection is always a valid tag.
            let storedSort = SmartField(rawValue: criteria.sortBy ?? "")
            _sortField = State(initialValue: storedSort.flatMap { SmartField.sortableFields.contains($0) ? $0 : nil } ?? .dateAdded)
            _sortAscending = State(initialValue: criteria.sortAscending)
            _autoUpdate = State(initialValue: criteria.autoUpdate)
        } else {
            _name = State(initialValue: "")
            _matchType = State(initialValue: .all)
            _rules = State(initialValue: [EditableRule()])
            _limitEnabled = State(initialValue: false)
            _limitValue = State(initialValue: 25)
            _sortField = State(initialValue: .dateAdded)
            _sortAscending = State(initialValue: false)
            _autoUpdate = State(initialValue: true)
        }
    }

    private var isEditing: Bool { editingPlaylistID != nil }

    private var headerTitle: String {
        isEditing ? String(localized: "Edit Smart Playlist") : String(localized: "New Smart Playlist")
    }

    private var saveButtonTitle: String {
        isEditing ? String(localized: "Save") : String(localized: "Create")
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        rules.contains(where: \.isComplete)
    }

    var body: some View {
        VStack(spacing: 0) {
            PlaylistEditorHeader(title: headerTitle) { isPresented = false }
            Divider()
            PlaylistNameField(name: $name)
            Divider()
            content
            Divider()
            PlaylistEditorFooter(
                summary: matchSummary,
                saveTitle: saveButtonTitle,
                canSave: canSave,
                onCancel: { isPresented = false },
                onSave: { save() }
            )
        }
        .frame(width: 640, height: 560)
        .onAppear { scheduleMatchCount() }
        .onChange(of: criteriaSignature) { scheduleMatchCount() }
        .onDisappear { countTask?.cancel() }
    }

    // MARK: - Content

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            matchSelector

            // Only the rules list scrolls, so the name/match controls stay pinned at the
            // top and the limit/auto-update options stay pinned above the footer no matter
            // how many condition rows the user adds.
            ScrollView {
                rulesList
                    // Reserve room for the overlay scrollbar so it never draws on top of
                    // the per-row remove (-) button and block clicks.
                    .padding(.trailing, 16)
                    // Top inset so the first row's text-field focus ring isn't clipped by
                    // the scroll container's edge.
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()

            optionsSection
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var matchSelector: some View {
        HStack(spacing: 6) {
            Text("Match")
            Picker("", selection: $matchType) {
                Text("all").tag(SmartPlaylistCriteria.MatchType.all)
                Text("any").tag(SmartPlaylistCriteria.MatchType.any)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            Text("of the following rules")
            Spacer()
        }
        .font(.subheadline)
    }

    private var rulesList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach($rules) { $rule in
                SmartRuleRow(
                    rule: $rule,
                    canRemove: rules.count > 1,
                    onAdd: { addRule(after: rule) },
                    onRemove: { removeRule(rule) }
                )
            }
        }
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Toggle(isOn: $limitEnabled) {
                    Text("Limit to")
                }
                .toggleStyle(.checkbox)

                TextField("", value: $limitValue, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                    .disabled(!limitEnabled)

                Text("tracks")
                    .foregroundColor(limitEnabled ? .primary : .secondary)
            }

            // Selection sort, only meaningful when limiting (it decides which tracks survive)
            if limitEnabled {
                HStack(spacing: 10) {
                    Text("selected by")
                        .foregroundColor(.secondary)

                    Picker("", selection: $sortField) {
                        ForEach(SmartField.sortableFields) { field in
                            Text(field.displayName).tag(field)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: RuleLayout.fieldWidth)

                    Picker("", selection: $sortAscending) {
                        Text("Ascending").tag(true)
                        Text("Descending").tag(false)
                    }
                    .labelsHidden()
                    .pickerStyle(.radioGroup)
                    .horizontalRadioGroupLayout()
                }
                .font(.subheadline)
                .padding(.leading, 20)
            }

            Toggle(isOn: $autoUpdate) {
                Text("Update automatically on library changes")
            }
            .toggleStyle(.checkbox)
        }
    }
}
