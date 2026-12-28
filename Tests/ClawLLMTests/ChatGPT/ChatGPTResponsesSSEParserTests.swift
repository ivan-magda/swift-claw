import ClawCore
import Foundation
import Testing

@testable import ClawLLM

private typealias Support = ChatGPTProviderTestSupport

@Suite
struct ChatGPTResponsesSSEParserTests {
  // MARK: - Reconstruction

  /// The whole reply for the recorded basic stream, whose terminal carries `"output":null`. Every
  /// field is a literal: an expectation re-derived from the accumulator would move with it and pin
  /// nothing. If reconstruction ever read the terminal's own `output`, `content` would be empty.
  @Test
  func nullOutputTerminalStillReconstructsTheWholeReplyFromItemEvents() throws {
    // given
    let stream = try Self.fixture("basic-response")

    // when
    let run = try Self.consume(stream)

    // then
    #expect(run.deltas == ["Hello", ", wor"])
    #expect(run.response.content == "Hello, world!")
    #expect(run.response.finishReason == "stop")
    #expect(run.response.usage == ChatUsage(promptTokens: 11, completionTokens: 5, totalTokens: 16))
    #expect(run.response.toolCalls.isEmpty)
  }

  /// A byte-at-a-time delivery cuts multi-byte scalars, field lines, and event delimiters apart. The
  /// reply is identical to the whole-chunk delivery, which is what proves the framing buffers rather
  /// than decoding what it happens to hold.
  @Test
  func splitUTF8ScalarsAndFragmentedFieldLinesReconstructIdentically() throws {
    // given
    let stream = Self.messageStream(text: "héllo → 🌍 done")

    // when
    let whole = try Self.consume(stream)
    let dribbled = try Self.consume(stream, chunkSize: 1)

    // then
    #expect(dribbled.response.content == "héllo → 🌍 done")
    #expect(dribbled.response.content == whole.response.content)
    #expect(dribbled.deltas == whole.deltas)
  }

  // MARK: - Tool Calls

  /// `response.done` is the observed alias for a successful terminal, and the arguments `.done`
  /// event reconciles a delta assembly that only ever reached `{"zone":"UT`.
  @Test
  func toolStreamReconcilesArgumentsAndFinishesWithToolCalls() throws {
    // given
    let stream = try Self.fixture("tool-response")

    // when
    let run = try Self.consume(stream)

    // then
    #expect(run.deltas.isEmpty)
    #expect(run.response.content.isEmpty)
    #expect(
      run.response.toolCalls == [
        ToolCall(id: "call_abc", name: "clock", argumentsJSON: #"{"zone":"UTC"}"#),
      ]
    )
    #expect(run.response.finishReason == "tool_calls")
    #expect(run.response.usage == ChatUsage(promptTokens: 20, completionTokens: 9, totalTokens: 29))
  }

  // MARK: - Message Phases

  /// Commentary and analysis are the model's working notes. They never reach a delta or the final
  /// answer; the paired positive is the `final_answer` item in the same stream, which does both.
  @Test
  func commentaryAndAnalysisNeverReachADeltaOrTheFinalAnswer() throws {
    // given
    let stream = try Self.fixture("reasoning-response")

    // when
    let run = try Self.consume(stream)

    // then
    #expect(run.deltas == ["The answer."])
    #expect(run.response.content == "The answer.")
    #expect(run.response.content.contains("weighing the options") == false)
    #expect(run.response.content.contains("scratch work") == false)
  }

  /// Every other terminal state the route can name is a failure rather than a short answer.
  @Test(arguments: [
    #"{"type":"response.incomplete","response":{"id":"r","status":"incomplete","#
      + #""incomplete_details":{"reason":"content_filter"}}}"#,
    #"{"type":"response.incomplete","response":{"id":"r","status":"incomplete"}}"#,
    #"{"type":"response.failed","response":{"id":"r","status":"failed","#
      + #""error":{"code":"server_error","message":"boom"}}}"#,
    #"{"type":"response.completed","response":{"id":"r","status":"cancelled"}}"#,
    #"{"type":"error","error":{"code":"rate_limit","message":"slow down"}}"#,
  ])
  func nonSuccessfulTerminalsBecomeProviderFailures(terminal: String) throws {
    // given
    let stream =
      Self.addedMessageEvent(index: 0, phase: "final")
      + Self.event(Self.textDelta(index: 0, text: "some text")) + Self.event(terminal)

    // then
    #expect(throws: ProviderError.self) {
      try Self.consume(stream)
    }
  }

  // MARK: - Malformed Items

  /// A call whose identity changes between events cannot be paired with its result, and inventing a
  /// winner would attach the output to someone else's call.
  @Test
  func aCallIDThatChangesBetweenEventsIsRejected() throws {
    // given
    let stream =
      Self.event(
        #"{"type":"response.output_item.added","output_index":0,"#
          + #""item":{"id":"fc_1","type":"function_call","call_id":"call_a","name":"clock"}}"#
      )
      + Self.event(
        #"{"type":"response.output_item.done","output_index":0,"#
          + #""item":{"id":"fc_1","type":"function_call","call_id":"call_b","#
          + #""name":"clock","arguments":"{}"}}"#
      ) + Self.event(Self.completed())

    // then
    #expect(throws: ProviderError.self) {
      try Self.consume(stream)
    }
  }

  /// Two items claiming one call ID would give the dispatcher two calls it cannot tell apart, and a
  /// tool result names only the ID.
  @Test
  func twoOutputItemsSharingOneCallIDAreRejected() throws {
    // given
    let stream =
      Self.functionCallEvents(index: 0, callID: "call_same", name: "clock")
      + Self.functionCallEvents(index: 1, callID: "call_same", name: "clock")
      + Self.event(Self.completed())

    // then
    #expect(throws: ProviderError.self) {
      try Self.consume(stream)
    }
  }

  // MARK: - Sanitized Diagnostics

  /// A failure after visible data still has to be reportable. The remote message reaches the owner
  /// stripped of the escape sequences that would repaint their terminal, with its whitespace
  /// collapsed, and the tokens already generated are accounted for.
  @Test
  func aFailureAfterVisibleDataIsReportedSanitizedWithObservedTokens() throws {
    // given
    var parser = ChatGPTResponsesSSEParser()
    var accumulator = Self.accumulator()
    let stream = try Self.fixture("error-response")

    // when
    var thrown: (any Error)?
    do {
      _ = try accumulator.consume(try parser.push(Data(stream.utf8)))
    } catch {
      thrown = error
    }
    let failure = try #require(thrown as? ProviderError)

    // then
    let message = try #require(Support.message(of: failure))
    #expect(message.contains("upstream exploded retry later"))
    #expect(message.contains("\u{1B}") == false)
    #expect(message.contains("[31m") == false)
    // "Partial visible text" — 20 graphemes through the existing estimator.
    #expect(accumulator.observedCompletionTokens == 7)
  }

  /// The redaction set the provider carries reaches the parser's diagnostics, so a route that echoed
  /// a bearer back cannot launder it through an error message.
  @Test
  func aRemoteDiagnosticIsRedactedWithTheSuppliedSecrets() throws {
    // given
    var accumulator = Self.accumulator(redacting: ["sk-live-secret"])
    var parser = ChatGPTResponsesSSEParser()
    let stream = Self.event(
      #"{"type":"error","error":{"code":"bad","message":"token sk-live-secret rejected"}}"#
    )

    // when
    var thrown: (any Error)?
    do {
      _ = try accumulator.consume(try parser.push(Data(stream.utf8)))
    } catch {
      thrown = error
    }
    let failure = try #require(thrown as? ProviderError)

    // then
    let message = try #require(Support.message(of: failure))
    #expect(message.contains("sk-live-secret") == false)
    #expect(message.contains(SecretRedactor.replacement))
  }
}

// MARK: - Stream Assembly

extension ChatGPTResponsesSSEParserTests {
  fileprivate struct StreamRun {
    let deltas: [String]
    let response: ChatResponse
  }

  /// Any identity will do: nothing here asserts on the issuer, only on the material stamped with it.
  /// Generating one rather than pinning a literal is what says so.
  fileprivate static func accumulator(
    redacting secrets: [String] = []
  ) -> ChatGPTResponsesAccumulator {
    ChatGPTResponsesAccumulator(
      identity: ChatGPTReplayIdentity(profileID: UUID(), wireModel: "gpt-5", epoch: UUID()),
      redactionValues: secrets
    )
  }

  /// Drives the parser and the accumulator the way the provider will: every chunk the transport
  /// hands over is pushed, framed, and consumed in one batch.
  fileprivate static func consume(_ stream: String, chunkSize: Int? = nil) throws -> StreamRun {
    var parser = ChatGPTResponsesSSEParser()
    var accumulator = accumulator()
    var deltas: [String] = []
    var response: ChatResponse?

    for chunk in chunks(of: Data(stream.utf8), size: chunkSize) {
      for event in try accumulator.consume(try parser.push(chunk)) {
        switch event {
        case .delta(let text):
          deltas.append(text)
        case .progress:
          continue
        case .finished(let finished):
          response = finished
        }
      }
    }

    guard let response else {
      _ = try accumulator.finish()
      throw ProviderError.terminal(status: nil, message: "the stream produced no terminal")
    }
    return StreamRun(deltas: deltas, response: response)
  }

  fileprivate static func chunks(of data: Data, size: Int?) -> [Data] {
    guard let size, size > 0 else {
      return [data]
    }
    return stride(from: 0, to: data.count, by: size).map { start in
      Data(data[data.startIndex + start..<min(data.startIndex + start + size, data.endIndex)])
    }
  }

  fileprivate static func fixture(_ name: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
      "Fixtures"
    ).appendingPathComponent("\(name).sse")
    return try String(contentsOf: url, encoding: .utf8)
  }
}

// MARK: - Event Fixtures

extension ChatGPTResponsesSSEParserTests {
  fileprivate static func event(_ payload: String, separator: String = "\n") -> String {
    "data: \(payload)\(separator)\(separator)"
  }

  fileprivate static func addedMessage(index: Int, phase: String) -> String {
    #"{"type":"response.output_item.added","output_index":\#(index),"#
      + #""item":{"id":"msg_\#(index)","type":"message","role":"assistant","#
      + #""status":"in_progress","phase":"\#(phase)","content":[]}}"#
  }

  fileprivate static func addedMessageEvent(index: Int, phase: String) -> String {
    event(addedMessage(index: index, phase: phase))
  }

  fileprivate static func doneMessage(index: Int, phase: String, text: String) -> String {
    #"{"type":"response.output_item.done","output_index":\#(index),"#
      + #""item":{"id":"msg_\#(index)","type":"message","role":"assistant","#
      + #""status":"completed","phase":"\#(phase)","#
      + #""content":[{"type":"output_text","text":"\#(text)"}]}}"#
  }

  fileprivate static func textDelta(index: Int, text: String) -> String {
    #"{"type":"response.output_text.delta","output_index":\#(index),"#
      + #""item_id":"msg_\#(index)","delta":"\#(text)"}"#
  }

  fileprivate static func completed(id: String = "resp_1") -> String {
    #"{"type":"response.completed","response":{"id":"\#(id)","status":"completed","output":null}}"#
  }

  fileprivate static func functionCallEvents(index: Int, callID: String, name: String) -> String {
    let item =
      #"{"id":"fc_\#(index)","type":"function_call","call_id":"\#(callID)","#
      + #""name":"\#(name)","arguments":"{}"}"#
    return event(#"{"type":"response.output_item.added","output_index":\#(index),"item":\#(item)}"#)
      + event(#"{"type":"response.output_item.done","output_index":\#(index),"item":\#(item)}"#)
  }

  /// One visible message whose text is delivered as a single delta and restated by its done item —
  /// the shape most framing tests only need as a carrier.
  fileprivate static func messageStream(text: String) -> String {
    addedMessageEvent(index: 0, phase: "final") + event(textDelta(index: 0, text: text))
      + event(doneMessage(index: 0, phase: "final", text: text)) + event(completed())
  }
}
