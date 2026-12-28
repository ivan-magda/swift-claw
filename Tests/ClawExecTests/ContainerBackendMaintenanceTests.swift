import ClawCore
import ClawSubprocess
import Foundation
import Testing

@testable import ClawExec

@Suite
struct ContainerBackendMaintenanceTests {
  @Test
  func reaperRequiresBothOwnedPrefixAndLabel() async throws {
    // given
    let fixture = try MaintenanceFixture()
    defer { fixture.remove() }
    let owned = "clawd-exec-11111111-2222-3333-4444-555555555555"
    let prefixOnly = "clawd-exec-aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    let labelOnly = "someone-elses-container"
    let firstList = """
      [
        {"id":"\(owned)","configuration":{"id":"\(owned)","labels":{"clawd.exec":"1"}}},
        {"id":"\(prefixOnly)","configuration":{"id":"\(prefixOnly)","labels":{}}},
        {"id":"\(labelOnly)","configuration":{"id":"\(labelOnly)","labels":{"clawd.exec":"1"}}}
      ]
      """
    let finalList = """
      [
        {"id":"\(prefixOnly)","configuration":{"id":"\(prefixOnly)","labels":{}}},
        {"id":"\(labelOnly)","configuration":{"id":"\(labelOnly)","labels":{"clawd.exec":"1"}}}
      ]
      """
    let runner = ScriptedCommandRunner { command, history in
      if command.arguments == ContainerInvocation.listAll() {
        return jsonCommandResult(history.count == 1 ? firstList : finalList)
      }
      return commandResult(.exited(0))
    }
    let backend = fixture.backend(commands: runner)

    // when
    let reaped = await backend.reapOwnedContainersForTesting()

    // then
    #expect(reaped)
    let arguments = await runner.recorded().map(\.arguments)
    #expect(arguments.contains(ContainerInvocation.stop(owned)))
    #expect(arguments.contains(ContainerInvocation.kill(owned)))
    #expect(arguments.contains(ContainerInvocation.remove(owned)))
    #expect(!arguments.contains(ContainerInvocation.remove(prefixOnly)))
    #expect(!arguments.contains(ContainerInvocation.remove(labelOnly)))
  }

  @Test
  func workloadDigestMismatchFailsBeforeCanary() async throws {
    // given
    let fixture = try MaintenanceFixture(
      inspectedDigest: "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    )
    defer { fixture.remove() }
    let runner = ScriptedCommandRunner { command, history in
      fixture.response(for: command, history: history)
    }
    let backend = fixture.backend(commands: runner)

    // when
    let health = await backend.prepare()

    // then
    #expect(!health.imageDigestOK)
    #expect(!health.isReady)
    #expect(await backend.preparedInitImageForTesting == nil)
    #expect(
      !(await runner.recorded()).contains {
        $0.arguments.first == "run"
      }
    )
  }

  @Test
  func canaryReportsEachGuestAndHostHardeningBit() async throws {
    // given
    let fixture = try MaintenanceFixture(
      guestProbe: GuestProbeFixture(
        capsEmpty: true,
        netIsolated: false,
        reaperOK: true,
        rootfsRO: true,
        stagingRO: true,
        interpretersOK: true
      )
    )
    defer { fixture.remove() }
    let runner = ScriptedCommandRunner { command, history in
      fixture.response(for: command, history: history)
    }
    let backend = fixture.backend(commands: runner)

    // when
    let health = await backend.prepare()

    // then
    #expect(health.available)
    #expect(health.imageDigestOK)
    #expect(health.capsEmpty)
    #expect(!health.netIsolated)
    #expect(health.capsMatch)
    #expect(health.reaperOK)
    #expect(health.rootfsRO)
    #expect(health.stagingRO)
    #expect(health.interpretersOK)
    #expect(!health.isReady)
    #expect(health.lastError == "sandbox canary hardening check failed")
    #expect(await backend.preparedInitImageForTesting == nil)
  }
}

private struct GuestProbeFixture: Sendable {
  let capsEmpty: Bool
  let netIsolated: Bool
  let reaperOK: Bool
  let rootfsRO: Bool
  let stagingRO: Bool
  let interpretersOK: Bool

  static let passing = GuestProbeFixture(
    capsEmpty: true,
    netIsolated: true,
    reaperOK: true,
    rootfsRO: true,
    stagingRO: true,
    interpretersOK: true
  )

  var json: String {
    """
    {"capsEmpty":\(capsEmpty),"netIsolated":\(netIsolated),\
    "reaperOK":\(reaperOK),"rootfsRO":\(rootfsRO),\
    "stagingRO":\(stagingRO),"interpretersOK":\(interpretersOK)}
    """
  }
}

private final class MaintenanceFixture: @unchecked Sendable {
  let root: URL
  let settings: ExecSandboxSettings
  let initImage: String
  let inspectedDigest: String
  let guestProbe: GuestProbeFixture

  init(
    initImage: String = "ghcr.io/apple/containerization/vminit:1.1.0",
    inspectedDigest: String =
      "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    guestProbe: GuestProbeFixture = .passing
  ) throws {
    root = FileManager.default.temporaryDirectory.appending(
      path: "clawd-maintenance-tests-\(UUID().uuidString.lowercased())"
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let digestReference =
      // swiftlint:disable:next line_length // Keep the full pinned image digest intact.
      "cgr.dev/swift-claw/python@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    guard let workloadImage = PinnedImageReference.parse(digestReference) else {
      throw MaintenanceFixtureError.missingIdentity
    }
    settings = ExecSandboxSettings(workloadImage: workloadImage, memoryMiB: 1024, cpus: 4)
    self.initImage = initImage
    self.inspectedDigest = inspectedDigest
    self.guestProbe = guestProbe
  }

  func backend(commands: any SubprocessRunning) -> ContainerBackend {
    ContainerBackend(
      settings: settings,
      stateRoot: root,
      commands: commands,
      sanitizeReason: {
        $0
      },
      now: {
        ContinuousClock.now
      },
      supportedHost: {
        true
      }
    )
  }

  func response(
    for command: SubprocessCommand,
    history _: [SubprocessCommand]
  ) -> SubprocessResult {
    let arguments = command.arguments
    if arguments == ContainerInvocation.systemStatus() {
      return jsonCommandResult(#"{"status":"running"}"#)
    }
    if arguments == ContainerInvocation.systemVersion() {
      return jsonCommandResult(
        #"[{"version":"1.1.0","buildType":"release","commit":"5973b9c","appName":"container"}]"#
      )
    }
    if arguments == ContainerInvocation.listAll() {
      return jsonCommandResult("[]")
    }
    if arguments == ContainerInvocation.systemPropertyList() {
      return jsonCommandResult("{\"vminit\":{\"image\":\"\(initImage)\"}}")
    }
    if arguments == ContainerInvocation.inspectImage(settings.workloadImage.description) {
      return jsonCommandResult(
        """
        [{"configuration":{"name":"\(settings.workloadImage.description)",\
        "descriptor":{"digest":"\(inspectedDigest)"}}}]
        """
      )
    }
    if arguments.first == "run" && arguments.contains("--detach") {
      return commandResult(.exited(0), stdout: Data("canary-name".utf8))
    }
    if arguments.first == "inspect" {
      let name = arguments[1]
      return jsonCommandResult(
        """
        [{"configuration":{"id":"\(name)",\
        "image":{"reference":"\(settings.workloadImage.description)",\
        "descriptor":{"digest":"\(inspectedDigest)"}},\
        "labels":{"clawd.exec":"1"},"resources":{"cpus":4,"memoryInBytes":1073741824},\
        "readOnly":true,"useInit":true,"capAdd":[],"capDrop":["ALL"]},\
        "status":{"state":"running"}}]
        """
      )
    }
    if arguments.first == "exec" {
      return jsonCommandResult(guestProbe.json)
    }
    return commandResult(.exited(0))
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
  }
}

private enum MaintenanceFixtureError: Error {
  case missingIdentity
}
