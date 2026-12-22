import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = CGFloat(size * scale)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(n), pixelsHigh: Int(n),
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let context = NSGraphicsContext.current!.cgContext
        context.scaleBy(x: n / 256, y: n / 256)
        context.translateBy(x: 128, y: 128)
        let rect = CGRect(x: -105, y: -105, width: 210, height: 210)
        let tile = NSBezierPath(roundedRect: rect, xRadius: 47, yRadius: 47)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 6, color: NSColor.black.withAlphaComponent(0.27).cgColor)
        NSColor.systemIndigo.setFill()
        tile.fill()
        context.restoreGState()
        let gradient = NSGradient(colors: [
            NSColor(srgbRed: 0.53, green: 0.68, blue: 1, alpha: 1),
            NSColor(srgbRed: 0.39, green: 0.31, blue: 0.91, alpha: 1),
            NSColor(srgbRed: 0.22, green: 0.09, blue: 0.55, alpha: 1)
        ])!
        gradient.draw(in: tile, angle: -61)
        NSColor.white.withAlphaComponent(0.24).setStroke()
        tile.stroke()

        // Six aperture blades surround the rising chart. Simplify the glyph at Finder's smallest sizes.
        let small = n <= 32
        let blade = NSBezierPath()
        blade.appendArc(withCenter: .zero, radius: 83, startAngle: 0, endAngle: small ? 53 : 57)
        blade.curve(to: NSPoint(x: -6, y: 49), controlPoint1: NSPoint(x: 24, y: 74),
                    controlPoint2: NSPoint(x: 6, y: 64))
        blade.curve(to: NSPoint(x: 83, y: 0), controlPoint1: NSPoint(x: 27, y: 56),
                    controlPoint2: NSPoint(x: 68, y: 37))
        blade.close()
        let sheen = NSGradient(starting: .white, ending: NSColor.white.withAlphaComponent(0.76))!
        context.saveGState()
        for _ in 0..<6 {
            sheen.draw(in: blade, angle: 150)
            context.rotate(by: .pi / 3)
        }
        context.restoreGState()
        NSColor.white.setFill()
        for i in -1...1 {
            let x = CGFloat(i) * 21
            let y = CGFloat(i) * 10
            if !small {
                NSBezierPath(roundedRect: CGRect(x: x - 2, y: y - 25, width: 4, height: 50),
                             xRadius: 2, yRadius: 2).fill()
            }
            let height: CGFloat = small ? 38 : 28
            NSBezierPath(roundedRect: CGRect(x: x - 7, y: y - height / 2, width: 14, height: height),
                         xRadius: 3, yRadius: 3).fill()
        }
        NSGraphicsContext.current = nil
        let file = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(file))
    }
}
