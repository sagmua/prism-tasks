import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: CGFloat(size) - y) }

func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
    let path = CGMutablePath()
    path.move(to: point(points[0].0, points[0].1))
    for (x, y) in points.dropFirst() { path.addLine(to: point(x, y)) }
    path.closeSubpath()
    return path
}

func gradient(_ context: CGContext, inside path: CGPath, _ colors: [UInt32], opacity: CGFloat = 1,
              from: CGPoint = point(200, 190), to: CGPoint = point(765, 850)) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let shades = colors.map { color($0, alpha: opacity) }
    let gradient = CGGradient(colorsSpace: space, colors: shades as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func outline(_ context: CGContext, _ path: CGPath, _ hex: UInt32, alpha: CGFloat, width: CGFloat) {
    context.saveGState()
    context.setStrokeColor(color(hex, alpha: alpha))
    context.setLineWidth(width)
    context.setLineJoin(.round)
    context.addPath(path)
    context.strokePath()
    context.restoreGState()
}

let first: (CGFloat, CGFloat) = (147, 487)
let firstTop: (CGFloat, CGFloat) = (263, 390)
let elbow: (CGFloat, CGFloat) = (432, 550)
let tipInside: (CGFloat, CGFloat) = (749, 210)
let summit: (CGFloat, CGFloat) = (833, 162)
let tipOutside: (CGFloat, CGFloat) = (897, 345)
let heel: (CGFloat, CGFloat) = (463, 841)
let toe: (CGFloat, CGFloat) = (376, 798)
let firstBottom: (CGFloat, CGFloat) = (191, 613)
let ridge: (CGFloat, CGFloat) = (444, 699)
let tipRidge: (CGFloat, CGFloat) = (804, 324)
let firstRidge: (CGFloat, CGFloat) = (285, 519)
let crystal = polygon([first, firstTop, elbow, tipInside, summit, tipOutside, heel, toe, firstBottom])

func draw(_ context: CGContext, markOnly: Bool) {
    if !markOnly {
        let tile = CGPath(roundedRect: CGRect(x: 96, y: 96, width: 832, height: 832),
                          cornerWidth: 182, cornerHeight: 182, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -19), blur: 32, color: color(0x151020, alpha: 0.30))
        context.setFillColor(color(0x1B132A))
        context.addPath(tile)
        context.fillPath()
        context.restoreGState()
        gradient(context, inside: tile, [0x42335B, 0x221A36, 0x171323], from: point(225, 160), to: point(838, 896))
        let inner = CGPath(roundedRect: CGRect(x: 102, y: 102, width: 820, height: 820),
                           cornerWidth: 177, cornerHeight: 177, transform: nil)
        outline(context, inner, 0xD6B9FF, alpha: 0.21, width: 4)
    }
    context.saveGState()
    if markOnly {
        context.translateBy(x: -109, y: -101)
        context.scaleBy(x: 1.21, y: 1.21)
    }
    context.setShadow(offset: CGSize(width: 0, height: -17), blur: 24, color: color(0x100C20, alpha: 0.54))
    context.addPath(crystal)
    context.setFillColor(color(0x503498))
    context.fillPath()
    context.setShadow(offset: .zero, blur: 0)
    gradient(context, inside: polygon([first, firstTop, firstRidge, firstBottom]), [0xF5D6FF, 0xAB80F5])
    gradient(context, inside: polygon([firstTop, elbow, ridge, firstRidge]), [0xBB92FA, 0x7852D6])
    gradient(context, inside: polygon([firstRidge, ridge, toe, firstBottom]), [0xA97BF5, 0x5D3CB4])
    gradient(context, inside: polygon([elbow, tipInside, summit, tipRidge, ridge]), [0xF1DFFF, 0xAB80F1, 0x784DCC],
             from: point(775, 221), to: point(464, 680))
    gradient(context, inside: polygon([summit, tipOutside, tipRidge]), [0xD0B5FF, 0x7653CD],
             from: point(833, 180), to: point(869, 397))
    gradient(context, inside: polygon([tipRidge, tipOutside, heel, ridge]), [0xA277F5, 0x6944C2, 0x43277D],
             from: point(795, 380), to: point(477, 813))
    gradient(context, inside: polygon([ridge, heel, toe]), [0x8C60E0, 0x4C2E8E])
    outline(context, crystal, 0xE2C7FF, alpha: 0.27, width: 3)
    let seams = CGMutablePath()
    seams.move(to: point(elbow.0, elbow.1))
    seams.addLine(to: point(ridge.0, ridge.1))
    seams.addLine(to: point(tipRidge.0, tipRidge.1))
    seams.addLine(to: point(summit.0, summit.1))
    seams.move(to: point(firstTop.0, firstTop.1))
    seams.addLine(to: point(firstRidge.0, firstRidge.1))
    outline(context, seams, 0xF7E5FF, alpha: 0.22, width: 3)
    context.restoreGState()
}

func render(_ pixels: Int, markOnly: Bool) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / CGFloat(size)
    context.scaleBy(x: scale, y: scale)
    draw(context, markOnly: markOnly)
    let bytes = NSMutableData()
    let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
    return bytes as Data
}

func chunk(_ type: String, _ payload: Data) -> Data {
    var length = UInt32(payload.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: &length) { Data($0) } + payload
}

// ICNS stores each PNG as a four-character icon type, a big-endian size, and the PNG bytes.
let sizes: [(String, Int)] = [
    ("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024),
    ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)
]
var payload = Data()
var images: [Int: Data] = [:]
for (type, pixels) in sizes {
    let png = images[pixels] ?? render(pixels, markOnly: false)
    images[pixels] = png
    payload.append(chunk(type, png))
}
try chunk("icns", payload).write(to: folder.appendingPathComponent("AppIcon.icns"))
try render(256, markOnly: true).write(to: folder.appendingPathComponent("PrismMark.png"))
