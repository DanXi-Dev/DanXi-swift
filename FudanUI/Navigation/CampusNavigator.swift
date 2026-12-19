import SwiftUI
import Combine

public class CampusNavigator: ObservableObject {
    public let campusSection = PassthroughSubject<String, Never>()
    private var pendingCampusSection: String?
    
    public init() { }

    public func navigate(to section: String) {
        pendingCampusSection = section
        campusSection.send(section)
    }

    public func consumePendingCampusSection() -> String? {
        defer { pendingCampusSection = nil }
        return pendingCampusSection
    }
}
