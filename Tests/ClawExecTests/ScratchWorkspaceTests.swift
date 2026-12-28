import ClawCore
import Foundation
import Testing

@testable import ClawExec

@Suite
struct ScratchWorkspaceTests {
  /// One violation per case: `validate` throws at its first failing guard, so a request that
  /// stacked several would let any one guard be deleted while the next still threw.
  enum InvalidRequestCase: CaseIterable {
    case pathEscapingInput
    case reservedEntrypointNameAsInput
    case caseFoldedDuplicateInputs
    case executableInput
    case entrypointNamedForAnotherLanguage
    case readOnlyEntrypoint

    var request: ExecutionRequest {
      switch self {
      case .pathEscapingInput:
        requestWith(inputs: [Self.input("../escape")])
      case .reservedEntrypointNameAsInput:
        requestWith(inputs: [Self.input(".clawd-entrypoint.payload")])
      case .caseFoldedDuplicateInputs:
        requestWith(inputs: [Self.input("Readme"), Self.input("README")])
      case .executableInput:
        requestWith(inputs: [StagedFile(name: "input", bytes: Data(), mode: .readExecute)])
      case .entrypointNamedForAnotherLanguage:
        requestWith(language: .sh)
      case .readOnlyEntrypoint:
        requestWith(
          entrypoint: StagedFile(
            name: ".clawd-entrypoint.py",
            bytes: Data("print('ok')".utf8),
            mode: .readOnly
          )
        )
      }
    }

    var reason: String {
      switch self {
      case .pathEscapingInput, .reservedEntrypointNameAsInput:
        "invalid staged input name"
      case .caseFoldedDuplicateInputs:
        "duplicate staged input name"
      case .executableInput:
        "staged input mode is not read-only"
      case .entrypointNamedForAnotherLanguage, .readOnlyEntrypoint:
        "invalid execution entrypoint"
      }
    }
  }

  @Test(arguments: InvalidRequestCase.allCases)
  func materializerRejectsEachInvalidRequestBeforeRunDirectory(
    _ invalidCase: InvalidRequestCase
  ) throws {
    // given
    let fixture = try ScratchFixture()
    defer { fixture.remove() }

    // when / then
    #expect(throws: ScratchWorkspaceError.invalidRequest(invalidCase.reason)) {
      try ScratchWorkspace.create(
        stateRoot: fixture.root,
        identity: try fixedIdentity(),
        request: invalidCase.request
      )
    }
    let runDirectory = fixture.root.appending(path: "exec-scratch").appending(
      path: try fixedIdentity().identifier
    )
    #expect(!FileManager.default.fileExists(atPath: runDirectory.path))
  }

  @Test
  func materializerRefusesStateRootThatCannotCrossAMountDirective() throws {
    // given
    let root = FileManager.default.temporaryDirectory.appending(
      path: "clawd-scratch-tests-comma,\(UUID().uuidString.lowercased())"
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }

    // when / then
    #expect(
      throws: ScratchWorkspaceError.invalidRequest(
        "state root path contains characters that cannot cross a mount directive"
      )
    ) {
      try ScratchWorkspace.create(
        stateRoot: root,
        identity: try fixedIdentity(),
        request: executionRequest()
      )
    }
    let scratchRoot = root.appending(path: "exec-scratch")
    #expect(!FileManager.default.fileExists(atPath: scratchRoot.path))
  }
}

// MARK: - Invalid Request Builders

private extension ScratchWorkspaceTests.InvalidRequestCase {
  static func input(_ name: String) -> StagedFile {
    StagedFile(name: name, bytes: Data(), mode: .readOnly)
  }

  func requestWith(
    language: ExecLanguage = .python,
    entrypoint: StagedFile = pythonEntrypoint(),
    inputs: [StagedFile] = []
  ) -> ExecutionRequest {
    ExecutionRequest(
      language: language,
      entrypoint: entrypoint,
      inputs: inputs,
      network: false,
      timeout: .seconds(1)
    )
  }
}
