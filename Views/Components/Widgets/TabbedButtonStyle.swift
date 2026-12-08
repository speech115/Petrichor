import SwiftUI

// MARK: - Styling Options

struct TabbedButtonStyle: Equatable {
    let showIcon: Bool
    let showTitle: Bool
    let iconSize: CGFloat
    let textSize: CGFloat
    let iconTextSpacing: CGFloat
    let buttonWidth: CGFloat?
    let verticalPadding: CGFloat
    let contentShapeRadius: CGFloat?
    let backgroundViewRadius: CGFloat?
    let expandButtons: Bool
    // Margin reserved on each side of the icon/label, ensuring the content never
    // runs to the button edge regardless of (localized) label length.
    let horizontalContentPadding: CGFloat

    var buttonHeight: CGFloat? {
        (self.iconSize == 14 && !self.showTitle && self.verticalPadding == 0) ? 24 : nil
    }

    static let standard = TabbedButtonStyle(
        showIcon: true,
        showTitle: true,
        iconSize: 13,
        textSize: 12,
        iconTextSpacing: 5,
        buttonWidth: 90,
        verticalPadding: 5,
        contentShapeRadius: 6,
        backgroundViewRadius: 6,
        expandButtons: false,
        horizontalContentPadding: 0
    )

    static let modern = TabbedButtonStyle(
        showIcon: true,
        showTitle: true,
        iconSize: 13,
        textSize: 12,
        iconTextSpacing: 5,
        buttonWidth: 90,
        verticalPadding: 5,
        contentShapeRadius: 16,
        backgroundViewRadius: 16,
        expandButtons: false,
        horizontalContentPadding: 0
    )

    static let compact = TabbedButtonStyle(
        showIcon: true,
        showTitle: true,
        iconSize: 11,
        textSize: 10,
        iconTextSpacing: 4,
        buttonWidth: 80,
        verticalPadding: 5,
        contentShapeRadius: 6,
        backgroundViewRadius: 6,
        expandButtons: false,
        horizontalContentPadding: 12
    )

    static let moderncompact = TabbedButtonStyle(
        showIcon: true,
        showTitle: true,
        iconSize: 11,
        textSize: 10,
        iconTextSpacing: 4,
        buttonWidth: 80,
        verticalPadding: 5,
        contentShapeRadius: 16,
        backgroundViewRadius: 16,
        expandButtons: false,
        horizontalContentPadding: 12
    )

    static let flexible = TabbedButtonStyle(
        showIcon: true,
        showTitle: true,
        iconSize: 12,
        textSize: 11,
        iconTextSpacing: 4,
        buttonWidth: nil,
        verticalPadding: 4,
        contentShapeRadius: 6,
        backgroundViewRadius: 6,
        expandButtons: true,
        horizontalContentPadding: 0
    )
}

extension SettingsView.SettingsTab: TabbedItem {
    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .appearance: return String(localized: "Appearance")
        case .library: return String(localized: "Library")
        case .integrations: return String(localized: "Integrations")
        case .about: return String(localized: "About")
        }
    }
}

struct WindowDragPreventer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        NonDraggableView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    class NonDraggableView: NSView {
        override var mouseDownCanMoveWindow: Bool {
            false
        }
    }
}
