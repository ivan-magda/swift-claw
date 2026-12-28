import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawLLM

@Suite
struct CompatibleProgressTests {
  @Test
  func splitCredentialsAreRedactedBeforePublication() async throws {
    // given
    let secret = "sk-line\nkey"
    let prefix = String(repeating: "x", count: 170) + " "
    let frames = try [
      frame(["delta": ["reasoning_details": [detail(prefix + "sk-line\n", id: "safe")]]]),
      frame(["delta": ["reasoning_details": [detail("key sk-line", id: "safe")]]]),
      frame(["delta": ["reasoning_details": [detail(" key ready", id: "safe")]]]),
      frame(["delta": ["content": "answer"]]),
      done,
    ]
    let executor = ScriptedHTTPExecutor([.stream(okHead, frames)])
    let credentials = ScriptedLLMCredentialSource(redactionValues: [secret])
    let provider = makeProvider(config: makeConfig(), http: executor, credentials: credentials)

    // when
    let (events, _, terminal) = await drain(provider.stream(request: request()))
    let progress = events.compactMap { event -> LLMProgressEvent? in
      guard case .progress(let value) = event else {
        return nil
      }
      return value
    }
    let displayed = rendered(progress)

    // then
    #expect(try completed(terminal).content == "answer")
    #expect(
      displayed == prefix + SecretRedactor.replacement + " "
        + SecretRedactor.replacement + " ready"
    )
  }
}

// MARK: - Fixtures

private extension CompatibleProgressTests {
  var okHead: HTTPStreamHead {
    HTTPStreamHead(statusCode: 200, headers: [:])
  }

  var done: Data {
    Data("data: [DONE]\n\n".utf8)
  }

  func request(enabled: Bool = true) -> ChatRequest {
    ChatRequest(
      model: "gpt-4o",
      messages: [ChatMessage(role: .user, content: "dates")],
      maxOutputTokens: 256,
      progressExplanationsEnabled: enabled
    )
  }

  func detail(_ summary: String, id: String, index: Int? = 0) -> [String: Any] {
    var fields: [String: Any] = ["type": "reasoning.summary", "summary": summary, "id": id]
    if let index {
      fields["index"] = index
    }
    return fields
  }

  func frame(_ choice: [String: Any], usage: [String: Int] = [:]) throws -> Data {
    var fields: [String: Any] = ["choices": [choice]]
    if !usage.isEmpty {
      fields["usage"] = usage
    }
    let json = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    let text = try #require(String(bytes: json, encoding: .utf8))
    return Data(("data: " + text + "\n\n").utf8)
  }

  func completed(_ termination: LLMStreamTermination) throws -> ChatResponse {
    guard case .completed(let response) = termination else {
      throw CompatibleProgressFailure.expectedCompletion
    }
    return response
  }

  func rendered(_ events: [LLMProgressEvent]) -> String {
    var text = ""
    for event in events {
      switch event.text {
      case .append(let fragment):
        text += fragment
      case .replace(let replacement):
        text = replacement
      case .complete:
        break
      }
    }
    return text
  }
}

private enum CompatibleProgressFailure: Error {
  case expectedCompletion
}
