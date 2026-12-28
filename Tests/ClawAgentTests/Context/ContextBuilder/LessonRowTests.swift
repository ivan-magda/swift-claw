import Foundation
import Testing

@testable import ClawAgent
@testable import ClawCore

/// The pinned lesson row: a job's frozen lessons reach the model as untrusted, fenced, whole data —
/// or the assembly fails. Substituting a truncated set would evaluate a hypothesis the binding
/// never froze, and emitting the row at the system tier would turn advisory data into authority.
@Suite("Lesson row")
struct LessonRowTests {
  @Test
  func lessonsRenderInsideTheFenceAndAreNeverSplitAcrossTiers() throws {
    // given — a set at the algorithm's per-lesson ceiling, and a workspace whose own untrusted
    // rows share the fence, so the assertion is about this row and not about being the only one
    let lessons = [
      String(repeating: "a", count: LessonSetLimits.maxLessonBytes),
      String(repeating: "b", count: LessonSetLimits.maxLessonBytes),
    ]
    let set = try LessonSet.canonical(jobID: 7, lessons: lessons)
    let builder = makeLessonBuilder(
      workspace: FakeWorkspace(files: [.user: .present("owner profile")])
    )

    // when
    let result = try builder.assemble(
      snapshot: lessonSnapshot(),
      sessionID: 1,
      origin: .scheduled,
      lessons: set
    )

    // then — one untrusted user message carries the whole set behind the label, and no system row
    // ever repeats it
    let untrusted = try #require(
      result.messages.first { message in
        message.role == .user
      }
    ).content
      .text
    #expect(untrusted.contains("label=\"\(ContextBuilder.lessonsLabel)\""))
    #expect(untrusted.contains(lessons[0]))
    #expect(untrusted.contains(lessons[1]))
    let system = try #require(
      result.messages.first { message in
        message.role == .system
      }
    )
    #expect(system.content.text.contains(lessons[0]) == false)
  }
}

private func makeLessonBuilder(
  workspace: FakeWorkspace = FakeWorkspace(),
  memoryStore: FakeMemoryStore = FakeMemoryStore(),
  budget: ContextBudget = .default
) -> ContextBuilder {
  ContextBuilder(
    systemPrompt: "system policy",
    proactiveSystemPrompt: "proactive policy",
    workspace: workspace,
    memoryStore: memoryStore,
    retriever: EmptyRetriever(),
    budget: budget,
    journalFiles: nil,
    journalPolicy: .disabled,
    now: {
      Date(timeIntervalSince1970: 0)
    }
  )
}

private func lessonSnapshot(isTainted: Bool = false) -> SessionContextSnapshot {
  SessionContextSnapshot(
    sessionKey: SessionKey.scheduledJob(id: 7),
    history: [StoredMessage(role: .user, content: "run the job", provenance: .trusted)],
    historyMessageIDs: [1],
    windowStartMessageID: 0,
    isTainted: isTainted,
    hasPrivateData: false
  )
}
