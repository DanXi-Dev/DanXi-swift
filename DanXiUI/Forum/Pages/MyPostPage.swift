import SwiftUI
import ViewUtils
import DanXiKit

struct MyPostPage: View {
    @ObservedObject private var settings = ForumSettings.shared
    @State private var nextPageDate: Date?
    
    var body: some View {
        ForumList {
            AsyncCollection { (presentations: [HolePresentation]) in
                var cursor = presentations.isEmpty ? nil : nextPageDate
                while true {
                    try Task.checkCancellation()
                    let holes = try await ForumAPI.listMyHoles(startTime: cursor)
                    if holes.isEmpty {
                        return []
                    }
                    guard let nextDate = holes.last?.timeUpdated,
                          cursor == nil || nextDate.ISO8601Format() < cursor!.ISO8601Format() else {
                        throw ForumPaginationError.noProgress
                    }
                    cursor = nextDate
                    nextPageDate = nextDate
                    let visible = holes.compactMap { hole -> HolePresentation? in
                        guard !settings.hiddenMyHoles.contains(hole.id) else { return nil }
                        let presentation = HolePresentation(hole: hole)
                        guard !(settings.foldedContent == .hide && presentation.sensitive) else { return nil }
                        return presentation
                    }
                    if !visible.isEmpty {
                        return visible
                    }
                }
            } content: { presentation in
                if !settings.hiddenMyHoles.contains(presentation.hole.id) && !(settings.foldedContent == .hide && presentation.sensitive) {
                    let fold = settings.foldedContent == .fold && presentation.sensitive
                    Section {
                        HoleView(presentation: presentation, fold: fold)
                            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            withAnimation {
                                settings.hiddenMyHoles.append(presentation.hole.id)
                            }
                        } label: {
                            Label {
                                Text("Hide", bundle: .module)
                            } icon: {
                                Image(systemName: "eye.slash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(String(localized: "My Post", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .watermark()
    }
}
