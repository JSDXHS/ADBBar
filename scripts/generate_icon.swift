#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.iconset>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let s = CGFloat(pixelSize)
    let rect = CGRect(x: 0, y: 0, width: s, height: s)
    let inset = s * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let corner = s * 0.22

    // macOS Squircle 风格圆角矩形背景渐变
    let bgPath = CGPath(roundedRect: cardRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colors = [
        CGColor(red: 0.11, green: 0.34, blue: 0.85, alpha: 1.0),
        CGColor(red: 0.07, green: 0.65, blue: 0.62, alpha: 1.0)
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
        options: []
    )
    ctx.restoreGState()

    // 外框高光描边
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.25))
    ctx.setLineWidth(max(1.5, s * 0.015))
    ctx.strokePath()
    ctx.restoreGState()

    // 居中绘制极简手机轮廓
    let phoneW = s * 0.36
    let phoneH = s * 0.56
    let phoneRect = CGRect(
        x: (s - phoneW) / 2,
        y: (s - phoneH) / 2,
        width: phoneW,
        height: phoneH
    )
    let phonePath = CGPath(roundedRect: phoneRect, cornerWidth: s * 0.055, cornerHeight: s * 0.055, transform: nil)
    ctx.saveGState()
    ctx.addPath(phonePath)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
    ctx.fillPath()
    ctx.addPath(phonePath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
    ctx.setLineWidth(max(2.0, s * 0.028))
    ctx.strokePath()
    ctx.restoreGState()

    // 居中向下的安装箭头
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
    ctx.setLineWidth(max(2.2, s * 0.036))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let cx = s * 0.5
    let topY = s * 0.60
    let botY = s * 0.40
    let wing = s * 0.085

    ctx.move(to: CGPoint(x: cx, y: topY))
    ctx.addLine(to: CGPoint(x: cx, y: botY))
    ctx.move(to: CGPoint(x: cx - wing, y: botY + wing))
    ctx.addLine(to: CGPoint(x: cx, y: botY))
    ctx.addLine(to: CGPoint(x: cx + wing, y: botY + wing))
    ctx.strokePath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    let rep = renderIcon(pixelSize: px)
    let pngData = rep.representation(using: .png, properties: [:])!
    try pngData.write(to: outputDir.appendingPathComponent(filename))
}
