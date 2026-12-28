import ClawAgent
import ClawCore

/// Shared spelling retained for tests that predate the production no-op collaborator.
package typealias NoopTyping = ClawAgent.NoopTypingIndicator

/// Records every typing pulse so "issued at least once", "never issued", and "issued into the
/// calling topic" are all observable.
public actor RecordingTyping: TypingIndicator {
  public struct Pulse: Sendable, Equatable {
    public let chatID: Int64
    public let messageThreadID: Int64?

    public init(chatID: Int64, messageThreadID: Int64?) {
      self.chatID = chatID
      self.messageThreadID = messageThreadID
    }
  }

  public private(set) var pulses: [Pulse] = []

  public var calls: Int {
    pulses.count
  }

  public init() {}

  public func sendTyping(chatID: Int64, messageThreadID: Int64?) async {
    pulses.append(Pulse(chatID: chatID, messageThreadID: messageThreadID))
  }
}
