// Renders Resources/AppIcon.icns: a folder with a filter funnel. Run: swift scripts/make_icon.swift
import AppKit

func render(_ size: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()
    let rect = NSRect(x: 0, y: 0, width: size, height: size).insetBy(dx: size * 0.1, dy: size * 0.1)
    let bg = NSBezierPath(roundedRect: rect, xRadius: size * 0.18, yRadius: size * 0.18)
    NSGradient(colors: [NSColor(calibratedRed: 0.16, green: 0.47, blue: 0.96, alpha: 1),
                        NSColor(calibratedRed: 0.05, green: 0.27, blue: 0.75, alpha: 1)])!.draw(in: bg, angle: -90)
    let config = NSImage.SymbolConfiguration(pointSize: size * 0.42, weight: .semibold)
        .applying(.init(paletteColors: [.white]))
    if let folder = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let s = folder.size
        folder.draw(in: NSRect(x: rect.midX - s.width / 2 - size * 0.04, y: rect.midY - s.height / 2 + size * 0.03,
                               width: s.width, height: s.height))
    }
    let badge = NSImage.SymbolConfiguration(pointSize: size * 0.22, weight: .bold)
        .applying(.init(paletteColors: [NSColor(calibratedRed: 0.05, green: 0.27, blue: 0.75, alpha: 1), NSColor(calibratedRed: 1, green: 0.78, blue: 0.2, alpha: 1)]))
    if let funnel = NSImage(systemSymbolName: "line.3.horizontal.decrease.circle.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(badge) {
        let s = funnel.size
        funnel.draw(in: NSRect(x: rect.maxX - s.width - size * 0.06, y: rect.minY + size * 0.08, width: s.width, height: s.height))
    }
    img.unlockFocus()
    return img
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let rep = NSBitmapImageRep(data: render(CGFloat(px)).tiffRepresentation!)!
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try! task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
