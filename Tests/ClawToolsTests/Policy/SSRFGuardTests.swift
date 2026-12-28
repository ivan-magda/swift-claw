import ClawCore
import Foundation
import Testing

@testable import ClawTools

@Suite
struct SSRFGuardTests {
  // FR-T8's pinned refusal table — every row here is an address web_fetch must refuse.
  private static let blockedAddresses: [String] = [
    // loopback
    "127.0.0.1",
    "127.8.8.8",
    "::1",
    // RFC-1918
    "10.0.0.1",
    "10.255.255.255",
    "172.16.0.1",
    "172.31.255.254",
    "192.168.1.1",
    // link-local (incl. the cloud metadata endpoint) and v6 link-local
    "169.254.0.1",
    "169.254.169.254",
    "fe80::1",
    "febf::1",
    // CGNAT
    "100.64.0.1",
    "100.127.255.254",
    // ULA
    "fc00::1",
    "fdff::1",
    // unspecified
    "0.0.0.0",
    "::",
    // multicast / broadcast
    "224.0.0.1",
    "239.255.255.255",
    "255.255.255.255",
    "ff02::1",
    // reserved / documentation
    "192.0.2.1",
    "198.51.100.7",
    "203.0.113.9",
    "198.18.0.1",
    "240.0.0.1",
    "2001:db8::1",
    // IPv4-mapped IPv6 wrapping a private address (unwrapped and re-checked)
    "::ffff:127.0.0.1",
    "::ffff:10.0.0.1",
    "::ffff:192.168.0.1",
    "::ffff:169.254.169.254",
    // NAT64 (64:ff9b::/96) wrapping loopback / the cloud-metadata endpoint
    "64:ff9b::7f00:1",
    "64:ff9b::a9fe:a9fe",
    // IPv4-compatible ::a.b.c.d (deprecated) wrapping loopback / a private address
    "::127.0.0.1",
    "::10.0.0.1",
  ]

  @Test(arguments: blockedAddresses)
  func refusesNonPublicAddress(_ text: String) throws {
    // given
    let address = try #require(ResolvedAddress.parse(text), "unparseable fixture: \(text)")

    // when / then
    #expect(SSRFGuard.isPublic(address) == false, "\(text) must be refused")
  }
}
