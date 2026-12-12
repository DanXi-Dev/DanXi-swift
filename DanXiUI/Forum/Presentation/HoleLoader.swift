import SwiftUI
import ViewUtils
import DanXiKit

struct HoleLoader: Hashable {
    var floorId: Int?
    var holeId: Int?
    var hole: Hole?
    var floor: Floor?
    
    // MARK: - Initializer
    
    init() { }
    
    init(floorId: Int) {
        self.floorId = floorId
    }
    
    init(holeId: Int) {
        self.holeId = holeId
    }
    
    init(_ hole: Hole) {
        self.hole = hole
    }
    
    init(_ floor: Floor) {
        self.floor = floor
    }
    
    // MARK: - Loaders
    
    func load() async throws -> HoleModel {
        if let target = floorId ?? floor?.id {
            let floors = try await ForumAPI.getFloorSurroundings(id: target, size: 5, knownFloor: floor)
            guard let first = floors.first, first.ranking != nil else { throw URLError(.badServerResponse) }
            let hole = try await ForumAPI.getHole(id: first.holeId)
            return await HoleModel(hole: hole, floors: floors, scrollTo: target)
        }
        if let hole { return await HoleModel(hole: hole) }
        guard let holeId else { throw URLError(.badURL) }
        let hole = try await ForumAPI.getHole(id: holeId)
        return await HoleModel(hole: hole)
    }
}

struct HoleLoaderPage: View {
    let loader: HoleLoader

    var body: some View {
        AsyncContentView(
            defaultAction: loader.load,
            previousAction: { try await $0.loadPreviousFloors() },
            nextAction: { try await $0.loadMoreFloors() }
        ) { model, actions in
            HolePage(model, pageActions: actions)
        }
    }
}
