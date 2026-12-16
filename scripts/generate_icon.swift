#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Generates a crisp macOS squircle AppIcon (1024x1024 PNG + .icns) for SnapLens.
let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let projectDir = scriptDir.deletingLastPathComponent()
let assetsDir = projectDir.appendingPathComponent("Assets", isDirectory: true)
try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> CGImage {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    let s = CGFloat(size)
    let pad = s * 0.08
    let cardRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let corner = s * 0.21
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Deep slate gradient background
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()
    let bgColors = [
        CGColor(srgbRed: 0.08, green: 0.11, blue: 0.15, alpha: 1.0),
        CGColor(srgbRed: 0.13, green: 0.18, blue: 0.24, alpha: 1.0)
    ] as CFArray
    let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
        options: []
    )
    ctx.restoreGState()

    // Subtle rim highlight
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.setLineWidth(max(1.5, s * 0.008))
    ctx.strokePath()
    ctx.restoreGState()

    // Signature green viewfinder brackets (#07C160)
    let green = CGColor(srgbRed: 0.027, green: 0.757, blue: 0.376, alpha: 1.0)
    let inset = s * 0.25
    let arm = s * 0.14
    let lw = s * 0.048
    let fMinX = inset
    let fMaxX = s - inset
    let fMinY = inset
    let fMaxY = s - inset

    ctx.saveGState()
    ctx.setStrokeColor(green)
    ctx.setLineWidth(lw)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // 4 viewfinder corners
    let corners: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: fMinX, y: fMaxY - arm), CGPoint(x: fMinX, y: fMaxY), CGPoint(x: fMinX + arm, y: fMaxY)),
        (CGPoint(x: fMaxX - arm, y: fMaxY), CGPoint(x: fMaxX, y: fMaxY), CGPoint(x: fMaxX, y: fMaxY - arm)),
        (CGPoint(x: fMinX, y: fMinY + arm), CGPoint(x: fMinX, y: fMinY), CGPoint(x: fMinX + arm, y: fMinY)),
        (CGPoint(x: fMaxX - arm, y: fMinY), CGPoint(x: fMaxX, y: fMinY), CGPoint(x: fMaxX, y: fMinY + arm))
    ]
    for (a, b, c) in corners {
        ctx.beginPath()
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.addLine(to: c)
        ctx.strokePath()
    }

    // Center AI lens sparkle ring
    let lensRadius = s * 0.125
    let lensRect = CGRect(x: s / 2 - lensRadius, y: s / 2 - lensRadius, width: lensRadius * 2, height: lensRadius * 2)
    ctx.setFillColor(CGColor(srgbRed: 0.027, green: 0.757, blue: 0.376, alpha: 0.22))
    ctx.fillEllipse(in: lensRect)
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92))
    ctx.setLineWidth(s * 0.028)
    ctx.strokeEllipse(in: lensRect)

    let coreRadius = s * 0.042
    ctx.setFillColor(green)
    ctx.fillEllipse(in: CGRect(x: s / 2 - coreRadius, y: s / 2 - coreRadius, width: coreRadius * 2, height: coreRadius * 2))
    ctx.restoreGState()

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: -1)
    }
    try data.write(to: url)
}

let master = renderIcon(size: 1024)
try savePNG(master, to: assetsDir.appendingPathComponent("AppIcon-1024.png"))

let iconsetDir = assetsDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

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
    try savePNG(renderIcon(size: px), to: iconsetDir.appendingPathComponent(filename))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", assetsDir.appendingPathComponent("AppIcon.icns").path]
try proc.run()
proc.waitUntilExit()
try? FileManager.default.removeItem(at: iconsetDir)

if proc.terminationStatus == 0 {
    print("Generated AppIcon.icns successfully.")
} else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
