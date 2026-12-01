#!/usr/bin/env swift
// Renders the Agent Tiles app icon into Resources/Assets.xcassets/AppIcon.appiconset.
// Usage: swift scripts/make-icon.swift [--dev | --ios] [output-dir]
//   --dev draws a "DEV" band for the Debug build and writes AppIcon-Dev.appiconset by default.
//   --ios draws the iPhone app's icon: full-bleed and opaque (iOS rounds it), one 1024 px image in
//   Mobile/Assets.xcassets/AppIcon.appiconset.
// Colors come from Sources/Theme (dark variant).
import AppKit

func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func rr(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fillGradient(_ ctx: CGContext, _ path: CGPath, _ top: CGColor, _ bottom: CGColor, _ rect: CGRect) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
    ctx.restoreGState()
}

let args = CommandLine.arguments.dropFirst()
let dev = args.contains("--dev")
let ios = args.contains("--ios")

/// Draws on a 1024pt canvas (origin bottom-left), scaled to `px`.
func render(px: Int) -> Data {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    // App Store Connect rejects iOS icons with an alpha channel.
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: (ios ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // App body on Apple's macOS grid: 824×824 inset 100, with a soft drop shadow. iOS: the whole canvas.
    let body = ios ? CGRect(x: 0, y: 0, width: 1024, height: 1024) : CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = ios ? CGPath(rect: body, transform: nil) : rr(body, 186)
    if !ios {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: c(0x000000, 0.35))
        ctx.addPath(bodyPath); ctx.setFillColor(c(0x0b0d12)); ctx.fillPath()
        ctx.restoreGState()
    }
    fillGradient(ctx, bodyPath, c(0x1c2130), c(0x0b0d12), body)
    if !ios {
        // Hairline rim light.
        ctx.saveGState()
        ctx.addPath(rr(body.insetBy(dx: 2, dy: 2), 184)); ctx.setStrokeColor(c(0xffffff, 0.08)); ctx.setLineWidth(4); ctx.strokePath()
        ctx.restoreGState()
    }

    // Tiles: a tall terminal pane on the left, two stacked panes on the right.
    let pad: CGFloat = ios ? 190 : 92, gap: CGFloat = 36, r: CGFloat = 56
    let inner = body.insetBy(dx: pad, dy: pad)
    let leftW = (inner.width - gap) * 0.56
    let left = CGRect(x: inner.minX, y: inner.minY, width: leftW, height: inner.height)
    let rightX = left.maxX + gap, rightW = inner.maxX - rightX
    let halfH = (inner.height - gap) / 2
    let topRight = CGRect(x: rightX, y: inner.minY + halfH + gap, width: rightW, height: halfH)
    let botRight = CGRect(x: rightX, y: inner.minY, width: rightW, height: halfH)

    // Left: dark terminal pane with accent border, header dots, and a ">_" prompt.
    let leftPath = rr(left, r)
    fillGradient(ctx, leftPath, c(0x161a24), c(0x0d1016), left)
    ctx.saveGState()
    ctx.addPath(rr(left.insetBy(dx: 3, dy: 3), r - 3)); ctx.setStrokeColor(c(0x86a8ff, 0.55)); ctx.setLineWidth(6); ctx.strokePath()
    ctx.restoreGState()

    let chevron = CGMutablePath()
    let cx = left.minX + 78, cy = left.midY + 6
    chevron.move(to: CGPoint(x: cx, y: cy + 62))
    chevron.addLine(to: CGPoint(x: cx + 66, y: cy))
    chevron.addLine(to: CGPoint(x: cx, y: cy - 62))
    ctx.saveGState()
    ctx.addPath(chevron); ctx.setStrokeColor(c(0x86a8ff)); ctx.setLineWidth(30)
    ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
    ctx.restoreGState()
    // Cursor block.
    let cursor = CGRect(x: cx + 104, y: cy - 66, width: 96, height: 30)
    ctx.addPath(rr(cursor, 15)); ctx.setFillColor(c(0xd8dce7)); ctx.fillPath()

    // Right: status panes in the Theme's working and attention colors.
    func statusTile(_ rect: CGRect, _ top: UInt32, _ bottom: UInt32) {
        let p = rr(rect, r)
        fillGradient(ctx, p, c(top), c(bottom), rect)
        ctx.saveGState()
        ctx.addPath(rr(rect.insetBy(dx: 2, dy: 2), r - 2)); ctx.setStrokeColor(c(0xffffff, 0.22)); ctx.setLineWidth(4); ctx.strokePath()
        ctx.restoreGState()
    }
    statusTile(topRight, 0x6fd6e8, 0x2a9fb5)   // working
    statusTile(botRight, 0xf7c36c, 0xd9902a)   // needs you

    if dev { devBand(ctx, body: body, bodyPath: bodyPath) }

    let img = ctx.makeImage()!
    return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
}

/// A red-orange "DEV" band across the bottom of the body, clipped to its rounded corners.
func devBand(_ ctx: CGContext, body: CGRect, bodyPath: CGPath) {
    let band = CGRect(x: body.minX, y: body.minY, width: body.width, height: 210)
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    fillGradient(ctx, CGPath(rect: band, transform: nil), c(0xf27a54), c(0xd4502c), band)
    ctx.setFillColor(c(0xffffff, 0.25)); ctx.fill(CGRect(x: band.minX, y: band.maxY - 4, width: band.width, height: 4))
    ctx.restoreGState()

    let font = NSFont.systemFont(ofSize: 132, weight: .heavy)
    let text = NSAttributedString(string: "DEV", attributes: [
        .font: font, .foregroundColor: NSColor.white, .kern: 18,
    ])
    let line = CTLineCreateWithAttributedString(text)
    let bounds = CTLineGetImageBounds(line, ctx)
    ctx.textPosition = CGPoint(x: band.midX - bounds.width / 2 - bounds.minX,
                               y: band.midY - bounds.height / 2 - bounds.minY + 6)
    CTLineDraw(line, ctx)
}

let out = args.first { !$0.hasPrefix("--") }
    ?? (ios ? "Mobile/Assets.xcassets/AppIcon.appiconset"
            : "Resources/Assets.xcassets/\(dev ? "AppIcon-Dev" : "AppIcon").appiconset")
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

if ios {
    try render(px: 1024).write(to: URL(fileURLWithPath: "\(out)/icon-1024.png"))
    let contents = """
    {
      "images" : [
        { "idiom" : "universal", "platform" : "ios", "size" : "1024x1024", "filename" : "icon-1024.png" }
      ],
      "info" : { "version" : 1, "author" : "xcode" }
    }

    """
    try contents.write(toFile: "\(out)/Contents.json", atomically: true, encoding: .utf8)
    print("Wrote the iOS icon to \(out)")
    exit(0)
}

var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try render(px: pt * scale).write(to: URL(fileURLWithPath: "\(out)/\(name)"))
        images.append(#"    { "idiom" : "mac", "size" : "\#(pt)x\#(pt)", "scale" : "\#(scale)x", "filename" : "\#(name)" }"#)
    }
}
let contents = "{\n  \"images\" : [\n\(images.joined(separator: ",\n"))\n  ],\n  \"info\" : { \"version\" : 1, \"author\" : \"xcode\" }\n}\n"
try contents.write(toFile: "\(out)/Contents.json", atomically: true, encoding: .utf8)
print("Wrote \(images.count) icons to \(out)")
