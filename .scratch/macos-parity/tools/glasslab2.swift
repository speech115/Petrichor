import SwiftUI
import AppKit
struct V: Identifiable { let id: String; let g: Glass; let fill: Double }
let variants: [V] = [
  V(id: "regular", g: .regular, fill: 0),
  V(id: "tint w.2", g: .regular.tint(.white.opacity(0.2)), fill: 0),
  V(id: "tint w.35", g: .regular.tint(.white.opacity(0.35)), fill: 0),
  V(id: "tint w.5", g: .regular.tint(.white.opacity(0.5)), fill: 0),
  V(id: "fill w.04", g: .regular, fill: 0.04),
  V(id: "fill w.08", g: .regular, fill: 0.08),
  V(id: "fill w.12", g: .regular, fill: 0.12),
  V(id: "tint gray", g: .regular.tint(Color(nsColor: .controlBackgroundColor)), fill: 0),
  V(id: "tint quaternaryFill", g: .regular.tint(Color(nsColor: .quaternarySystemFill)), fill: 0),
]
let dark = CommandLine.arguments.count > 1 && CommandLine.arguments[1] == "dark"
struct Lab: View {
  var body: some View {
    HStack(spacing: 0) {
      ForEach(dark ? [30.0, 35.0] : [255.0, 250.0], id: \.self) { bg in
        VStack(alignment: .leading, spacing: 12) {
          ForEach(variants) { v in
            Capsule().fill(Color.white.opacity(v.fill)).frame(width: 220, height: 52).glassEffect(v.g, in: Capsule())
          }
        }
        .padding(24).frame(width: 300, height: 700).background(Color(.sRGB, white: bg / 255))
      }
    }
  }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let w = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 600, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
w.contentView = NSHostingView(rootView: Lab())
w.orderBack(nil)
print(w.windowNumber); fflush(stdout)
DispatchQueue.main.asyncAfter(deadline: .now() + 6) { exit(0) }
app.run()
