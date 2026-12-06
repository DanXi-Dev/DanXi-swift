import Foundation
import Darwin

struct ATrustResourcePlan {
    let table: ATrustRouteTable
    let nodes: [String: [ATrustNodeEndpoint]]
    let majorGroup: String
    let dns: [String: [String]]
    let resolvers: [String]

    init(_ session: ATrustSession) throws {
        let resources = try JSONSerialization.jsonObject(with: session.resourceData) as? [String: Any] ?? [:]
        let client = ((resources["sdpPolicy"] as? [String: Any])?["data"] as? [String: Any])?["clientOption"] as? [String: Any] ?? [:]
        let firstOption = client["dnsOption"] as? [String: Any] ?? [:]
        let dnsOption = (firstOption["firstDNS"] as? String)?.isEmpty == false ? firstOption : client["dnsOptionV2"] as? [String: Any] ?? [:]
        resolvers = [dnsOption["firstDNS"], dnsOption["secondDNS"]].compactMap { $0 as? String }.filter { SangforAddressBytes.ipv4($0) != nil }
        let appList = (resources["appList"] as? [String: Any])?["data"] as? [String: Any] ?? [:]
        let groups = appList["appInfo"] as? [[String: Any]] ?? []
        let apps = groups.flatMap { $0["apps"] as? [[String: Any]] ?? [] }
        let config = appList["config"] as? [String: Any] ?? [:]
        let nodeConfig = config["nodeGroupConf"] as? [String: Any] ?? [:]
        majorGroup = (nodeConfig["majorNodeGroup"] as? [String: Any])?["id"] as? String ?? ""
        var nodes: [String: [ATrustNodeEndpoint]] = [:]
        for group in nodeConfig["nodeGroupList"] as? [[String: Any]] ?? [] {
            guard let id = group["id"] as? String else { continue }
            for item in group["addressInfo"] as? [[String: Any]] ?? [] {
                guard (item["type"] as? String)?.lowercased() == "wan", let address = item["address"] as? String,
                      let endpoint = ATrustNodeEndpoint(address.replacingOccurrences(of: "{{sdpcHost}}", with: session.configuration.gateway.host!)),
                      (1...65535).contains(endpoint.port) else { continue }
                nodes[id, default: []].append(endpoint)
            }
        }
        self.nodes = nodes
        var routes: [ATrustRoute] = [], dns: [String: [String]] = [:]
        for app in apps where app["accessModel"] as? String == "L3VPN" {
            guard let id = app["id"] as? String, let group = app["nodeGroupId"] as? String else { continue }
            for address in app["addressList"] as? [[String: Any]] ?? [] {
                guard let host = address["host"] as? String, let proto = address["protocol"] as? String,
                      ["tcp", "all"].contains(proto), let ports = address["port"] as? String else { continue }
                let split = ports.split(separator: "-").compactMap { Int($0) }
                guard (1...2).contains(split.count), let first = split.first, let last = split.last,
                      first >= 1, last <= 65535, first <= last else { continue }
                let range = host.split(separator: "-")
                let normalized = range.count == 2 && range.allSatisfy { SangforAddressBytes.ipv4(String($0)) != nil }
                    ? range.joined(separator: "~") : host.lowercased()
                routes.append(ATrustRoute(host: normalized, protocolName: proto, portMin: first, portMax: last,
                    appId: id, nodeGroupId: group,
                    enableTcpPrefL3: app["enableTCPPrefL3"] as? Bool ?? false))
                if let ips = address["ip"] as? [String] { dns[host.lowercased()] = ips }
            }
        }
        table = ATrustRouteTable(routes: routes)
        self.dns = dns
    }

    func target(host: String, port: Int, resolved: [String]? = nil) throws -> (route: ATrustRoute, dialHost: String, node: ATrustNodeEndpoint) {
        var route = table.matchTcp(destinationHost: host, port: port)
        var dialHost = host
        if route == nil {
            for ip in resolved ?? dns[host] ?? Self.resolveIPv4(host) {
                if let match = table.matchTcp(destinationHost: ip, port: port) {
                    route = match
                    // Use the address resolved through campus DNS for an IP
                    // resource; inner HTTPS still verifies the original name.
                    dialHost = ip
                    break
                }
            }
        }
        guard let route, let node = (nodes[route.nodeGroupId] ?? nodes[majorGroup])?.first else {
            throw ATrustFailure.unauthorizedResource
        }
        return (route, dialHost, node)
    }

    static func resolveIPv4(_ host: String) -> [String] {
        if SangforAddressBytes.ipv4(host) != nil { return [host] }
        var hints = addrinfo(), result: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, nil, &hints, &result) == 0 else { return [] }
        defer { if let result { freeaddrinfo(result) } }
        var pointer = result, addresses: [String] = []
        while let node = pointer {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(node.pointee.ai_addr, node.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: buffer))
            }
            pointer = node.pointee.ai_next
        }
        return addresses
    }
}
