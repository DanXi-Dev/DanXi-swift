import SwiftUI
#if !os(watchOS)
import EventKit
import Disk
#endif
import Utils

public class CourseModel: ObservableObject {
    
    // MARK: - Factory Methods
    
    /// Factory constructor for graduate student to create a new model from network
    /// - Returns: A new model loaded from network
    public static func freshLoadForGraduate() async throws -> CourseModel {
        let (courses, currentSemester) = try await GraduateCourseStore.shared.getRefreshedCourses()
        let week = computeWeekOffset(from: currentSemester.startDate, courses: courses)
        let model = CourseModel(studentType: .grad, courses: courses, semester: currentSemester, semesters: [], week: week)
        model.refreshCache()
        return model
    }
    
    /// Factory constructor for undergraduate student to create a new model from network
    /// - Returns: A new model loaded from network
    public static func freshLoadForUndergraduate() async throws -> CourseModel {
        let (semesters, currentSemesterFromServer) = try await UndergraduateCourseStore.shared.getRefreshedSemesters()
        guard !semesters.isEmpty else {
            let description = String(localized: "Semester list is empty", bundle: .module)
            throw LocatableError(description)
        }
        let currentSemester = currentSemesterFromServer ?? semesters.last! // this force unwrap cannot fail, as semesters is checked to be not empty.

        let courses = try await UndergraduateCourseStore.shared.getRefreshedCourses(semester: currentSemester)
        let startDate = currentSemester.startDate
        let week = computeWeekOffset(from: startDate, courses: courses)
        let model = CourseModel(studentType: .undergrad, courses: courses, semester: currentSemester, semesters: semesters, week: week)
        model.refreshCache()
        return model
    }
    
    /// Factory constructor for recreatng a model from local cache
    /// - Parameter studentType: the type of the student. If it's not matched with cache, it will return `nil` and invalidate cache.
    /// - Returns: A model recreated from local cache
    public static func loadCache(for studentType: StudentType) throws -> CourseModel? {
        // for preview purpose
        if let cache = try? Disk.retrieve("preview/fdutools/course-model.json", from: .applicationSupport, as: CourseModelCache.self) {
            return CourseModel(cache: cache, week: 1)
        }
        
        guard let cache = CourseModelCacheStore.shared.load() else {
            return nil
        }
        
        guard cache.studentType == studentType else {
            CourseModelCacheStore.shared.remove()
            return nil
        }

        let reconciledCache = reconcileCache(cache)
        let week = computeWeekOffset(from: reconciledCache.semester.startDate, courses: reconciledCache.courses)
        return CourseModel(cache: reconciledCache, week: week)
    }
    
    public func getConflictingCourses() -> [Course]? {
        var codes = Set<String>(CourseSettings.shared.hiddenCourses)
        let conflicts = courses.filter { course in
            guard !codes.contains(course.code) else { return false }
            if courses.contains(where: { other in
                guard studentType != .undergrad || course.code != other.code else { return false }
                return course.id != other.id && course.conflicts(with: other) && !CourseSettings.shared.hiddenCourses.contains(other.code)
            }) {
                codes.insert(course.code)
                return true
            }
            else{
                return false
            }
        }
        return conflicts.isEmpty ? nil : conflicts
    }
    
    // MARK: - Initializers
    
    init(studentType: StudentType, courses: [Course], semester: Semester, semesters: [Semester], week: Int) {
        self.studentType = studentType
        self.courses = courses
        self.semester = semester
        self.semesters = semesters
        self.week = week
    }
    
    init(cache: CourseModelCache, week: Int) {
        self.studentType = cache.studentType
        self.courses = cache.courses
        self.semester = cache.semester
        self.semesters = cache.semesters
        self.week = week
    }
    
    // MARK: - Source of Truth
    
    let studentType: StudentType
    @Published public var courses: [Course]
    @Published public var semester: Semester
    @Published public var semesters: [Semester]
    @Published public var week: Int
    @Published public var networkError: Error? = nil
    
    // MARK: - Computed Property
    
    public var filteredSemsters: [Semester] {
        let currentYear = Calendar.current.component(.year, from: Date())
        
        var filtered = semesters.filter({ $0.year > currentYear - 5 && $0.year <= currentYear })
        if !filtered.contains(where: { $0 == semester }) {
            filtered.append(semester)
        }
        
        return filtered.sorted()
    }
    
    public var weekRange: ClosedRange<Int> {
        if let max = courses.compactMap({ $0.onWeeks.max() }).max(),
           let min = courses.compactMap({ $0.onWeeks.min() }).min() {
            return min...max
        }
        
        return 1...1
    }
    
    public var weekStart: Date? {
        guard let semesterStartDate = self.semester.startDate else {
            return nil
        }
        let calendar = Calendar.current
        let dateComponents = DateComponents(weekOfYear: week - 1)
        return calendar.date(byAdding: dateComponents, to: semesterStartDate)
    }
    
    public var coursesInThisWeek: [Course] {
        courses.filter { course in
            !CourseSettings.shared.hiddenCourses.contains(course.code) && course.onWeeks.contains(week)
        }
    }
    
    // MARK: - Model Update
    
    /// Work to be done after semester is changed.
    ///
    /// - Important: For graduate timetables, UI should not call this method.
    @MainActor public func updateSemester() async {
        guard studentType == .undergrad else {
            return
        }
        if let resolved = semesters.first(where: { $0 == semester }), semester.startDate == nil {
            semester.startDate = resolved.startDate
        }
        semester.startDate = SemesterStartDateStore.shared.resolveStartDate(
            for: .undergrad,
            semesterId: semester.semesterId,
            serverStartDate: nil,
            cachedStartDate: semester.startDate,
            configStartDate: ConfigurationCenter.configuration.semesterStartDate[semester.semesterId]
        )
        if let idx = semesters.firstIndex(of: semester), semesters[idx].startDate == nil, let startDate = semester.startDate {
            semesters[idx].startDate = startDate
        }

        courses = []
        do {
            courses = try await UndergraduateCourseStore.shared.getCachedCourses(semester: semester)
            week = computeWeekOffset(from: semester.startDate, courses: courses)
            refreshCache()
        } catch {
            networkError = error
        }
    }
    
    
    /// Refresh courses in current semester and refresh semesters list.
    ///
    /// - Important: For graduate timetables, UI should not call this method.
    @MainActor public func refresh() async {
        guard studentType == .undergrad else {
            return
        }
        let previousSemester = semester
        let previousSemesters = semesters
        do {
            let refreshedCourses = try await UndergraduateCourseStore.shared.getRefreshedCourses(semester: semester)
            let (fetchedSemesters, currentSemester) = try await UndergraduateCourseStore.shared.getRefreshedSemesters()
            guard !fetchedSemesters.isEmpty else {
                let description = String(localized: "Semester list is empty", bundle: .module)
                throw LocatableError(description)
            }

            let mergedSemesters = Self.mergeUndergraduateSemesters(
                fetched: fetchedSemesters,
                previousSemesters: previousSemesters,
                previousSelectedSemester: previousSemester
            )
            let updatedSemester: Semester
            if let matched = mergedSemesters.first(where: { $0 == previousSemester }) {
                updatedSemester = matched
            } else if let currentSemester,
                      let matchedCurrent = mergedSemesters.first(where: { $0 == currentSemester }) {
                updatedSemester = matchedCurrent
            } else {
                updatedSemester = mergedSemesters.last! // force unwrap is safe as fetchedSemesters is checked not empty
            }

            courses = refreshedCourses
            semesters = mergedSemesters
            semester = updatedSemester
            updateWeekAfterRefresh(previousSemester: previousSemester)
            refreshCache()
        } catch {
            networkError = error
        }
    }

    /// Refresh graduate courses.
    @MainActor public func refreshForGraduate() async {
        let previousSemester = semester
        do {
            guard studentType == .grad else {
                throw LocatableError()
            }
            let (courses, fetchedSemester) = try await GraduateCourseStore.shared.getRefreshedCourses()
            var updatedSemester = GraduateCourseStore.reconcileSemester(
                fetchedSemester,
                previousSemester: previousSemester
            )
            if updatedSemester.startDate == nil,
               updatedSemester == previousSemester,
               let preservedStartDate = previousSemester.startDate {
                updatedSemester.startDate = preservedStartDate
            }
            if let preservedStartDate = updatedSemester.startDate,
               fetchedSemester.startDate == nil {
                await GraduateCourseStore.shared.updateSemesterStartDate(preservedStartDate, for: updatedSemester)
            }

            self.courses = courses
            self.semester = updatedSemester
            self.semesters = []
            updateWeekAfterRefresh(previousSemester: previousSemester)
            refreshCache()
        } catch {
            networkError = error
        }
    }
    
    /// The semester start date received from server might be incorrect. This method support user to manually set the start date.
    public func manualResetSemesterStartDate(startDate: Date) {
        let normalizedDate = Calendar.current.startOfDay(for: startDate)
        semester.startDate = normalizedDate
        if let idx = semesters.firstIndex(of: semester) {
            semesters[idx].startDate = normalizedDate
        }
        week = computeWeekOffset(from: normalizedDate, courses: courses)

        let currentSemester = semester
        let currentStudentType = studentType
        SemesterStartDateStore.shared.setManualStartDate(
            normalizedDate,
            for: currentStudentType,
            semesterId: currentSemester.semesterId
        )
        refreshCache(sync: true)

        Task {
            switch currentStudentType {
            case .undergrad:
                await UndergraduateCourseStore.shared.updateSemesterStartDate(
                    normalizedDate,
                    for: currentSemester.semesterId
                )
            case .grad:
                await GraduateCourseStore.shared.updateSemesterStartDate(
                    normalizedDate,
                    for: currentSemester
                )
            case .staff:
                break
            }
        }
    }
    
    
    /// An internal method that persists data to disk when model updates.
    func refreshCache(sync: Bool = false) {
        let cache = CourseModelCache(
            studentType: studentType,
            courses: courses,
            semester: semester,
            semesters: studentType == .grad ? [] : semesters
        )
        CourseModelCacheStore.shared.save(cache, sync: sync)
    }

    private func updateWeekAfterRefresh(previousSemester: Semester) {
        if semester != previousSemester || (previousSemester.startDate == nil && semester.startDate != nil) {
            week = computeWeekOffset(from: semester.startDate, courses: courses)
        } else {
            let range = weekRange
            if week < range.lowerBound {
                week = range.lowerBound
            } else if week > range.upperBound {
                week = range.upperBound
            }
        }
    }

    static func mergeUndergraduateSemesters(
        fetched: [Semester],
        previousSemesters: [Semester],
        previousSelectedSemester: Semester?,
        startDateStore: SemesterStartDateStore = .shared,
        configStartDates: [Int: Date] = ConfigurationCenter.configuration.semesterStartDate
    ) -> [Semester] {
        var fallbackPool = previousSemesters
        if let previousSelectedSemester {
            if let idx = fallbackPool.firstIndex(of: previousSelectedSemester) {
                if previousSelectedSemester.startDate != nil {
                    fallbackPool[idx].startDate = previousSelectedSemester.startDate
                }
            } else {
                fallbackPool.append(previousSelectedSemester)
            }
        }

        return UndergraduateCourseStore.reconcileSemesters(
            fetched,
            previousSemesters: fallbackPool,
            startDateStore: startDateStore,
            configStartDates: configStartDates
        )
    }

    static func reconcileCache(
        _ cache: CourseModelCache,
        startDateStore: SemesterStartDateStore = .shared,
        configStartDates: [Int: Date] = ConfigurationCenter.configuration.semesterStartDate,
        undergradStoredSemesters: [Semester]? = nil,
        gradStoredSemester: Semester? = nil
    ) -> CourseModelCache {
        switch cache.studentType {
        case .undergrad:
            let storedSemesters = undergradStoredSemesters
                ?? (try? Disk.retrieve("fdutools/undergrad-semesters.json", from: .appGroup, as: [Semester].self))
                ?? []
            let baseSemesters = cache.semesters.isEmpty ? storedSemesters : cache.semesters
            let resolvedSemesters = mergeUndergraduateSemesters(
                fetched: baseSemesters,
                previousSemesters: storedSemesters,
                previousSelectedSemester: cache.semester,
                startDateStore: startDateStore,
                configStartDates: configStartDates
            )
            var resolvedSemester = cache.semester
            let matchedListDate = resolvedSemesters.first(where: { $0 == cache.semester })?.startDate
            resolvedSemester.startDate = startDateStore.resolveStartDate(
                for: .undergrad,
                semesterId: cache.semester.semesterId,
                serverStartDate: nil,
                cachedStartDate: cache.semester.startDate ?? matchedListDate,
                configStartDate: configStartDates[cache.semester.semesterId]
            )
            var syncedSemesters = resolvedSemesters
            if let idx = syncedSemesters.firstIndex(of: resolvedSemester),
               let startDate = resolvedSemester.startDate {
                syncedSemesters[idx].startDate = startDate
            }
            return CourseModelCache(
                studentType: cache.studentType,
                courses: cache.courses,
                semester: resolvedSemester,
                semesters: syncedSemesters
            )

        case .grad:
            let storedSemester = gradStoredSemester
                ?? (try? Disk.retrieve("fdutools/grad-semesters.json", from: .appGroup, as: Semester.self))
            let sameSemesterStoredDate = storedSemester == cache.semester ? storedSemester?.startDate : nil
            var resolvedSemester = cache.semester
            resolvedSemester.startDate = startDateStore.resolveStartDate(
                for: .grad,
                semesterId: cache.semester.semesterId,
                serverStartDate: nil,
                cachedStartDate: cache.semester.startDate ?? sameSemesterStoredDate
            )
            return CourseModelCache(
                studentType: cache.studentType,
                courses: cache.courses,
                semester: resolvedSemester,
                semesters: []
            )

        case .staff:
            return cache
        }
    }
    
    // MARK: - Calendars
    
    #if !os(watchOS)
    
    public struct CourseKey: Identifiable, Hashable {
        public var id: String { code }
        public let code: String
        public let name: String
    }
    
    /// The courses retrieved from server are separated.
    /// To create a unified selection page, distinct courses with same ID should be grouped by the same key.
    public var calendarMap: [CourseKey: [Course]] {
        var map: [CourseKey: [Course]] = [:]
        
        for course in courses {
            let key = CourseKey(code: course.code, name: course.name)
            map[key, default: []].append(course)
        }
        
        return map
    }
    
    public func exportToCalendar(to calendar: EKCalendar, keys: Set<CourseKey>, eventStore: EKEventStore) throws {
        guard let startDate = semester.startDate else { return }
        
        for key in keys {
            guard let courses = self.calendarMap[key] else { continue }
            for course in courses {
                if !CourseSettings.shared.hiddenCourses.contains(course.code) {
                    try course.exportEvents(for: eventStore, to: calendar, semesterStart: startDate)
                }
            }
        }
        
        try eventStore.commit()
    }
    
    #endif
}

func computeWeekOffset(from startDate: Date?, courses: [Course]) -> Int {
    let max = courses.compactMap({ $0.onWeeks.max() }).max() ?? 1
    let min = courses.compactMap({ $0.onWeeks.min() }).min() ?? 1

    guard let startDate = startDate else { return min }

    let calendar = Calendar.current
    let normalizedStart = calendar.startOfDay(for: startDate)
    let normalizedToday = calendar.startOfDay(for: Date.now)
    let components = calendar.dateComponents([.day], from: normalizedStart, to: normalizedToday)
    let days = components.day ?? 0
    let weeks = (days >= 0 ? (days / 7) : ((days - 6) / 7)) + 1

    if weeks < min {
        return min
    }
    if weeks > max {
        return max
    }
    return weeks
}


struct CourseModelCache: Codable {
    let studentType: StudentType
    let courses: [Course]
    let semester: Semester
    let semesters: [Semester]
}

// MARK: - Extension to Course for Calendar Export

extension Course {
    /// Determine whether the course is recurrent on every week
    var weekly: Bool {
        guard let max = onWeeks.max(), let min = onWeeks.min() else { return false }
        return (max - min) == (onWeeks.count - 1)
    }
    
    /// Determine whether the course is recurrent every two week
    var doubleWeekly: Bool {
        guard self.onWeeks.count > 1 else { return false }
        let onWeeks = self.onWeeks.sorted()
        for i in 1..<onWeeks.count {
            if onWeeks[i] - onWeeks[i - 1] != 2 { return false }
        }
        return true
    }
    
    /// For `EKRecurrenceRule`'s `interval` param
    var recurrentWeek: Int? {
        if weekly { return 1 }
        if doubleWeekly { return 2 }
        return nil
    }
    
    /// Compute the actual start time and end time of a course on a given week, with respect to `semesterStart`.
    func computeTime(from semesterStart: Date, on week: Int) -> (Date, Date) {
        let calendar = Calendar.current
        let timeZone = TimeZone(identifier: "Asia/Shanghai")
        let days = (week - 1) * 7 + weekday // first week has index 1, thus it should be subtracted
        let day = calendar.date(byAdding: DateComponents(day: days), to: semesterStart)!
        var components = calendar.dateComponents([.year, .month, .day], from: day)
        
        let startTime = ClassTimeSlot.getItem(start + 1).start
        let startComponent = calendar.dateComponents([.hour, .minute], from: startTime)
        components.hour = startComponent.hour
        components.minute = startComponent.minute
        components.timeZone = timeZone
        let startDate = calendar.date(from: components)!
        
        let endTime = ClassTimeSlot.getItem(end + 1).end
        let endComponent = calendar.dateComponents([.hour, .minute], from: endTime)
        components.hour = endComponent.hour
        components.minute = endComponent.minute
        components.timeZone = timeZone
        let endDate = calendar.date(from: components)!
        
        return (startDate, endDate)
    }
    
    #if !os(watchOS)
    func exportEvents(for eventStore: EKEventStore, to calendar: EKCalendar, semesterStart: Date) throws {
        guard !onWeeks.isEmpty else { return }
        let onWeeks = self.onWeeks.sorted()
        if let recurrentWeek = recurrentWeek {
            let event = EKEvent(eventStore: eventStore)
            event.title = name
            event.location = location
            (event.startDate, event.endDate) = computeTime(from: semesterStart, on: onWeeks.first!)
            let recurrenceRule = EKRecurrenceRule(
                recurrenceWith: .weekly,
                interval: recurrentWeek,
                end: EKRecurrenceEnd(occurrenceCount: (onWeeks.last! - onWeeks.first!) / recurrentWeek + 1)
            )
            event.addRecurrenceRule(recurrenceRule)
            event.calendar = calendar
            try eventStore.save(event, span: .thisEvent, commit: false)
        } else {
            for week in onWeeks {
                let event = EKEvent(eventStore: eventStore)
                event.title = name
                event.location = location
                (event.startDate, event.endDate) = computeTime(from: semesterStart, on: week)
                event.calendar = calendar
                try eventStore.save(event, span: .thisEvent, commit: false)
            }
        }
    }
    #endif
}
