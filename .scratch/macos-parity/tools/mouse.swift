import CoreGraphics
import Foundation
let a = CommandLine.arguments
if a[1] == "pos" { let p = CGEvent(source: nil)!.location; print("\(Int(p.x)) \(Int(p.y))"); exit(0) }
let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
let t: CGEventType = a[1] == "down" ? .leftMouseDown : a[1] == "up" ? .leftMouseUp : .mouseMoved
CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
