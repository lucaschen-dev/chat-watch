// Renders the original Chat Watch icon for the iPhone and Apple Watch asset catalogs.
// Usage: swift Tools/make_icon.swift <output.png> [watch]
// Apple applies the platform masks to the full-bleed square.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
)!
let canvas = CGRect(x: 0, y: 0, width: size, height: size)
let isWatch = CommandLine.arguments.dropFirst(2).first == "watch"

context.setFillColor(CGColor(gray: 1, alpha: 1))
context.fill(canvas)
context.translateBy(x: 0, y: CGFloat(size))
context.scaleBy(x: 1, y: -1)

// The Watch launcher shows a smaller icon within a circular mask.
if isWatch {
    context.translateBy(x: canvas.midX, y: canvas.midY)
    context.scaleBy(x: 1.08, y: 1.08)
    context.translateBy(x: -canvas.midX, y: -canvas.midY)
}

let outline = CGMutablePath()
outline.move(to: CGPoint(x: 405, y: 244))
outline.addLine(to: CGPoint(x: 619, y: 244))
outline.addCurve(
    to: CGPoint(x: 722, y: 347),
    control1: CGPoint(x: 676, y: 244),
    control2: CGPoint(x: 722, y: 290)
)
outline.addLine(to: CGPoint(x: 722, y: 579))
outline.addCurve(
    to: CGPoint(x: 619, y: 682),
    control1: CGPoint(x: 722, y: 636),
    control2: CGPoint(x: 676, y: 682)
)
outline.addLine(to: CGPoint(x: 456, y: 682))
outline.addQuadCurve(to: CGPoint(x: 431, y: 692), control: CGPoint(x: 442, y: 682))
outline.addLine(to: CGPoint(x: 367, y: 750))
outline.addQuadCurve(to: CGPoint(x: 352, y: 743), control: CGPoint(x: 352, y: 763))
outline.addLine(to: CGPoint(x: 352, y: 667))
outline.addCurve(
    to: CGPoint(x: 302, y: 579),
    control1: CGPoint(x: 322, y: 649),
    control2: CGPoint(x: 302, y: 617)
)
outline.addLine(to: CGPoint(x: 302, y: 347))
outline.addCurve(
    to: CGPoint(x: 405, y: 244),
    control1: CGPoint(x: 302, y: 290),
    control2: CGPoint(x: 348, y: 244)
)
outline.closeSubpath()

context.setStrokeColor(CGColor(gray: 0.045, alpha: 1))
context.setLineJoin(.round)
context.setLineCap(.round)
context.setLineWidth(46)
context.addPath(outline)
context.strokePath()

context.setLineWidth(38)
context.move(to: CGPoint(x: 420, y: 423))
context.addLine(to: CGPoint(x: 604, y: 423))
context.move(to: CGPoint(x: 420, y: 507))
context.addLine(to: CGPoint(x: 538, y: 507))
context.strokePath()

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "AppIcon.png")
let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, context.makeImage()!, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("could not write \(output.path)") }
print("wrote \(output.path)")
