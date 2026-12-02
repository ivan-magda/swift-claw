import ClawCore
import Testing

@Suite
struct EnglishPluralTests {
  @Test(
    arguments: [
      (1, "step", nil, "1 step"),
      (0, "step", nil, "0 steps"),
      (2, "step", nil, "2 steps"),
      (1, "directory", "directories", "1 directory"),
      (2, "directory", "directories", "2 directories"),
    ] as [(Int, String, String?, String)]
  )
  func countedAgreesNounWithCount(
    count: Int,
    singular: String,
    plural: String?,
    expected: String
  ) {
    // when
    let phrase = EnglishPlural.counted(count, singular, plural: plural)

    // then
    #expect(phrase == expected)
  }
}
