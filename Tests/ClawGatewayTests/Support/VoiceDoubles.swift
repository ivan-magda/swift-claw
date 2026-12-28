import ClawCore
import ClawTestSupport
import Foundation

actor StubVoiceTranscriber: VoiceTranscribing {
  private let transcript: String
  private var parkFirst: AsyncGate?

  init(transcript: String = "spoken words", parkFirst: AsyncGate? = nil) {
    self.transcript = transcript
    self.parkFirst = parkFirst
  }

  func transcribe(audioFileAt url: URL) async throws(VoiceTranscriptionError) -> String {
    if let gate = parkFirst {
      parkFirst = nil
      gate.open()
      await suspendUntilCancelled()
      throw VoiceTranscriptionError.cancelled
    }
    return transcript
  }
}
