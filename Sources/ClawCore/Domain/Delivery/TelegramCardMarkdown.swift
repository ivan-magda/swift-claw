import Foundation

/// Authored Telegram Rich Markdown cards. Keep encoded fields and literal blocks complete
/// when a card is too large for one message.
public enum TelegramCardMarkdown {
  private static let paragraphBreak = "\n\n"

  public static func paragraphs(_ blocks: [String]) -> String {
    blocks.joined(separator: paragraphBreak)
  }

  public static func field(label: String, value: String) -> String {
    htmlBlocks(value, opening: "<p><b>\(label):</b> ", closing: "</p>", preformatted: false)
  }

  public static func literal(_ value: String) -> String {
    htmlBlocks(value, opening: "<pre>", closing: "</pre>", preformatted: true)
  }

  /// Markdown indentation keeps a tool preview literal without obscuring it on a plain retry.
  public static func indentedPreview(_ value: String) -> String {
    let indent = "    "
    let blocks = boundedBlocks(value, opening: indent) { character in
      character.isNewline
        ? String(character) + indent
        : String(character)
    }
    return paragraphs(blocks)
  }

  public static func split(text: String) -> [String] {
    var chunks: [String] = []
    var current = ""

    for block in text.components(separatedBy: paragraphBreak) where !block.isEmpty {
      let parts =
        block.utf8.count <= ReplySplitter.limit
        ? [block]
        : boundedBlocks(block)

      for part in parts {
        let joined =
          current.isEmpty ? part : paragraphs([current, part])

        if joined.utf8.count > ReplySplitter.limit {
          chunks.append(current)
          current = part
        } else {
          current = joined
        }
      }
    }

    if !current.isEmpty {
      chunks.append(current)
    }

    return chunks
  }
}

// MARK: - Block Encoding

private extension TelegramCardMarkdown {
  static func htmlBlocks(
    _ value: String,
    opening: String,
    closing: String,
    preformatted: Bool
  ) -> String {
    let blocks = boundedBlocks(
      value,
      opening: opening,
      closing: closing
    ) { character in
      switch character {
      case "\n":
        preformatted ? "&#10;" : "<br>"
      case "\r":
        preformatted ? "&#13;" : "<br>"
      case "\r\n":
        preformatted ? "&#13;&#10;" : "<br>"
      default:
        String(character)
          .replacingOccurrences(of: "&", with: "&amp;")
          .replacingOccurrences(of: "<", with: "&lt;")
          .replacingOccurrences(of: ">", with: "&gt;")
      }
    }
    return paragraphs(blocks)
  }

  static func boundedBlocks(
    _ value: String,
    opening: String = "",
    closing: String = "",
    encode: (Character) -> String = {
      String($0)
    }
  ) -> [String] {
    let bodyByteLimit = ReplySplitter.limit - opening.utf8.count - closing.utf8.count
    var blocks: [String] = []
    var body = ""
    var bodyBytes = 0

    func append(_ encoded: String) {
      let encodedBytes = encoded.utf8.count

      if bodyBytes + encodedBytes > bodyByteLimit {
        blocks.append(opening + body + closing)
        body = ""
        bodyBytes = 0
      }

      body += encoded
      bodyBytes += encodedBytes
    }

    for character in value {
      let encoded = encode(character)

      if encoded.utf8.count <= bodyByteLimit {
        append(encoded)
      } else {
        for scalar in character.unicodeScalars {
          append(encode(Character(scalar)))
        }
      }
    }

    blocks.append(opening + body + closing)

    return blocks
  }
}
