import Foundation

extension JSONDecoder {
    static var defaultDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // Reuse both formats within a response without sharing mutable state across requests.
        let seconds = ISO8601DateFormatter()
        seconds.formatOptions = [.withTimeZone, .withInternetDateTime]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withTimeZone, .withFractionalSeconds, .withInternetDateTime]

        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let dateString = try container.decode(String.self)
            
            if dateString.isEmpty {
                return Date(timeIntervalSince1970: 0)
            }
            
            var iso8601TimeString = dateString
            if !iso8601TimeString.contains("+") && !iso8601TimeString.contains("Z") {
                iso8601TimeString.append("+00:00") // add timezone manually
            }
            
            let formatter = iso8601TimeString.contains(".") ? fractional : seconds
            if let date = formatter.date(from: iso8601TimeString) {
                return date
            }
            
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Cannot decode date string \(dateString)")
        }
        return decoder
    }
}
