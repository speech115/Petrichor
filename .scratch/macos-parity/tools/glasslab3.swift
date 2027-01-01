import AppKit
let dark = CommandLine.arguments[1] == "dark"
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let w = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 600, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 500))
for (col, bgv) in (dark ? [30.0, 35.0] : [255.0, 250.0]).enumerated() {
  let bg = NSView(frame: NSRect(x: Double(col) * 300, y: 0, width: 300, height: 500)); bg.wantsLayer = true
  bg.layer!.backgroundColor = NSColor(srgbRed: bgv/255, green: bgv/255, blue: bgv/255, alpha: 1).cgColor
  root.addSubview(bg)
  let configs: [(NSGlassEffectView.Style, NSColor?)] = [
    (.regular, nil), (.clear, nil), (.regular, .controlBackgroundColor),
    (.regular, NSColor.white.withAlphaComponent(0.3)), (.regular, .windowBackgroundColor),
  ]
  for (i, c) in configs.enumerated() {
    let g = NSGlassEffectView(frame: NSRect(x: 40, y: 420 - i * 80, width: 220, height: 52))
    g.style = c.0; g.cornerRadius = 26; g.tintColor = c.1; g.contentView = NSView()
    bg.addSubview(g)
  }
}
w.contentView = root; w.orderBack(nil)
print(w.windowNumber); fflush(stdout)
DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }
app.run()
