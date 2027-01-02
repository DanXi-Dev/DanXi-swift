import SwiftUI
import ViewUtils
import DanXiKit

struct SearchTagPage: View {
    let tagName: String
    @StateObject private var model: SearchTagModel
    @ObservedObject private var settings = ForumSettings.shared
    @State private var unfoldAll = false
    
    init(tagName: String) {
        self.tagName = tagName
        self._model = StateObject(wrappedValue: SearchTagModel(tagName: tagName))
    }
    
    private var isFoldedSensitiveTag: Bool {
        !settings.blockedTags.contains(tagName) && settings.foldedContent == .fold && tagName.starts(with: "*")
    }
    
    var body: some View {
        Group {
            if settings.isTagHidden(tagName) {
                Text("This tag has been blocked", bundle: .module)
                    .foregroundColor(.secondary)
            } else {
                ForumList {
                    AsyncCollection(model.holes, endReached: model.endReached, showsEndDivider: true, action: model.loadMoreHoles) { presentation in
                        let fold = !unfoldAll && settings.foldedContent == .fold && presentation.sensitive
                        Section {
                            HoleView(presentation: presentation, fold: fold)
                                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                        }
                    }
                    .id(model.configurationId)
                }
                .refreshable {
                    try? await withHaptics(success: false) {
                        try await model.refresh()
                    }
                }
            }
        }
        .onChange(of: settings.blockedHoles) { _ in
            withAnimation {
                model.applyFilterSettings()
            }
        }
        .onChange(of: settings.blockedTags) { _ in
            if !isFoldedSensitiveTag {
                unfoldAll = false
            }
            withAnimation {
                model.applyFilterSettings()
            }
        }
        .onChange(of: settings.foldedContent) { _ in
            if !isFoldedSensitiveTag {
                unfoldAll = false
            }
            withAnimation {
                model.applyFilterSettings()
            }
        }
        .toolbar {
            if isFoldedSensitiveTag {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation {
                            unfoldAll.toggle()
                        }
                    } label: {
                        Image(systemName: unfoldAll ? "eye.slash" : "eye")
                            .imageScale(.medium)
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(tagName)
        .watermark()
    }
}
