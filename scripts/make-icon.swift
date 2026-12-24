// Draws the app icon (block / defrag map) and writes Resources/AppIcon.icns. Run: swift scripts/make-icon.swift
// One 4x4 map at every size (the same as the mark in the app's header), kept well clear of the rounded corners.
import AppKit

let map = ["####", "##W.", ".#.-", "-.#."]
let colors: [Character: UInt32] = ["#": 0xFFB000, "-": 0x8A6A1E, "W": 0xFFFFFF, ".": 0x2F281E]

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// Draws in a 1024 unit space, scaled to the pixel size.
func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = NSAffineTransform(); scale.scale(by: CGFloat(pixels) / 1024); scale.concat()
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    color(0x13100D).setFill(); body.fill()
    color(0x3A3226).setStroke(); body.lineWidth = 6; body.stroke()   // keeps the edge visible on a dark Dock
    let span: CGFloat = 488, gap: CGFloat = 18, origin = (1024 - span) / 2
    let cell = (span - gap * CGFloat(map.count - 1)) / CGFloat(map.count)
    for (r, line) in map.enumerated() {
        for (c, ch) in line.enumerated() {
            color(colors[ch]!).setFill()
            NSRect(x: origin + CGFloat(c) * (cell + gap), y: 1024 - origin - CGFloat(r) * (cell + gap) - cell, width: cell, height: cell).fill()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("lofy-\(UUID().uuidString).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! png(pixels: base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try! png(pixels: base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try! tool.run(); tool.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
