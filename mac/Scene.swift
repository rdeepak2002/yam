import SwiftUI

struct SceneData: Decodable {
    struct Control: Decodable, Identifiable {
        let id, title: String
    }
    struct Layer: Decodable {
        let width, height: Int
        let x, y, anchor, speed, bob, period, fps: Double
        let endAnchor, endX: Double?
        let tile: Bool
        let frames: [Data]
    }

    let height, scale: Int
    let placement, label: String
    let colors: [String: Int]
    let syntax, ansi: [Int]
    let buttons: [Control]
    let layers: [Layer]
    let wallpaper: Layer?
    struct Badge: Decodable {
        let id, title: String
        let icon: Layer
    }
    let badges: [Badge]?
    let spaceBadges: [Badge]?
    let opacity: Double?
    let appearance, font, monospace: String?

    func applying(to palette: Palette) -> Palette {
        var result = palette
        let keys: [String: WritableKeyPath<Palette, Int>] = [
            "base": \.base, "chrome": \.chrome, "border": \.border, "hover": \.hover,
            "selected": \.selected, "blue": \.blue, "accent": \.accent, "text": \.text,
            "muted": \.muted, "green": \.green, "amber": \.amber
        ]
        for (key, value) in colors where (0...0xFFFFFF).contains(value) {
            if let path = keys[key] { result[keyPath: path] = value }
        }
        if syntax.count == 6 { result.syntax = syntax }
        if ansi.count == 16 { result.ansi = ansi }
        return result
    }
}

/// Decode pixel buffers once per workspace event. During animation each
/// layer only needs a frame index, position and optional horizontal repeats.
struct AnimatedScene {
    struct Strip {
        let layer: SceneData.Layer
        let frames: [Image]
    }
    let data: SceneData
    let strips: [Strip]
    let wallpaper: Image?
    struct Portrait {
        let strip: Strip
        let title: String
    }
    let badges, spaceBadges: [String: Portrait]

    init(_ data: SceneData) throws {
        guard (0...200).contains(data.height), (1...6).contains(data.scale),
              data.layers.count <= 64, data.buttons.count <= 5,
              Set(data.buttons.map(\.id)).count == data.buttons.count else { throw ProjectError("Invalid theme dimensions.") }
        self.data = data
        func decode(_ item: SceneData.Layer) throws -> Strip {
            guard (1...2048).contains(item.width), (1...320).contains(item.height),
                  !item.tile || item.width >= 8, (1...48).contains(item.frames.count),
                  (0...24).contains(item.fps), item.period >= 0.1,
                  [item.x, item.y, item.anchor, item.speed, item.bob].allSatisfy({ abs($0) <= 4096 })
            else { throw ProjectError("Invalid sprite dimensions or timing.") }
            let images = try item.frames.map { bytes -> Image in
                guard bytes.count == item.width * item.height * 4,
                      let provider = CGDataProvider(data: bytes as CFData),
                      let image = CGImage(width: item.width, height: item.height, bitsPerComponent: 8,
                        bitsPerPixel: 32, bytesPerRow: item.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                else { throw ProjectError("Invalid theme frame.") }
                return Image(decorative: image, scale: 1).interpolation(.none)
            }
            return Strip(layer: item, frames: images)
        }
        strips = try data.layers.map(decode)
        wallpaper = try data.wallpaper.flatMap { try decode($0).frames.first }
        func portraits(_ badges: [SceneData.Badge]) throws -> [String: Portrait] {
            guard badges.count <= 64 else { throw ProjectError("Too many theme badges.") }
            var icons = [String: Portrait]()
            for badge in badges {
                icons[badge.id] = Portrait(strip: try decode(badge.icon), title: badge.title)
            }
            return icons
        }
        badges = try portraits(data.badges ?? [])
        spaceBadges = try portraits(data.spaceBadges ?? [])
    }

    func draw(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        let scale = CGFloat(data.scale)
        context.scaleBy(x: scale, y: scale)
        let extent = size.width / scale
        for strip in strips {
            let layer = strip.layer
            let frame = strip.frames[Int(time * layer.fps) % strip.frames.count]
            let image = context.resolve(frame)
            var x = layer.anchor * extent + layer.x + time * layer.speed
            var width = Double(layer.width)
            if let end = layer.endAnchor, !layer.tile {
                width = end * extent + (layer.endX ?? 0) - x
                if width <= 0 { continue }
            }
            let y = layer.y + layer.bob * sin(time * 2 * .pi / layer.period)
            if layer.tile { x -= ceil(x / width) * width }
            repeat {
                context.draw(image, in: CGRect(x: x.rounded(), y: y.rounded(), width: width, height: Double(layer.height)))
                x += width
            } while layer.tile && x < extent
        }
    }
}

struct ThemePortrait: View {
    let badge: AnimatedScene.Portrait
    let runner: ThemeRunner
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let strip = badge.strip
        let rate = strip.layer.fps
        Group {
            if strip.frames.count == 1 || rate == 0 || reduced || runner.suspended {
                strip.frames[0].resizable().scaledToFill()
            } else {
                TimelineView(.animation(minimumInterval: 1 / rate)) { clock in
                    let elapsed = max(0, clock.date.timeIntervalSince(runner.start))
                    strip.frames[Int(elapsed * rate) % strip.frames.count].resizable().scaledToFill()
                }
            }
        }
        .frame(width: size, height: size).clipped()
        .background(Ink.base.opacity(0.7))
        .overlay(Rectangle().strokeBorder(Ink.accent.opacity(0.7), lineWidth: 1))
        .help(badge.title).accessibilityLabel(badge.title)
    }
}

struct SceneView: View {
    let scene: AnimatedScene
    let runner: ThemeRunner
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduced || runner.suspended)) { clock in
            let seconds = reduced ? 0 : max(0, clock.date.timeIntervalSince(runner.start))
            Canvas { context, size in scene.draw(&context, size: size, time: seconds) }
        }.accessibilityLabel(scene.data.label)
            .frame(height: CGFloat(scene.data.height))
            .clipped()
            .overlay(alignment: .topLeading) {
                if !scene.data.label.isEmpty {
                    Text(scene.data.label).font(.system(size: 11, weight: .medium))
                        .lineLimit(1).padding(.vertical, 5).padding(.horizontal, 9)
                        .background(Ink.chrome.opacity(0.94), in: Capsule())
                        .frame(maxWidth: 230, alignment: .leading).padding(8)
                }
            }
            .overlay(alignment: .topTrailing) {
                HStack {
                    ForEach(scene.data.buttons) { control in
                        Button(control.title) { runner.action(control.id) }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Ink.text).padding(.vertical, 5).padding(.horizontal, 9)
                            .background(Ink.chrome.opacity(0.94), in: Capsule())
                    }
                }.padding(8)
            }
    }
}
