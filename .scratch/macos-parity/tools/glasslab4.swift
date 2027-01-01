import AppKit
let dark = CommandLine.arguments[1] == "dark"
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let mats: [(String, NSVisualEffectView.Material)] = [
  ("popover", .popover), ("menu", .menu), ("hudWindow", .hudWindow), ("headerView", .headerView),
  ("titlebar", .titlebar), ("sidebar", .sidebar), ("toolTip", .toolTip), ("selection", .selection),
  ("fullScreenUI", .fullScreenUI), ("sheet", .sheet),
]
let w = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 300, height: 80 * mats.count + 40), styleMask: [.borderless], backing: .buffered, defer: false)
w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
let root = NSView(frame: w.contentRect(forFrameRect: w.frame)); root.wantsLayer = true
let bgv = dark ? 35.0 : 255.0
root.layer!.backgroundColor = NSColor(srgbRed: bgv/255, green: bgv/255, blue: bgv/255, alpha: 1).cgColor
for (i, m) in mats.enumerated() {
  let v = NSVisualEffectView(frame: NSRect(x: 40, y: 20 + i * 80, width: 220, height: 52))
  v.material = m.1; v.blendingMode = .withinWindow; v.state = .active; v.wantsLayer = true; v.layer!.cornerRadius = 26
  root.addSubview(v)
}
w.contentView = root; w.orderBack(nil)
print(w.windowNumber); fflush(stdout)
DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }
app.run()
