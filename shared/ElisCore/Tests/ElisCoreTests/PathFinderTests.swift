import Testing
@testable import ElisCore

struct PathFinderTests {
    @Test func findsAbsoluteAndHomePathsWithKnownExtensions() {
        #expect(PathFinder.paths(in: "see /w/a.swift and ~/notes.md, then /w/bin/tool") == ["/w/a.swift", "~/notes.md"])
    }
    @Test func stripsLineSuffixAndTrailingPunctuation() {
        #expect(PathFinder.paths(in: "at /w/a.swift:12:4. Also (/w/b.png).") == ["/w/a.swift", "/w/b.png"])
    }
    @Test func ignoresURLsAndOtherUsersHomes() {
        #expect(PathFinder.paths(in: "https://x.org/a.png file:///w/c.txt ~bob/d.txt") == [])
    }
    @Test func findsPathsInsideQuotesAndJSONValues() {
        #expect(PathFinder.paths(in: #"{"file_path":"/w/a.json"} `~/b.txt` '/w/c.log'"#) == ["/w/a.json", "~/b.txt", "/w/c.log"])
    }
    @Test func dedupesInFirstAppearanceOrder() {
        #expect(PathFinder.paths(in: "/w/b.md /w/a.md /w/b.md") == ["/w/b.md", "/w/a.md"])
    }
    @Test func extensionMatchIsCaseInsensitive() { #expect(PathFinder.paths(in: "/w/Shot.PNG") == ["/w/Shot.PNG"]) }
    @Test func nonASCIINamesAndSpacesStopAtWhitespace() {
        #expect(PathFinder.paths(in: "/w/звіт.md /w/my file.txt") == ["/w/звіт.md"])
    }
    @Test func equalsColonAndCommaStartAPath() {
        #expect(PathFinder.paths(in: "f=/w/a.md x:/w/b.md y,/w/c.md") == ["/w/a.md", "/w/b.md", "/w/c.md"])
    }
    @Test func midWordSlashDoesNotStartAPath() { #expect(PathFinder.paths(in: "x/w/a.md") == []) }
    @Test func semicolonIsDroppedFromTheEnd() { #expect(PathFinder.paths(in: "/w/a.md; /w/b.md:") == ["/w/a.md", "/w/b.md"]) }
    @Test func doubleSlashDoesNotStartAPath() { #expect(PathFinder.paths(in: "//w/a.md") == []) }
    @Test func colonOrSemicolonBeforeAPathEndsThePrevious() {
        #expect(PathFinder.paths(in: "PATH=/a/b:/w/c.md") == ["/w/c.md"])
        #expect(PathFinder.paths(in: "/w/a.md:/w/bin") == ["/w/a.md"])
        #expect(PathFinder.paths(in: "/w/a.md;/w/b.md") == ["/w/a.md", "/w/b.md"])
    }
    @Test func asterisksAreBoundaries() { #expect(PathFinder.paths(in: "**/w/a.md**") == ["/w/a.md"]) }
    @Test func degenerateInputs() {
        for text in ["", "/", "~", "~/", "/w/a.md:abc"] { #expect(PathFinder.paths(in: text) == []) }
        #expect(PathFinder.paths(in: "/w/a.swift:12") == ["/w/a.swift"])
    }
    @Test func longRunsAreRejectedAndScanStaysLinear() {
        #expect(PathFinder.paths(in: String(repeating: ":/x", count: 350_000) + " /w/a.md") == ["/w/a.md"])
        #expect(PathFinder.paths(in: "/" + String(repeating: "a", count: 5000) + ".md /w/b.md") == ["/w/b.md"])
    }
}
