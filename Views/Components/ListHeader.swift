import SwiftUI

// MARK: - List Header Style View Modifier

struct ListHeaderStyle: ViewModifier {
    let height: CGFloat
    let padding: EdgeInsets
    let opaque: Bool

    init(height: CGFloat = 36, padding: EdgeInsets? = nil, opaque: Bool = false) {
        self.height = height
        self.padding = padding ?? EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        self.opaque = opaque
    }

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(opaque ? Color(platformColor: .windowBackgroundColor) : Color.clear)
    }
}

// MARK: - View Extension

extension View {
    func listHeaderStyle(height: CGFloat = 36, padding: EdgeInsets? = nil, opaque: Bool = false) -> some View {
        modifier(ListHeaderStyle(height: height, padding: padding, opaque: opaque))
    }
}

// MARK: - List Header Container

struct ListHeader<Content: View>: View {
    enum HeaderType {
        case simple
    }

    let type: HeaderType
    let height: CGFloat?
    let padding: EdgeInsets?
    let opaque: Bool
    let content: () -> Content

    init(
        type: HeaderType = .simple,
        height: CGFloat? = nil,
        padding: EdgeInsets? = nil,
        opaque: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.type = type
        self.height = height
        self.padding = padding
        self.opaque = opaque
        self.content = content
    }

    var body: some View {
        HStack {
            content()
        }
        .listHeaderStyle(
            height: height ?? 36,
            padding: padding,
            opaque: opaque
        )
    }
}

// MARK: - Specialized Header Components

struct PlaylistHeader<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        content()
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
    }
}

struct EntityHeader<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        content()
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Common Header Text Styles

struct HeaderTitleStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.headline)
    }
}

struct HeaderSubtitleStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.caption)
            .foregroundColor(.secondary)
    }
}

extension View {
    func headerTitleStyle() -> some View {
        modifier(HeaderTitleStyle())
    }

    func headerSubtitleStyle() -> some View {
        modifier(HeaderSubtitleStyle())
    }
}
