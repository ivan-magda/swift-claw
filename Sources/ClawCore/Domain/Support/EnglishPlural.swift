/// English count phrases for owner-facing text: "1 step", "0 steps", "2 directories".
public enum EnglishPlural {
  /// The count followed by the noun in the form that agrees with it.
  ///
  /// - Parameter plural: The plural form; `nil` appends "s" to `singular`.
  public static func counted(_ count: Int, _ singular: String, plural: String? = nil) -> String {
    let noun = count == 1 ? singular : plural ?? "\(singular)s"
    return "\(count) \(noun)"
  }
}
