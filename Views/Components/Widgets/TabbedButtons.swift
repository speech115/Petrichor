import SwiftUI

// MARK: - Animation Type
enum TabbedButtonAnimation {
    case fade
    case transform
}

// MARK: - Animation Constants
private enum AnimationConstants {
    static let transformDuration: Double = 0.2
    static let transformTextDelay: Double = 0.1
    static let fadeDuration: Double = 0.15
    static let hoverDuration: Double = 0.1
}

// MARK: - Button Width Measurement
// Collects the widest tab's intrinsic content width so every button can adopt a
// single uniform width, which keeps the moving (transform) background aligned and gives
// locale-agnostic margins regardless of label length.
private struct TabButtonWidthPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Generic Tab Protocol
protocol TabbedItem: Hashable {
    var title: String { get }
    var icon: String { get }
    var selectedIcon: String { get }
}

// MARK: - Default implementation for selectedIcon
extension TabbedItem {
    var selectedIcon: String { icon }
}

// MARK: - Reusable Tabbed Buttons Component
struct TabbedButtons<Item: TabbedItem>: View {
    let items: [Item]
    @Binding var selection: Item
    let style: TabbedButtonStyle
    var animation: TabbedButtonAnimation = .fade

    @State private var measuredContentWidth: CGFloat = 0

    // Uniform width applied to every button: the widest tab's intrinsic content,
    // floored by the style's nominal width so short labels never shrink below it.
    private var resolvedButtonWidth: CGFloat? {
        let floor = style.buttonWidth ?? 0
        let width = max(floor, measuredContentWidth)
        return width > 0 ? width : nil
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(items, id: \.self) { item in
                TabbedButton(
                    item: item,
                    isSelected: selection == item,
                    style: style,
                    animation: animation,
                    resolvedWidth: resolvedButtonWidth
                ) { selection = item }
            }
        }
        .onPreferenceChange(TabButtonWidthPreferenceKey.self) { measuredContentWidth = $0 }
        .padding(4)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: style == .moderncompact ? 16 : 8)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)

                // Moving background for transform animation
                if animation == .transform {
                    movingBackground
                }
            }
        )
    }

    @ViewBuilder private var movingBackground: some View {
        if let selectedIndex = items.firstIndex(of: selection) {
            GeometryReader { geometry in
                let totalWidth = geometry.size.width - 8 // Account for padding
                let buttonWidth = totalWidth / CGFloat(items.count)
                let xOffset = CGFloat(selectedIndex) * buttonWidth + 4 // Account for padding

                RoundedRectangle(cornerRadius: style.backgroundViewRadius)
                    .fill(Color.accentColor)
                    .frame(
                        width: buttonWidth - 1, // Account for spacing
                        height: geometry.size.height - 8 // Account for padding
                    )
                    .position(
                        x: xOffset + (buttonWidth - 1) / 2,
                        y: geometry.size.height / 2
                    )
                    .animation(.easeInOut(duration: AnimationConstants.transformDuration), value: selectedIndex)
            }
        }
    }
}

// MARK: - Individual Tab Button
private struct TabbedButton<Item: TabbedItem>: View {
    let item: Item
    let isSelected: Bool
    let style: TabbedButtonStyle
    let animation: TabbedButtonAnimation
    let resolvedWidth: CGFloat?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: style.iconTextSpacing) {
                if style.showIcon {
                    iconImage(for: isSelected ? item.selectedIcon : item.icon)
                        .font(.system(size: style.iconSize, weight: .medium))
                }

                Text(item.title)
                    .font(.system(size: style.textSize, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(isSelected ? Color.white : isHovered ? .primary : .secondary)
            // The moving background reaches the tab before its label turns white.
            .animation(
                .easeInOut(duration: AnimationConstants.transformDuration)
                    .delay(animation == .transform && isSelected ? AnimationConstants.transformTextDelay : 0),
                value: isSelected
            )
            .padding(.horizontal, style.horizontalContentPadding)
            .background(
                GeometryReader { geometry in
                    Color.clear
                        .preference(key: TabButtonWidthPreferenceKey.self, value: geometry.size.width)
                }
            )
            .frame(
                minWidth: resolvedWidth,
                maxWidth: style.expandButtons ? .infinity : resolvedWidth
            )
            .padding(.vertical, style.verticalPadding)
            .background(backgroundView)
            .contentShape(RoundedRectangle(cornerRadius: style.contentShapeRadius))
        }
        .buttonStyle(.plain)
        .background(WindowDragPreventer())
        .onHover { isHovered = $0 }
    }

    private func iconImage(for iconName: String) -> Image {
        iconName.hasPrefix("custom.") ? Image(iconName) : Image(systemName: iconName)
    }

    /// With `.transform` the selection is the one moving background behind all tabs.
    private var backgroundView: some View {
        RoundedRectangle(cornerRadius: style.backgroundViewRadius)
            .fill(
                isSelected ? (animation == .fade ? Color.accentColor : .clear)
                    : isHovered ? Color.primary.opacity(0.06) : .clear
            )
            .animation(.easeOut(duration: AnimationConstants.fadeDuration), value: isSelected)
            .animation(.easeOut(duration: AnimationConstants.hoverDuration), value: isHovered)
    }
}
