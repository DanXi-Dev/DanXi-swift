import SwiftUI
import DanXiKit

struct SimpleFloorView: View {
    let floor: Floor
    var compact = false
    @Environment(\.dynamicTypeSize) private var typeSize
    
    var body: some View {
        VStack(alignment: .leading, spacing: 5.0) {
            let poster = PosterView(name: floor.anonyname, isPoster: false)
            if compact && !typeSize.isAccessibilitySize {
                HStack(alignment: .firstTextBaseline) {
                    poster
                    Spacer()
                    metadata
                }
            } else {
                poster
            }
            Text(inlineAttributed(floor.content))
                .font(.callout)
                .foregroundColor(floor.deleted ? .secondary : .primary)
                .multilineTextAlignment(.leading)
                .lineLimit(6)
            if !compact || typeSize.isAccessibilitySize {
                metadata
            }
        }
        .listRowInsets(EdgeInsets(top: 11, leading: 11, bottom: 11, trailing: 11))
    }
    
    private var metadata: some View {
        HStack {
            Text(verbatim: "##\(String(floor.id))")
            if !compact || typeSize.isAccessibilitySize { Spacer() }
            Text(floor.timeCreated.autoFormatted())
        }
        .font(.caption)
        .foregroundColor(compact ? .secondary : .separator)
    }
}

#Preview {
    let floor: Floor = decodePreviewData(filename: "floor", directory: "forum")
    
    List {
        SimpleFloorView(floor: floor)
    }
}
