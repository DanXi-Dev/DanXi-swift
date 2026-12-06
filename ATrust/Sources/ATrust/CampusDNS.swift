import Foundation

/// DNS over the authenticated campus TCP tunnel, avoiding local fake-IP DNS.
enum CampusDNS {
    static func query(_ host: String) throws -> Data {
        let id = UInt16.random(in: 0...UInt16.max)
        var bytes = [UInt8(id >> 8), UInt8(id & 255), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in host.split(separator: ".", omittingEmptySubsequences: false) {
            let value = Array(label.utf8)
            guard (1...63).contains(value.count), value.allSatisfy({ $0 < 128 }) else { throw URLError(.badURL) }
            bytes.append(UInt8(value.count)); bytes.append(contentsOf: value)
        }
        bytes.append(contentsOf: [0, 0, 1, 0, 1])
        guard bytes.count <= 270 else { throw URLError(.badURL) }
        return Data(bytes)
    }

    static func addresses(_ response: Data, query: Data) throws -> (addresses: [String], ttl: Int) {
        let bytes = [UInt8](response), request = [UInt8](query)
        guard bytes.count >= 12, request.count >= 17, bytes[0...1] == request[0...1],
              bytes[2] & 0x80 != 0, bytes[2] & 0x7a == 0, bytes[3] & 0x0f == 0,
              bytes[4] == 0, bytes[5] == 1 else { throw URLError(.badServerResponse) }
        func number(_ offset: Int) -> Int { Int(bytes[offset]) * 256 + Int(bytes[offset + 1]) }
        func name(_ start: inout Int) throws -> String {
            var cursor = start, result: [String] = [], visited = Set<Int>(), jumped = false
            for _ in 0..<128 {
                guard cursor < bytes.count, visited.insert(cursor).inserted else { throw URLError(.badServerResponse) }
                let length = Int(bytes[cursor]); cursor += 1
                if length & 0xc0 == 0xc0 {
                    guard cursor < bytes.count else { throw URLError(.badServerResponse) }
                    if !jumped { start = cursor + 1; jumped = true }
                    cursor = (length & 63) * 256 + Int(bytes[cursor]); continue
                }
                guard length <= 63, cursor + length <= bytes.count else { throw URLError(.badServerResponse) }
                if length == 0 { if !jumped { start = cursor }; return result.joined(separator: ".").lowercased() }
                guard let label = String(bytes: bytes[cursor..<(cursor + length)], encoding: .ascii) else { throw URLError(.badServerResponse) }
                result.append(label); cursor += length
            }
            throw URLError(.badServerResponse)
        }
        var offset = 12
        let question = try name(&offset)
        let expectedQuestion = request[12...].dropLast(5)
        let actualLabels = question.split(separator: ".").flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) }
        guard actualLabels == Array(expectedQuestion), offset + 4 <= bytes.count, number(offset) == 1, number(offset + 2) == 1 else { throw URLError(.badServerResponse) }
        offset += 4
        let count = number(6)
        guard count <= 128 else { throw URLError(.badServerResponse) }
        var records: [(name: String, ip: String?, alias: String?, ttl: Int)] = []
        for _ in 0..<count {
            let owner = try name(&offset)
            guard offset + 10 <= bytes.count else { throw URLError(.badServerResponse) }
            let type = number(offset), family = number(offset + 2), length = number(offset + 8)
            let ttl = bytes[(offset + 4)..<(offset + 8)].reduce(0) { $0 * 256 + Int($1) }
            offset += 10
            guard offset + length <= bytes.count else { throw URLError(.badServerResponse) }
            if family == 1, type == 1, length == 4 {
                records.append((owner, bytes[offset..<(offset + 4)].map(String.init).joined(separator: "."), nil, ttl))
            } else if family == 1, type == 5 {
                var aliasOffset = offset
                let alias = try name(&aliasOffset)
                guard aliasOffset == offset + length else { throw URLError(.badServerResponse) }
                records.append((owner, nil, alias, ttl))
            }
            offset += length
        }
        var permitted = Set([question]), ttl = 300
        for _ in 0..<8 {
            for record in records where permitted.contains(record.name) {
                ttl = min(ttl, record.ttl)
                if let alias = record.alias { permitted.insert(alias) }
            }
        }
        return (records.filter { permitted.contains($0.name) }.compactMap(\.ip), max(0, ttl))
    }
}
