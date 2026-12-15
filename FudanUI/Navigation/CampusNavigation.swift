import SwiftUI
import FudanKit
import ViewUtils
import Utils

struct CampusNavigation<Label: View>: View {
    @EnvironmentObject private var navigator: AppNavigator
    @EnvironmentObject private var tabViewModel: TabViewModel
    let label: () -> Label
    
    var body: some View {
        label()
            .navigationDestination(for: CampusSection.self) { section in
                section.destination
                    .environmentObject(navigator)
                    .environmentObject(tabViewModel)
            }
            .navigationDestination(for: Book.self) { book in
                BookDetailPage(book)
                    .environmentObject(navigator)
            }
    }
}

public struct CampusContent: View {
    @EnvironmentObject private var tabViewModel: TabViewModel
    @EnvironmentObject private var navigator: AppNavigator
    @EnvironmentObject private var campusNavigator: CampusNavigator
    @State private var path = NavigationPath()
    
    func appendContent(value: any Hashable) {
        path.append(value)
    }
    
    func appendDetail(value: any Hashable) {
        path.append(value)
    }

    private func navigate(toSection rawSection: String) {
        guard navigator.isCompactMode,
              let section = CampusSection(rawValue: rawSection) else {
            return
        }
        #if os(watchOS)
        path = NavigationPath([section])
        #else
        appendDetail(value: section)
        #endif
    }
    
    public init() {
        
    }
    
    public var body: some View {
        NavigationStack(path: $path) {
            CampusNavigation {
                CampusHome()
            }
        }
        .onReceive(navigator.contentSubject) { value in
            appendContent(value: value)
        }
        .onReceive(navigator.detailSubject) { value, _ in
            if navigator.isCompactMode {
                appendDetail(value: value)
            }
        }
        #if !os(watchOS)
        .onReceive(tabViewModel.navigationControl) { _ in
            if path.isEmpty {
                tabViewModel.scrollControl.send()
            } else {
                path.removeLast(path.count)
            }
        }
        #endif
        .onAppear {
            if let section = campusNavigator.consumePendingCampusSection() {
                navigate(toSection: section)
            }
        }
        .onReceive(campusNavigator.campusSection) { section in
            _ = campusNavigator.consumePendingCampusSection()
            navigate(toSection: section)
        }
    }
}

public struct CampusDetail: View {
    @EnvironmentObject private var navigator: AppNavigator
    @EnvironmentObject private var campusNavigator: CampusNavigator
    @State private var path = NavigationPath()
    
    func appendDetail(item: any Hashable, replace: Bool) {
        if replace {
            path.removeLast(path.count)
        }
        path.append(item)
    }
    
    public init() {
        
    }
    
    public var body: some View {
        NavigationStack(path: $path) {
            CampusNavigation {
                Image(systemName: "square.stack")
                    .symbolVariant(.fill)
                    .foregroundStyle(.tertiary)
                    .font(.system(size: 60))
            }
        }
        .onReceive(navigator.detailSubject) { item, replace in
            appendDetail(item: item, replace: replace)
        }
        .onReceive(campusNavigator.campusSection) { section in
            guard let section = CampusSection(rawValue: section) else { return }
            appendDetail(item: section, replace: false)
        }
    }
}
