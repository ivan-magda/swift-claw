import ClawCore
import Foundation
import GRDB

extension ResetFixture {
  func clearTrialPointer() throws {
    try env.queue.write { db in
      try db.execute(
        sql: "UPDATE job_learning_state SET open_trial_id = NULL WHERE job_id = ?",
        arguments: [env.jobID]
      )
    }
  }

  func failResetAudit() throws {
    try env.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER fail_reset_audit BEFORE INSERT ON audit_events
          WHEN NEW.action = '\(AuditAction.learningReset.rawValue)'
          BEGIN SELECT RAISE(ABORT, 'forced reset audit failure'); END
          """
      )
    }
  }

  func allowResetAudit() throws {
    try env.queue.write { db in
      try db.execute(sql: "DROP TRIGGER fail_reset_audit")
    }
  }
}
