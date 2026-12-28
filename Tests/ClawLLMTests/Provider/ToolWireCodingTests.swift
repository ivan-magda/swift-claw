import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawLLM

@Suite
struct ToolWireCodingTests {
  /// These tests only exercise encoding and parsing, so the transport is never reached; the empty
  /// script makes an accidental dispatch fail loudly rather than look like a pass.
  private func wireProvider() -> OpenAICompatibleProvider {
    makeProvider(
      config: makeConfig(
        baseURL: "http://localhost/v1",
        maxTokensField: .maxTokens,
        apiKey: "",
        model: "m",
        maxOutputTokens: 100,
        retryBudget: 1
      ),
      http: ScriptedHTTPExecutor([])
    )
  }

  private func encodeToDictionary(_ request: ChatRequest) throws -> [String: Any] {
    let data = try wireProvider().encode(request: request)
    let object = try JSONSerialization.jsonObject(with: data)
    return object as? [String: Any] ?? [:]
  }

  @Test
  func assistantProposalAndToolResultEncodeTheExchangeShape() throws {
    // given — an assistant anchor (empty content) and its tool result message
    let request = ChatRequest(
      model: "m",
      messages: [
        ChatMessage(role: .user, content: "read it"),
        ChatMessage(
          role: .assistant,
          content: "",
          toolCalls: [
            ToolCall(
              id: "call_1",
              name: "web_fetch",
              argumentsJSON: #"{"url":"https://e.example/"}"#
            ),
          ]
        ),
        ChatMessage(role: .tool, content: "page text", toolCallID: "call_1"),
      ],
      maxOutputTokens: 100
    )

    // when
    let payload = try encodeToDictionary(request)

    // then
    let messages = try #require(payload["messages"] as? [[String: Any]])
    let anchor = messages[1]
    #expect(anchor["role"] as? String == "assistant")
    #expect(anchor["content"] == nil)  // empty content + tool_calls → omitted
    let calls = try #require(anchor["tool_calls"] as? [[String: Any]])
    #expect(calls[0]["id"] as? String == "call_1")
    #expect(calls[0]["type"] as? String == "function")
    let function = try #require(calls[0]["function"] as? [String: Any])
    #expect(function["name"] as? String == "web_fetch")
    #expect(function["arguments"] as? String == #"{"url":"https://e.example/"}"#)
    let toolMessage = messages[2]
    #expect(toolMessage["role"] as? String == "tool")
    #expect(toolMessage["tool_call_id"] as? String == "call_1")
    #expect(toolMessage["content"] as? String == "page text")
  }
}
