import Foundation
#if !os(watchOS)
import Disk
#endif
import Utils

/// Thread-safe, persistent storage for user-configured semester start date overrides
/// and unified resolution precedence across undergraduate and graduate course flows.
final class SemesterStartDateStore: ClearableStorage, @unchecked Sendable {
    static let shared = SemesterStartDateStore()

    private static let cachePath = "fdutools/manual-semester-start-dates.json"

    private let queue = DispatchQueue(label: "com.fduhole.danxi.semester-start-date-store")
    private let loadOverrides: () -> [String: Date]
    private let saveOverrides: ([String: Date]) -> Void
    private let removeOverrides: () -> Void
    private var overrides: [String: Date]

    init(
        loadOverrides: @escaping () -> [String: Date] = {
            (try? Disk.retrieve(SemesterStartDateStore.cachePath, from: .appGroup, as: [String: Date].self)) ?? [:]
        },
        saveOverrides: @escaping ([String: Date]) -> Void = { overrides in
            try? Disk.save(overrides, to: .appGroup, as: SemesterStartDateStore.cachePath)
        },
        removeOverrides: @escaping () -> Void = {
            try? Disk.remove(SemesterStartDateStore.cachePath, from: .appGroup)
        }
    ) {
        self.loadOverrides = loadOverrides
        self.saveOverrides = saveOverrides
        self.removeOverrides = removeOverrides
        self.overrides = loadOverrides()
    }

    private static func key(for studentType: StudentType, semesterId: Int) -> String {
        "\(studentType.rawValue)-\(semesterId)"
    }

    func manualStartDate(for studentType: StudentType, semesterId: Int) -> Date? {
        let storageKey = Self.key(for: studentType, semesterId: semesterId)
        return queue.sync {
            overrides[storageKey]
        }
    }

    func setManualStartDate(_ date: Date, for studentType: StudentType, semesterId: Int) {
        let normalizedDate = Calendar.current.startOfDay(for: date)
        let storageKey = Self.key(for: studentType, semesterId: semesterId)
        queue.sync {
            overrides[storageKey] = normalizedDate
            saveOverrides(overrides)
        }
    }

    func resolveStartDate(
        for studentType: StudentType,
        semesterId: Int,
        serverStartDate: Date?,
        cachedStartDate: Date?,
        configStartDate: Date? = nil
    ) -> Date? {
        if let manual = manualStartDate(for: studentType, semesterId: semesterId) {
            return manual
        }
        if let serverStartDate {
            return serverStartDate
        }
        if let cachedStartDate {
            return cachedStartDate
        }
        return configStartDate
    }

    func clearCache() async throws {
        queue.sync {
            overrides.removeAll()
            removeOverrides()
        }
    }
}

/// Serialized persistence for `fdutools/course-model.json` to avoid out-of-order writes
/// or concurrent delete/save races between cache loads, refreshes, and manual updates.
final class CourseModelCacheStore: @unchecked Sendable {
    static let shared = CourseModelCacheStore()

    private static let cachePath = "fdutools/course-model.json"

    private let queue = DispatchQueue(label: "com.fduhole.danxi.course-model-cache")
    private let loadCacheClosure: () -> CourseModelCache?
    private let saveCacheClosure: (CourseModelCache) -> Void
    private let removeCacheClosure: () -> Void

    init(
        load: @escaping () -> CourseModelCache? = {
            try? Disk.retrieve(CourseModelCacheStore.cachePath, from: .appGroup, as: CourseModelCache.self)
        },
        save: @escaping (CourseModelCache) -> Void = { cache in
            try? Disk.save(cache, to: .appGroup, as: CourseModelCacheStore.cachePath)
        },
        remove: @escaping () -> Void = {
            try? Disk.remove(CourseModelCacheStore.cachePath, from: .appGroup)
        }
    ) {
        self.loadCacheClosure = load
        self.saveCacheClosure = save
        self.removeCacheClosure = remove
    }

    func load() -> CourseModelCache? {
        queue.sync {
            loadCacheClosure()
        }
    }

    func save(_ cache: CourseModelCache, sync: Bool = false) {
        if sync {
            queue.sync {
                saveCacheClosure(cache)
            }
        } else {
            queue.async { [saveCacheClosure] in
                saveCacheClosure(cache)
            }
        }
    }

    func remove() {
        queue.sync {
            removeCacheClosure()
        }
    }
}
