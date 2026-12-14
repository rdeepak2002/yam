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
        print("Patch line numbering and counts passed")
    }
}
