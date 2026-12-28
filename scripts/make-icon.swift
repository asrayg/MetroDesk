// Draws the original app icon: three coloured tracks meeting at an amber dot-matrix station marker.
import AppKit
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let box = CGRect(x: 100, y: 100, width: 824, height: 824)
    c.addPath(CGPath(roundedRect: box, cornerWidth: 186, cornerHeight: 186, transform: nil)); c.clip()
    func col(_ h: Int) -> CGColor { CGColor(red: CGFloat(h >> 16) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
    c.setFillColor(col(0x0B0F14)); c.fill(box)
    c.setLineWidth(58); c.setLineCap(.round); c.setLineJoin(.round)
    func line(_ h: Int, _ p: [(CGFloat, CGFloat)]) {
        c.setStrokeColor(col(h)); c.addLines(between: p.map { CGPoint(x: $0.0, y: $0.1) }); c.strokePath()
    }
    line(0xE0314B, [(60, 760), (300, 760), (512, 548), (512, 60)])
    line(0x1E9BE6, [(60, 300), (264, 300), (512, 512), (964, 512)])
    line(0x18B85A, [(964, 250), (760, 250), (512, 498), (512, 512), (700, 760), (964, 760)])
    c.setFillColor(col(0x0B0F14)); c.fillEllipse(in: CGRect(x: 322, y: 322, width: 380, height: 380))
    // Lit dots form a forward arrow.
    let lit = ["0001000", "0001100", "1111110", "1111111", "1111110", "0001100", "0001000"]
    for (y, row) in lit.enumerated() { for (x, ch) in row.enumerated() {
        c.setFillColor(ch == "1" ? col(0xFFB000) : col(0x2A2212))
        c.fillEllipse(in: CGRect(x: 380 + CGFloat(x) * 38 + 2, y: 380 + CGFloat(6 - y) * 38 + 2, width: 32, height: 32))
    } }
    return rep.representation(using: .png, properties: [:])!
}
var images: [String] = []
for (pt, s) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let f = "icon_\(pt)@\(s)x.png"
    try draw(pt * s).write(to: out.appendingPathComponent(f))
    images.append("{\"idiom\":\"mac\",\"size\":\"\(pt)x\(pt)\",\"scale\":\"\(s)x\",\"filename\":\"\(f)\"}")
}
try "{\"images\":[\(images.joined(separator: ","))],\"info\":{\"version\":1,\"author\":\"xcode\"}}".write(to: out.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
