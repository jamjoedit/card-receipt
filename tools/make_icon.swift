import AppKit
// App icon: dark graphite tile, white seal, green tick.
let size: CGFloat = 1024
let green = NSColor(red: 0.16, green: 0.78, blue: 0.40, alpha: 1)
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(white: 0.24, alpha: 1), ending: NSColor(white: 0.08, alpha: 1))!.draw(in: path, angle: -90)
NSColor(white: 1, alpha: 0.10).setStroke(); path.lineWidth = 6; path.stroke()
// White seal
let sealCfg = NSImage.SymbolConfiguration(pointSize: 500, weight: .regular)
    .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
if let seal = NSImage(systemSymbolName: "seal.fill", accessibilityDescription: nil)?.withSymbolConfiguration(sealCfg) {
    let s = seal.size
    seal.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2, width: s.width, height: s.height))
}
// Green tick on top
let tickCfg = NSImage.SymbolConfiguration(pointSize: 250, weight: .black)
    .applying(NSImage.SymbolConfiguration(paletteColors: [green]))
if let tick = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?.withSymbolConfiguration(tickCfg) {
    let s = tick.size
    tick.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2 - 4, width: s.width, height: s.height))
}
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
