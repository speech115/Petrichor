import SwiftUI

struct EqualizerView: View {
    @EnvironmentObject var playbackManager: PlaybackManager

    /// Edited locally and handed back whole on each change.
    @State private var effects = AudioEffects()

    private let frequencies = EqualizerFrequency.allCases

    var body: some View {
        VStack(spacing: 20) {
            topControlsRow

            eqSlidersSection
                .disabled(!effects.eqEnabled)
                .opacity(effects.eqEnabled ? 1.0 : 0.5)
        }
        .padding(20)
        .frame(width: 500, height: 300)
        .onAppear { effects = playbackManager.effects }
        .onChange(of: effects) { playbackManager.effects = effects }
        .configureEqualizerWindow()
    }

    // MARK: - Top Controls Row

    private var topControlsRow: some View {
        HStack {
            Toggle("On", isOn: $effects.eqEnabled)
                #if os(macOS)
                .toggleStyle(.checkbox)
                #else
                .toggleStyle(.switch)
                #endif

            Spacer()

            Toggle("Stereo Widening", isOn: $effects.stereoWidening)
                #if os(macOS)
                .toggleStyle(.checkbox)
                #else
                .toggleStyle(.switch)
                #endif
                .disabled(!effects.eqEnabled)

            presetPicker
        }
    }

    // MARK: - Preset Picker

    private var presetPicker: some View {
        Picker("", selection: Binding(
            get: { effects.curve },
            set: { curve in withAnimation(.easeInOut(duration: 0.1)) { effects.curve = curve } }
        )) {
            Text("Custom").tag(AudioEffects.Curve.custom)

            Divider()

            ForEach(EqualizerPreset.allCases, id: \.self) { preset in
                Text(preset.displayName).tag(AudioEffects.Curve.preset(preset))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(width: 140)
        .disabled(!effects.eqEnabled)
    }

    // MARK: - EQ Sliders Section

    private var eqSlidersSection: some View {
        HStack(alignment: .top, spacing: 16) {
            VerticalSlider(
                value: Binding(
                    get: { effects.preamp },
                    set: { effects.preamp = $0.rounded(.toNearestOrAwayFromZero) }
                ),
                label: "Preamp"
            )

            VStack(spacing: 0) {
                Text("+12 dB")
                    .font(.caption)
                    .lineLimit(1)
                Spacer()
                Text("0 dB")
                    .font(.caption)
                    .lineLimit(1)
                Spacer()
                Text("-12 dB")
                    .font(.caption)
                    .lineLimit(1)
            }
            .padding(.top, 1)
            .padding(.bottom, 25)
            .fixedSize(horizontal: true, vertical: false)

            ForEach(Array(frequencies.enumerated()), id: \.offset) { index, frequency in
                VerticalSlider(
                    value: Binding(
                        get: { effects.gains[index] },
                        set: { newValue in
                            // Dragging a band turns the shown curve into the custom one.
                            var gains = effects.gains
                            gains[index] = newValue.rounded(.toNearestOrAwayFromZero)
                            effects.customGains = gains
                            effects.curve = .custom
                        }
                    ),
                    label: frequency.label
                )
            }
        }
        .padding(.top, 8)
    }
}

extension View {
    func configureEqualizerWindow() -> some View {
        #if os(macOS)
        self.background(EqualizerWindowConfigurator())
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct EqualizerWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        
        DispatchQueue.main.async {
            if let window = view.window {
                window.styleMask.insert(.utilityWindow)
                window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
                window.isMovable = true
            }
        }
        
        return view
    }
    
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif


#Preview {
    EqualizerView()
        .environmentObject({
            let libraryManager = LibraryManager()
            let playlistManager = PlaylistManager()
            return PlaybackManager(
                libraryManager: libraryManager,
                playlistManager: playlistManager
            )
        }())
        .frame(width: 500, height: 300)
}
