import Foundation

/// One key/value pair of a JSON object. A list of members (rather than a
/// dictionary) is used because the gateway signs the *bytes* of the request
/// body, so key order has to be exactly the order the reference client emits.
struct SangforJsonMember {
  let key: String
  let value: SangforJsonValue

  init(_ key: String, _ value: SangforJsonValue) {
    self.key = key
    self.value = value
  }
}

/// A JSON value with deterministic, insertion-ordered objects.
indirect enum SangforJsonValue {
  case string(String)
  case int(Int)
  case object([SangforJsonMember])


}

/// JSON writer that reproduces Dart's `jsonEncode` byte for byte.
///
/// The aTrust request signature is an HMAC over `utf8.encode(jsonEncode(map))`,
/// so any difference in escaping, spacing, or key order invalidates it. The
/// rules mirrored here are Dart's: no insignificant whitespace, `"`/`\` and the
/// five short control escapes, every other code point below U+0020 as a
/// lowercase `\u00xx`, and everything else (including U+007F and non-ASCII)
/// passed through as UTF-8.
enum SangforJsonEncoder {
  static func encode(_ value: SangforJsonValue) -> Data {
    var bytes = [UInt8]()
    write(value, into: &bytes)
    return Data(bytes)
  }

  static func encodeToBytes(_ value: SangforJsonValue) -> [UInt8] {
    var bytes = [UInt8]()
    write(value, into: &bytes)
    return bytes
  }

  private static func write(_ value: SangforJsonValue, into bytes: inout [UInt8]) {
    switch value {
    case .int(let number):
      bytes.append(contentsOf: Array(String(number).utf8))
    case .string(let text):
      writeString(text, into: &bytes)
    case .object(let members):
      bytes.append(UInt8(ascii: "{"))
      for (index, member) in members.enumerated() {
        if index > 0 { bytes.append(UInt8(ascii: ",")) }
        writeString(member.key, into: &bytes)
        bytes.append(UInt8(ascii: ":"))
        write(member.value, into: &bytes)
      }
      bytes.append(UInt8(ascii: "}"))
    }
  }

  private static func writeString(_ text: String, into bytes: inout [UInt8]) {
    bytes.append(UInt8(ascii: "\""))
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"":
        bytes.append(contentsOf: Array("\\\"".utf8))
      case "\\":
        bytes.append(contentsOf: Array("\\\\".utf8))
      case "\u{08}":
        bytes.append(contentsOf: Array("\\b".utf8))
      case "\u{09}":
        bytes.append(contentsOf: Array("\\t".utf8))
      case "\n":
        bytes.append(contentsOf: Array("\\n".utf8))
      case "\u{0c}":
        bytes.append(contentsOf: Array("\\f".utf8))
      case "\r":
        bytes.append(contentsOf: Array("\\r".utf8))
      default:
        if scalar.value < 0x20 {
          let escape = String(
            format: "\\u%04x",
            scalar.value
          )
          bytes.append(contentsOf: Array(escape.utf8))
        } else {
          var buffer = [UInt8](repeating: 0, count: 4)
          var count = 0
          UTF8.encode(scalar, into: { byte in
            if count < buffer.count { buffer[count] = byte }
            count += 1
          })
          bytes.append(contentsOf: buffer.prefix(count))
        }
      }
    }
    bytes.append(UInt8(ascii: "\""))
  }


}

/// Typed access to a decoded JSON document (responses from the gateway).
struct SangforJsonObject {
  let raw: [String: Any]

  init(_ raw: [String: Any]) {
    self.raw = raw
  }

  /// Parses UTF-8 [data] as a JSON object, or nil when it is not one.
  static func parse(_ data: Data) -> SangforJsonObject? {
    guard
      let object = try? JSONSerialization.jsonObject(with: data),
      let map = object as? [String: Any]
    else { return nil }
    return SangforJsonObject(map)
  }

  func string(_ key: String) -> String? {
    raw[key] as? String
  }

  func int(_ key: String) -> Int? {
    if let number = raw[key] as? Int { return number }
    if let number = raw[key] as? NSNumber { return number.intValue }
    if let text = raw[key] as? String { return Int(text) }
    return nil
  }

}
