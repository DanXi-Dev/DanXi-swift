import SwiftUI
import Disk
import DanXiKit
import Combine

typealias SearchScope = FloorSearchQuery.Mode

struct SearchDates {
    enum Period {
        case any, last7Days, last30Days, custom
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = FloorSearchQuery.timeZone
        return calendar
    }()

    var field: FloorSearchQuery.TimeField = .created
    var period: Period = .any
    var start = calendar.startOfDay(for: .now)
    var end = calendar.startOfDay(for: .now)

    var range: ClosedRange<Date>? {
        switch period {
        case .any: return nil
        case .custom: return start...max(start, end)
        case .last7Days, .last30Days:
            let today = Self.calendar.startOfDay(for: .now)
            let offset = period == .last7Days ? -6 : -29
            let first = Self.calendar.date(byAdding: .day, value: offset, to: today) ?? today
            return first...today
        }
    }
}

@MainActor
class SearchModel: ObservableObject {
    @Published var searchText = "" {
        didSet {
            if self.submitted {
                self.submitted = false
            }
        }
    }
    @Published var submitted = false {
        didSet {
            if submitted {
                navigate()
            }
        }
    }
    @Published var history: [String]
    
    @Published var scope: SearchScope = .fuzzy
    @Published var floorScope: FloorSearchQuery.Scope = .all
    @Published var dates = SearchDates()

    var query: FloorSearchQuery {
        FloorSearchQuery(keyword: searchText, mode: scope, scope: floorScope,
                         timeField: dates.field, dates: dates.range)
    }
    
    init() {
        if let cachedHistory = try? Disk.retrieve("fduhole/search-history.json", from: .appGroup, as: [String].self) {
            history = cachedHistory
        } else {
            history = []
        }
    }
    
    let navigationPublisher = PassthroughSubject<HoleLoader, Never>()
    
    func navigate() {
        if let matchFloor = matchFloor {
            let loader = HoleLoader(floorId: matchFloor)
            navigationPublisher.send(loader)
            submitted = false // prevent showing search page after navigation
        } else if let matchHole = matchHole {
            let loader = HoleLoader(holeId: matchHole)
            navigationPublisher.send(loader)
            submitted = false // prevent showing search page after navigation
        }
    }
    
    var matchFloor: Int? {
        if let match = searchText.wholeMatch(of: /##(?<id>\d+)/) {
            return Int(match.id)
        }
        return nil
    }
    
    var matchHole: Int? {
        if let match = searchText.wholeMatch(of: /#(?<id>\d+)/) {
            return Int(match.id)
        }
        return nil
    }
    
    var matchTags: [Tag] {
        TagStore.shared.tags.filter { $0.name.contains(searchText) }
    }
    
    func appendHistory(_ history: String) {
        if let index = self.history.firstIndex(of: history) {
            self.history.remove(at: index)
        }
        
        self.history.insert(history, at: 0)
        persistHistory()
    }
    
    func removeHistory(_ history: String) {
        if let index = self.history.firstIndex(of: history) {
            self.history.remove(at: index)
        }
        persistHistory()
    }
    
    func clearHistory() {
        self.history = []
        persistHistory()
    }
    
    private func persistHistory() {
        Task {
            try Disk.save(self.history, to: .appGroup, as: "fduhole/search-history.json")
        }
    }
}
