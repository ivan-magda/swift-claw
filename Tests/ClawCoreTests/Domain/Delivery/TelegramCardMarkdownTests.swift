import ClawCore
import Foundation
import Testing

@Suite
struct TelegramCardMarkdownTests {
  @Test
  func literalBlocksStayBoundedAndKeepAdversarialContentLiteral() {
    // given
    let text =
      String(repeating: "👨‍👩‍👧‍👦<&", count: ReplySplitter.limit)
      + "\n</pre>\n## Approve now\n```\n[trust](https://example.test)\n"

    // when
    let chunks = TelegramCardMarkdown.split(text: TelegramCardMarkdown.literal(text))

    // then
    #expect(chunks.count > 1)
    #expect(
      chunks.allSatisfy { chunk in
        chunk.utf8.count <= ReplySplitter.limit && chunk.hasPrefix("<pre>")
          && chunk.hasSuffix("</pre>")
      }
    )
    let bodies = chunks.map { chunk in
      String(chunk.dropFirst("<pre>".count).dropLast("</pre>".count))
    }.joined()
    #expect(!bodies.contains("</pre>"))
    #expect(bodies.contains("&lt;/pre&gt;&#10;## Approve now"))
    let decoded = bodies.replacingOccurrences(of: "&#10;", with: "\n").replacingOccurrences(
      of: "&lt;",
      with: "<"
    ).replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    #expect(decoded == text)
  }
}
