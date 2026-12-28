import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawTools

/// Group mode has no approval keyboard, so allowed calls must reach `execute` and hard refusals
/// must stop before it. The suite asserts observable effects at the dispatcher seam.
@Suite
struct GroupModeToolPolicyTests {
  private static let memoryText = "The owner's private project is called Operation Nightjar Falcon."

  // MARK: - Fixtures

  private func makeGate() -> ToolPolicyGate {
    ToolPolicyGate(
      argGuard: ExfilArgGuard(secretValues: ["s3cret-value-1"]),
      privateFileLoader: {
        [Self.memoryText]
      },
      enabledDangerousTools: [ExecuteCodeTool.name],
      journalEnabled: false
    )
  }

  private func makeDispatcher(tools: [any Tool]) -> GatedToolDispatcher {
    GatedToolDispatcher(registry: ToolRegistry(tools: tools), gate: makeGate())
  }

  private func context(mode: ChatMode, trifectaHeld: Bool = false) -> ToolDispatchContext {
    ToolDispatchContext(
      sessionTainted: trifectaHeld,
      runIngestedUntrusted: false,
      assemblyPrivateData: trifectaHeld,
      runPrivateData: false,
      sessionHasPrivateData: false,
      approvalAlreadyPending: false,
      mode: mode
    )
  }

  private func writeCall(path: String, content: String = "hello from the topic") -> ToolCall {
    ToolCall(
      id: "call-write",
      name: "file_write",
      argumentsJSON: #"{"path":"\#(path)","content":"\#(content)"}"#
    )
  }

  // MARK: - Group-mode refusals

  @Test
  func groupModeRefusesMemoryWrite() async {
    // given
    let dispatcher = makeDispatcher(tools: [
      MemoryWriteTool(redactor: SecretRedactor(secretValues: [])),
    ])
    let call = ToolCall(
      id: "call-memory",
      name: "memory_write",
      argumentsJSON: #"{"text":"the crew met on Monday","kind":"project"}"#
    )

    // when
    let outcome = await dispatcher.dispatch(call: call, context: context(mode: .group))

    // then — refused by the gate, never reaching the tool's approval-only stub
    #expect(outcome.requiresApproval == nil)
    #expect(outcome.observation.status == .error)
    #expect(outcome.observation.content.contains("approval resume path") == false)
  }

  @Test
  func groupModeRefusesPrivilegedPromptFileWrite() async throws {
    // given — filename enumeration belongs to WorkspaceValuesTests
    let root = try makeTemporaryRoot(prefix: "claw-group-gate")
    let name = WorkspaceFile.soul.relativePath
    let dispatcher = makeDispatcher(tools: [
      FileWriteTool(workspaceRoot: root, redactor: SecretRedactor(secretValues: [])),
    ])

    // when
    let outcome = await dispatcher.dispatch(
      call: writeCall(path: name),
      context: context(mode: .group)
    )

    // then
    #expect(outcome.observation.status == .error)
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) == false)
  }
}
