import Foundation

/// Removal only. Keep retired provider names isolated here until this upgrade
/// migration can be dropped. Never touch UIS or community credentials/cookies.
public enum LegacyStateMigration {
    public static func run(defaults: UserDefaults = .standard, cookies: HTTPCookieStorage = .shared) {
        let marker = "campus-network-retired-state-removed-v1"
        guard !defaults.bool(forKey: marker) else { return }
        for key in ["enable-webvpn", "community-route-mode", "webvpn-cookies"] {
            defaults.removeObject(forKey: key)
        }
        for cookie in cookies.cookies ?? [] {
            if cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == "webvpn.fudan.edu.cn" {
                cookies.deleteCookie(cookie)
            }
        }
        defaults.set(true, forKey: marker)
    }
}
