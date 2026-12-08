import SwiftUI

// MARK: - Editable Rule

/// Mutable mirror of `SmartPlaylistCriteria.Rule` used while editing in the sheet
/// (the stored model's fields are `let`). Converted back to `Rule` on save.
struct EditableRule: Identifiable {
    let id = UUID()
    var field: SmartField = .artist
    var condition: SmartPlaylistCriteria.Condition = .contains
    var value: String = ""

    /// A rule is complete (and worth saving) when its value editor always carries a
    /// value (boolean / date) or the user supplied a valid one (text / number / duration).
    var isComplete: Bool {
        switch field.valueKind {
        case .boolean, .date:
            return true
        case .duration:
            return SmartPlaylistDuration.seconds(from: value.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
        case .text, .number:
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

// MARK: - Rule Row Layout

/// Shared widths/spacing so every control in a rule row lines up across rows. The widths
/// are kept small enough that a full row fits inside the sheet without overflowing, which
/// is what previously compressed the dropdowns and ate the side padding.
enum RuleLayout {
    static let fieldWidth: CGFloat = 150
    static let operatorWidth: CGFloat = 150
    static let valueWidth: CGFloat = 150
    static let spacing: CGFloat = 8
}

// MARK: - Smart Rule Row

struct SmartRuleRow: View {
    @Binding var rule: EditableRule
    let canRemove: Bool
    let onAdd: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: RuleLayout.spacing) {
            Picker("", selection: $rule.field) {
                ForEach(SmartField.allCases) { field in
                    Text(field.displayName).tag(field)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: RuleLayout.fieldWidth)
            .onChange(of: rule.field) { _, newField in
                // Keep operator/value valid for the newly-selected field.
                if !newField.operators.contains(rule.condition) {
                    rule.condition = newField.operators.first ?? .equals
                }
                rule.value = newField.defaultValue
            }

            Picker("", selection: conditionBinding) {
                ForEach(rule.field.operators, id: \.self) { condition in
                    Text(condition.displayName(for: rule.field.valueKind)).tag(condition)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: RuleLayout.operatorWidth)

            valueEditor

            Spacer(minLength: 0)

            Button(action: onRemove) {
                Image(systemName: "minus")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.bordered)
            .disabled(!canRemove)
            .help("Remove rule")

            Button(action: onAdd) {
                Image(systemName: "plus")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.bordered)
            .help("Add rule")
        }
    }

    @ViewBuilder private var valueEditor: some View {
        switch rule.field.valueKind {
        case .text:
            TextField("Value", text: $rule.value)
                .textFieldStyle(.roundedBorder)
                .frame(width: RuleLayout.valueWidth)

        case .number:
            TextField("Value", text: $rule.value)
                .textFieldStyle(.roundedBorder)
                .frame(width: RuleLayout.valueWidth)
                .onChange(of: rule.value) { _, newValue in
                    let digits = newValue.filter { $0.isNumber }
                    if digits != newValue { rule.value = digits }
                }

        case .duration:
            TextField("H:MM:SS", text: $rule.value)
                .textFieldStyle(.roundedBorder)
                .frame(width: RuleLayout.valueWidth)
                .onChange(of: rule.value) { _, newValue in
                    let allowed = newValue.filter { $0.isNumber || $0 == ":" }
                    if allowed != newValue { rule.value = allowed }
                }

        case .date:
            DatePicker("", selection: dateBinding, displayedComponents: [.date])
                .labelsHidden()
                .datePickerStyle(.field)
                .frame(width: RuleLayout.valueWidth)

        case .boolean:
            Picker("", selection: boolBinding) {
                Text("Yes").tag(true)
                Text("No").tag(false)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: RuleLayout.valueWidth)
        }
    }

    /// Coerces the operator selection to always be one of the current field's valid
    /// operators. Without this, switching to a field whose operator set excludes the
    /// previously-selected condition leaves the menu holding a value that is no longer
    /// an option.
    private var conditionBinding: Binding<SmartPlaylistCriteria.Condition> {
        Binding(
            get: {
                let operators = rule.field.operators
                return operators.contains(rule.condition) ? rule.condition : (operators.first ?? .equals)
            },
            set: { rule.condition = $0 }
        )
    }

    /// Bridges the stored "yyyy-MM-dd" value string to the Date the picker edits.
    private var dateBinding: Binding<Date> {
        Binding(
            get: { SmartPlaylistDate.date(from: rule.value) ?? Date() },
            set: { rule.value = SmartPlaylistDate.string(from: $0) }
        )
    }

    /// Bridges the stored "true"/"false" value string to a Bool the picker edits.
    private var boolBinding: Binding<Bool> {
        Binding(
            get: { rule.value.lowercased() == "true" },
            set: { rule.value = $0 ? "true" : "false" }
        )
    }
}
