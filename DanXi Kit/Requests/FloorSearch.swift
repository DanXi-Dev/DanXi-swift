import Foundation

public struct FloorSearchQuery: Hashable {
    public enum Mode: String { case fuzzy = "normal", accurate = "exact", advanced }
    public enum Scope: String { case all, main, reply }
    public enum TimeField: String { case created = "created_at", updated = "updated_at" }

    public static let timeZone = TimeZone(identifier: "Asia/Shanghai")!

    public var keyword: String
    public var mode: Mode
    public var scope: Scope
    public var timeField: TimeField
    /// Inclusive calendar days in Beijing time.
    public var dates: ClosedRange<Date>?

    public init(keyword: String, mode: Mode = .fuzzy, scope: Scope = .all,
                timeField: TimeField = .created, dates: ClosedRange<Date>? = nil) {
        self.keyword = keyword
        self.mode = mode
        self.scope = scope
        self.timeField = timeField
        self.dates = dates
    }

    func payload(cursor: String?) -> [String: Any] {
        var body: [String: Any] = ["search": keyword, "mode": mode.rawValue, "time_field": timeField.rawValue]
        if scope != .all { body["scope"] = scope.rawValue }
        if let cursor { body["cursor"] = cursor }
        if let dates {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = Self.timeZone
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = Self.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            body["from"] = formatter.string(from: dates.lowerBound)
            if let nextDay = calendar.date(byAdding: .day, value: 1, to: dates.upperBound) {
                body["before"] = formatter.string(from: nextDay)
            }
        }
        return body
    }
}

public struct FloorSearchPage: Decodable {
    public let items: [Floor]
    public let nextCursor: String
}

public enum FloorSearchError: Error {
    case invalidCursor
}

extension ForumAPI {
    public static func searchFloors(_ query: FloorSearchQuery, cursor: String? = nil) async throws -> FloorSearchPage {
        do {
            return try await requestWithResponse("/v2/floors/search", base: forumURL, payload: query.payload(cursor: cursor))
        } catch let error as HTTPError where cursor != nil && error.code == 400 {
            // The same query already succeeded. Its continuation may have expired.
            throw FloorSearchError.invalidCursor
        }
    }
}
