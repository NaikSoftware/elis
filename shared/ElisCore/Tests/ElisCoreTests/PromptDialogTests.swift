@testable import ElisCore
import Testing

typealias VectorDialog = Vectors.Dialog

extension Vectors.Dialog {
    init(_ d: PromptDialog) {
        self.init(top: d.top, header: d.header, body: d.body, boxed: d.boxed, question: d.question, footer: d.footer,
                  review: d.review, preview: d.preview, answers: d.answers, reviewQuestions: d.reviewQuestions,
                  options: d.options.map {
                      Vectors.Option(number: $0.number, label: $0.label, checked: $0.checked, cursor: $0.cursor,
                                     belowRule: $0.belowRule, row: $0.row, lastRow: $0.lastRow)
                  })
    }
}

struct PromptDialogTests {
    @Test func dialogMatchesThePhone() throws {
        let v = try ScreenVectors.load()
        for entry in v.grids {
            #expect(PromptDialog.read(try ScreenVectors.grid(entry)).map(VectorDialog.init) == entry.dialog, "\(entry.name)")
        }
    }

    @Test func ukrainianLabelsReadWhole() throws {
        let v = try ScreenVectors.load()
        let entry = try #require(v.grids.first { $0.name == "card-ask-single-uk-45" })
        let d = try #require(PromptDialog.read(try ScreenVectors.grid(entry)))
        #expect(d.options.compactMap { $0.number == nil ? nil : $0.label }.prefix(3)
            == ["Північ 🍎", "Harbour light on the long southern breakwater", "Острів"])
    }
}
