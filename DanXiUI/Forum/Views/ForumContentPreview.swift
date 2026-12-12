import SwiftUI
import DanXiKit

struct ForumContentPreview: View {
    private let content: FloorContent
    private let interactive: Bool
    private let hideLeadingMention: Bool

    init(_ content: FloorContent, interactive: Bool = false, hideLeadingMention: Bool = false) {
        self.content = content
        self.interactive = interactive
        self.hideLeadingMention = hideLeadingMention
    }

    init(content: String, contextMentions: [Mention] = [], contextFloors: [Floor] = []) {
        self.init(FloorContent(content, mentions: contextMentions, floors: contextFloors))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let mention = content.leadingMention, !hideLeadingMention || content.document == nil {
                FloorMentionCard(mention: mention, interactive: interactive)
            }
            if let document = content.document {
                CustomMarkdown(document, mentions: content.mentionsByURL, interactive: interactive)
            }
        }
    }
}

struct FloorMentionCard: View {
    let mention: FloorMention
    let interactive: Bool

    var body: some View {
        switch mention {
        case .local(let floor):
            if interactive { LocalMentionView(floor) } else { MentionView(floor) }
        case .remote(let mention):
            if interactive { RemoteMentionView(mention) } else { MentionView(mention) }
        }
    }
}
