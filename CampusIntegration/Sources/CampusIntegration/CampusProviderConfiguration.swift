import Foundation
import ATrust
import CampusNetwork

/// University endpoints and app policy are assembled here, outside the vendor library.
enum CampusProviderConfiguration {
    static let native = try! ATrustConfiguration(
        gateway: URL(string: "https://vpn.fudan.edu.cn")!,
        identityHost: "id.fudan.edu.cn", oauthClientID: "vpn",
        keychainService: "io.github.danxi.campus.atrust", userAgent: "DanXi/2.4 CampusAccess",
        // Explicitly approved on 2026-12-01. Never learn or replace this pin at
        // runtime; it applies only to this node and port, not inner HTTPS.
        nodePins: ["175.186.248.37:441": ["2175CA3FCCE34BA8289ECDF0E64E65DA8DF87C5A7BB2817A98ED5F62CA0C29D6"]],
        allowsDestination: { host, port in
            guard let url = URL(string: "\(port == 80 ? "http" : "https")://\(host):\(port)") else { return false }
            return CampusHTTPClient.handles(url)
        })
}
