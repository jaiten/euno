// Renders Afterword's 1024 px app icon: a sage-to-lilac gradient with a soft speech-wave mark.
// Usage: swift scripts/make-icon.swift Afterword/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png")
let space = CGColorSpace(name: CGColorSpace.sRGB)!
// No alpha channel: App Store icons must be opaque.
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }

let gradient = CGGradient(colorsSpace: space, colors: [color(0.33, 0.50, 0.41), color(0.24, 0.38, 0.32), color(0.36, 0.33, 0.50)] as CFArray,
                          locations: [0, 0.55, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(size)), end: CGPoint(x: CGFloat(size), y: 0), options: [])

// A warm glow behind the mark.
let glow = CGGradient(colorsSpace: space, colors: [color(1, 0.95, 0.85, 0.35), color(1, 0.95, 0.85, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 540), startRadius: 0, endCenter: CGPoint(x: 512, y: 540), endRadius: 460, options: [])

// Speech wave: rounded bars, tallest in the middle.
let heights: [CGFloat] = [150, 270, 420, 560, 420, 300, 190]
let barWidth: CGFloat = 64, gap: CGFloat = 38
let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
var x = (CGFloat(size) - total) / 2
ctx.setFillColor(color(0.99, 0.97, 0.93))
for h in heights {
    let rect = CGRect(x: x, y: (CGFloat(size) - h) / 2, width: barWidth, height: h)
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
    ctx.fillPath()
    x += barWidth + gap
}

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("Couldn't write \(out.path)") }
print("Wrote \(out.path)")
