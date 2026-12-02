import Foundation
import SwiftUI

// In-process API fixtures for the production BrowseModel and CollectionLoader.
// No sockets, credentials, posts, uploads, or production server changes.
struct Tag { let name: String }
struct Hole: Identifiable {
    let id: Int
    var timeUpdated: Date
    var timeCreated: Date
    var tags: [Tag] = []
}
struct HolePresentation: Identifiable {
    let hole: Hole
    var id: Int { hole.id }
}
struct Division: Identifiable { let id: Int; var pinned: [Hole] = [] }
@MainActor final class DivisionStore {
    static let shared = DivisionStore()
    var divisions: [Division] = []
    func refreshDivisions() async throws {}
}
@MainActor final class ForumSettings {
    enum Folded { case hide, fold }
    static let shared = ForumSettings()
    var blockedTags: [String] = []
    var foldedContent = Folded.fold
    var blockedHoles: [Int] = []
}
@MainActor enum ForumAPI {
    static var requests: [Date?] = []
    static var fetch: (Date?) async throws -> [Hole] = { _ in [] }
    static func listHolesInDivision(divisionId: Int, startTime: Date?, order: String) async throws -> [Hole] {
        requests.append(startTime)
        return try await fetch(startTime)
    }
    static func listHoles(startTime: Date?, order: String) async throws -> [Hole] {
        try await listHolesInDivision(divisionId: 0, startTime: startTime, order: order)
    }
}
extension Bundle { static let module = Bundle.main }

@main struct PaginationRegression {
    @MainActor static func settle(_ loader: CollectionLoader) async throws {
        for _ in 0..<200 {
            if !loader.isLoading { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        fatalError("Request did not settle")
    }
    @MainActor static func main() async throws {
        let key = "forum-browse-option"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        UserDefaults.standard.set("division", forKey: key)
        let date = { (v: Int) in Date(timeIntervalSince1970: Double(v)) }
        let hole = { (id: Int, v: Int) in Hole(id: id, timeUpdated: date(v), timeCreated: date(v)) }
        let model = BrowseModel(division: Division(id: 1))
        ForumAPI.fetch = { cursor in
            switch cursor {
            case nil: return [hole(1, 100), hole(2, 90)]
            case date(90): return [hole(3, 80)]
            case date(80): return []
            default: fatalError("Unexpected cursor")
            }
        }
        try await model.loadMoreHoles()
        try await model.loadMoreHoles()
        try await model.loadMoreHoles()
        try await model.loadMoreHoles()
        precondition(ForumAPI.requests == [nil, date(90), date(80)])
        precondition(model.holes.map(\.id) == [1, 2, 3] && model.endReached)

        // Raw cursor survives filtered pages and deduplication within a page.
        model.baseDate = date(500)
        ForumSettings.shared.blockedHoles = [4]
        ForumAPI.requests = []
        ForumAPI.fetch = { cursor in
            if cursor == date(500) { return [hole(4, 400)] }
            if cursor == date(400) { return [hole(5, 300), hole(5, 300)] }
            return []
        }
        try await model.loadMoreHoles()
        try await model.loadMoreHoles()
        precondition(ForumAPI.requests == [date(500), date(400), date(300)])
        precondition(model.holes.map(\.id) == [5] && model.endReached)

        // Repeated cursor is a retryable error, never a false end or infinite loop.
        model.baseDate = date(500)
        ForumAPI.fetch = { _ in [hole(6, 400)] }
        try await model.loadMoreHoles()
        do { try await model.loadMoreHoles(); fatalError("Expected no-progress error") }
        catch ForumPaginationError.noProgress {}
        precondition(!model.endReached && model.holes.map(\.id) == [6])

        // Refresh resets the cursor from the refreshed raw first page.
        ForumAPI.fetch = { _ in [hole(7, 450)] }
        try await model.refresh()
        ForumAPI.requests = []
        ForumAPI.fetch = { _ in [] }
        try await model.loadMoreHoles()
        precondition(ForumAPI.requests == [date(450)])

        // Old division results must not append after a configuration change.
        model.baseDate = nil
        var suspended: CheckedContinuation<[Hole], Error>?
        ForumAPI.fetch = { _ in try await withCheckedThrowingContinuation { suspended = $0 } }
        let pending = Task { try await model.loadMoreHoles() }
        while suspended == nil { await Task.yield() }
        model.division = Division(id: 2)
        suspended?.resume(returning: [hole(9, 100)])
        try await pending.value
        precondition(model.holes.isEmpty && !model.endReached)

        // Row task cancellation does not cancel the collection-owned request.
        let loader = CollectionLoader()
        var calls = 0
        var completion: CheckedContinuation<Void, Error>?
        let row = Task { @MainActor in
            loader.load { calls += 1; try await withCheckedThrowingContinuation { completion = $0 } }
        }
        await row.value
        row.cancel()
        while completion == nil { await Task.yield() }
        loader.load { calls += 1 }
        precondition(calls == 1 && loader.isLoading)
        completion?.resume()
        try await settle(loader)
        precondition(loader.error == nil)

        // Cancellation and ordinary failures stop the spinner and require explicit retry.
        for error in [CancellationError() as Error, URLError(.cancelled), URLError(.timedOut)] {
            loader.load { throw error }
            try await settle(loader)
            precondition(loader.error != nil)
            loader.load { calls += 100 }
            precondition(!loader.isLoading && calls == 1)
            loader.load(retry: true) { calls += 1 }
            try await settle(loader)
            precondition(loader.error == nil)
            calls = 1
        }

        // A cancelled old completion cannot overwrite a newer loading state.
        loader.load { try await withCheckedThrowingContinuation { completion = $0 } }
        await Task.yield()
        loader.cancel()
        var nextCompletion: CheckedContinuation<Void, Error>?
        loader.load { try await withCheckedThrowingContinuation { nextCompletion = $0 } }
        while nextCompletion == nil { await Task.yield() }
        completion?.resume(throwing: URLError(.timedOut))
        await Task.yield()
        precondition(loader.isLoading && loader.error == nil)
        nextCompletion?.resume()
        try await settle(loader)

        // Deallocation cancels the request; the request must not retain its owner.
        var owner: CollectionLoader? = CollectionLoader()
        weak var weakOwner = owner
        var cancelled = false
        owner?.load {
            do { try await Task.sleep(for: .seconds(60)) }
            catch { cancelled = Task.isCancelled; throw error }
        }
        await Task.yield()
        owner = nil
        for _ in 0..<100 where !cancelled { await Task.yield() }
        precondition(weakOwner == nil && cancelled)
        print("PASS: cursor continuation, filtering, deduplication, EOF, no-progress, refresh, stale configuration, row cancellation, single-flight, failure/retry, stale completion, owner deallocation")
    }
}
