import Testing

@testable import ClawCore

@Suite
struct CoderRequestTests {
  @Test(arguments: [
    CoderSource.githubRepository(url: "http://github.com/owner/project"),
    .githubRepository(url: "https://example.com/owner/project"),
    .githubRepository(url: "https://user@github.com/owner/project"),
    .githubRepository(url: "https://github.com/owner/project?token=value"),
    .githubRepository(url: "https://github.com/owner/project#readme"),
    .githubRepository(url: "https://github.com:443/owner/project"),
    .githubRepository(url: "https://github.com/owner/project/pulls"),
    .githubRepository(url: "https://github.com/owner/--upload-pack"),
    .githubRepository(url: "https://github.com/owner/%70roject"),
    .githubIssue(url: "https://github.com/owner/project/pull/12"),
    .githubIssue(url: "https://github.com/owner/project/issues/0"),
    .githubIssue(url: "https://github.com/owner/project/issues/+1"),
  ])
  func githubURLValidation(source: CoderSource) {
    // given
    let request = request(source: source, workspace: .separate)

    // when
    let validate = {
      try request.validated()
    }

    // then
    #expect(throws: CoderError.self) {
      try validate()
    }
  }
}

// MARK: - Requests

private extension CoderRequestTests {
  func request(
    source: CoderSource = .local(path: "/tmp/project"),
    task: String? = "Fix retry handling",
    workspace: CoderWorkspaceMode = .inPlace,
    startRef: String? = nil,
    deliverable: CoderDeliverable = .localChanges,
    baseBranch: String? = nil,
    instructions: String? = nil,
    publishExistingChanges: Bool = false
  ) -> CoderRequest {
    CoderRequest(
      source: source,
      task: task,
      workspace: workspace,
      startRef: startRef,
      deliverable: deliverable,
      baseBranch: baseBranch,
      instructions: instructions,
      publishExistingChanges: publishExistingChanges
    )
  }
}
