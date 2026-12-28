import Foundation
import Testing

@testable import ClawCore

@Suite
struct PolicyFingerprintTests {
  // MARK: - staticSubhash

  private func tool(
    name: String,
    params: JSONValue = .object(["type": .string("object")]),
    provenance: Provenance = .trusted,
    risk: RiskLevel = .safe,
    egress: ToolEgressClass = .none,
    fenceLabel: String? = nil,
    invocationIdentity: String? = nil,
    requiresInteractiveRequester: Bool = false,
    requiresGroupApproval: Bool = false
  ) -> ToolDefinition {
    ToolDefinition(
      name: name,
      description: "d",
      parameters: params,
      metadataProvenance: provenance,
      egressClass: egress,
      riskLevel: risk,
      fenceLabel: fenceLabel,
      invocationIdentity: invocationIdentity,
      requiresInteractiveRequester: requiresInteractiveRequester,
      requiresGroupApproval: requiresGroupApproval
    )
  }

  private func subhash(
    tools: [ToolDefinition] = [],
    egress: LLMEgressIdentity = .configuredEndpoint("https://llm.example"),
    search: Bool = false,
    root: String = "/workspace",
    exempt: [CIDR] = [],
    exec: ExecConfig = .disabledDefault,
    journalEnabled: Bool
  ) -> String {
    PolicyFingerprint.staticSubhash(
      inputs: PolicyFingerprint.StaticInputs(
        tools: tools,
        llmEgress: egress,
        searchEndpointPresent: search,
        workspaceRoot: root,
        webFetchExemptCIDRs: exempt,
        exec: exec,
        journalEnabled: journalEnabled
      )
    )
  }

  @Test
  func invocationIdentityIsAnInputClass() {
    // given / when / then — two identically advertised MCP tools at different endpoints are
    // different actions, so an outstanding approval may not survive the endpoint change.
    #expect(
      subhash(
        tools: [tool(name: "mcp__docs__search", invocationIdentity: "https://a/mcp")],
        journalEnabled: false
      )
        != subhash(
          tools: [tool(name: "mcp__docs__search", invocationIdentity: "https://b/mcp")],
          journalEnabled: false
        )
    )
  }

  @Test
  func llmEgressEndpointIsAnInputClass() {
    // given / when / then — the configured egress endpoint is a hashed config class
    #expect(
      subhash(egress: .configuredEndpoint("https://a"), journalEnabled: false)
        != subhash(egress: .configuredEndpoint("https://b"), journalEnabled: false)
    )
  }

  @Test
  func webFetchExemptCIDRsAreAnInputClass() throws {
    // given — the SSRF exemption list is egress policy; changing it must void an outstanding
    // web_fetch approval (else a pending action resolves under a policy that was not in force)
    let pool = try #require(CIDR.parse("198.18.0.0/15"))

    // when / then — presence changes the hash; absence is the strict default
    #expect(
      subhash(exempt: [], journalEnabled: false) != subhash(exempt: [pool], journalEnabled: false)
    )
  }

  private func execConfig(
    enabled: Bool = false,
    imageCharacter: Character? = nil,
    registries: [String] = ["cgr.dev"],
    memoryMiB: Int = 1024,
    cpus: Int = 4,
    timeoutSeconds: Int = 30,
    allowEgress: Bool = false
  ) throws -> ExecConfig {
    let image = try imageCharacter.map { character in
      try #require(
        PinnedImageReference.parse(
          "cgr.dev/chainguard/python@sha256:" + String(repeating: character, count: 64)
        )
      )
    }
    return ExecConfig(
      enabled: enabled,
      image: image,
      imageRegistryAllowlist: registries,
      memoryMiB: memoryMiB,
      cpus: cpus,
      timeoutSeconds: timeoutSeconds,
      allowEgress: allowEgress
    )
  }

  @Test
  func everyExecPolicyFieldIsAnInputClass() throws {
    // given
    let baseline = try execConfig()
    let mutations = try [
      execConfig(enabled: true),
      execConfig(imageCharacter: "a"),
      execConfig(registries: ["cgr.dev", "images.example.com"]),
      execConfig(memoryMiB: 2048),
      execConfig(cpus: 2),
      execConfig(timeoutSeconds: 60),
      execConfig(allowEgress: true),
    ]

    // when
    let baselineHash = subhash(exec: baseline, journalEnabled: false)
    let mutationHashes = mutations.map { config in
      subhash(exec: config, journalEnabled: false)
    }

    // then: each field change produces a different policy fingerprint
    #expect(
      mutationHashes.allSatisfy {
        $0 != baselineHash
      }
    )
    #expect(Set(mutationHashes).count == mutations.count)
  }

  @Test(arguments: 0..<4)
  func combinedIsSensitiveToEachPromptMaterial(_ index: Int) {
    // given
    var mutated = ["sys", "soul", "agents", "tools"]
    mutated[index] += "-changed"

    // when / then — a strict-inequality voider: any prompt-file edit flips the fingerprint (§3.2)
    #expect(
      PolicyFingerprint.combined(
        staticSubhash: "s",
        promptMaterials: ["sys", "soul", "agents", "tools"]
      ) != PolicyFingerprint.combined(staticSubhash: "s", promptMaterials: mutated)
    )
  }
}
