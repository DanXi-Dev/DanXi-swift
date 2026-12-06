import Foundation

// Minimal types required by the upstream TCP protocol encoder. This app does
// not claim that its process has passed a vendor endpoint-security check.
enum SangforProtocolError: Error {
    case invalidLength(String), unexpectedMarker(String), truncated(String), unsupportedAddressType(UInt8)
}
enum ATrustL3Protocol {
    static func bigEndian16(_ value: UInt16) -> Data { Data([UInt8(value >> 8), UInt8(value & 255)]) }
}
struct ATrustProcessInfo {
    let name: String
    let path: String
    let fingerprint: String
    let version: String
    let platform: String
    func jsonValue() -> SangforJsonValue {
        .object([
            SangforJsonMember("name", .string(name)),
            SangforJsonMember("digital_signature", .string("")),
            SangforJsonMember("platform", .string(platform)),
            SangforJsonMember("fingerprint", .string(fingerprint)),
            SangforJsonMember("description", .string(name)),
            SangforJsonMember("path", .string(path)),
            SangforJsonMember("version", .string(version)),
            // Ordinary app process, outside the vendor's isolated workspace.
            SangforJsonMember("security_env", .string("normal"))
        ])
    }
}
