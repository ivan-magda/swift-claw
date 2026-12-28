import ClawCore
import ClawTestSupport
import Foundation
import Synchronization
import Testing

@testable import ClawAuth

// MARK: - Shared doubles

typealias RecordingCredentialStore = RecordingLLMCredentialStore
typealias ScriptedRefresh = ScriptedChatGPTOAuthRefresh

/// Counts callers as they enter `authorization()` and latches a gate on the nth.
///
/// Every caller reads the wall date once on entry, before the actor can be released, so the nth
/// reading is proof that n callers have been admitted and placed — parked on a flight or answered.
/// That is what lets a test open a refresh's gate knowing every waiter it means to test is already
/// registered, with no scheduling guess and no wall-clock window.
final class ArrivalCounter: Sendable {
  private let arrivals = Mutex(0)
  private let target: Int
  let reached = AsyncGate()

  init(target: Int) {
    self.target = target
  }

  var wallDate: @Sendable () -> Date {
    { [self] in
      let arrived = arrivals.withLock { current -> Int in
        current += 1
        return current
      }
      if arrived >= target {
        reached.open()
      }
      return CredentialFixture.wallNow
    }
  }
}

// MARK: - Fixture

/// The shared scripted values for both ChatGPT credential suites. Module-scoped so the source suite
/// and the shutdown suite cannot drift into disagreeing about what a stored credential looks like.
enum CredentialFixture {
  static let wallNow = OAuthFixture.wallNow
  /// Minted once and never asserted against a literal: what the cases care about is that a rotation
  /// carries the same local identity through, whatever it happens to be.
  static let profileID = UUID()

  static let firstGeneration = LLMCredentialGeneration(value: 1)
  static let secondGeneration = LLMCredentialGeneration(value: 2)

  static let rotatedAccess = "rotated-access-token"
  static let rotatedRefresh = "rotated-refresh-token"

  /// A token life measured from the fixed wall date, so a case names the exact side of the skew it
  /// means to sit on instead of a tolerance around the process clock.
  static func stored(
    access: String = OAuthFixture.accessToken,
    refresh: String = OAuthFixture.refreshToken,
    expiresIn seconds: Int
  ) -> StoredOAuthCredential {
    StoredOAuthCredential(
      profileID: profileID,
      accessToken: access,
      refreshToken: refresh,
      expiresAt: wallNow.addingTimeInterval(TimeInterval(seconds))
    )
  }

  static func pair(
    access: String = rotatedAccess,
    refresh: String? = rotatedRefresh,
    expiresIn seconds: Int = 3600
  ) -> ChatGPTTokenPair {
    ChatGPTTokenPair(
      accessToken: access,
      refreshToken: refresh,
      expiresAt: wallNow.addingTimeInterval(TimeInterval(seconds))
    )
  }

  static func source(
    credential: StoredOAuthCredential?,
    store: RecordingCredentialStore = RecordingCredentialStore(),
    oauth: ScriptedRefresh = ScriptedRefresh(),
    clock: ScriptedClock = ScriptedClock { _ in },
    wallDate: @escaping @Sendable () -> Date = {
      wallNow
    }
  ) -> ChatGPTCredentialSource<ScriptedClock> {
    ChatGPTCredentialSource(
      initialCredential: credential,
      store: store,
      oauth: oauth,
      clock: clock,
      wallDate: wallDate
    )
  }
}

/// A caller held in flight, carrying its ending as a value instead of throwing it out of the task.
/// That is what lets a case park several callers at once and then ask each how it ended.
typealias Caller = Task<Result<LLMRequestAuthorization, any Error>, Never>

func authorizing(_ source: ChatGPTCredentialSource<ScriptedClock>) -> Caller {
  Task {
    do {
      return .success(try await source.authorization())
    } catch {
      return .failure(error)
    }
  }
}

extension ChatGPTCredentialError {
  var throttleDelay: Duration? {
    guard case .throttled(let retryAfter) = self else {
      return nil
    }
    return retryAfter
  }

  var unavailableDelay: Duration? {
    guard case .temporarilyUnavailable(let retryAfter, _) = self else {
      return nil
    }
    return retryAfter
  }
}

// MARK: - States and outcomes

@Suite(.timeLimit(.minutes(1)))
struct ChatGPTCredentialSourceTests {
  @Test
  func aWriteFailureWithholdsTheRotatedPairAndRetriesOnlyTheWrite() async throws {
    // given
    let store = RecordingCredentialStore(failing: .publicationFailed)
    let oauth = ScriptedRefresh([.success(CredentialFixture.pair())])
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 10),
      store: store,
      oauth: oauth
    )

    // when — the first call rotates and cannot publish
    let failure = await #expect(throws: ChatGPTCredentialError.self) {
      try await source.authorization()
    }

    // then — nothing was exposed
    #expect(failure == .persistenceFailed(.publicationFailed))

    // when — the store recovers and a later caller retries
    store.stopFailing()
    let authorization = try await source.authorization()

    // then — the retry spent no second rotation, only the pending write
    #expect(await oauth.callCount == 1)
    #expect(store.saveAttempts == 2)
    #expect(authorization.headers["Authorization"] == "Bearer \(CredentialFixture.rotatedAccess)")
    #expect(authorization.generation == CredentialFixture.secondGeneration)
  }

  @Test
  func anOmittedRefreshTokenKeepsTheOldOne() async throws {
    // given
    let store = RecordingCredentialStore()
    let oauth = ScriptedRefresh([.success(CredentialFixture.pair(refresh: nil))])
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 10),
      store: store,
      oauth: oauth
    )

    // when
    _ = try await source.authorization()

    // then
    let saved = try #require(store.saved.first)
    #expect(saved.refreshToken == OAuthFixture.refreshToken)
    #expect(saved.accessToken == CredentialFixture.rotatedAccess)
    #expect(await oauth.tokensSeen == [OAuthFixture.refreshToken])
  }

  @Test
  func aRotatedPairKeepsBothPairsRedactable() async throws {
    // given
    let oauth = ScriptedRefresh([.success(CredentialFixture.pair())])
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 10),
      oauth: oauth
    )

    // when
    let authorization = try await source.authorization()

    // then — a request in flight under either pair still has its secrets scrubbed
    let values = Set(authorization.redactionValues)
    #expect(
      values.isSuperset(of: [
        CredentialFixture.rotatedAccess,
        CredentialFixture.rotatedRefresh,
        OAuthFixture.accessToken,
        OAuthFixture.refreshToken,
      ])
    )
  }

  /// A rotated pair reaches the actor as a `ChatGPTTokenPair`, whose initializer is public — the wire
  /// client's gate is a convention outside this module, so the same bar is re-applied here.
  @Test
  func anUnsafeRotatedTokenNeverBecomesAuthorization() async throws {
    // given
    let store = RecordingCredentialStore()
    let oauth = ScriptedRefresh([.success(CredentialFixture.pair(access: "rotated with spaces"))])
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 10),
      store: store,
      oauth: oauth
    )

    // when
    let failure = await #expect(throws: ChatGPTCredentialError.self) {
      try await source.authorization()
    }

    // then — nothing unexamined was written, let alone published
    #expect(failure == .authenticationRequired)
    #expect(store.saveAttempts == 0)
  }

  // MARK: - Generation-aware rejection

  @Test
  func aStaleGenerationRejectionIsIgnored() async throws {
    // given
    let oauth = ScriptedRefresh()
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 3600),
      oauth: oauth
    )
    let live = try await source.authorization()

    // when — a 401 from a request that authorized under an older snapshot lands late
    await source.reject(
      generation: LLMCredentialGeneration(value: live.generation.value - 1),
      disposition: .authenticationRequired
    )

    // then — the current snapshot is untouched
    let authorization = try await source.authorization()
    #expect(authorization.generation == CredentialFixture.firstGeneration)
    #expect(await oauth.callCount == 0)
  }

  @Test
  func aMatchingFirstRejectionDurablyForcesRefreshAfterRestart() async throws {
    // given
    let store = RecordingCredentialStore()
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 3600),
      store: store
    )

    // when — the worker records the rejected generation, then exits before another authorization.
    await source.reject(generation: CredentialFixture.firstGeneration, disposition: .refresh)
    try await source.shutdown()

    // then — a fresh source sees an expired durable snapshot and cannot reuse the rejected access.
    let persisted = try #require(store.saved.first)
    #expect(
      ChatGPTCredentialFreshness.classify(
        expiresAt: persisted.expiresAt,
        now: CredentialFixture.wallNow
      ) == .expired
    )
    let oauth = ScriptedRefresh([.success(CredentialFixture.pair())])
    let restarted = CredentialFixture.source(credential: persisted, store: store, oauth: oauth)
    let authorization = try await restarted.authorization()
    #expect(await oauth.callCount == 1)
    #expect(authorization.generation == CredentialFixture.secondGeneration)
    #expect(authorization.headers["Authorization"] == "Bearer \(CredentialFixture.rotatedAccess)")
  }

  @Test
  func aRejectedTokenMarkerWriteFailureRetriesTheMarkerBeforeRefreshing() async throws {
    // given
    let store = RecordingCredentialStore(failing: .publicationFailed)
    let oauth = ScriptedRefresh([.success(CredentialFixture.pair())])
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 3600),
      store: store,
      oauth: oauth
    )
    await source.reject(generation: CredentialFixture.firstGeneration, disposition: .refresh)
    #expect(store.saveAttempts == 1)
    store.stopFailing()

    // when
    let authorization = try await source.authorization()

    // then — the pending force-refresh path first makes the marker durable, then performs exactly
    // one refresh and publishes its rotation. Installing the marker itself would reuse the token.
    #expect(await oauth.callCount == 1)
    #expect(store.saveAttempts == 3)
    #expect(store.saved[0].expiresAt == Date(timeIntervalSince1970: 0))
    #expect(store.saved[1].expiresAt == Date(timeIntervalSince1970: 0))
    #expect(store.saved[2].accessToken == CredentialFixture.rotatedAccess)
    #expect(authorization.generation == CredentialFixture.secondGeneration)
    #expect(authorization.headers["Authorization"] == "Bearer \(CredentialFixture.rotatedAccess)")
  }

  // MARK: - Single flight

  @Test
  func concurrentCallersShareOneFlightAndOneAnswer() async throws {
    // given — a flight that cannot finish until its gate opens, and an arrival count that only
    // reaches three once every caller is placed
    let release = AsyncGate()
    defer { release.open() }
    let arrivals = ArrivalCounter(target: 3)
    let oauth = ScriptedRefresh(
      [.success(CredentialFixture.pair())],
      hold: .ignoringCancellation(release)
    )
    let store = RecordingCredentialStore()
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 10),
      store: store,
      oauth: oauth,
      wallDate: arrivals.wallDate
    )

    // when
    let callers = (0..<3).map { _ in
      authorizing(source)
    }
    await arrivals.reached.wait()
    release.open()
    var answers: [LLMRequestAuthorization] = []
    for caller in callers {
      answers.append(try await caller.value.get())
    }

    // then — one rotation, one write, one answer
    #expect(await oauth.callCount == 1)
    #expect(store.saveAttempts == 1)
    #expect(Set(answers.map(\.generation)) == [CredentialFixture.secondGeneration])
    #expect(
      answers.allSatisfy { answer in
        answer.headers["Authorization"] == "Bearer \(CredentialFixture.rotatedAccess)"
      }
    )
  }

  @Test
  func cancellingOneWaiterLeavesTheFlightAndTheOthersAlone() async throws {
    // given
    let release = AsyncGate()
    defer { release.open() }
    let arrivals = ArrivalCounter(target: 3)
    let oauth = ScriptedRefresh(
      [.success(CredentialFixture.pair())],
      hold: .ignoringCancellation(release)
    )
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 10),
      oauth: oauth,
      wallDate: arrivals.wallDate
    )
    let stayers = (0..<2).map { _ in
      authorizing(source)
    }
    let leaver = authorizing(source)
    await arrivals.reached.wait()

    // when — one waiter walks away while the shared flight is still parked
    leaver.cancel()
    let leaverOutcome = await leaver.value

    // then — it left with the cancellation it raised, and it took nothing with it
    #expect(throws: CancellationError.self) {
      try leaverOutcome.get()
    }
    release.open()
    for stayer in stayers {
      let authorization = try await stayer.value.get()
      #expect(authorization.generation == CredentialFixture.secondGeneration)
    }
    #expect(await oauth.callCount == 1)
  }

  /// The finalizer is guarded by the flight's operation ID rather than by the state alone, so a
  /// completion belonging to an older flight cannot save, publish, bump the generation, clear the
  /// flight, or resume its waiters. Driven directly: no sequence of public calls can produce two
  /// overlapping flights, which is the point — the guard is what keeps it that way.
  @Test
  func aStaleFlightCannotFinalizeANewerOperation() async throws {
    // given
    let release = AsyncGate()
    defer { release.open() }
    let arrivals = ArrivalCounter(target: 1)
    let store = RecordingCredentialStore()
    let oauth = ScriptedRefresh(
      [.success(CredentialFixture.pair())],
      hold: .ignoringCancellation(release)
    )
    let source = CredentialFixture.source(
      credential: CredentialFixture.stored(expiresIn: 10),
      store: store,
      oauth: oauth,
      wallDate: arrivals.wallDate
    )
    let caller = authorizing(source)
    await arrivals.reached.wait()

    // when — a completion arrives quoting an operation this actor is not running
    await source.finalize(
      flightID: 9999,
      result: .success(CredentialFixture.pair(access: "stale-access", refresh: "stale-refresh"))
    )

    // then — nothing was written and nobody was resumed
    #expect(store.saveAttempts == 0)

    // when — the live flight finishes
    release.open()
    let authorization = try await caller.value.get()

    // then — the live operation's own answer is what lands
    #expect(store.saved.map(\.accessToken) == [CredentialFixture.rotatedAccess])
    #expect(authorization.generation == CredentialFixture.secondGeneration)
    #expect(authorization.headers["Authorization"] == "Bearer \(CredentialFixture.rotatedAccess)")
  }
}
