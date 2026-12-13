import AppKit

let requested = CommandLine.arguments.dropFirst().compactMap { CGWindowID($0) }
guard requested.count == 2 else { fatalError("Expected YAM and source window numbers") }
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
let matching = list.filter { requested.contains($0[kCGWindowNumber as String] as? CGWindowID ?? 0) }
for item in matching {
    print(item[kCGWindowNumber as String] as! CGWindowID, item[kCGWindowBounds as String] as! [String: CGFloat])
}
if matching.first?[kCGWindowNumber as String] as? CGWindowID != requested.first { exit(1) }
