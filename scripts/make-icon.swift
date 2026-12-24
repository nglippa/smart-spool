// Draws the SmartSpool app icon into an asset catalog. Run: swift scripts/make-icon.swift
import AppKit

let folder = URL(fileURLWithPath: "App/Resources/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

/// Everything is laid out on a 1024-point canvas.
func draw(_ c: CGContext) {
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
    let space = CGColorSpaceCreateDeviceRGB()

    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0.35))
    c.addPath(shape)
    c.setFillColor(color(0x23272E))
    c.fillPath()
    c.restoreGState()

    c.addPath(shape)
    c.clip()
    let background = CGGradient(colorsSpace: space, colors: [color(0x3A404A), color(0x1C1F25)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    let center = CGPoint(x: 492, y: 534)
    func circle(_ radius: CGFloat) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }

    // Far flange
    c.setFillColor(color(0x12141A))
    c.fillEllipse(in: circle(300).offsetBy(dx: 14, dy: -16))
    // Near flange
    c.setFillColor(color(0xD9DCE1))
    c.fillEllipse(in: circle(300))
    // Wound filament
    c.setFillColor(color(0xF26B21))
    c.fillEllipse(in: circle(250))
    c.setLineWidth(5)
    for radius in stride(from: CGFloat(146), to: 246, by: 17) {
        c.setStrokeColor(color(0xB4470C, 0.55))
        c.strokeEllipse(in: circle(radius))
    }
    // Loose strand leaving the winding
    c.setLineCap(.round)
    c.setLineWidth(30)
    c.setStrokeColor(color(0xF26B21))
    c.move(to: CGPoint(x: center.x, y: center.y - 235))
    c.addCurve(
        to: CGPoint(x: 850, y: 372), control1: CGPoint(x: 660, y: center.y - 250),
        control2: CGPoint(x: 700, y: 170))
    c.strokePath()
    // Hub
    c.setFillColor(color(0xD9DCE1))
    c.fillEllipse(in: circle(126))
    c.setFillColor(color(0x2A2E36))
    for step in 0..<3 {
        let angle = CGFloat(step) * 2 * .pi / 3 + .pi / 2
        c.fillEllipse(in: CGRect(x: center.x + cos(angle) * 74 - 27, y: center.y + sin(angle) * 74 - 27, width: 54, height: 54))
    }
    c.fillEllipse(in: circle(30))
}

var images: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw(context)
        let name = "icon_\(points)x\(points)@\(scale)x.png"
        let data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        try data.write(to: folder.appendingPathComponent(name))
        images.append(#"{"idiom":"mac","size":"\#(points)x\#(points)","scale":"\#(scale)x","filename":"\#(name)"}"#)
    }
}
try #"{"images":[\#(images.joined(separator: ","))],"info":{"author":"xcode","version":1}}"#
    .write(to: folder.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
try #"{"info":{"author":"xcode","version":1}}"#
    .write(to: folder.deletingLastPathComponent().appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Icon written")
