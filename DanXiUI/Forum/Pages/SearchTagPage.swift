import SwiftUI
import ViewUtils
import DanXiKit

struct SearchTagPage: View {
    @ObservedObject private var tagStore = TagStore.shared
    @State private var selectedTags: [String]
    @State private var searchText = ""
    @FocusState private var isInputFocused: Bool
    @ScaledMetric(relativeTo: .footnote) private var activeInputMinWidth: CGFloat = 80
    
    init(tagName: String) {
        self._selectedTags = State(initialValue: [tagName])
    }
    
    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    private var suggestedTags: [Tag] {
        guard !trimmedSearchText.isEmpty else { return [] }
        return Array(
            tagStore.tags
                .filter { !selectedTags.contains($0.name) && $0.name.localizedCaseInsensitiveContains(trimmedSearchText) }
                .sorted {
                    let lExact = $0.name.caseInsensitiveCompare(trimmedSearchText) == .orderedSame
                    let rExact = $1.name.caseInsensitiveCompare(trimmedSearchText) == .orderedSame
                    return lExact != rExact ? lExact : $0.temperature > $1.temperature
                }
                .prefix(8)
        )
    }
    
    private func addTag(_ name: String) {
        searchText = ""
        isInputFocused = false
        if !selectedTags.contains(name) {
            withAnimation {
                selectedTags.append(name)
            }
        }
    }
    
    var body: some View {
        ForumList {
            Section {
                WrappingHStack(alignment: .leading, verticalSpacing: 6) {
                    ForEach(selectedTags, id: \.self) { tagName in
                        Button {
                            withAnimation {
                                selectedTags.removeAll { $0 == tagName }
                            }
                        } label: {
                            if tagStore.tags.first(where: { $0.name == tagName })?.highlight == true {
                                HighlightTagView(tagName, deletable: true)
                            } else {
                                TagView(tagName, deletable: true)
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    
                    TextField(selectedTags.isEmpty ? String(localized: "Add Tag", bundle: .module) : "", text: $searchText)
                        .font(.footnote)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isInputFocused)
                        .submitLabel(.done)
                        .onSubmit {
                            if let match = suggestedTags.first(where: { $0.name.caseInsensitiveCompare(trimmedSearchText) == .orderedSame }) {
                                addTag(match.name)
                            } else {
                                isInputFocused = false
                            }
                        }
                        .layoutStreched(minWidth: isInputFocused || !searchText.isEmpty || selectedTags.isEmpty ? activeInputMinWidth : 1)
                }
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .onTapGesture {
                    isInputFocused = true
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            }
            
            if !suggestedTags.isEmpty {
                Section {
                    ForEach(suggestedTags) { tag in
                        Button {
                            addTag(tag.name)
                        } label: {
                            HStack {
                                Label(tag.name, systemImage: "tag")
                                    .foregroundColor(randomColor(tag.name))
                                Label(String(tag.temperature), systemImage: "flame")
                                    .font(.footnote)
                                    .foregroundColor(.separator)
                            }
                        }
                    }
                }
            }
            
            if !selectedTags.isEmpty {
                let currentTags = selectedTags
                AsyncCollection { (presentations: [HolePresentation]) in
                    let holes = try await ForumAPI.listHolesByTags(
                        tagNames: currentTags,
                        startTime: presentations.last?.hole.timeUpdated
                    )
                    let existingIds = Set(presentations.map(\.id))
                    return holes
                        .filter { !existingIds.contains($0.id) }
                        .map { HolePresentation(hole: $0) }
                } content: { presentation in
                    Section {
                        HoleView(presentation: presentation)
                            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    }
                }
                .id(currentTags)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(selectedTags.isEmpty ? String(localized: "All Tags", bundle: .module) : selectedTags.joined(separator: " + "))
        .watermark()
        .task {
            if !tagStore.initialized {
                try? await tagStore.refreshTags()
            }
        }
    }
}
