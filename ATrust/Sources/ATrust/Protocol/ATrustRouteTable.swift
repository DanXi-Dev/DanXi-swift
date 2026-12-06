import Foundation

/// One routed resource as the gateway publishes it.
struct ATrustRoute: Equatable {
  let host: String
  /// `tcp`, `udp`, or `all`; the JSON key is `protocol`.
  let protocolName: String
  let portMin: Int
  let portMax: Int
  let appId: String
  let nodeGroupId: String
  let enableTcpPrefL3: Bool

}

/// A node endpoint: `host:port`, or `[host]:port` for IPv6.
struct ATrustNodeEndpoint: Equatable {
  let host: String
  let port: Int

  /// Parses `host:port`, defaulting to 441 like the reference client.
  init?(_ text: String) {
    if text.hasPrefix("[") {
      guard let close = text.firstIndex(of: "]") else { return nil }
      host = String(text[text.index(after: text.startIndex)..<close])
      let rest = text[text.index(after: close)...]
      if rest.isEmpty {
        port = 441
      } else if rest.hasPrefix(":"), let parsed = Int(rest.dropFirst()) {
        port = parsed
      } else {
        return nil
      }
      return
    }
    guard let colon = text.lastIndex(of: ":") else {
      host = text
      port = 441
      return
    }
    guard let parsed = Int(text[text.index(after: colon)...]) else { return nil }
    host = String(text[..<colon])
    port = parsed
  }

  init(host: String, port: Int) {
    self.host = host
    self.port = port
  }
}

/// Route matching for the tunnel data plane, mirroring the reference client.
struct ATrustRouteTable {
  let routes: [ATrustRoute]

  init(routes: [ATrustRoute]) {
    self.routes = routes
  }

  /// Only TCP resources authorized for the TCP tunnel may match.
  func matchTcp(destinationHost: String, port: Int) -> ATrustRoute? {
    routes.first { route in
      guard ["all", "tcp"].contains(route.protocolName), !route.enableTcpPrefL3,
            (route.portMin...route.portMax).contains(port) else { return false }
      return SangforAddressBytes.ipv4(destinationHost) != nil
        ? Self.hostCovers(route.host, address: destinationHost)
        : Self.domainCovers(route.host, host: destinationHost)
    }
  }

  /// True when [host] (an address, CIDR, or `min~max` range) covers [address].
  static func hostCovers(_ host: String, address: String) -> Bool {
    if host.contains("/") {
      let parts = host.split(separator: "/")
      guard parts.count == 2,
        let base = ipv4Value(String(parts[0])),
        let prefix = Int(parts[1]),
        let destination = ipv4Value(address),
        (0...32).contains(prefix)
      else { return false }
      if prefix == 0 { return true }
      let mask: UInt32 = prefix == 32
        ? 0xffff_ffff
        : 0xffff_ffff << UInt32(32 - prefix)
      return base & mask == destination & mask
    }
    if host.contains("~") {
      let bounds = host.split(separator: "~")
      guard bounds.count == 2,
        let low = ipv4Value(String(bounds[0])),
        let high = ipv4Value(String(bounds[1])),
        let destination = ipv4Value(address)
      else { return false }
      return destination >= low && destination <= high
    }
    if ipv4Value(host) != nil { return host == address }
    return false
  }

  /// True when a literal or wildcard domain pattern covers [host].
  static func domainCovers(_ pattern: String, host: String) -> Bool {
    var pattern = pattern.trimmingCharacters(in: .whitespaces)
    if pattern.hasPrefix("*.") { pattern = String(pattern.dropFirst(1)) }
    if pattern.contains("*") { return false }
    if pattern.isEmpty { return false }
    if pattern.hasPrefix(".") { return host.hasSuffix(pattern) }
    return host == pattern
  }

  static func ipv4Value(_ text: String) -> UInt32? {
    guard let bytes = SangforAddressBytes.ipv4(text) else { return nil }
    return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16
      | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
  }
}
