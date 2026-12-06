//
// MusicActionRow (iOS)
//
// Apple Music's playlist/collection action row under the header: a Liquid Glass
// Shuffle circle, a solid Play capsule, and an optional Liquid Glass trailing
// circle (Pin to Home for playlists), closed by a hairline across the page.
// Shared by Favorite Songs, regular/smart playlists and Discover.
//

import SwiftUI

struct MusicActionRow: View {
    struct TrailingAction {
        let systemImage: String
        let label: String
        let isActive: Bool
        let action: () -> Void
    }

    var playDisabled = false
    let onPlay: () -> Void
    let onShuffle: () -> Void
    var trailingAction: TrailingAction?

    @Environment(\.displayScale)
    private var displayScale
    @State private var hapticCounter = 0

    var body: some View {
        VStack(spacing: 24) {
            GlassEffectContainer(spacing: 14) {
                HStack(spacing: 14) {
                    Button {
                        hapticCounter += 1
                        onShuffle()
                    } label: {
                        HeroCircleLabel(systemImage: Icons.shuffleFill, side: 48)
                    }
                    .buttonStyle(.plain)
                    .disabled(playDisabled)
                    .opacity(playDisabled ? 0.4 : 1)
                    .accessibilityLabel(String(localized: "Shuffle"))

                    HeroPlayButton(shape: .capsule, isDisabled: playDisabled) {
                        hapticCounter += 1
                        onPlay()
                    }
                    .frame(maxWidth: 210)

                    if let trailingAction {
                        Button {
                            hapticCounter += 1
                            trailingAction.action()
                        } label: {
                            HeroCircleLabel(systemImage: trailingAction.systemImage, side: 48)
                                .foregroundStyle(trailingAction.isActive ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(trailingAction.label)
                        .accessibilityAddTraits(trailingAction.isActive ? .isSelected : [])
                    }
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: hapticCounter)

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1 / displayScale)
                .padding(.horizontal, 20)
        }
    }
}
