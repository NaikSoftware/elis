import Testing
@testable import ElisCore

struct CanvasTextTests {
    @Test func shortTextShowsWhole() {
        #expect(CanvasText.preview("fix the build") == ("fix the build", false))
        let exact = String(repeating: "a", count: 160)
        #expect(CanvasText.preview(exact) == (exact, false))
        #expect(CanvasText.preview("") == ("", false))
    }

    @Test func longTextShowsItsFirstThreeLinesWithoutMarkdownMarkers() {
        #expect(CanvasText.preview("# Title\n\n- **one**\n- two\n- three\n- four") == ("Title\none\ntwo", true))
        #expect(CanvasText.preview("> quoted `code`\n```swift\n1. _step_\n```\nlast") == ("quoted code\nstep\nlast", true))
        let long = String(repeating: "b", count: 300)
        #expect(CanvasText.preview(long) == (String(repeating: "b", count: 240), true))
    }

    @Test func emphasisAndHeadingMarkersGoButIdentifiersAndIssueNumbersStay() {
        let text = "## Heading\nsnake_case and src/**/*.swift stay\n**bold** and _it_, done\n#123 is an issue"
        #expect(CanvasText.preview(text) == ("Heading\nsnake_case and src/**/*.swift stay\nbold and it, done", true))
        #expect(CanvasText.preview("#123 is an issue\n__init__ * 2") == ("#123 is an issue\ninit * 2", true))
    }

    @Test func emphasisGoesWhereItsNeighboursDiffer() {
        let text = "**Note:** text\n**Done.** and (**x**) and _it_, ok\nsnake_case src/**/*.swift a * 2"
        #expect(CanvasText.preview(text) == ("Note: text\nDone. and (x) and it, ok\nsnake_case src/**/*.swift a * 2", true))
    }

    @Test func aRuleLineIsNotText() {
        #expect(CanvasText.preview("***\n---\n*\n_ _\nfirst\nsecond") == ("first\nsecond", true))
    }

    @Test func aPreviewIsNeverEmptyAndNeverOverThreeLines() {
        let inputs = [
            "```\n```\n***",
            "\n\n\n```\n```",
            "*\n*\n*\n*\n*\n*",
            String(repeating: "x", count: 200_000),
            String(repeating: "👨‍👩‍👧‍👦", count: 500),
            String(repeating: "#\n", count: 100),
        ]
        for input in inputs {
            let preview = CanvasText.preview(input)
            #expect(preview.text.contains { !$0.isWhitespace })
            #expect(preview.text.split(separator: "\n", omittingEmptySubsequences: false).count <= 3)
            #expect(preview.text.count <= 3 * 240 + 2)
        }
        #expect(CanvasText.preview(String(repeating: "👨‍👩‍👧‍👦", count: 500)).text == String(repeating: "👨‍👩‍👧‍👦", count: 240))
        #expect(CanvasText.preview("   \n  ") == ("", false))
    }
}
