import Foundation
import SwiftyJSON
import Utils

/// API collection from `my.fudan.edu.cn`.
/// This API collection has some duplicated functions, but it is 
/// preferred for better performance.
///
/// - Important:
///     ``login()`` should be called before invoking any API.
///
/// This API collection includes the following functions:
/// - Canteen
/// - ECard balance & spending history
/// - Electricity usage
public enum MyAPI {
    static let loginURL = URL(string: "https://my.fudan.edu.cn/")!

    public enum HistoryAccessError: Error { case verificationRequired }

    /// API for daily electricity usage
    /// - Returns: A list of ``ElectricityLog``, which contains a date and the electricity used in this date
    ///
    /// This API use data format prescribed in ``DateValue``
    public static func getElectricityLogs(allowLogin: Bool = true) async throws -> [ElectricityLog] {
        let url = URL(string: "https://my.fudan.edu.cn/data_tables/ykt_xszsqyydqk.json")!
        // a magical payload discovered by @singularity-s0
        let payload = "draw=1&columns%5B0%5D%5Bdata%5D=0&columns%5B0%5D%5Bname%5D=&columns%5B0%5D%5Bsearchable%5D=true&columns%5B0%5D%5Borderable%5D=false&columns%5B0%5D%5Bsearch%5D%5Bvalue%5D=&columns%5B0%5D%5Bsearch%5D%5Bregex%5D=false&columns%5B1%5D%5Bdata%5D=1&columns%5B1%5D%5Bname%5D=&columns%5B1%5D%5Bsearchable%5D=true&columns%5B1%5D%5Borderable%5D=false&columns%5B1%5D%5Bsearch%5D%5Bvalue%5D=&columns%5B1%5D%5Bsearch%5D%5Bregex%5D=false&start=0&length=10&search%5Bvalue%5D=&search%5Bregex%5D=false"
        let request = constructRequest(url, payload: payload.data(using: .utf8))
        let data = try await fetch(request, allowLogin: allowLogin)
        let dateValues = try decodeMyAPIResponse(data: data)
        return dateValues.map { dateValue in
            ElectricityLog(id: UUID(), date: dateValue.date, usage: dateValue.value)
        }
    }

    static func fetch(_ request: URLRequest, allowLogin: Bool) async throws -> Data {
        if allowLogin {
            return try await Authenticator.shared.authenticate(request, loginURL: loginURL)
        }
        let (body, response) = try await URLSession.campusSession.data(for: request)
        if response.url?.host == "id.fudan.edu.cn" || (response as? HTTPURLResponse)?.statusCode == 401 {
            throw HistoryAccessError.verificationRequired
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.url?.host == loginURL.host else { throw URLError(.badServerResponse) }
        return body
    }
    
    private static func decodeMyAPIResponse(data: Data) throws -> [DateValue] {
        guard let rows = try JSON(data: data)["data"].array else { throw URLError(.cannotParseResponse) }
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        return rows.compactMap { row in
            // Daily readings may include a time, and usage can be a JSON number or a string.
            let fields = row.arrayValue.suffix(2)
            guard fields.count == 2, let timestamp = fields.first?.string,
                  let date = dateFormatter.date(from: String(timestamp.prefix(10))),
                  let usage = fields.last, let value = Float(usage.stringValue) else {
                return nil
            }
            return DateValue(date: date, value: value)
        }
    }
    
    /// Struct used in multiple MyAPI responses, including electricity usage and ecard spending
    private struct DateValue: Codable {
        public let date: Date
        public let value: Float
    }
}
