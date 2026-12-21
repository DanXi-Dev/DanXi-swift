import SwiftUI
import ViewUtils
import Utils
import BetterSafariView
import DanXiKit

struct CurriculumNavigation<Label: View>: View {
    @EnvironmentObject private var navigator: AppNavigator
    let label: () -> Label
    
    var body: some View {
        label()
            .navigationDestination(for: CourseGroup.self) { course in
                CoursePage(courseGroup: course)
            }
            .navigationDestination(for: CurriculumSection.self) { section in
                switch section {
                case .moderate:
                    CurriculumModeratePage()
                }
            }
    }
}

public struct CurriculumContent: View {
    @EnvironmentObject private var tabViewModel: TabViewModel
    @EnvironmentObject private var navigator: AppNavigator
    @State private var path = NavigationPath()
    
    @State private var openURL: URL? = nil
    
    func appendContent(value: any Hashable) {
        path.append(value)
    }
    
    func appendDetail(value: any Hashable) {
        path.append(value)
    }
    
    public init() { }
    
    public var body: some View {
        NavigationStack(path: $path) {
            CurriculumNavigation {
                CurriculumHomePage()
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
        .onReceive(tabViewModel.navigationControl) { _ in
            if path.isEmpty {
                tabViewModel.scrollControl.send()
            } else {
                path.removeLast(path.count)
            }
        }
    }
}

public struct CurriculumEmbeddedContent: View {
    @EnvironmentObject private var tabViewModel: TabViewModel
    @EnvironmentObject private var navigator: AppNavigator
    @Binding private var path: NavigationPath
    
    @State private var openURL: URL? = nil
    
    func appendContent(value: any Hashable) {
        path.append(value)
    }
    
    func appendDetail(value: any Hashable) {
        path.append(value)
    }
    
    public init(path: Binding<NavigationPath>) {
        self._path = path
    }
    
    public var body: some View {
        CurriculumNavigation {
            CurriculumHomePage()
        }
        .onReceive(navigator.contentSubject) { value in
            appendContent(value: value)
        }
        .onReceive(navigator.detailSubject) { value, _ in
            if navigator.isCompactMode {
                appendDetail(value: value)
            }
        }
        .onReceive(tabViewModel.navigationControl) { _ in
            if path.isEmpty {
                tabViewModel.scrollControl.send()
            } else {
                path.removeLast(path.count)
            }
        }
    }
}

private enum CurriculumDetailRoot {
    case course(CourseGroup)
    case section(CurriculumSection)
}

public struct CurriculumDetail: View {
    public init() { }
    
    public var body: some View {
        DetailNavigationStack(
            resolveRoot: { item -> CurriculumDetailRoot? in
                if let course = item as? CourseGroup {
                    return .course(course)
                }
                if let section = item as? CurriculumSection {
                    return .section(section)
                }
                return nil
            },
            root: { root in
                switch root {
                case .course(let course):
                    CoursePage(courseGroup: course)
                case .section(.moderate):
                    CurriculumModeratePage()
                }
            },
            placeholder: {
                Image(systemName: "books.vertical")
                    .symbolVariant(.fill)
                    .foregroundStyle(.tertiary)
                    .font(.system(size: 60))
            },
            navigation: { root in
                CurriculumNavigation {
                    root
                }
            }
        )
    }
}
