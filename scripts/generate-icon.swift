#!/usr/bin/env swift

import Foundation

// macOS owns the tile and corner mask. Give Icon Composer only the white
// foreground so the legacy icon normalizer cannot add another background.
let resources = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Pluma/Resources")
let source = resources.appending(path: "Assets.xcassets/PlumaMark.imageset/PlumaMark.svg")
let destination = resources.appending(path: "PlumaIcon.icon/Assets/Pluma.svg")
let document = try XMLDocument(contentsOf: source, options: [.nodePreserveWhitespace])
guard let svg = document.rootElement(), svg.name == "svg",
      let width = svg.attribute(forName: "width"),
      let height = svg.attribute(forName: "height"),
      let fill = svg.attribute(forName: "fill") else {
    fatalError("The Pluma mark must declare its SVG dimensions and fill.")
}
width.stringValue = "1024"
height.stringValue = "1024"
fill.stringValue = "#FFFFFF"
try FileManager.default.createDirectory(
    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
)
try (svg.xmlString(options: [.nodeCompactEmptyElement]) + "\n").write(
    to: destination, atomically: true, encoding: .utf8
)
print("Updated the PlumaIcon foreground from the menu bar vector")
