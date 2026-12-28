import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawGateway

@Suite
struct VoiceMessageServiceTests {
  private let attachment = VoiceAttachment(
    fileID: "F1",
    durationSeconds: 8,
    mimeType: "audio/ogg",
    fileSizeBytes: 4
  )

  private func makeService(
    fetcher: any MediaFetching = StubMediaFetcher(),
    transcriber: any VoiceTranscribing,
    stagingDirectory: URL,
    secretValues: [String] = [],
    maxDownloadBytes: Int = 16 * 1024 * 1024,
    maxTranscriptCharacters: Int = 20_000,
    transcriptionDeadline: Duration = .seconds(120)
  ) -> VoiceMessageService {
    VoiceMessageService(
      fetcher: fetcher,
      transcriber: transcriber,
      stagingDirectory: stagingDirectory,
      redactor: SecretRedactor(secretValues: secretValues),
      maxDownloadBytes: maxDownloadBytes,
      maxTranscriptCharacters: maxTranscriptCharacters,
      transcriptionDeadline: transcriptionDeadline,
      logger: TestLog.silent
    )
  }

  @Test
  func redactsSecretsFromTheTranscript() async throws {
    // given — a transcript that happens to speak a configured secret aloud
    let staging = try makeTemporaryRoot(prefix: "voice-service-tests")
    defer { try? FileManager.default.removeItem(at: staging) }
    let service = makeService(
      transcriber: StubVoiceTranscriber(transcript: "the token is hunter2 okay"),
      stagingDirectory: staging,
      secretValues: ["hunter2"]
    )

    // when
    let result = await service.transcribe(attachment)

    // then
    #expect(try result.get() == "the token is \(SecretRedactor.replacement) okay")
  }

  @Test
  func wedgedTranscriptionHitsTheDeadlineInsteadOfStallingForever() async throws {
    // given — an engine that never returns until cancelled
    let staging = try makeTemporaryRoot(prefix: "voice-service-tests")
    defer { try? FileManager.default.removeItem(at: staging) }
    let service = makeService(
      transcriber: StubVoiceTranscriber(parkFirst: AsyncGate()),
      stagingDirectory: staging,
      transcriptionDeadline: .milliseconds(50)
    )

    // when
    let result = await service.transcribe(attachment)

    // then — the intake loop gets its thread back with a typed failure
    #expect(result == .failure(.timedOut))
  }
}
