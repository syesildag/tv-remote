import AppKit

// Draws the icon: swift tools/icon.swift FOLDER.iconset
let folder = URL(filePath: CommandLine.arguments[1])
let night = NSColor(red: 0x10 / 255, green: 0x12 / 255, blue: 0x18 / 255, alpha: 1)
let top = NSColor(red: 0x2B / 255, green: 0x30 / 255, blue: 0x3E / 255, alpha: 1)
let amber = NSColor(red: 1, green: 0xB3 / 255, blue: 0x47 / 255, alpha: 1)
let light = NSColor(red: 0xF0 / 255, green: 0xF2 / 255, blue: 0xF7 / 255, alpha: 1)

func circle(_ x: Double, _ y: Double, _ r: Double) -> NSBezierPath { NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
func bar(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

func draw() { // on 1024 × 1024 points
    NSGradient(starting: top, ending: night)!.draw(in: bar(100, 100, 824, 824, 186), angle: -90)
    // The remote: a ring with the amber key of Salon, and two keys below.
    light.setFill()
    circle(512, 590, 236).fill()
    night.setFill()
    for turn in 0..<4 {
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: -34, y: 162))
        arrow.line(to: NSPoint(x: 0, y: 196))
        arrow.line(to: NSPoint(x: 34, y: 162))
        arrow.lineWidth = 22
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        var place = AffineTransform(translationByX: 512, byY: 590)
        place.rotate(byDegrees: Double(turn) * 90)
        arrow.transform(using: place)
        night.setStroke()
        arrow.stroke()
    }
    circle(512, 590, 118).fill()
    amber.setFill()
    circle(512, 590, 100).fill()
    light.setFill()
    bar(276, 214, 216, 74, 37).fill()
    bar(532, 214, 216, 74, 37).fill()
}

try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        NSGraphicsContext.current!.cgContext.scaleBy(x: Double(pixels) / 1024, y: Double(pixels) / 1024)
        draw()
        try picture.representation(using: .png, properties: [:])!.write(to: folder.appending(path: "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
    }
}
