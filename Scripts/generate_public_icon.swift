import AppKit
import ImageIO
import UniformTypeIdentifiers

// Original vector artwork for the public project. No fonts or external images.
let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size, flipped: false) { bounds in
    let top = NSColor(srgbRed: 0.18, green: 0.26, blue: 0.59, alpha: 1)
    let bottom = NSColor(srgbRed: 0.13, green: 0.50, blue: 0.63, alpha: 1)
    NSGradient(starting: bottom, ending: top)?.draw(in: bounds, angle: 65)

    let keyboard = NSBezierPath(roundedRect: NSRect(x: 168, y: 202, width: 688, height: 456),
                                xRadius: 104, yRadius: 104)
    NSColor(srgbRed: 0.10, green: 0.17, blue: 0.35, alpha: 1).setFill()
    keyboard.fill()
    NSColor(srgbRed: 0.40, green: 0.81, blue: 0.87, alpha: 1).setStroke()
    keyboard.lineWidth = 14
    keyboard.stroke()

    NSColor(srgbRed: 0.85, green: 0.95, blue: 0.99, alpha: 1).setFill()
    for row in 0..<2 {
        for column in 0..<5 {
            let key = NSRect(x: 244 + 112 * column, y: 436 - 98 * row, width: 86, height: 70)
            NSBezierPath(roundedRect: key, xRadius: 19, yRadius: 19).fill()
        }
    }
    let space = NSRect(x: 342, y: 252, width: 340, height: 54)
    NSBezierPath(roundedRect: space, xRadius: 24, yRadius: 24).fill()

    let arrows = NSBezierPath()
    arrows.lineWidth = 23
    arrows.lineCapStyle = .round
    arrows.lineJoinStyle = .round
    arrows.move(to: NSPoint(x: 297, y: 752))
    arrows.line(to: NSPoint(x: 677, y: 752))
    arrows.move(to: NSPoint(x: 633, y: 796))
    arrows.line(to: NSPoint(x: 677, y: 752))
    arrows.line(to: NSPoint(x: 633, y: 708))
    arrows.move(to: NSPoint(x: 727, y: 850))
    arrows.line(to: NSPoint(x: 347, y: 850))
    arrows.move(to: NSPoint(x: 391, y: 894))
    arrows.line(to: NSPoint(x: 347, y: 850))
    arrows.line(to: NSPoint(x: 391, y: 806))
    NSColor(srgbRed: 0.65, green: 0.92, blue: 0.96, alpha: 1).setStroke()
    arrows.stroke()
    return true
}
let output = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
let encoded = NSMutableData()
guard let raster = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let encoder = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("Unable to prepare the public app icon.")
}
CGImageDestinationAddImage(encoder, raster, nil)
guard CGImageDestinationFinalize(encoder) else { fatalError("Unable to render the public app icon.") }

// ImageIO can attach EXIF to a generated bitmap. Retain the visual chunks only.
let imageData = encoded as Data
var outputData = Data(imageData.prefix(8))
let visualChunks: Set<String> = ["IHDR", "IDAT", "IEND", "sRGB", "gAMA", "cHRM", "iCCP", "pHYs", "PLTE", "tRNS"]
var offset = 8
while offset + 12 <= imageData.count {
    let length = imageData[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
    let end = offset + 12 + length
    guard end <= imageData.count else { fatalError("Invalid icon PNG.") }
    let type = String(decoding: imageData[offset + 4..<offset + 8], as: UTF8.self)
    if visualChunks.contains(type) { outputData.append(contentsOf: imageData[offset..<end]) }
    offset = end
}
try outputData.write(to: output, options: .atomic)
