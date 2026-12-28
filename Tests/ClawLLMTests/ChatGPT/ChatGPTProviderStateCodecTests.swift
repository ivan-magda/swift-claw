import ClawCore
import Foundation
import Testing

@testable import ClawLLM

/// The replay codec's two halves, asserted against the specified encoding rather than against
/// itself: the issuer goldens below were derived with `shasum -a 256` outside this process, so the
/// two agreeing means the identity is the one the design pins rather than merely self-consistent.
@Suite
struct ChatGPTProviderStateCodecTests {
  /// Re-login mints a new profile ID, which is the only thing the hash is derived from — so every
  /// state the old profile minted reads as another origin's and is left behind.
  @Test
  func reloginMakesPriorStateForeign() throws {
    // given
    let history = [
      ChatMessage(
        role: .assistant,
        content: "hi",
        providerState: try Self.state(reasoning: "ENC", identity: Self.identity(epoch: Self.epoch))
      ),
    ]
    let mintedEpoch = Self.fixedUUID("99999999-9999-4999-8999-999999999999")

    // when
    let selection = Self.codec(newEpoch: mintedEpoch).decodeCompatibleHistory(
      messages: history,
      profileID: Self.reloginProfileID,
      wireModel: Self.wireModel
    )

    // then
    #expect(selection.turns.isEmpty)
    #expect(selection.drops.foreign == 1)
    #expect(selection.identity.epoch == mintedEpoch)
    #expect(selection.identity.credentialProfileHash == "e79acd97ac88086665d85a762f43d533")
  }

  /// A model switch changes what the encrypted reasoning was produced by, so state minted under the
  /// other model is not replayable even for the same owner.
  @Test
  func wrongModelIsForeign() throws {
    // given
    let history = [
      ChatMessage(
        role: .assistant,
        content: "hi",
        providerState: try Self.state(reasoning: "ENC", identity: Self.identity(epoch: Self.epoch))
      ),
    ]

    // when
    let selection = Self.codec().decodeCompatibleHistory(
      messages: history,
      profileID: Self.profileID,
      wireModel: "gpt-5-codex"
    )

    // then
    #expect(selection.turns.isEmpty)
    #expect(selection.drops.foreign == 1)
  }

  /// The epoch is derived from the newest compatible state, and only that epoch replays. An older
  /// epoch in the same history is the poisoned material a recovery walked away from; replaying it
  /// would undo the recovery.
  @Test
  func onlyTheNewestCompatibleEpochIsReplayed() throws {
    // given
    let history = [
      ChatMessage(
        role: .assistant,
        content: "old",
        providerState: try Self.state(reasoning: "OLD", identity: Self.identity(epoch: Self.epoch))
      ),
      ChatMessage(role: .user, content: "again"),
      ChatMessage(
        role: .assistant,
        content: "new",
        providerState: try Self.state(
          reasoning: "NEW",
          identity: Self.identity(epoch: Self.otherEpoch)
        )
      ),
    ]

    // when
    let selection = Self.codec().decodeCompatibleHistory(
      messages: history,
      profileID: Self.profileID,
      wireModel: Self.wireModel
    )

    // then
    #expect(selection.identity.epoch == Self.otherEpoch)
    #expect(selection.turns.keys.sorted() == [2])
    #expect(selection.turns[2]?.reasoning.first?.encryptedContent == "NEW")
    #expect(selection.drops.staleEpoch == 1)
  }

  // MARK: - Normalization

  /// The durable payload, byte for byte. It is two arrays under sorted keys and nothing else — no
  /// item IDs, because `store: false` leaves the backend unable to resolve them on the replay this
  /// payload exists to feed.
  @Test
  func encodedPayloadMatchesTheGoldenVector() throws {
    // given
    let items = ChatGPTReplayItems(
      reasoning: [ChatGPTReasoningItem(encryptedContent: "ENC", summary: ["thought"])],
      assistantMessages: [
        ChatGPTAssistantMessageItem(
          role: "assistant",
          status: "completed",
          phase: "final",
          outputText: ["hi"]
        ),
      ]
    )

    // when
    let state = try Self.codec().encodeResponseState(
      items: items,
      identity: Self.identity(epoch: Self.epoch)
    )

    // then
    #expect(state.issuer == Self.goldenIssuer)
    #expect(
      try Self.rendered(state) == """
        {"assistant_messages":[{"content":[{"text":"hi","type":"output_text"}],"phase":"final",\
        "role":"assistant","status":"completed","type":"message"}],"reasoning":\
        [{"encrypted_content":"ENC","summary":["thought"],"type":"reasoning"}]}
        """
    )
  }

  /// The rule the whole normalization exists to protect: state substitutes for the assistant text a
  /// turn would otherwise synthesize, and the calls travel beside it untouched. A codec that let
  /// state stand for the whole turn would silently drop the tool proposal.
  @Test
  func stateReplacesSynthesizedTextButNeverFunctionCalls() throws {
    // given
    let calls = [
      ToolCall(id: "call_1", name: "web_fetch", argumentsJSON: #"{"url":"https://example.com"}"#),
      ToolCall(id: "call_2", name: "clock", argumentsJSON: "{}"),
    ]
    let items = ChatGPTReplayItems(
      reasoning: [ChatGPTReasoningItem(encryptedContent: "ENC")],
      assistantMessages: [ChatGPTAssistantMessageItem(outputText: ["let me look"])]
    )
    let history = [
      ChatMessage(
        role: .assistant,
        content: "let me look",
        toolCalls: calls,
        providerState: try Self.codec().encodeResponseState(
          items: items,
          identity: Self.identity(epoch: Self.epoch)
        )
      ),
    ]

    // when
    let selection = Self.codec().decodeCompatibleHistory(
      messages: history,
      profileID: Self.profileID,
      wireModel: Self.wireModel
    )

    // then
    let turn = try #require(selection.turns[0])
    #expect(turn.assistantMessages.map(\.outputText) == [["let me look"]])
    #expect(turn.reasoning.map(\.encryptedContent) == ["ENC"])
    #expect(turn.toolCalls == calls)
  }
}

// MARK: - Fixtures

extension ChatGPTProviderStateCodecTests {
  /// A fixture literal, read once. A failure here is a typo in the constant below rather than a
  /// condition any test is meant to observe, so it stops the run where the typo is instead of
  /// travelling through every signature as an optional nothing ever expects to be empty.
  fileprivate static func fixedUUID(_ text: String) -> UUID {
    guard let uuid = UUID(uuidString: text) else {
      preconditionFailure("fixture is not a UUID: \(text)")
    }
    return uuid
  }

  /// The payload as text. The failable initializer is the honest one: everything asserted here was
  /// written by the encoder as UTF-8 JSON, so bytes that will not convert are a real failure rather
  /// than something to paper over with replacement characters.
  fileprivate static func rendered(_ state: ProviderExchangeState) throws -> String {
    try #require(String(bytes: state.payload, encoding: .utf8))
  }

  fileprivate static let profileID = fixedUUID("00000000-0000-4000-8000-000000000001")
  fileprivate static let reloginProfileID = fixedUUID("00000000-0000-4000-8000-000000000002")
  fileprivate static let wireModel = "gpt-5"
  fileprivate static let epoch = fixedUUID("11111111-1111-4111-8111-111111111111")
  fileprivate static let otherEpoch = fixedUUID("22222222-2222-4222-8222-222222222222")

  /// Derived outside this process with `shasum -a 256` over the lowercase profile UUID and the wire
  /// model, first sixteen bytes apiece.
  fileprivate static let goldenIssuer =
    "openai-chatgpt-responses-v1:11e594f481958c10e3015d0bf0447a22:"
    + "b0a9d642d12f553129c39513f7ce2605:11111111-1111-4111-8111-111111111111"

  fileprivate static func identity(epoch: UUID) -> ChatGPTReplayIdentity {
    ChatGPTReplayIdentity(profileID: profileID, wireModel: wireModel, epoch: epoch)
  }

  fileprivate static func codec(
    newEpoch: UUID = fixedUUID("00000000-0000-4000-8000-00000000ffff")
  ) -> ChatGPTProviderStateCodec {
    ChatGPTProviderStateCodec {
      newEpoch
    }
  }

  fileprivate static func state(
    reasoning: String,
    identity: ChatGPTReplayIdentity
  ) throws -> ProviderExchangeState {
    try codec().encodeResponseState(
      items: ChatGPTReplayItems(
        reasoning: [ChatGPTReasoningItem(encryptedContent: reasoning)],
        assistantMessages: [ChatGPTAssistantMessageItem(outputText: ["hi"])]
      ),
      identity: identity
    )
  }
}
