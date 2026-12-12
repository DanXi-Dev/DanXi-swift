import Foundation
import Combine
struct Floor: Equatable {
    let id: Int
    var ranking: Int?
}
struct Hole { let id: Int }
struct FloorPresentation: Identifiable {
    let id = UUID()
    let floor: Floor
    let storey: Int
    init(floor: Floor, storey: Int, floors: [Floor]) { self.floor = floor; self.storey = storey }
}
@MainActor enum ForumAPI {
    static var calls: [Int] = []
    static var sizes: [Int?] = []
    static var all: [Floor] = []
    static var fetch: (Int) async throws -> [Floor] = { _ in [] }
    static func listFloorsInHole(holeId: Int, startFloor: Int, size: Int? = nil) async throws -> [Floor] {
        calls.append(startFloor)
        sizes.append(size)
        return try await fetch(startFloor)
    }
    static func getHole(id: Int) async throws -> Hole { Hole(id: id) }
    static func listAllFloors(holeId: Int) async throws -> [Floor] { all }
}
extension Bundle { static let module = Bundle.main }
@main struct HoleTailRegression {
    @MainActor static func main() async throws {
        let model = HoleTailModel()
        model.floors = (1...3).map { FloorPresentation(floor: Floor(id: $0), storey: $0, floors: []) }
        model.endReached = true
        let originalIDs = model.floors.map(\.id)
        try await model.loadMoreFloors()
        precondition(ForumAPI.calls.isEmpty, "Automatic appearance must not poll EOF")
        var updates = 0
        let observation = model.$floors.dropFirst().sink { _ in updates += 1 }
        try await model.checkForNewReplies()
        try await model.checkForNewReplies()
        precondition(ForumAPI.calls == [3,3] && updates == 0)
        precondition(model.endReached && model.floors.map(\.id) == originalIDs)
        ForumAPI.fetch = { offset in offset == 3 ? [Floor(id:4),Floor(id:5)] : [] }
        try await model.checkForNewReplies()
        precondition(model.floors.map(\.floor.id) == [1,2,3,4,5] && !model.endReached)
        precondition(Array(model.floors.prefix(3)).map(\.id) == originalIDs)
        try await model.loadMoreFloors()
        precondition(model.endReached && ForumAPI.calls == [3,3,3,5])
        ForumAPI.fetch = { _ in try await Task.sleep(for: .milliseconds(40)); return [] }
        let first = Task { try await model.checkForNewReplies() }
        await Task.yield()
        try await Task.sleep(for: .milliseconds(5))
        try await model.checkForNewReplies()
        try await first.value
        precondition(ForumAPI.calls == [3,3,3,5,5], "Only one tail request at a time")
        ForumAPI.fetch = { _ in throw URLError(.timedOut) }
        do { try await model.checkForNewReplies(); fatalError("Expected error") } catch {}
        precondition(model.endReached && !model.loading && model.floors.count == 5)
        ForumAPI.fetch = { _ in [] }
        try await model.checkForNewReplies()
        precondition(model.endReached && !model.loading)
        withExtendedLifetime(observation) {}
        print("PASS: EOF recheck, empty response preserves rows, append preserves IDs, cursor continuation, single flight, error retry")
        try await testCenteredPage()
    }

    @MainActor static func testCenteredPage() async throws {
        let model = HoleTailModel()
        let rows = (0..<30).map { Floor(id: 100 + 3 * $0, ranking: $0) }
        ForumAPI.all = rows
        ForumAPI.calls = []
        ForumAPI.sizes = []
        model.floors = rows[13...23].map { FloorPresentation(floor: $0, storey: $0.ranking! + 1, floors: []) }
        let originalIDs = model.floors.map(\.id)
        ForumAPI.fetch = { offset in
            if offset == 24 {
                try await Task.sleep(for: .milliseconds(30))
                return Array(rows[24...])
            }
            try await Task.sleep(for: .milliseconds(10))
            return Array(rows[3..<13])
        }
        async let next: Void = model.loadMoreFloors()
        async let previous: Void = model.loadPreviousFloors()
        async let duplicate: Void = model.loadPreviousFloors()
        _ = try await (next, previous, duplicate)
        precondition(ForumAPI.calls.sorted() == [3, 24] && ForumAPI.sizes.compactMap { $0 } == [10])
        precondition(model.floors.map(\.floor) == Array(rows[3...]))
        precondition(model.floors.map(\.storey) == Array(4...30))
        precondition(model.floors[10...20].map(\.id) == originalIDs)
        ForumAPI.fetch = { _ in [] }
        try await model.loadMoreFloors()
        precondition(model.endReached && !model.allFloorsLoaded)
        ForumAPI.fetch = { _ in [rows[3]] }
        do { try await model.loadPreviousFloors(); fatalError("Repeated page") }
        catch ForumPaginationError.noProgress {}
        ForumAPI.fetch = { _ in Array(rows.prefix(3)) }
        try await model.loadPreviousFloors()
        precondition(ForumAPI.calls.last == 0 && ForumAPI.sizes.last == 3)
        precondition(model.allFloorsLoaded && model.floors.map(\.floor) == rows)
        let count = ForumAPI.calls.count
        try await model.loadPreviousFloors()
        precondition(ForumAPI.calls.count == count)
        model.floors = Array(model.floors[13...23])
        try await model.loadAllFloors()
        precondition(model.floors.map(\.floor) == rows && model.floors[13...23].map(\.id) == originalIDs)
        print("PASS: concurrent prepend and append, absolute storeys, retry, clipped prefix, full-list order")
    }
}
