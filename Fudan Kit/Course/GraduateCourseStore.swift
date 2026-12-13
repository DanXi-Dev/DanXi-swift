import Foundation
#if !os(watchOS)
import Disk
#endif
import Utils

public actor GraduateCourseStore: ClearableStorage {
    public static let shared = GraduateCourseStore()

    private var cachedSemester: Semester?
    private var cachedCourses: [Course]?

    init() {
        if var semester = try? Disk.retrieve("fdutools/grad-semesters.json", from: .appGroup, as: Semester.self) {
            semester.startDate = SemesterStartDateStore.shared.resolveStartDate(
                for: .grad,
                semesterId: semester.semesterId,
                serverStartDate: nil,
                cachedStartDate: semester.startDate
            )
            self.cachedSemester = semester
        }

        if let courses = try? Disk.retrieve("fdutools/grad-course-map.json", from: .appGroup, as: [Course].self) {
            self.cachedCourses = courses
        }
    }

    public func getCachedCourse() async throws -> ([Course], Semester) {
        if var cachedSemester, let cachedCourses {
            cachedSemester.startDate = SemesterStartDateStore.shared.resolveStartDate(
                for: .grad,
                semesterId: cachedSemester.semesterId,
                serverStartDate: nil,
                cachedStartDate: cachedSemester.startDate
            )
            self.cachedSemester = cachedSemester
            return (cachedCourses, cachedSemester)
        }

        return try await getRefreshedCourses()
    }

    public func getSemesterInfo() async throws -> ([Semester], Semester?) {
        let (_, semester) = try await getCachedCourse()
        return ([semester], semester)
    }

    public func getRefreshedCourses() async throws -> ([Course], Semester) {
        let (courses, fetchedSemester) = try await GraduateCourseAPI.getCourses()
        let semester = Self.reconcileSemester(fetchedSemester, previousSemester: cachedSemester)
        try saveCache(courses: courses, semester: semester)
        return (courses, semester)
    }

    public func updateSemesterStartDate(_ startDate: Date, for semester: Semester) {
        let normalizedDate = Calendar.current.startOfDay(for: startDate)
        var updated = (cachedSemester == semester ? cachedSemester : nil) ?? semester
        updated.startDate = normalizedDate
        cachedSemester = updated
        try? Disk.save(updated, to: .appGroup, as: "fdutools/grad-semesters.json")
    }

    public func clearCache() async throws {
        cachedSemester = nil
        cachedCourses = nil
        try? Disk.remove("fdutools/grad-semesters.json", from: .appGroup)
        try? Disk.remove("fdutools/grad-course-map.json", from: .appGroup)
    }

    static func reconcileSemester(
        _ fetchedSemester: Semester,
        previousSemester: Semester?,
        startDateStore: SemesterStartDateStore = .shared
    ) -> Semester {
        var semester = fetchedSemester
        let sameSemesterCachedDate = previousSemester == fetchedSemester ? previousSemester?.startDate : nil
        // The endpoint has no reliable semester start date. Preserve a manual override or
        // cached start date for the same semester instead of replacing it with nil on refresh.
        semester.startDate = startDateStore.resolveStartDate(
            for: .grad,
            semesterId: fetchedSemester.semesterId,
            serverStartDate: fetchedSemester.startDate,
            cachedStartDate: sameSemesterCachedDate
        )
        return semester
    }

    private func saveCache(courses: [Course], semester: Semester) throws {
        cachedCourses = courses
        cachedSemester = semester

        try Disk.save(semester, to: .appGroup, as: "fdutools/grad-semesters.json")
        try Disk.save(courses, to: .appGroup, as: "fdutools/grad-course-map.json")
    }
}
