import Foundation

public actor ClassroomStore: ClearableStorage {
    public static let shared = ClassroomStore()

    private var classroomsCache: [ClassroomQuery: [Classroom]] = [:]

    public func getClassrooms(for query: ClassroomQuery, refresh: Bool = false) async throws -> [Classroom] {
        if !refresh, let classrooms = classroomsCache[query] {
            return classrooms
        }

        let classrooms = try await ClassroomAPI.getClassrooms(for: query)
        classroomsCache[query] = classrooms
        return classrooms
    }

    public func clearCache() {
        classroomsCache = [:]
    }

    public func setupPreview(_ cache: [Building: [Classroom]], date: Date = .now) {
        for (building, classrooms) in cache {
            classroomsCache[ClassroomQuery(building: building, date: date)] = classrooms
        }
    }
}

/// The classroom service uses the calendar day in Shanghai, even when the device is abroad.
public enum ClassroomDates {
    public static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    /// Yesterday through 14 days from today, inclusive, in Shanghai time.
    public static func selectableDates(relativeTo now: Date = .now) -> ClosedRange<Date> {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 14, to: today) ?? today
        return start...end
    }

    public static func validSelection(_ date: Date, relativeTo now: Date = .now) -> Date {
        let day = calendar.startOfDay(for: date)
        return selectableDates(relativeTo: now).contains(day) ? day : calendar.startOfDay(for: now)
    }
}

/// A schedule request and its cache key identify one building on one Shanghai day.
public struct ClassroomQuery: Hashable {
    public let building: Building
    public let date: Date

    public init(building: Building, date: Date = .now) {
        self.building = building
        self.date = ClassroomDates.calendar.startOfDay(for: date)
    }
}
