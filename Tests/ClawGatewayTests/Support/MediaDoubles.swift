import ClawCore
import ClawTestSupport
import Foundation

/// A download can be cancelled on its first attempt and succeed on redelivery.
actor StubMediaFetcher: MediaFetching {
  private struct FetchFailed: Error {}

  private let bytes: Data
  private let parkFirst: AsyncGate?
  private(set) var didFetch = false

  init(bytes: Data = Data("OggS".utf8), parkFirst: AsyncGate? = nil) {
    self.bytes = bytes
    self.parkFirst = parkFirst
  }

  func downloadFile(fileID: String, maxBytes: Int) async throws -> Data {
    let first = !didFetch
    didFetch = true
    if first, let parkFirst {
      parkFirst.open()
      await suspendUntilCancelled()
      throw FetchFailed()
    }
    return bytes
  }
}
