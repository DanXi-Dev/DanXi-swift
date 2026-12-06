import Foundation
import Security
import SwiftSoup

enum UISProtocol {
    static let origin = URL(string: "https://id.fudan.edu.cn")!

    static func qrImage(_ source: String) throws -> Data {
        guard source.utf8.count <= 1024 * 1024,
              let comma = source.firstIndex(of: ","),
              ["data:image/png;base64", "data:image/jpeg;base64", "data:image/gif;base64"].contains(String(source[..<comma]).lowercased()),
              let bytes = Data(base64Encoded: String(source[source.index(after: comma)...])), !bytes.isEmpty else {
            throw UISFailure.invalidQRImage
        }
        // Do not fetch arbitrary remote image URLs or execute SVG/HTML here.
        return bytes
    }

    static func isIdentityURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == origin.host && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil
    }

    static func scalar(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }

    static func code(_ value: [String: Any]) -> Int { Int(scalar(value["code"]) ?? "") ?? -1 }

    static func parameters(_ url: URL) throws -> (lck: String, entity: String) {
        guard isIdentityURL(url), let fragment = url.fragment,
              let components = URLComponents(string: origin.absoluteString + fragment),
              let query = components.queryItems,
              let lck = query.first(where: { $0.name == "lck" })?.value, !lck.isEmpty,
              let entity = query.first(where: { $0.name == "entityId" })?.value, !entity.isEmpty else {
            throw UISFailure.incompatible("login parameters")
        }
        return (lck, entity)
    }

    static func form(_ data: Data) throws -> URLRequest? {
        let document = try SwiftSoup.parse(String(decoding: data, as: UTF8.self))
        guard let form = try document.getElementById("logon"),
              let url = URL(string: try form.attr("action"), relativeTo: origin)?.absoluteURL else { return nil }
        let fields = try form.select("input[name]").array().map {
            URLQueryItem(name: try $0.attr("name"), value: try $0.attr("value"))
        }
        guard !fields.isEmpty else { throw UISFailure.incompatible("login result") }
        var request = URLRequest(url: url)
        if try form.attr("method").lowercased() == "post" {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = encodedForm(fields)
        } else {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.queryItems = (components.queryItems ?? []) + fields
            request.url = components.url
        }
        return request
    }

    static func encodedForm(_ fields: [URLQueryItem]) -> Data {
        var components = URLComponents(); components.queryItems = fields
        // '+' means space in a form body; URLComponents leaves it unescaped.
        return Data((components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    }

    static func encrypt(password: String, publicKey: String) throws -> String {
        let encoded = publicKey.replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
        guard let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else {
            throw UISFailure.incompatible("public key")
        }
        // Security accepts the RSA PKCS#1 sequence. getJsPublicKey returns SPKI.
        let keyBytes = try rsaSequence(bytes)
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(keyBytes as CFData, attributes as CFDictionary, nil),
              SecKeyIsAlgorithmSupported(key, .encrypt, .rsaEncryptionPKCS1),
              let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, Data(password.utf8) as CFData, nil) else {
            throw UISFailure.incompatible("password encryption")
        }
        return (cipher as Data).base64EncodedString()
    }

    static func rsaSequence(_ bytes: Data) throws -> Data {
        let bytes = [UInt8](bytes)
        func item(_ index: inout Int, tag: UInt8, limit: Int) throws -> Range<Int> {
            guard index + 2 <= limit, bytes[index] == tag else { throw UISFailure.incompatible("public key DER") }
            index += 1
            var length = Int(bytes[index]); index += 1
            if length & 128 != 0 {
                let count = length & 127
                guard (1...4).contains(count), index + count <= limit else { throw UISFailure.incompatible("public key DER") }
                length = 0
                for _ in 0..<count { length = length * 256 + Int(bytes[index]); index += 1 }
            }
            guard length <= limit - index else { throw UISFailure.incompatible("public key DER") }
            let result = index..<(index + length); index += length; return result
        }
        var index = 0
        let outer = try item(&index, tag: 0x30, limit: bytes.count)
        guard index == bytes.count, !outer.isEmpty else { throw UISFailure.incompatible("public key DER") }
        index = outer.lowerBound
        if bytes[index] == 0x02 { return Data(bytes) }
        _ = try item(&index, tag: 0x30, limit: outer.upperBound)
        let bitString = try item(&index, tag: 0x03, limit: outer.upperBound)
        guard bitString.count > 1, bytes[bitString.lowerBound] == 0 else { throw UISFailure.incompatible("public key DER") }
        return Data(bytes[(bitString.lowerBound + 1)..<bitString.upperBound])
    }
}
