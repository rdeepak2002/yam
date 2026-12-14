import Foundation

@main
enum PatchTests {
    static func main() {
        let patch = Patch("--- a/p\n+++ b/p\n@@ -11 +13,2 @@ fn a()\n-foo\r\n+bar\r\n+++actual\n@@ -90,2 +5 @@\n same\n-bye\n\\ No newline at end of file\n", hash: "test")
        precondition(patch.additions == 2 && patch.deletions == 2)
        precondition(patch.lines[3].old == 11 && patch.lines[3].new == nil)
        precondition(patch.lines[4].old == nil && patch.lines[4].new == 13)
        precondition(patch.lines[5].new == 14 && patch.lines[5].text == "+++actual")
        precondition(patch.lines[7].old == 90 && patch.lines[7].new == 5)
        precondition(patch.lines.last?.kind == .header)
        precondition(patch.unified.first?.left == 2 && patch.split.count == 7)
        precondition(patch.split[1].left == 3 && patch.split[1].right == 4)
        precondition(patch.split[2].left == nil && patch.split[2].right == 5)
        precondition(patch.split[5].left == 8 && patch.split[5].right == nil)
        let raw = "@@ -1 +1 @@\n-🎛️ level: 12%\r\n+🎛️ level: 8%\r\n"
        let update = Patch(raw, hash: "h")
        precondition(update.raw == raw && update.split.count == 2)
        let spans = update.lines.compactMap { line in
            line.emphasis.map { (line.text as NSString).substring(with: $0) }
        }
        precondition(spans == ["12", "8"])
        let binary = Patch("Binary files differ\n", hash: "bin")
        precondition(binary.unified.count == 1 && binary.split.count == 1)
        print("Unified and split numbering, missing lines, original text and Unicode emphasis passed")
    }
}
