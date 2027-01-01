import SwiftUI

struct PlaylistHeader<Content: View>: View {
    var insets = EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20)
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(insets)
            .frame(maxWidth: .infinity)
    }
}
