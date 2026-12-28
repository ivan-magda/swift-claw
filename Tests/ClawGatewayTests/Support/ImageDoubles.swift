import Foundation

/// Canned image bodies for tests that need "a real image" and do not care which one.
enum ImageFixtures {
  /// The shortest body `ImageMediaType.sniff` accepts as a JPEG.
  static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
}
