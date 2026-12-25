import XCTest
@testable import FudanKit

final class SemesterStartDateTests: XCTestCase {

    private func localDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return Calendar.current.date(from: components)!
    }

    private func makeInMemoryStartDateStore() -> SemesterStartDateStore {
        var backing: [String: Date] = [:]
        return SemesterStartDateStore(
            loadOverrides: { backing },
            saveOverrides: { backing = $0 },
            removeOverrides: { backing = [:] }
        )
    }

    // MARK: - Undergraduate HTML Start Date Extraction

    func testExtractStartDatesFromStandardSingleQuotedJSON() {
        let html = """
        <script>
        var semesters = JSON.parse('[{"id":485,"startDate":"2025-08-31"},{"id":487,"startDate":"2026-02-22"}]');
        </script>
        """

        let map = UndergraduateCourseAPI.extractSemesterStartDates(from: html)
        XCTAssertEqual(map[485], localDate(2025, 9, 1))
        XCTAssertEqual(map[487], localDate(2026, 2, 23))
    }

    func testExtractStartDatesHandlesEscapedQuotesAndSingleQuotes() {
        let html = #"""
        <script>
        var semesters = JSON.parse('[{\"id\":485,\"nameEn\":\"Fall\'s \\\"Special\\\" Term\",\"startDate\":\"2025-08-31\"}]');
        </script>
        """#

        let map = UndergraduateCourseAPI.extractSemesterStartDates(from: html)
        XCTAssertEqual(map[485], localDate(2025, 9, 1))
    }

    func testExtractStartDatesHandlesDoubleQuotedJSONParseAndDirectArray() {
        let doubleQuotedHTML = #"""
        <script>
        const semesters = JSON.parse("[{\"id\":501,\"startDate\":\"2026-08-30\"}]");
        </script>
        """#
        let directArrayHTML = """
        <script>
        let semesters = [{"id": 502, "startDate": "2027-02-21"}];
        </script>
        """

        XCTAssertEqual(UndergraduateCourseAPI.extractSemesterStartDates(from: doubleQuotedHTML)[501], localDate(2026, 8, 31))
        XCTAssertEqual(UndergraduateCourseAPI.extractSemesterStartDates(from: directArrayHTML)[502], localDate(2027, 2, 22))
    }

    func testExtractStartDatesSkipsEmptyPlaceholderAndMalformedEntries() {
        let html = """
        <script>
        var semesters = [];
        semesters = JSON.parse('[
            {"id": 100, "startDate": ""},
            {"id": 101, "startDate": null},
            {"id": 102, "startDate": "2025-02-30"},
            {"id": 103, "startDate": "not-a-date"},
            {"id": 485, "startDate": "2025-08-31 00:00:00"},
            {"id": "487", "startDate": "2026-02-22"}
        ]');
        </script>
        """

        let map = UndergraduateCourseAPI.extractSemesterStartDates(from: html)
        XCTAssertNil(map[100])
        XCTAssertNil(map[101])
        XCTAssertNil(map[102])
        XCTAssertNil(map[103])
        XCTAssertEqual(map[485], localDate(2025, 9, 1))
        XCTAssertEqual(map[487], localDate(2026, 2, 23))
    }

    // MARK: - Resolution Precedence & Store Reconciliation

    func testStartDateResolutionPrecedence() async throws {
        let store = makeInMemoryStartDateStore()
        let manual = localDate(2025, 9, 8, hour: 15, minute: 30)
        let server = localDate(2025, 9, 1)
        let cached = localDate(2025, 9, 2)
        let config = localDate(2025, 9, 3)

        // Without manual override: server > cached > config
        XCTAssertEqual(
            store.resolveStartDate(for: .undergrad, semesterId: 485, serverStartDate: server, cachedStartDate: cached, configStartDate: config),
            server
        )
        XCTAssertEqual(
            store.resolveStartDate(for: .undergrad, semesterId: 485, serverStartDate: nil, cachedStartDate: cached, configStartDate: config),
            cached
        )
        XCTAssertEqual(
            store.resolveStartDate(for: .undergrad, semesterId: 485, serverStartDate: nil, cachedStartDate: nil, configStartDate: config),
            config
        )

        // With manual override: manual wins and is normalized to start of day
        store.setManualStartDate(manual, for: .undergrad, semesterId: 485)
        XCTAssertEqual(
            store.resolveStartDate(for: .undergrad, semesterId: 485, serverStartDate: server, cachedStartDate: cached, configStartDate: config),
            localDate(2025, 9, 8)
        )

        // Isolated per student type
        XCTAssertNil(
            store.resolveStartDate(for: .grad, semesterId: 485, serverStartDate: nil, cachedStartDate: nil)
        )

        try await store.clearCache()
        XCTAssertNil(store.manualStartDate(for: .undergrad, semesterId: 485))
    }

    func testUndergraduateRefreshPreservesCachedAndManualStartDates() {
        let store = makeInMemoryStartDateStore()
        let cachedDate = localDate(2025, 9, 1)
        let manualDate = localDate(2026, 2, 24)
        let serverDate = localDate(2026, 2, 23)
        let configDate = localDate(2024, 9, 2)

        store.setManualStartDate(manualDate, for: .undergrad, semesterId: 487)

        let previous = [
            Semester(year: 2025, type: .first, semesterId: 485, startDate: cachedDate, weekCount: 18),
            Semester(year: 2025, type: .second, semesterId: 487, startDate: manualDate, weekCount: 18)
        ]

        // Server omits startDate for 485 and 444, returns serverDate for 487
        let fetched = [
            Semester(year: 2024, type: .first, semesterId: 444, startDate: nil, weekCount: 18),
            Semester(year: 2025, type: .first, semesterId: 485, startDate: nil, weekCount: 18),
            Semester(year: 2025, type: .second, semesterId: 487, startDate: serverDate, weekCount: 18)
        ]

        let merged = CourseModel.mergeUndergraduateSemesters(
            fetched: fetched,
            previousSemesters: previous,
            previousSelectedSemester: previous[0],
            startDateStore: store,
            configStartDates: [444: configDate]
        )

        XCTAssertEqual(merged.first(where: { $0.semesterId == 444 })?.startDate, configDate)
        XCTAssertEqual(merged.first(where: { $0.semesterId == 485 })?.startDate, cachedDate)
        XCTAssertEqual(merged.first(where: { $0.semesterId == 487 })?.startDate, manualDate)
    }

    func testGraduateRefreshPreservesManualStartDateAndDoesNotLeakAcrossSemesters() {
        let store = makeInMemoryStartDateStore()
        let manualDate = localDate(2025, 9, 1)
        store.setManualStartDate(manualDate, for: .grad, semesterId: 20251)

        let previousSemester = Semester(year: 2025, type: .first, semesterId: 20251, startDate: manualDate, weekCount: 20)
        let refreshedSameSemester = Semester(year: 2025, type: .first, semesterId: 20251, startDate: nil, weekCount: 20)
        let refreshedNewSemester = Semester(year: 2025, type: .second, semesterId: 20252, startDate: nil, weekCount: 20)

        let resolvedSame = GraduateCourseStore.reconcileSemester(
            refreshedSameSemester,
            previousSemester: previousSemester,
            startDateStore: store
        )
        XCTAssertEqual(resolvedSame.startDate, manualDate)

        // Even if store had no cachedSemester, manual override is still preserved
        let resolvedSameNoPrev = GraduateCourseStore.reconcileSemester(
            refreshedSameSemester,
            previousSemester: nil,
            startDateStore: store
        )
        XCTAssertEqual(resolvedSameNoPrev.startDate, manualDate)

        // Different semester should NOT inherit old semester's start date
        let resolvedNext = GraduateCourseStore.reconcileSemester(
            refreshedNewSemester,
            previousSemester: previousSemester,
            startDateStore: store
        )
        XCTAssertNil(resolvedNext.startDate)
    }

    func testReconcileCacheHealsMissingStartDateAndSyncsList() {
        let store = makeInMemoryStartDateStore()
        let storedDate = localDate(2025, 9, 1)

        let brokenCache = CourseModelCache(
            studentType: .undergrad,
            courses: [],
            semester: Semester(year: 2025, type: .first, semesterId: 485, startDate: nil, weekCount: 18),
            semesters: [Semester(year: 2025, type: .first, semesterId: 485, startDate: nil, weekCount: 18)]
        )
        let storedSemesters = [
            Semester(year: 2025, type: .first, semesterId: 485, startDate: storedDate, weekCount: 18)
        ]

        let healed = CourseModel.reconcileCache(
            brokenCache,
            startDateStore: store,
            configStartDates: [:],
            undergradStoredSemesters: storedSemesters,
            gradStoredSemester: nil
        )

        XCTAssertEqual(healed.semester.startDate, storedDate)
        XCTAssertEqual(healed.semesters.first?.startDate, storedDate)
    }

    func testCourseModelCacheStoreSerializesRemoveAndSave() {
        var persisted: CourseModelCache?
        let cacheStore = CourseModelCacheStore(
            load: { persisted },
            save: { persisted = $0 },
            remove: { persisted = nil }
        )

        let semester = Semester(year: 2025, type: .first, semesterId: 485, startDate: localDate(2025, 9, 1), weekCount: 18)
        let oldCache = CourseModelCache(studentType: .grad, courses: [], semester: semester, semesters: [])
        let newCache = CourseModelCache(studentType: .undergrad, courses: [], semester: semester, semesters: [semester])

        cacheStore.save(oldCache, sync: true)
        cacheStore.remove()
        cacheStore.save(newCache, sync: true)

        let loaded = cacheStore.load()
        XCTAssertEqual(loaded?.studentType, .undergrad)
        XCTAssertEqual(loaded?.semester.startDate, localDate(2025, 9, 1))
    }

    func testComputeWeekOffsetUsesStartOfDay() {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date.now)
        // Start date 14 days ago at 23:00 should still be Week 3 today, not Week 2.
        let twoWeeksAgoLate = calendar.date(byAdding: .hour, value: 23, to: calendar.date(byAdding: .day, value: -14, to: todayStart)!)!
        let course = Course(id: UUID(), name: "Test", code: "TEST101", teacher: "T", location: "R", weekday: 0, start: 0, end: 1, onWeeks: Array(1...16))

        XCTAssertEqual(computeWeekOffset(from: twoWeeksAgoLate, courses: [course]), 3)
        XCTAssertEqual(computeWeekOffset(from: nil, courses: [course]), 1)
    }
}
