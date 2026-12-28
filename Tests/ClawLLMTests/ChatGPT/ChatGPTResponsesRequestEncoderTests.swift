import ClawCore
import Foundation
import Testing

@testable import ClawLLM

private typealias Support = ChatGPTProviderTestSupport

@Suite
struct ChatGPTResponsesRequestEncoderTests {
  /// The whole body for a request carrying tools and a completed tool round trip. The tools are
  /// supplied unsorted so the array proves it keeps request order while the cache key does not.
  @Test
  func requestWithToolsEncodesTheGoldenBody() throws {
    // given
    let request = ChatRequest(
      model: "gpt-5",
      messages: [
        ChatMessage(role: .system, content: "S"),
        ChatMessage(role: .user, content: "u"),
        ChatMessage(
          role: .assistant,
          content: "thinking out loud",
          toolCalls: [ToolCall(id: "call_1", name: "clock", argumentsJSON: "{}")]
        ),
        ChatMessage(role: .tool, content: "12:00", toolCallID: "call_1"),
        ChatMessage(role: .assistant, content: "It is noon."),
      ],
      maxOutputTokens: 4096,
      tools: [Support.webFetchTool, Support.clockTool]
    )

    // when
    let body = try encodeBody(request)

    // then
    #expect(
      body == """
        {"include":["reasoning.encrypted_content"],\
        "input":[\
        {"content":[{"text":"u","type":"input_text"}],"role":"user","type":"message"},\
        {"content":[{"text":"thinking out loud","type":"output_text"}],\
        "role":"assistant","status":"completed","type":"message"},\
        {"arguments":"{}","call_id":"call_1","name":"clock","type":"function_call"},\
        {"call_id":"call_1","output":"12:00","type":"function_call_output"},\
        {"content":[{"text":"It is noon.","type":"output_text"}],\
        "role":"assistant","status":"completed","type":"message"}],\
        "instructions":"S",\
        "model":"gpt-5",\
        "parallel_tool_calls":true,\
        "prompt_cache_key":"swift-claw:fd25691adfb5ff2a3c9ef65a",\
        "store":false,\
        "stream":true,\
        "tool_choice":"auto",\
        "tools":[\
        {"description":"Fetch a URL.","name":"web_fetch",\
        "parameters":{"properties":{"url":{"type":"string"}},"required":["url"],"type":"object"},\
        "strict":false,"type":"function"},\
        {"description":"Read the clock.","name":"clock",\
        "parameters":{"type":"object"},"strict":false,"type":"function"}]}
        """
    )
  }

  /// Replay state is the issuing adapter's alone. Rendering it into the prompt would hand opaque
  /// material to the model as text and put it somewhere the daemon promises it never goes.
  @Test
  func providerStateIsNeverEncodedAsText() throws {
    // given
    let marker = "REPLAY-MARKER-9f2c"
    let request = ChatRequest(
      model: "gpt-5",
      messages: [
        ChatMessage(role: .user, content: "hello"),
        ChatMessage(
          role: .assistant,
          content: "visible answer",
          providerState: ProviderExchangeState(
            issuer: "ISSUER-MARKER-9f2c",
            payload: Data(marker.utf8)
          )
        ),
      ],
      maxOutputTokens: 4096
    )

    // when
    let body = try encodeBody(request)

    // then
    #expect(body.contains(marker) == false)
    #expect(body.contains("ISSUER-MARKER") == false)
    #expect(body.contains(marker.data(using: .utf8)?.base64EncodedString() ?? "") == false)
    // The message itself was encoded, so the absences above are the state's and not the message's.
    #expect(body.contains("visible answer"))
  }
}

// MARK: - Fixtures

extension ChatGPTResponsesRequestEncoderTests {
  fileprivate var encoder: ChatGPTResponsesRequestEncoder {
    ChatGPTResponsesRequestEncoder()
  }

  fileprivate func encodeBody(_ request: ChatRequest) throws -> String {
    try #require(String(data: encoder.encode(request: request), encoding: .utf8))
  }
}
