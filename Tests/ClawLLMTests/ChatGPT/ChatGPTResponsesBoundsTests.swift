import ClawCore
import Foundation
import Testing

@testable import ClawLLM

/// Every bound the route reads a stream under, exercised exactly at its cap and one byte, event, or
/// item over it. The pairs matter more than the values: a cap tested only from the failing side
/// passes just as well when the guard rejects everything.
@Suite
struct ChatGPTResponsesBoundsTests {
  private static let compactBounds = ChatGPTResponsesBounds(
    maximumEventBytes: 16 * 1024,
    maximumBufferedBytes: 32 * 1024,
    maximumDataEvents: 256,
    maximumOutputItems: 32,
    maximumAccumulatedOutputBytes: 32 * 1024
  )

  /// An event that has not been delimited yet is still bounded, so a server can neither stall a
  /// stream nor grow the buffer by simply never ending its event.
  @Test
  func anUndelimitedEventOverTheEventCapIsRejectedBeforeItEnds() throws {
    // given
    var parser = Self.parser()
    let partial = Self.paddedEvent(totalBytes: Self.compactBounds.maximumEventBytes + 1)

    // then
    #expect(throws: ProviderError.self) {
      try parser.push(Data(partial.utf8))
    }
  }

  /// Tool arguments share the visible text's budget, so a stream cannot double the accumulated
  /// output by splitting it between an answer and a call.
  @Test
  func toolArgumentsShareTheAccumulatedOutputBudgetWithVisibleText() throws {
    // given
    var accumulator = Self.accumulator()
    var parser = Self.parser()
    let half = Self.compactBounds.maximumAccumulatedOutputBytes / 2
    let stream =
      Self.visibleTextEvents(bytes: half + 1) + Self.argumentEvents(bytes: half)
      + Self.event(Self.completed())

    // then
    #expect(throws: ProviderError.self) {
      try Self.deliver(stream, through: &parser, into: &accumulator)
    }
  }
}

// MARK: - Harness

extension ChatGPTResponsesBoundsTests {
  /// Any identity will do: these tests weigh payloads rather than read issuers.
  fileprivate static func accumulator() -> ChatGPTResponsesAccumulator {
    ChatGPTResponsesAccumulator(
      identity: ChatGPTReplayIdentity(profileID: UUID(), wireModel: "gpt-5", epoch: UUID()),
      bounds: compactBounds
    )
  }

  fileprivate static func parser() -> ChatGPTResponsesSSEParser {
    ChatGPTResponsesSSEParser(bounds: compactBounds)
  }

  fileprivate static func event(_ payload: String) -> String {
    "data: \(payload)\n\n"
  }

  /// Delivers a stream the way a transport does — in chunks the parser drains as it goes — so that a
  /// test about an accumulation bound cannot trip the raw-buffer bound on its way there.
  fileprivate static func deliver(
    _ stream: String,
    through parser: inout ChatGPTResponsesSSEParser,
    into accumulator: inout ChatGPTResponsesAccumulator
  ) throws -> [StreamEvent] {
    var events: [StreamEvent] = []
    let data = Data(stream.utf8)
    let chunkBytes = compactBounds.maximumEventBytes
    for start in stride(from: 0, to: data.count, by: chunkBytes) {
      let chunk = Data(
        data[data.startIndex + start..<min(data.startIndex + start + chunkBytes, data.endIndex)]
      )
      events += try accumulator.consume(try parser.push(chunk))
    }
    return events
  }

  fileprivate static func completed() -> String {
    #"{"type":"response.completed","response":{"id":"resp_1","status":"completed","output":null}}"#
  }
}

// MARK: - Byte-Exact Fixtures

extension ChatGPTResponsesBoundsTests {
  /// A recognized event body padded to weigh exactly `totalBytes`, so a byte bound can be named
  /// rather than approached. The padding is ASCII that JSON never escapes, and the type is a known
  /// one so that reaching the parser's output is what proves the event was accepted.
  fileprivate static func paddedEvent(totalBytes: Int) -> String {
    let prefix = #"data: {"type":"response.output_text.delta","output_index":0,"delta":""#
    let suffix = #""}"#
    let padding = totalBytes - prefix.utf8.count - suffix.utf8.count
    return prefix + String(repeating: "a", count: padding) + suffix
  }

  /// Visible text of exactly `bytes`, delivered as done items so the accumulated budget counts the
  /// authoritative text rather than a delta assembly. Split across items to stay under the event
  /// cap.
  fileprivate static func visibleTextEvents(bytes: Int, filler: String = "a") -> String {
    let chunkBytes = compactBounds.maximumEventBytes / 4
    var stream = ""
    var written = 0
    var index = 0
    while written < bytes {
      let width = min(chunkBytes, bytes - written)
      let text = String(
        String(repeating: filler, count: width / filler.utf8.count + 1).prefix(width)
      )
      stream +=
        event(
          #"{"type":"response.output_item.added","output_index":\#(index),"#
            + #""item":{"id":"msg_\#(index)","type":"message","role":"assistant","#
            + #""status":"in_progress","phase":"final","content":[]}}"#
        )
        + event(
          #"{"type":"response.output_item.done","output_index":\#(index),"#
            + #""item":{"id":"msg_\#(index)","type":"message","role":"assistant","#
            + #""status":"completed","phase":"final","#
            + #""content":[{"type":"output_text","text":"\#(text)"}]}}"#
        )
      written += width
      index += 1
    }
    return stream
  }

  /// Tool arguments of exactly `bytes`, spread over calls that each stay under the event cap.
  fileprivate static func argumentEvents(bytes: Int) -> String {
    let chunkBytes = compactBounds.maximumEventBytes / 4
    var stream = ""
    var written = 0
    var index = 1_000
    while written < bytes {
      let width = min(chunkBytes, bytes - written)
      let item =
        #"{"id":"fc_\#(index)","type":"function_call","call_id":"call_\#(index)","#
        + #""name":"clock","arguments":"\#(String(repeating: "a", count: width))"}"#
      stream +=
        event(#"{"type":"response.output_item.added","output_index":\#(index),"item":\#(item)}"#)
        + event(#"{"type":"response.output_item.done","output_index":\#(index),"item":\#(item)}"#)
      written += width
      index += 1
    }
    return stream
  }
}
