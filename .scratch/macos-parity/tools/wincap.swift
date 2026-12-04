// wincap <window_id> <seconds> <out.bin>: grayscale frames of one window via ScreenCaptureKit,
// every 8th row, every 2nd column. Record = [f64 t][u32 w][u32 h][w*h bytes].
import ScreenCaptureKit
import CoreMedia
import Foundation
import AppKit
_ = NSApplication.shared
let a = CommandLine.arguments
let wid = UInt32(a[1])!, secs = Double(a[2])!
FileManager.default.createFile(atPath: a[3], contents: nil)
let fh = FileHandle(forWritingAtPath: a[3])!
final class Out: NSObject, SCStreamOutput {
  var n = 0
  func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
    if let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
       let st = att.first?[.status] as? Int, st != SCFrameStatus.complete.rawValue { return }
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let ow = w / 2, oh = h / 8
    var buf = [UInt8](repeating: 0, count: ow * oh)
    for y in 0..<oh { let row = base + (y * 8) * bpr
      for x in 0..<ow { let p = row + x * 8; buf[y * ow + x] = UInt8((Int(p[2]) * 54 + Int(p[1]) * 183 + Int(p[0]) * 19) >> 8) } }
    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
    var t = CMSampleBufferGetPresentationTimeStamp(sb).seconds; var uw = UInt32(ow), uh = UInt32(oh)
    var d = Data(bytes: &t, count: 8); d.append(Data(bytes: &uw, count: 4)); d.append(Data(bytes: &uh, count: 4)); d.append(contentsOf: buf)
    fh.write(d); n += 1
  }
}
let out = Out()
Task {
  let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
  guard let w = c.windows.first(where: { $0.windowID == wid }) else { print("no window"); exit(1) }
  let f = SCContentFilter(desktopIndependentWindow: w)
  let cfg = SCStreamConfiguration()
  cfg.width = Int(w.frame.width * 2); cfg.height = Int(w.frame.height * 2)
  cfg.minimumFrameInterval = CMTime(value: 1, timescale: 120); cfg.showsCursor = false; cfg.queueDepth = 8
  cfg.pixelFormat = kCVPixelFormatType_32BGRA
  let s = SCStream(filter: f, configuration: cfg, delegate: nil)
  try s.addStreamOutput(out, type: .screen, sampleHandlerQueue: DispatchQueue(label: "q"))
  try await s.startCapture(); print("started"); fflush(stdout)
  try await Task.sleep(for: .seconds(secs))
  try await s.stopCapture(); fh.closeFile(); print("frames", out.n); exit(0)
}
RunLoop.main.run()
