import Foundation
import Combine
struct Floor: Equatable { let id: Int }
struct Hole { let id: Int }
struct FloorPresentation: Identifiable {
    let id = UUID()
    let floor: Floor
    let storey: Int
    init(floor: Floor, storey: Int, floors: [Floor]) { self.floor = floor; self.storey = storey }
}
@MainActor enum ForumAPI {
    static var calls: [Int] = []
    static var fetch: (Int) async throws -> [Floor] = { _ in [] }
    static func listFloorsInHole(holeId: Int, startFloor: Int) async throws -> [Floor] {
        calls.append(startFloor)
        return try await fetch(startFloor)
    }
    static func getHole(id: Int) async throws -> Hole { Hole(id: id) }
    static func listAllFloors(holeId: Int) async throws -> [Floor] { [] }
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
    }
}
