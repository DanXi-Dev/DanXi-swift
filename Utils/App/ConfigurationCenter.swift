import Foundation
import Combine
#if canImport(Disk)
import Disk
#endif

// MARK: - Configuration Center

/**
 A process-wide cache for configuration fetched from the backend.

 - Important: This hotfix serializes updates on the main actor, but `configuration` remains
   synchronously readable from any executor. A read racing with an update can therefore still
   cause a data race in the reference-counted storage used by its fields.
 - Note: Concurrent calls to `refresh()` are not deduplicated, so completion order determines
   which response becomes current. Detached cache writes may also finish out of order or may not
   finish before the app is suspended or terminated.
 */
public enum ConfigurationCenter {
    public static var configuration = AppConfiguration()

    public static let semesterMapPublisher = PassthroughSubject<[Int: Date], Never>()
    public static let bannerPublisher = PassthroughSubject<[Banner], Never>()
    public static let highlightTagIdsPublisher = PassthroughSubject<[Int], Never>()

    public static func initialFetch() {
        let cachedConfiguration = try? Disk.retrieve("configuration.json", from: .appGroup, as: AppConfiguration.self)

        Task { @MainActor in
            if let cachedConfiguration {
                self.configuration = cachedConfiguration
            }
            try? await refresh()
        }
    }

    public static func refresh() async throws {
        let url = URL(string: "https://danxi-static.fduhole.com/swift.json")!
        let (data, _) = try await URLSession.defaultSession.data(from: url)
        
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        decoder.dateDecodingStrategy = .formatted(dateFormatter)
        
        let configurationResponse = try decoder.decode(ConfigurationResponse.self, from: data)
        let configuration = configurationResponse.constructConfiguration()
        await saveConfiguration(configuration)
    }

    private struct ConfigurationResponse: Codable {
        let semesterStartDate: [String: Date]
        let banners: [Banner]
        let userAgent: String
        let highlightTagIds: [Int]
        let sticker: [Sticker]?

        func constructConfiguration() -> AppConfiguration {
            var convertedSemsterStartDate: [Int: Date] = [:]
            for (idString, date) in semesterStartDate {
                if let id = Int(idString) {
                    convertedSemsterStartDate[id] = date
                }
            }

            return AppConfiguration(
                semesterStartDate: convertedSemsterStartDate,
                banners: banners,
                userAgent: userAgent,
                highlightTagIds: highlightTagIds,
                stickers: sticker ?? []
            )
        }
    }

    /// Serialize shared state updates on the main actor.
    @MainActor
    static func saveConfiguration(_ configuration: AppConfiguration) {
        let previousConfiguration = Self.configuration
        Self.configuration = configuration

        if configuration.semesterStartDate != previousConfiguration.semesterStartDate {
            semesterMapPublisher.send(configuration.semesterStartDate)
        }
        if configuration.banners != previousConfiguration.banners {
            bannerPublisher.send(configuration.banners)
        }
        if configuration.highlightTagIds != previousConfiguration.highlightTagIds {
            highlightTagIdsPublisher.send(configuration.highlightTagIds)
        }

        Task.detached(priority: .background) {
            try? Disk.save(configuration, to: .appGroup, as: "configuration.json")
        }
    }
}

// MARK: - Data Definitions

/// App configuration that is provided by DanXi backend to remotely control app's behavior.
///
/// This type include some static methods for loading and updating configurations, and some publishers
/// to propagate the update to views that depends on this change.
public struct AppConfiguration: Codable, Sendable {
    /// A map provided by DanXi backend to indicate the start date of each semester ID.
    public let semesterStartDate: [Int: Date]
    public let banners: [Banner]
    public static let defaultUserAgent = "Mozilla/5.0 (iPhone) AppleWebKit Mobile DXSwift"

    public let userAgent: String
    public let highlightTagIds: [Int]
    public let stickers: [Sticker]
    
    /// Initializer that creates an empty configuration
    init() {
        semesterStartDate = [:]
        banners = []
        userAgent = Self.defaultUserAgent
        highlightTagIds = []
        stickers = []
    }
    
    init(
        semesterStartDate: [Int: Date],
        banners: [Banner],
        userAgent: String,
        highlightTagIds: [Int],
        stickers: [Sticker]
    ) {
        self.semesterStartDate = semesterStartDate
        self.banners = banners
        self.userAgent = userAgent
        self.highlightTagIds = highlightTagIds
        self.stickers = stickers
    }
}

/// Banner that is displayed at the top of forum page.
public struct Banner: Codable, Equatable, Sendable {
    public let title: String
    /// Action can be a floor ID (##123456), a hole ID (#12345), or a URL.
    public let action: String
    /// Text that should be displayed on the button.
    public let button: String
}

/// Remote-controlled sticker image
public struct Sticker: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let sha256: String
    public let url: URL
}
