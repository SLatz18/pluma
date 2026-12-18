#!/usr/bin/env swift

import AppKit
import Foundation

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let projectURL = scriptURL
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let outputURL = projectURL
    .appending(path: "Pluma/Resources/Assets.xcassets/AppIcon.appiconset")

let outputs: [(String, Int)] = [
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

// Use the same vector as the menu bar, including the two equal inner gaps.
// Raise the intrinsic resolution before AppKit decodes the SVG.
let markURL = outputURL.deletingLastPathComponent().appending(path: "PlumaMark.imageset/PlumaMark.svg")
let vector = try String(contentsOf: markURL, encoding: .utf8)
    .replacingOccurrences(of: "width=\"18\" height=\"18\"", with: "width=\"1024\" height=\"1024\"")
    .replacingOccurrences(of: "#000000", with: "#FFFFFF")
guard let mark = NSImage(data: Data(vector.utf8)), mark.size == NSSize(width: 1024, height: 1024) else {
    fatalError("Cannot render the Pluma mark from \(markURL.path)")
}

func icon(size: Int) -> Data {
    let dimension = CGFloat(size)
    guard
        let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ),
        let context = NSGraphicsContext(bitmapImageRep: representation)
    else {
        fatalError("Unable to create app icon bitmap")
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    defer { NSGraphicsContext.restoreGraphicsState() }

    context.imageInterpolation = .high
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: dimension, height: dimension).fill()

    let inset = dimension * 0.045
    let tile = NSRect(
        x: inset,
        y: inset,
        width: dimension - (inset * 2),
        height: dimension - (inset * 2)
    )
    let tilePath = NSBezierPath(
        roundedRect: tile,
        xRadius: dimension * 0.22,
        yRadius: dimension * 0.22
    )

    NSColor(srgbRed: 0.11, green: 0.11, blue: 0.11, alpha: 1).setFill()
    tilePath.fill()

    // Leave a little more room for the counter at Finder's smallest sizes.
    let side = tile.width * (size <= 32 ? 0.89 : 0.81)
    let origin = (dimension - side) / 2
    mark.draw(
        in: NSRect(x: origin, y: origin, width: side, height: side),
        from: .zero,
        operation: .sourceOver,
        fraction: 1
    )

    context.flushGraphics()

    guard let png = representation.representation(using: .png, properties: [:]) else {
        fatalError("Unable to render app icon")
    }
    return png
}

try FileManager.default.createDirectory(
    at: outputURL,
    withIntermediateDirectories: true
)

for (filename, size) in outputs {
    try icon(size: size).write(to: outputURL.appending(path: filename))
}

print("Generated \(outputs.count) app icon files")
