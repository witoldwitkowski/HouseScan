// Draws the app icon. Run from the repository root:  swift Design/make-icon.swift
//
// A house in elevation, drawn as a floor plan is: heavy walls, one doorway with its swing.
// Across it, the laser. White on cyanotype blue is what the app calls measured, and the one
// orange line is the one thing it asks you to do.
import AppKit

enum Style { case light, dark, tinted }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

func icon(_ style: Style, size: Int = 1024) -> CGImage {
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)   // y runs up

    let ground: [CGColor], line: CGColor, laser: CGColor, grid: CGColor
    switch style {
    case .light:
        ground = [rgb(0.063, 0.514, 0.647), rgb(0.027, 0.318, 0.427)]
        line = rgb(0.984, 0.980, 0.965); laser = rgb(1.0, 0.463, 0.243); grid = rgb(1, 1, 1, 0.085)
    case .dark:
        ground = [rgb(0.055, 0.149, 0.192), rgb(0.024, 0.071, 0.098)]
        line = rgb(0.604, 0.843, 0.918); laser = rgb(1.0, 0.463, 0.243); grid = rgb(1, 1, 1, 0.05)
    case .tinted:
        ground = [rgb(0, 0, 0), rgb(0, 0, 0)]
        line = rgb(0.78, 0.78, 0.78); laser = rgb(1, 1, 1); grid = rgb(1, 1, 1, 0.06)
    }
    let gradient = CGGradient(colorsSpace: space, colors: ground as CFArray, locations: [0, 1])!
    c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 0, y: 0), options: [])

    c.setStrokeColor(grid); c.setLineWidth(4)
    for i in 1..<8 {
        let p = Double(i) * 128
        c.move(to: CGPoint(x: p, y: 0)); c.addLine(to: CGPoint(x: p, y: 1024))
        c.move(to: CGPoint(x: 0, y: p)); c.addLine(to: CGPoint(x: 1024, y: p))
    }
    c.strokePath()

    let left = 256.0, right = 768.0, base = 232.0, eave = 560.0, ridge = 812.0
    let hinge = 548.0, jamb = 700.0

    // Walls, broken at the doorway.
    c.setStrokeColor(line); c.setLineWidth(58); c.setLineJoin(.miter); c.setLineCap(.butt)
    c.move(to: CGPoint(x: hinge, y: base))
    c.addLine(to: CGPoint(x: left, y: base))
    c.addLine(to: CGPoint(x: left, y: eave))
    c.addLine(to: CGPoint(x: 512, y: ridge))
    c.addLine(to: CGPoint(x: right, y: eave))
    c.addLine(to: CGPoint(x: right, y: base))
    c.addLine(to: CGPoint(x: jamb, y: base))
    c.strokePath()

    // The door, open into the room, and its swing.
    c.setLineWidth(20)
    c.move(to: CGPoint(x: hinge - 10, y: base)); c.addLine(to: CGPoint(x: hinge - 10, y: base + 162))
    c.strokePath()
    c.setLineWidth(12)
    c.addArc(center: CGPoint(x: hinge - 10, y: base), radius: 156, startAngle: .pi / 2, endAngle: 0,
             clockwise: true)
    c.strokePath()

    // The laser, inside face to inside face, with a dimension line's end ticks.
    let y = 500.0, x0 = left + 29, x1 = right - 29
    c.setStrokeColor(laser); c.setLineWidth(30); c.setLineCap(.butt)
    c.move(to: CGPoint(x: x0, y: y)); c.addLine(to: CGPoint(x: x1, y: y)); c.strokePath()
    c.setLineWidth(26); c.setLineCap(.round)
    for x in [x0 + 13, x1 - 13] {
        c.move(to: CGPoint(x: x, y: y - 50)); c.addLine(to: CGPoint(x: x, y: y + 50))
    }
    c.strokePath()
    return c.makeImage()!
}

func write(_ image: CGImage, _ path: String) {
    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: path))
}

let assets = "App/HouseScan/Assets.xcassets"
write(icon(.light), "\(assets)/AppIcon.appiconset/icon-light.png")
write(icon(.dark), "\(assets)/AppIcon.appiconset/icon-dark.png")
write(icon(.tinted), "\(assets)/AppIcon.appiconset/icon-tinted.png")
write(icon(.light, size: 384), "\(assets)/Mark.imageset/mark.png")

try! """
{
  "images" : [
    { "filename" : "icon-light.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ],
      "filename" : "icon-dark.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "tinted" } ],
      "filename" : "icon-tinted.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}

""".write(toFile: "\(assets)/AppIcon.appiconset/Contents.json", atomically: true, encoding: .utf8)
try! """
{
  "images" : [ { "filename" : "mark.png", "idiom" : "universal" } ],
  "info" : { "author" : "xcode", "version" : 1 }
}

""".write(toFile: "\(assets)/Mark.imageset/Contents.json", atomically: true, encoding: .utf8)
