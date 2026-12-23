// Draws the layers of the app icon. Run: swift scripts/icon.swift Resources/AppIcon.icon/Assets
import AppKit

func layer(_ name: String, _ draw: (CGContext) -> Void) {
    let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(context)
    let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    try! png.write(to: URL(filePath: CommandLine.arguments[1]).appending(path: name + ".png"))
}
func colour(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }

layer("back") { c in
    c.translateBy(x: 512, y: 500); c.rotate(by: 0.16)
    c.setFillColor(colour(1, 0.86, 0.68))
    c.addPath(CGPath(roundedRect: CGRect(x: -215, y: -290, width: 470, height: 610), cornerWidth: 46, cornerHeight: 46, transform: nil)); c.fillPath()
}
layer("page") { c in
    c.translateBy(x: 500, y: 505); c.rotate(by: -0.05)
    c.setFillColor(colour(1, 1, 1))
    c.addPath(CGPath(roundedRect: CGRect(x: -240, y: -315, width: 480, height: 620), cornerWidth: 46, cornerHeight: 46, transform: nil)); c.fillPath()
    c.setFillColor(colour(0.86, 0.87, 0.9))
    for (y, width) in [(190.0, 210.0), (110, 330), (30, 330), (-50, 180), (-130, 150), (-210, 190)] {
        c.addPath(CGPath(roundedRect: CGRect(x: -170, y: y, width: width, height: 30), cornerWidth: 15, cornerHeight: 15, transform: nil))
    }
    c.fillPath()
}
layer("clip") { c in
    c.translateBy(x: 648, y: 430); c.rotate(by: -0.42)
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 112, y: 150)); p.addLine(to: CGPoint(x: 112, y: -120))
    p.addArc(center: CGPoint(x: 0, y: -120), radius: 112, startAngle: 0, endAngle: .pi, clockwise: true)
    p.addLine(to: CGPoint(x: -112, y: 190))
    p.addArc(center: CGPoint(x: -34, y: 190), radius: 78, startAngle: .pi, endAngle: 0, clockwise: true)
    p.addLine(to: CGPoint(x: 44, y: -100))
    p.addArc(center: CGPoint(x: 0, y: -100), radius: 44, startAngle: 0, endAngle: .pi, clockwise: true)
    p.addLine(to: CGPoint(x: -44, y: 120))
    c.setStrokeColor(colour(0.18, 0.28, 0.5)); c.setLineWidth(46); c.setLineCap(.round); c.setLineJoin(.round)
    c.addPath(p); c.strokePath()
}
