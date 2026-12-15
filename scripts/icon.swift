import AppKit

let dark = CommandLine.arguments.contains("--dark")
let source = URL(fileURLWithPath: dark ? "docs/yam-dark.svg" : "docs/yam.svg")
let folder = URL(fileURLWithPath: dark ? ".build/YAM-dark.iconset" : ".build/YAM.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let artwork = try String(contentsOf: source, encoding: .utf8)
// iOS clips the corners itself. Extend the background beneath the Mac outline.
let fullBleed = artwork.replacingOccurrences(of: #"(?m)^\s*<rect .*?/>$"#, with: "", options: .regularExpression)
    .replacingOccurrences(of: "</defs>", with: #"</defs><rect width="100" height="100" fill="url(#bg)"/>"#)
guard let image = NSImage(data: Data(artwork.utf8)),
      let phone = NSImage(data: Data(fullBleed.utf8)) else { fatalError("Unable to read the YAM symbol") }

func render(_ pixels: Int, padding: Bool) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (padding ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
    let margin = padding ? (CGFloat(pixels) * 0.095).rounded() : 0
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    (padding ? image : phone).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels).insetBy(dx: margin, dy: margin))
    NSGraphicsContext.restoreGraphicsState()
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 1 ? "" : "@2x"
        let name = "icon_\(size)x\(size)\(suffix).png"
        try render(size * scale, padding: true).write(to: folder.appendingPathComponent(name))
    }
}
if CommandLine.arguments.contains("--ios") {
    let target = "ios/Assets.xcassets/AppIcon.appiconset/YAM\(dark ? "-dark" : "").png"
    try render(1024, padding: false).write(to: URL(fileURLWithPath: target))
}
