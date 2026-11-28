// Иконка VPN Guard в стиле современных macOS: squircle по сетке Apple (824 из 1024),
// глубокий градиент, мягкое свечение и щит SF Symbols с градиентной заливкой.
// Использование: swift make_icon.swift <папка.iconset>
import Cocoa

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 1024, height: 1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high

    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

    // Тень под плиткой.
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowColor = .black.withAlphaComponent(0.35); sh.shadowBlurRadius = 28; sh.shadowOffset = NSSize(width: 0, height: -12)
    sh.set(); NSColor.black.setFill(); squircle.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Фон: ночной индиго → почти чёрный.
    NSGradient(colors: [NSColor(srgbRed: 0.13, green: 0.12, blue: 0.36, alpha: 1),
                        NSColor(srgbRed: 0.05, green: 0.06, blue: 0.16, alpha: 1)])!.draw(in: squircle, angle: -90)

    NSGraphicsContext.saveGraphicsState()
    squircle.addClip()
    // Свечение за щитом.
    NSGradient(colors: [NSColor(srgbRed: 0.15, green: 0.95, blue: 0.70, alpha: 0.30), NSColor(srgbRed: 0.10, green: 0.55, blue: 1.0, alpha: 0.0)])!
        .draw(fromCenter: NSPoint(x: 512, y: 380), radius: 0, toCenter: NSPoint(x: 512, y: 380), radius: 520, options: [])
    // Стеклянный блик сверху.
    let gloss = NSBezierPath(ovalIn: NSRect(x: -60, y: 600, width: 1144, height: 620))
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.08), NSColor.white.withAlphaComponent(0.0)])!.draw(in: gloss, angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Тонкая светлая кромка.
    let rim = NSBezierPath(roundedRect: tile.insetBy(dx: 2, dy: 2), xRadius: 183, yRadius: 183)
    rim.lineWidth = 4
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.35), NSColor.white.withAlphaComponent(0.03)])!.draw(in: rim, angle: -90)
    NSColor.white.withAlphaComponent(0.12).setStroke(); rim.stroke()

    // Щит с вырезанной галочкой, залитый градиентом мята → голубой.
    let cfg = NSImage.SymbolConfiguration(pointSize: 560, weight: .semibold)
    let sym = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
    let ss = sym.size
    let sr = NSRect(x: 512 - ss.width / 2, y: 505 - ss.height / 2, width: ss.width, height: ss.height)
    let shield = NSImage(size: ss, flipped: false) { r in
        NSGradient(colors: [NSColor(srgbRed: 0.55, green: 1.0, blue: 0.80, alpha: 1),
                            NSColor(srgbRed: 0.20, green: 0.85, blue: 0.75, alpha: 1),
                            NSColor(srgbRed: 0.25, green: 0.55, blue: 1.0, alpha: 1)])!.draw(in: r, angle: -90)
        sym.draw(in: r, from: .zero, operation: .destinationIn, fraction: 1)
        return true
    }
    shield.draw(in: sr)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! render(base * scale).representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
    }
}
