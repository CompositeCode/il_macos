import Testing
@testable import ILDesign

struct MarkdownBlocksTests {
    @Test func parsesEveryBlockKind() {
        let markdown = """
        # Title
        Some **bold** text
        that wraps.

        - item
        1. first
        - [x] done
        - [ ] todo
        > quoted
        ---
        [Ada's list](https://interlinedlist.com/lists/l_1 "il-embed")
        ```
        let x = 1
        ```
        """
        let blocks = MarkdownDocumentView.blocks(markdown)
        #expect(blocks == [
            .heading(1, "Title"), .paragraph("Some **bold** text that wraps."), .bullet("item"), .numbered(1, "first"),
            .task(true, "done"), .task(false, "todo"), .quote("quoted"), .rule,
            .embed(label: "Ada's list", url: "https://interlinedlist.com/lists/l_1"), .code("let x = 1"),
        ])
    }
}
