import SwiftUI

extension SmartPlaylistEditorSheet {
    // MARK: - Actions

    func addRule(after rule: EditableRule) {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else {
            rules.append(EditableRule())
            return
        }
        rules.insert(EditableRule(), at: index + 1)
    }

    func removeRule(_ rule: EditableRule) {
        guard rules.count > 1 else { return }
        rules.removeAll { $0.id == rule.id }
    }

    /// Converts the in-progress editor rows into persisted rules, dropping incomplete ones.
    func buildValidRules() -> [SmartPlaylistCriteria.Rule] {
        rules.compactMap { rule -> SmartPlaylistCriteria.Rule? in
            guard rule.isComplete else { return nil }
            var value = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
            // Duration is edited as H:MM:SS but persisted (and compared) as seconds.
            if rule.field.valueKind == .duration, let seconds = SmartPlaylistDuration.seconds(from: value) {
                value = String(Int(seconds))
            }
            return SmartPlaylistCriteria.Rule(field: rule.field.rawValue, condition: rule.condition, value: value)
        }
    }

    func save() {
        let validRules = buildValidRules()
        guard !validRules.isEmpty else { return }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let criteria = SmartPlaylistCriteria(
            matchType: matchType,
            rules: validRules,
            limit: limitEnabled ? max(1, limitValue) : nil,
            sortBy: limitEnabled ? sortField.rawValue : "dateAdded",
            sortAscending: limitEnabled ? sortAscending : true,
            autoUpdate: autoUpdate
        )

        if let editingID = editingPlaylistID {
            playlistManager.updateSmartPlaylistCriteria(playlistID: editingID, name: trimmedName, criteria: criteria)
        } else {
            playlistManager.createSmartPlaylist(name: trimmedName, criteria: criteria)
        }

        isPresented = false
    }

    // MARK: - Live Match Count

    /// Cheap signature of the rule-defining inputs so the count only re-runs on real edits
    /// (the limit/sort/auto-update options don't change how many tracks match).
    var criteriaSignature: String {
        matchType.rawValue + "|" + rules
            .map { "\($0.field.rawValue):\($0.condition.rawValue):\($0.value)" }
            .joined(separator: ";")
    }

    /// Footer text: nil when there are no complete rules to count, a placeholder while the
    /// debounced query is in flight, otherwise "Matches N songs".
    var matchSummary: String? {
        guard rules.contains(where: { $0.isComplete }) else { return nil }
        guard let count = matchCount else { return String(localized: "Checking matches…") }
        return String(localized: "Matches \(HelperUtils.songCount(count))")
    }

    func scheduleMatchCount() {
        countTask?.cancel()

        let validRules = buildValidRules()
        guard !validRules.isEmpty else {
            matchCount = 0
            return
        }

        matchCount = nil // mark in flight so the footer shows the placeholder
        let criteria = SmartPlaylistCriteria(matchType: matchType, rules: validRules)

        countTask = Task {
            try? await Task.sleep(nanoseconds: TimeConstants.searchDebounceDuration)
            guard !Task.isCancelled else { return }

            let count = await playlistManager.countMatches(for: criteria)

            await MainActor.run {
                guard !Task.isCancelled else { return }
                matchCount = count
            }
        }
    }
}
