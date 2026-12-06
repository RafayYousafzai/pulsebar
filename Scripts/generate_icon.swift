import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count > 1 else { exit(1) }
let iconsetPath = args[1]

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, filename) in sizes {
    let s = CGFloat(px)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { continue }

    let inset = s * 0.09
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    let colors = [
        CGColor(red: 0.11, green: 0.12, blue: 0.16, alpha: 1.0),
        CGColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s * 0.5, y: s),
            end: CGPoint(x: s * 0.5, y: 0),
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle glass border
    ctx.saveGState()
    ctx.addPath(path)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16))
    ctx.setLineWidth(max(1.0, s * 0.015))
    ctx.strokePath()
    ctx.restoreGState()

    // Draw 3 vertical fader tracks + glowing knobs
    let barXFractions: [CGFloat] = [0.33, 0.50, 0.67]
    let knobYFractions: [CGFloat] = [0.62, 0.40, 0.70]
    let barWidth = max(2.0, s * 0.062)
    let barBottom = s * 0.27
    let barTop = s * 0.73

    for i in 0..<3 {
        let cx = s * barXFractions[i]
        let knobY = s * knobYFractions[i]

        // Unfilled track
        let trackRect = CGRect(x: cx - barWidth / 2, y: barBottom, width: barWidth, height: barTop - barBottom)
        let trackPath = CGPath(roundedRect: trackRect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
        ctx.addPath(trackPath)
        ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.18))
        ctx.fillPath()

        // Active Cyan/Blue fill from bottom to knob
        let activeHeight = max(barWidth, knobY - barBottom)
        let activeRect = CGRect(x: cx - barWidth / 2, y: barBottom, width: barWidth, height: activeHeight)
        let activePath = CGPath(roundedRect: activeRect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
        ctx.addPath(activePath)
        ctx.setFillColor(CGColor(red: 0.24, green: 0.64, blue: 1.0, alpha: 1.0))
        ctx.fillPath()

        // Crisp white fader knob
        let knobR = max(2.5, s * 0.068)
        let knobRect = CGRect(x: cx - knobR, y: knobY - knobR, width: knobR * 2, height: knobR * 2)
        ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fillEllipse(in: knobRect)
    }

    guard let cgImage = ctx.makeImage() else { continue }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    if let pngData = rep.representation(using: .png, properties: [:]) {
        let outURL = URL(fileURLWithPath: iconsetPath).appendingPathComponent(filename)
        try? pngData.write(to: outURL)
    }
}
