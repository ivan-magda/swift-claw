import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawTools

@Suite
struct ExecuteCodeToolTests {
  private struct Workspace {
    let root: URL
    let outside: URL
  }

  private func makeWorkspace() throws -> Workspace {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "claw-execute-tool-\(UUID().uuidString)",
      isDirectory: true
    )
    let root = base.appendingPathComponent("workspace", isDirectory: true)
    let outside = base.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    return Workspace(root: root, outside: outside)
  }

  private func write(_ data: Data, relativePath: String, workspace: Workspace) throws {
    let destination = workspace.root.appendingPathComponent(relativePath)
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try data.write(to: destination)
  }

  private func makeTool(
    workspace: Workspace,
    backend: FakeExecutionBackend = FakeExecutionBackend(),
    allowEgress: Bool = false,
    secrets: [String] = []
  ) -> ExecuteCodeTool {
    ExecuteCodeTool(
      workspaceRoot: workspace.root,
      backend: backend,
      settings: ExecuteCodeSettings(
        memoryMiB: 1024,
        cpus: 4,
        timeout: .seconds(30),
        allowEgress: allowEgress
      ),
      redactor: SecretRedactor(secretValues: secrets)
    )
  }

  private func arguments(
    language: String = "python",
    code: String = "print('hello')",
    stage: [String] = [],
    network: Bool = false
  ) -> JSONValue {
    .object([
      "language": .string(language),
      "code": .string(code),
      "stage": .array(stage.map(JSONValue.string)),
      "network": .bool(network),
    ])
  }

  private func prepared(_ resolution: PreparedActionResolution?) throws -> PreparedToolAction {
    guard case .prepared(let action) = resolution else {
      Issue.record("expected prepared action, got \(String(describing: resolution))")
      throw PreparationFailure()
    }
    return action
  }

  private func refused(_ resolution: PreparedActionResolution?) -> Bool {
    guard case .refused = resolution else {
      return false
    }
    return true
  }

  private func recordedInvocation(
    tool: ExecuteCodeTool,
    arguments: JSONValue
  ) async throws -> (
    JSONValue,
    String
  ) {
    let action = try await prepared(tool.prepareAction(arguments: arguments))
    let recorded = try #require(JSONValue.parse(action.canonicalArgsJSON))
    return (recorded, action.canonicalTarget)
  }

  private func result(
    termination: ExecTermination,
    stdout: String = "",
    stderr: String = "",
    truncated: Bool = false
  ) -> ExecutionResult {
    ExecutionResult(
      terminationReason: termination,
      stdout: stdout,
      stderr: stderr,
      truncatedRawBytes: truncated
    )
  }

  private struct PreparationFailure: Error {}
}

extension ExecuteCodeToolTests {
  @Test
  func absoluteDotDotAndSymlinkEscapesRefuse() async throws {
    // given
    let workspace = try makeWorkspace()
    try "outside".write(
      to: workspace.outside.appendingPathComponent("secret.txt"),
      atomically: true,
      encoding: .utf8
    )
    try FileManager.default.createSymbolicLink(
      at: workspace.root.appendingPathComponent("escape.txt"),
      withDestinationURL: workspace.outside.appendingPathComponent("secret.txt")
    )
    let tool = makeTool(workspace: workspace)

    // when
    let absolute = await tool.prepareAction(
      arguments: arguments(stage: [workspace.outside.appendingPathComponent("secret.txt").path])
    )
    let dotDot = await tool.prepareAction(arguments: arguments(stage: ["../outside/secret.txt"]))
    let symlink = await tool.prepareAction(arguments: arguments(stage: ["escape.txt"]))
    let missing = await tool.prepareAction(arguments: arguments(stage: ["missing.txt"]))

    // then
    #expect(refused(absolute))
    #expect(refused(dotDot))
    #expect(refused(symlink))
    #expect(refused(missing))
  }

  @Test
  func networkNeedsTheOwnerConfigSwitch() async throws {
    // given
    let workspace = try makeWorkspace()

    // when
    let blocked = await makeTool(workspace: workspace).prepareAction(
      arguments: arguments(network: true)
    )
    let enabled = await makeTool(workspace: workspace, allowEgress: true).prepareAction(
      arguments: arguments(network: true)
    )

    // then
    #expect(refused(blocked))
    #expect(try prepared(enabled).canExfiltrate)
  }
}

extension ExecuteCodeToolTests {
  @Test
  func executeRevalidatesAndSendsOnlyRecordedCopies() async throws {
    // given
    let workspace = try makeWorkspace()
    try write(Data("input".utf8), relativePath: "notes/input.txt", workspace: workspace)
    let backend = FakeExecutionBackend(results: [
      result(termination: .exited(code: 0), stdout: "done"),
    ])
    let tool = makeTool(workspace: workspace, backend: backend, allowEgress: true)
    let (recorded, target) = try await recordedInvocation(
      tool: tool,
      arguments: arguments(
        language: "python",
        code: "print(open('/work/input.txt').read())",
        stage: ["notes/input.txt"],
        network: true
      )
    )

    // when
    let payload = await tool.execute(arguments: recorded, canonicalTarget: target)
    let requests = await backend.recordedRequests()

    // then
    #expect(payload.status == .ok)
    #expect(requests.count == 1)
    let request = try #require(requests.first)
    #expect(request.language == .python)
    #expect(request.entrypoint.name == ".clawd-entrypoint.py")
    #expect(request.entrypoint.mode == .readExecute)
    let entrypointText = try #require(String(bytes: request.entrypoint.bytes, encoding: .utf8))
    #expect(entrypointText.contains("/work/input.txt"))
    #expect(request.inputs.map(\.name) == ["input.txt"])
    #expect(request.inputs.map(\.mode) == [.readOnly])
    #expect(
      request.inputs.map { input in
        String(bytes: input.bytes, encoding: .utf8)
      } == ["input"]
    )
    #expect(request.network)
    #expect(request.timeout == .seconds(30))
  }

  @Test
  func contentDriftFailsBeforeBackend() async throws {
    // given
    let workspace = try makeWorkspace()
    try write(Data("approved".utf8), relativePath: "input.txt", workspace: workspace)
    let backend = FakeExecutionBackend(results: [result(termination: .exited(code: 0))])
    let tool = makeTool(workspace: workspace, backend: backend)
    let (recorded, target) = try await recordedInvocation(
      tool: tool,
      arguments: arguments(stage: ["input.txt"])
    )
    try write(Data("tampered".utf8), relativePath: "input.txt", workspace: workspace)

    // when
    let payload = await tool.execute(arguments: recorded, canonicalTarget: target)

    // then
    #expect(payload.status == .error)
    #expect(payload.content.contains("approved bytes"))
    #expect(await backend.recordedRequests().isEmpty)
  }

  @Test
  func symlinkRealpathDriftFailsBeforeBackend() async throws {
    // given
    let workspace = try makeWorkspace()
    try write(Data("first".utf8), relativePath: "first.txt", workspace: workspace)
    try write(Data("second".utf8), relativePath: "second.txt", workspace: workspace)
    let link = workspace.root.appendingPathComponent("input.txt")
    try FileManager.default.createSymbolicLink(
      at: link,
      withDestinationURL: workspace.root.appendingPathComponent("first.txt")
    )
    let backend = FakeExecutionBackend(results: [result(termination: .exited(code: 0))])
    let tool = makeTool(workspace: workspace, backend: backend)
    let (recorded, target) = try await recordedInvocation(
      tool: tool,
      arguments: arguments(stage: ["input.txt"])
    )
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(
      at: link,
      withDestinationURL: workspace.root.appendingPathComponent("second.txt")
    )

    // when
    let payload = await tool.execute(arguments: recorded, canonicalTarget: target)

    // then
    #expect(payload.status == .error)
    #expect(payload.content.contains("approved target"))
    #expect(await backend.recordedRequests().isEmpty)
  }

  @Test
  func rawArgumentsCannotCrossTheRecordedResumeSeam() async throws {
    // given
    let workspace = try makeWorkspace()
    let backend = FakeExecutionBackend(results: [result(termination: .exited(code: 0))])
    let tool = makeTool(workspace: workspace, backend: backend)

    // when
    let payload = await tool.execute(
      arguments: arguments(),
      canonicalTarget: "code_exec:python:0123456789abcdef"
    )

    // then
    #expect(payload.status == .error)
    #expect(payload.content.contains("unreadable"))
    #expect(await backend.recordedRequests().isEmpty)
  }

  @Test
  func networkPolicyDriftFailsBeforeBackend() async throws {
    // given
    let workspace = try makeWorkspace()
    let preparingTool = makeTool(workspace: workspace, allowEgress: true)
    let (recorded, target) = try await recordedInvocation(
      tool: preparingTool,
      arguments: arguments(network: true)
    )
    let backend = FakeExecutionBackend(results: [result(termination: .exited(code: 0))])
    let executingTool = makeTool(workspace: workspace, backend: backend, allowEgress: false)

    // when
    let payload = await executingTool.execute(arguments: recorded, canonicalTarget: target)

    // then
    #expect(payload.status == .error)
    #expect(payload.content.contains("no longer enabled"))
    #expect(await backend.recordedRequests().isEmpty)
  }
}

extension ExecuteCodeToolTests {
  @Test
  func successfulPrivateStagePropagatesPrivateData() async throws {
    // given
    let workspace = try makeWorkspace()
    try write(Data("private".utf8), relativePath: "MEMORY.md", workspace: workspace)
    let backend = FakeExecutionBackend(results: [result(termination: .exited(code: 0))])
    let tool = makeTool(workspace: workspace, backend: backend)
    let (recorded, target) = try await recordedInvocation(
      tool: tool,
      arguments: arguments(stage: ["MEMORY.md"])
    )

    // when
    let payload = await tool.execute(arguments: recorded, canonicalTarget: target)

    // then
    #expect(payload.status == .ok)
    #expect(payload.ingestedUntrusted)
    #expect(payload.readPrivateData)
  }
}

extension ExecuteCodeToolTests {
  @Test
  func stagedPathsAreRedactedInTheApprovalPreview() async throws {
    // given — a loaded secret value embedded in a staged file's own path
    let workspace = try makeWorkspace()
    let secret = "s3cr3t-path-token-abcdef"
    let relativePath = "notes/\(secret)/input.txt"
    try write(Data("data".utf8), relativePath: relativePath, workspace: workspace)
    let tool = makeTool(workspace: workspace, secrets: [secret])

    // when
    let action = try await prepared(tool.prepareAction(arguments: arguments(stage: [relativePath])))
    let preview = try #require(action.presentation.contentPreview)
    let recorded = try #require(JSONValue.parse(action.canonicalArgsJSON)?.objectValue)
    guard case .array(let stages) = recorded["stage"], let stage = stages.first?.objectValue else {
      Issue.record("recorded stage missing")
      return
    }

    // then — the owner-facing preview never leaks the secret from the path or realpath
    #expect(preview.contains(secret) == false)
    #expect(preview.contains(SecretRedactor.replacement))
    // ...while the canonical action keeps the true path and realpath for hash binding and resume.
    #expect(stage["path"]?.stringValue == relativePath)
    #expect(stage["realpath"]?.stringValue?.contains(secret) == true)
  }
}
