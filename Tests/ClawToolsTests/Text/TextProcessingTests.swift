import Foundation
import Testing

@testable import ClawTools

@Suite
struct TextProcessingTests {
  @Test(.timeLimit(.minutes(1)))
  func extractorHandlesHostileUnclosedMarkupInLinearTime() {
    // given — the two inputs that made the old backtracking regexes O(n²): a run of never-closed
    // `<script>` opens, and a long run of carriage returns. These sizes are small for the linear
    // scanner but still pathological for the old regex implementation.
    let unclosedScript = String(repeating: "<script>", count: 2 * 1024) + "PAYLOAD"
    let carriageReturns = String(repeating: "\r", count: 16 * 1024) + "tail"

    // when — the linear scan returns effectively instantly; a quadratic regression blows the limit
    let fromScript = HTMLTextExtractor.extractText(fromHTML: unclosedScript)
    let fromReturns = HTMLTextExtractor.extractText(fromHTML: carriageReturns)

    // then — the unterminated raw element swallows to EOF; the whitespace run collapses away
    #expect(fromScript.contains("PAYLOAD") == false)
    #expect(fromReturns == "tail")
  }
}
