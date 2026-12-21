// Usage: swift scripts/make-dmg-background.swift <out.tiff>
// Draws the 600x400pt install window background (1x and 2x in one TIFF). The arrow sits between
// the icon positions that build-app.sh gives Finder: app at x=150, Applications at x=450, y=200.
import AppKit

let args = CommandLine.arguments
guard args.count == 2 else { print("usage: make-dmg-background.swift <out.tiff>"); exit(1) }
let size = NSSize(width: 600, height: 400)
let blue = NSColor(srgbRed: 0.05, green: 0.2, blue: 0.9, alpha: 1)

func render(_ scale: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600 * scale, pixelsHigh: 400 * scale, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size   // points, so drawing below is scale independent
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGradient(starting: NSColor(srgbRed: 0.80, green: 0.87, blue: 1, alpha: 1),
               ending: NSColor(srgbRed: 0.97, green: 0.98, blue: 1, alpha: 1))!.draw(in: NSRect(origin: .zero, size: size), angle: 90)

    let text = "Drag MacKnows into Applications" as NSString
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: blue]
    text.draw(at: NSPoint(x: (size.width - text.size(withAttributes: attrs).width) / 2, y: 330), withAttributes: attrs)

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 252, y: 200)); arrow.line(to: NSPoint(x: 346, y: 200))
    arrow.move(to: NSPoint(x: 322, y: 224)); arrow.line(to: NSPoint(x: 346, y: 200)); arrow.line(to: NSPoint(x: 322, y: 176))
    arrow.lineWidth = 9; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
    blue.setStroke(); arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

try! NSBitmapImageRep.tiffRepresentationOfImageReps(in: [render(1), render(2)])!.write(to: URL(fileURLWithPath: args[1]))
