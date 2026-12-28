import ClawCore
import Foundation
import Testing

@testable import ClawExec

@Suite
struct ContainerInvocationTests {
  @Test
  func runArgvCannotEmitForbiddenExposureFlagsOrAmbientMounts() throws {
    // given
    let arguments = ContainerInvocation.run(
      context: ContainerLaunchContext(
        identity: try fixedIdentity(),
        scratchPath: "/approved-scratch",
        settings: try sandboxSettings(),
        initImage: "ghcr.io/apple/containerization/vminit:1.1.0"
      ),
      cidFilePath: "/control/run.cid",
      language: .python,
      network: false
    )
    let forbidden = ["--cap-add", "--volume", "-v", "--publish", "-p", "--ssh"]

    // when
    let joined = arguments.joined(separator: " ")

    // then
    #expect(
      forbidden.allSatisfy {
        !arguments.contains($0)
      }
    )
    #expect(!joined.contains(FileManager.default.homeDirectoryForCurrentUser.path))
    #expect(
      arguments.filter {
        $0 == "--mount"
      }.count == 1
    )
    #expect(arguments.contains("type=bind,source=/approved-scratch,target=/work,readonly"))
    #expect(arguments.containsSubsequence(["--network", "none"]))
    #expect(arguments.contains("--no-dns"))
    #expect(arguments.containsSubsequence(["--cap-drop", "ALL"]))
    #expect(arguments.contains("--read-only"))
  }
}

extension Array where Element: Equatable {
  fileprivate func containsSubsequence(_ subsequence: [Element]) -> Bool {
    guard !subsequence.isEmpty, subsequence.count <= count else {
      return false
    }
    return indices.dropLast(subsequence.count - 1).contains { index in
      Array(self[index..<(index + subsequence.count)]) == subsequence
    }
  }
}
