import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

extension ReflectionPersistenceTests {
  @Test(arguments: ManifestByteCorruption.allCases)
  func candidateArtifactRejectsChangedOrNonCanonicalManifestBytes(
    _ corruption: ManifestByteCorruption
  ) throws {
    // given
    let env = try BoundRunEnvironment.make()
    let fixture = try env.reflectionFixture()
    let operation = try env.startReflector(fixture)
    let baseline = try env.candidate(fixture: fixture, operation: operation)
    let schemaVersion =
      corruption == .wrongSchema
      ? CandidateSourceManifest.currentSchemaVersion + 1
      : CandidateSourceManifest.currentSchemaVersion
    let artifact = try artifactWithFeedback(baseline, schemaVersion: schemaVersion)
    try insertArtifactForReload(artifact, env: env)
    if corruption != .wrongSchema {
      let bytes = try corruptedManifestBytes(for: artifact, corruption: corruption)
      try replaceManifestBytes(bytes, digest: artifact.digest, env: env)
    }

    // when, then — Codable accepting unknown keys, a stale schema, or noncanonical bytes lets a
    // changed durable manifest collapse back onto the original trusted candidate identity
    #expect(throws: StoreError.self) {
      try env.learning.candidateArtifact(digest: artifact.digest)
    }
  }
}

enum ManifestByteCorruption: CaseIterable, Sendable {
  case unknownTopLevel
  case unknownEvidence
  case unknownEvaluation
  case unknownFeedback
  case wrongSchema
  case nonCanonical
}

// MARK: - Artifact Corruption Fixtures

private extension ReflectionPersistenceTests {
  func artifactWithFeedback(
    _ artifact: CandidateArtifact,
    schemaVersion: Int
  ) throws -> CandidateArtifact {
    let manifest = artifact.manifest
    let feedback = CandidateFeedbackSource(
      eventID: 91,
      digest: FeedbackEventDigest(rawValue: "feedback-event"),
      revision: manifest.feedbackRevision,
      subjectKind: .run,
      subjectDigest: String(manifest.evidence[0].runID),
      signal: .resultCorrection
    )
    return try CandidateArtifact(
      replacement: artifact.replacement,
      manifest: copyManifest(manifest, schemaVersion: schemaVersion, feedback: [feedback])
    )
  }

  func insertArtifactForReload(_ artifact: CandidateArtifact, env: BoundRunEnvironment) throws {
    try env.queue.write { db in
      try ScheduledLearningStoreGRDB.recordCandidateArtifact(db, artifact: artifact, now: env.now)
    }
  }

  func corruptedManifestBytes(
    for artifact: CandidateArtifact,
    corruption: ManifestByteCorruption
  ) throws -> Data {
    let original = try CanonicalJSON.data(encoding: artifact.manifest)
    if corruption == .nonCanonical {
      return original + Data(" ".utf8)
    }
    var object = try manifestObject(original)
    switch corruption {
    case .unknownTopLevel:
      object["unexpected"] = true
    case .unknownEvidence:
      var values = try nestedObjects(object, key: "evidence")
      values[0]["unexpected"] = true
      object["evidence"] = values
    case .unknownEvaluation:
      var values = try nestedObjects(object, key: "evaluations")
      values[0]["unexpected"] = true
      object["evaluations"] = values
    case .unknownFeedback:
      var values = try nestedObjects(object, key: "feedback")
      values[0]["unexpected"] = true
      object["feedback"] = values
    case .wrongSchema, .nonCanonical:
      throw ArtifactFixtureError.unsupportedCorruption
    }
    return try CanonicalJSON.data(fromJSONObject: object)
  }

  func manifestObject(_ bytes: Data) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
      throw ArtifactFixtureError.manifestIsNotAnObject
    }
    return object
  }

  func nestedObjects(_ object: [String: Any], key: String) throws -> [[String: Any]] {
    guard let values = object[key] as? [[String: Any]], values.isEmpty == false else {
      throw ArtifactFixtureError.missingNestedObject(key)
    }
    return values
  }

  func replaceManifestBytes(
    _ bytes: Data,
    digest: CandidateDigest,
    env: BoundRunEnvironment
  ) throws {
    // swiftlint:disable:next optional_data_string_conversion
    let json = String(decoding: bytes, as: UTF8.self)
    try env.queue.write { db in
      try db.execute(
        sql: "UPDATE learning_candidates SET source_manifest = ? WHERE candidate_digest = ?",
        arguments: [json, digest.rawValue]
      )
    }
  }

  func copyManifest(
    _ manifest: CandidateSourceManifest,
    schemaVersion: Int? = nil,
    jobID: Int64? = nil,
    feedback: [CandidateFeedbackSource]
  ) -> CandidateSourceManifest {
    CandidateSourceManifest(
      schemaVersion: schemaVersion ?? manifest.schemaVersion,
      origin: manifest.origin,
      algorithm: manifest.algorithm,
      jobID: jobID ?? manifest.jobID,
      epoch: manifest.epoch,
      triggerDigest: manifest.triggerDigest,
      triggerReason: manifest.triggerReason,
      qualifyingIssueCodes: manifest.qualifyingIssueCodes,
      operationID: manifest.operationID,
      carrierDigest: manifest.carrierDigest,
      resultDigest: manifest.resultDigest,
      baseDigest: manifest.baseDigest,
      baseRevision: manifest.baseRevision,
      feedbackRevision: manifest.feedbackRevision,
      evidence: manifest.evidence,
      evaluations: manifest.evaluations,
      feedback: feedback,
      predecessorCandidate: manifest.predecessorCandidate,
      predecessorFeedback: manifest.predecessorFeedback
    )
  }
}

private enum ArtifactFixtureError: Error {
  case manifestIsNotAnObject
  case missingNestedObject(String)
  case unsupportedCorruption
}
