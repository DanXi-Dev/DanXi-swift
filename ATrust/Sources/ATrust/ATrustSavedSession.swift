import Foundation

/// Persists gateway cookies, including session cookies, across app launches.
/// The gateway still decides whether the restored session is valid.
struct ATrustSavedSession: Codable {
    let deviceID: String
    let cookies: [Cookie]

    struct Cookie: Codable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let expires: Date?
        let secure: Bool?
        let httpOnly: Bool?

        init(_ cookie: HTTPCookie) {
            name = cookie.name; value = cookie.value; domain = cookie.domain; path = cookie.path
            expires = cookie.expiresDate; secure = cookie.isSecure; httpOnly = cookie.isHTTPOnly
        }

        func restore(host: String, now: Date) -> HTTPCookie? {
            guard Self.matches(domain, host: host), expires.map({ $0 > now }) ?? true else { return nil }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: value, .domain: domain, .path: path,
            ]
            // Older saves had no flags and restored every cookie as secure.
            if secure ?? true { properties[.secure] = "TRUE" }
            if httpOnly == true { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let expires { properties[.expires] = expires }
            return HTTPCookie(properties: properties)
        }

        static func matches(_ domain: String, host: String) -> Bool {
            let domain = domain.lowercased(), host = host.lowercased()
            let scopedDomain = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            return host == scopedDomain || domain.hasPrefix(".") && host.hasSuffix("." + scopedDomain)
        }
    }

    static func encode(deviceID: String, storage: HTTPCookieStorage?, gateway: URL) throws -> Data {
        // cookies(for: gateway) selects only cookies matching the root path and
        // silently drops /passport or /controller cookies needed after restart.
        let cookies = (storage?.cookies ?? []).filter { Cookie.matches($0.domain, host: gateway.host!) }
        return try JSONEncoder().encode(Self(deviceID: deviceID, cookies: cookies.map(Cookie.init)))
    }

    static func restore(_ data: Data, deviceID: String, storage: HTTPCookieStorage?, gateway: URL, now: Date = Date()) throws {
        let saved: Self
        do { saved = try JSONDecoder().decode(Self.self, from: data) }
        catch { throw ATrustFailure.invalidResponse("saved state") }
        guard saved.deviceID == deviceID else { throw ATrustFailure.invalidResponse("saved device") }
        for cookie in saved.cookies.compactMap({ $0.restore(host: gateway.host!, now: now) }) {
            storage?.setCookie(cookie)
        }
    }
}
