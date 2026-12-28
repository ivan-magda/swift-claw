import GRDB

/// Schema reads and constraint matching shared by the migration suites.
enum SchemaInspection {
  static func columnNames(_ reader: some DatabaseReader, table: String) throws -> [String] {
    try reader.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))").map { row in
        row["name"] as String
      }
    }
  }
}
