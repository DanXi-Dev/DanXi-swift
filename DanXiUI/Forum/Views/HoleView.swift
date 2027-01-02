import SwiftUI
import ViewUtils
import DanXiKit

struct HoleView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var favoriteStore = FavoriteStore.shared
    @ObservedObject private var subscriptionStore = SubscriptionStore.shared
    @ObservedObject private var settings = ForumSettings.shared
    
    private let presentation: HolePresentation
    private let fold: Bool
    private let pinned: Bool
    private let allowDrag: Bool
    private let rowInsets: EdgeInsets
    
    private var hole: Hole {
        presentation.hole
    }
    
    init(presentation: HolePresentation, fold: Bool = false, pinned: Bool = false, allowDrag: Bool = true, rowInsets: EdgeInsets = EdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 9)) {
        self.presentation = presentation
        self.fold = fold
        self.pinned = pinned
        self.allowDrag = allowDrag
        self.rowInsets = rowInsets
    }
    
    var body: some View {
        FoldedView(expand: !fold) {
            HStack(alignment: .center) {
                ScrollView(.horizontal, showsIndicators: false) {
                    tags
                }
                .allowsHitTesting(false)
                Spacer()
                Text("Folded", bundle: .module)
                    .foregroundColor(.secondary)
                    .font(.caption)
                    .fontWeight(.light)
                    .fixedSize()
            }
        } content: {
            // allowDrag == false on the iOS 26 forum home list, so posts can't be dragged (long-press still works)
            if allowDrag {
                fullContent
                    .onDrag {
                        let userActivity = NSUserActivity(activityType: "com.fduhole.forum.viewing-hole")
                        userActivity.userInfo = ["hole-id": hole.id]
                        let itemProvider = NSItemProvider(object: userActivity)
                        return itemProvider
                    }
            } else {
                fullContent
            }
        }
        .id(fold)
        .listRowInsets(rowInsets)
    }
    
    private var fullContent: some View {
        DetailLink(value: hole) {
            VStack(alignment: .leading) {
                tags
                    .padding(.bottom, 3.6)
                holeContent
            }
        }
        .contextMenu {
            previewActions
        } preview: {
            HolePreview(hole, presentation.prefetch, hole.prefetch)
        }
    }
    
    @ViewBuilder
    private var previewActions: some View {
        AsyncButton {
            try await withHaptics {
                try await favoriteStore.toggleFavorite(hole.id)
            }
        } label: {
            Group {
                if favoriteStore.isFavorite(hole.id) {
                    Label(String(localized: "Unfavorite", bundle: .module), systemImage: "star.slash")
                } else {
                    Label(String(localized: "Favorite", bundle: .module), systemImage: "star")
                }
            }
        }
            
        AsyncButton {
            try await withHaptics {
                try await subscriptionStore.toggleSubscription(hole.id)
            }
        } label: {
            if subscriptionStore.isSubscribed(hole.id) {
                Label(String(localized: "Unsubscribe", bundle: .module), systemImage: "bell.slash")
            } else {
                Label(String(localized: "Subscribe", bundle: .module), systemImage: "bell")
            }
        }
            
        Divider()
            
        Button(role: .destructive) {
            if !settings.blockedHoles.contains(hole.id) {
                withAnimation {
                    settings.blockedHoles.append(hole.id)
                }
            }
        } label: {
            Label(String(localized: "Don't Show This Hole", bundle: .module), systemImage: "eye.slash")
        }
    }
    
    private var holeContent: some View {
        Group {
            Text(presentation.firstFloorContent)
                .font(.callout)
                .relativeLineSpacing(.em(0.18))
                .foregroundColor(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(6)
                .padding(.leading, 3)
                .padding(.trailing, 1)
            
            lastFloor
            info
        }
    }
    
    private var tags: some View {
        HStack(alignment: .top) {
            WrappingHStack(alignment: .leading) {
                ForEach(hole.tags) { tag in
                    Group {
                        if tag.highlight {
                            HighlightTagView(tag.name)
                        } else {
                            TagView(tag.name)
                        }
                    }
                }
            }
            Spacer()
            HStack {
                if !hole.firstFloor.specialTag.isEmpty {
                    SpecialTagView(content: hole.firstFloor.specialTag)
                }
                if hole.timeDeleted != nil {
                    SpecialTagView(content: String(localized: "Deleted", bundle: .module))
                }
                if pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
    
    private var info: some View {
        HStack {
            Text(verbatim: "#\(String(hole.id))")
            if hole.hidden {
                Image(systemName: "eye.slash")
                    .foregroundStyle(.orange)
            }
            Spacer()
            Text(hole.timeCreated.autoFormatted())
            Spacer()
            actions
        }
        .font(.caption)
        .foregroundColor(.secondary)
        .padding(.top, 3)
    }
    
    private var actions: some View {
        HStack(alignment: .center, spacing: 15) {
            HStack(alignment: .center, spacing: 3) {
                Image(systemName: "eye")
                Text(String(hole.view))
            }
            
            HStack(alignment: .center, spacing: 3) {
                Image(systemName: "ellipsis.bubble")
                Text(String(hole.reply))
            }
        }
        .font(.caption2)
        .foregroundColor(.secondary)
    }
    
    @ViewBuilder
    private var lastFloor: some View {
        if let lastFloorContent = presentation.lastFloorContent {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(hole.lastFloor.anonyname) replied \(hole.lastFloor.timeCreated.formatted(.relative(presentation: .named, unitsStyle: .wide))):", bundle: .module)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    
                    Text(lastFloorContent)
                        .lineLimit(1)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .foregroundColor(.secondary)
            .padding(.leading, 8)
            .overlay(alignment: .leading) {
                Rectangle()
                    .frame(width: 2.8, height: nil)
                    .padding(.top, 2)
                    .foregroundStyle(.secondary.opacity(0.5))
                    .tint(.primary)
            }
            .padding(.vertical, 1)
            .padding(.leading, 8)
        }
    }
}

private struct HolePreview: View {
    @StateObject private var model: HoleModel
    private let floorPresentations: [FloorPresentation]
    
    init(_ hole: Hole, _ floorPresentations: [FloorPresentation], _ floors: [Floor]) {
        let model = HoleModel(hole: hole)
        model.endReached = true
        self.floorPresentations = floorPresentations
        self._model = StateObject(wrappedValue: model)
    }
    
    var body: some View {
        List {
            ForEach(floorPresentations) { floor in
                FloorView(presentation: floor)
            }
        }
        .listStyle(.inset)
        .disabled(true)
        .environmentObject(model)
    }
}

#Preview {
    let hole: Hole = decodePreviewData(filename: "hole", directory: "forum")
    let holePresentation = HolePresentation(hole: hole)
    
    List {
        HoleView(presentation: holePresentation)
    }
}
