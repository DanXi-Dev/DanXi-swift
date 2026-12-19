import Foundation
#if !os(watchOS)
import Disk
#endif
import Utils

public actor UndergraduateCourseStore: ClearableStorage {
    public static let shared = UndergraduateCourseStore()
    
    private var currentSemesterId: Int? = nil
    private var ids: String? = nil
    
    var semesters: [Semester]
    var courseMap: [Semester: [Course]]
    
    /// Initialize information from local cache
    init() {
        if let semesters = try? Disk.retrieve("fdutools/undergrad-semesters.json", from: .appGroup, as: [Semester].self) {
            self.semesters = Self.reconcileSemesters(semesters, previousSemesters: [])
        } else {
            self.semesters = []
        }
        
        if let courseMap = try? Disk.retrieve("fdutools/undergrad-course-map.json", from: .appGroup, as: [Semester: [Course]].self) {
            self.courseMap = courseMap
        } else {
            self.courseMap = [:]
        }
    }
    
    // MARK: Semester
    
    public func getCachedSemesters() async throws -> [Semester] {
        if !semesters.isEmpty {
            let resolved = Self.reconcileSemesters(self.semesters, previousSemesters: self.semesters)
            self.semesters = resolved
            return resolved
        }
        
        let (semesters, _) = try await getRefreshedSemesters()
        return semesters
    }
    
    public func getCurrentSemester() async throws -> Semester? {
        if let currentSemesterId = currentSemesterId {
            let resolved = Self.reconcileSemesters(self.semesters, previousSemesters: self.semesters)
            self.semesters = resolved
            return resolved.first(where: { $0.semesterId == currentSemesterId })
        }
        
        let (_, currentSemester) = try await getRefreshedSemesters()
        return currentSemester
    }
    
    public func getRefreshedSemesters() async throws -> ([Semester], Semester?) {
        let (fetchedSemesters, fetchedCurrentSemesterId) = try await UndergraduateCourseAPI.getSemesters()
        let resolvedSemesters = Self.reconcileSemesters(fetchedSemesters, previousSemesters: self.semesters)
        let currentSemester = resolvedSemesters.first(where: { $0.semesterId == fetchedCurrentSemesterId })
        self.currentSemesterId = fetchedCurrentSemesterId
        self.semesters = resolvedSemesters
        try Disk.save(resolvedSemesters, to: .appGroup, as: "fdutools/undergrad-semesters.json")
        
        return (resolvedSemesters, currentSemester)
    }

    public func updateSemesterStartDate(_ startDate: Date, for semesterId: Int) {
        let normalizedDate = Calendar.current.startOfDay(for: startDate)
        guard let idx = semesters.firstIndex(where: { $0.semesterId == semesterId }) else {
            return
        }
        semesters[idx].startDate = normalizedDate
        try? Disk.save(semesters, to: .appGroup, as: "fdutools/undergrad-semesters.json")
    }
    
    // MARK: Courses
    
    public func getCachedCourses(semester: Semester) async throws -> [Course] {
        if let courses = courseMap[semester] {
            return courses
        }
        
        return try await getRefreshedCourses(semester: semester)
    }
    
    public func getRefreshedCourses(semester: Semester) async throws -> [Course] {
        let courses = try await UndergraduateCourseAPI.getCourses(semesterId: semester.semesterId)
        self.courseMap[semester] = courses
        try Disk.save(self.courseMap, to: .appGroup, as: "fdutools/undergrad-course-map.json")
        
        return courses
    }

    public func clearCache() async throws {
        currentSemesterId = nil
        ids = nil
        semesters = []
        courseMap = [:]
        try? Disk.remove("fdutools/undergrad-semesters.json", from: .appGroup)
        try? Disk.remove("fdutools/undergrad-course-map.json", from: .appGroup)
    }

    static func reconcileSemesters(
        _ incoming: [Semester],
        previousSemesters: [Semester],
        startDateStore: SemesterStartDateStore = .shared,
        configStartDates: [Int: Date] = ConfigurationCenter.configuration.semesterStartDate
    ) -> [Semester] {
        let previousStartDates = Dictionary(
            previousSemesters.compactMap { semester -> (Int, Date)? in
                guard let startDate = semester.startDate else { return nil }
                return (semester.semesterId, startDate)
            },
            uniquingKeysWith: { first, _ in first }
        )

        return incoming.map { semester in
            var updated = semester
            updated.startDate = startDateStore.resolveStartDate(
                for: .undergrad,
                semesterId: semester.semesterId,
                serverStartDate: semester.startDate,
                cachedStartDate: previousStartDates[semester.semesterId],
                configStartDate: configStartDates[semester.semesterId]
            )
            return updated
        }
    }
}
