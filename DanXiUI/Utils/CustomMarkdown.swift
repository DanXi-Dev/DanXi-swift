import DanXiKit
import MarkdownUI
import SwiftUI
import ViewUtils
import Utils

public struct CustomMarkdown: View {
    private let document: MarkdownDocument
    private var mentions: [String: FloorMention] = [:]
    private var interactive = false
    @ObservedObject private var stickerStore = StickerStore.shared
    @State private var prepared: DisplayContent?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .callout) private var fontSize = 16.0

    private struct Request: Hashable {
        let source: String
        let fontSize: CGFloat
        let displayScale: CGFloat
        let dark: Bool
    }

    private struct DisplayContent {
        let request: Request
        let markdown: PreparedMarkdown
        let math: [MathExpression: RenderedMath]
    }

    private var request: Request {
        Request(source: document.source, fontSize: fontSize,
                displayScale: displayScale, dark: colorScheme == .dark)
    }

    private var theme: Theme {
        Theme.gitHub
            .paragraph { configuration in
                configuration.label.relativeLineSpacing(.em(0.18))
            }
            .text {
                ForegroundColor(.primary)
                BackgroundColor(.clear)
                FontSize(fontSize)
            }
            .link { ForegroundColor(Color.link) }
    }

    init(_ document: MarkdownDocument, mentions: [String: FloorMention], interactive: Bool) {
        self.document = document
        self.mentions = mentions
        self.interactive = interactive
    }

    public init(_ source: String) { self.document = MarkdownDocument(source) }

    // Retained for external clients; forum code always supplies the original source.
    public init(_ content: MarkdownContent) { self.document = MarkdownDocument(content.renderMarkdown()) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let prepared, prepared.request == request ||
                (prepared.request.source == request.source && prepared.markdown.expressions.isEmpty) {
                Markdown(prepared.markdown.content)
                    .markdownTheme(theme)
                    .markdownSoftBreakMode(.lineBreak)
                    .markdownImageProvider(CustomImageProvider(
                        expressions: prepared.markdown.expressions, math: prepared.math,
                        stickers: stickerStore.stickerImage, mentions: mentions, interactive: interactive
                    ))
                    .markdownInlineImageProvider(ImageProviderWithSticker(
                        expressions: prepared.markdown.expressions, math: prepared.math,
                        stickers: stickerStore.stickerImage, renderedFontSize: prepared.request.fontSize
                    ))
            }
        }
        .task(id: request) {
            let request = self.request
            guard !Task.isCancelled else { return }
            let result = await document.prepared.value
            guard !Task.isCancelled else { return }
            if result.expressions.isEmpty {
                prepared = DisplayContent(request: request, markdown: result, math: [:])
                return
            }
            do {
                let math = try await MathRenderer.shared.renderAll(Set(result.expressions.values),
                    fontSize: request.fontSize, displayScale: request.displayScale, dark: request.dark)
                try Task.checkCancellation()
                prepared = DisplayContent(request: request, markdown: result, math: math)
            } catch is CancellationError {
                return
            } catch {
                assertionFailure("Unexpected formula preparation error: \(error)")
            }
        }
    }
}

struct ImageProviderWithSticker: InlineImageProvider {
    let expressions: [String: MathExpression]
    let math: [MathExpression: RenderedMath]
    let stickers: [String: LoadedImage]
    let renderedFontSize: CGFloat

    func preparedAttachment(with url: URL, label: String, fontSize: CGFloat) -> Text? {
        if let sticker = stickers[url.absoluteString] {
            return StickerLayout.inlineAttachment(sticker.uiImage, fontSize: fontSize)
        }
        guard let expression = expressions[url.absoluteString] else {
            // In a heading or mixed table cell the renderer accepts Text attachments.
            // Keep even an image with an empty alt label accessible from that line.
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                var link = AttributedString(label.isEmpty ? String(localized: "[Image]", bundle: .module) : label)
                link.link = url
                return Text(link)
            }
            return nil
        }
        guard let rendered = math[expression] else {
            return Text(verbatim: expression.source)
        }
        // Headings may use a different font size; scale the prepared attachment without rerasterizing.
        let ratio = fontSize / renderedFontSize
        return Text(Image(rendered.image, scale: rendered.scale / ratio,
                          label: Text(verbatim: expression.source)).renderingMode(.original))
            .baselineOffset(rendered.baseline * ratio)
    }

    func attachment(with url: URL, label: String, fontSize: CGFloat,
                    displayScale: CGFloat, colorScheme: ColorScheme) async throws -> Text {
        // A deep link can open the floor before the forum home has loaded its stickers.
        guard url.scheme == nil else { return Text(verbatim: label) }
        try? await StickerStore.shared.initialize()
        if let loaded = await MainActor.run(body: { StickerStore.shared.stickerImage[url.absoluteString] }) {
            return StickerLayout.inlineAttachment(loaded.uiImage, fontSize: fontSize)
        }
        return Text(verbatim: label.isEmpty ? String(localized: "[Sticker]", bundle: .module) : label)
    }

    func image(with url: URL, label: String) async throws -> Image {
        guard let sticker = stickers[url.absoluteString] else {
            throw LocatableError(String(localized: "Sticker parse failed.", bundle: .module))
        }
        return StickerLayout.inlineImage(sticker.uiImage, fontSize: 16)
    }
}

struct CustomImageProvider: ImageProvider {
    let expressions: [String: MathExpression]
    let math: [MathExpression: RenderedMath]
    let stickers: [String: LoadedImage]
    let mentions: [String: FloorMention]
    let interactive: Bool

    func makeImage(url: URL?) -> some View {
        Group {
            if let url {
                if let mention = mentions[url.absoluteString] {
                    FloorMentionCard(mention: mention, interactive: interactive)
                } else if let expression = expressions[url.absoluteString] {
                    MathBlockView(expression: expression, rendered: math[expression])
                } else if let loadedImage = stickers[url.absoluteString] {
                    let size = StickerLayout.size(loadedImage.uiImage.size, maximumDimension: 160)
                    loadedImage.image
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: size.width, maxHeight: size.height)
                } else if url.scheme == nil {
                    Text("[Sticker]", bundle: .module)
                        .task { try? await StickerStore.shared.initialize() }
                } else if Proxy.shared.shouldTryProxy, Proxy.shared.outsideCampus {
                    ImageView(url, proxiedURL: Proxy.shared.createProxiedURL(url: url))
                } else {
                    ImageView(url)
                }
            } else {
                EmptyView()
            }
        }
    }
}


/// Bound presentation independently of the dimensions stored in the sticker cache.
enum StickerLayout {
    static func size(_ original: CGSize, maximumDimension: CGFloat) -> CGSize {
        guard original.width > 0, original.height > 0,
              original.width.isFinite, original.height.isFinite,
              maximumDimension > 0, maximumDimension.isFinite else { return .zero }
        let factor = min(1, maximumDimension / max(original.width, original.height))
        return CGSize(width: original.width * factor, height: original.height * factor)
    }

    static func inlineSize(_ original: CGSize, fontSize: CGFloat) -> CGSize {
        size(original, maximumDimension: min(128, fontSize * 2))
    }

    static func inlineAttachment(_ image: UIImage, fontSize: CGFloat) -> Text {
        let size = inlineSize(image.size, fontSize: fontSize)
        // Centre the sticker on the neighbouring text instead of resting its bottom on the baseline.
        let offset = (UIFont.systemFont(ofSize: fontSize).capHeight - size.height) / 2
        return Text(inlineImage(image, size: size)).baselineOffset(offset)
    }

    static func inlineImage(_ image: UIImage, fontSize: CGFloat) -> Image {
        inlineImage(image, size: inlineSize(image.size, fontSize: fontSize))
    }

    private static func inlineImage(_ image: UIImage, size: CGSize) -> Image {
        guard let cgImage = image.cgImage, size.width > 0 else {
            return Image(systemName: "photo")
        }
        // Adjust logical size without allocating or drawing a new bitmap.
        let scale = image.scale * image.size.width / size.width
        let bounded = UIImage(cgImage: cgImage, scale: scale, orientation: image.imageOrientation)
        return Image(uiImage: bounded).renderingMode(.original)
    }
}

func replaceMarkdownTags(_ content: String) -> String {
    let source = MarkdownSource(normalizeLineEndings(content: content))
    let definitions = source.spans.compactMap { span -> String? in
        guard case .definition = span.kind else { return nil }
        return String(source.source[span.range])
    }.joined(separator: "\n")
    var result = source.source
    for span in source.spans.reversed() {
        let label: String
        switch span.kind {
        case .math:
            label = String(localized: "[Formula]", bundle: .module)
        case .image:
            let markup = String(source.source[span.range])
            // Resolve reference-style images using the definitions from this floor.
            let imageSource = definitions.isEmpty ? markup : markup + "\n\n" + definitions
            guard let url = MarkdownContent.imageSources(in: imageSource).first else { continue }
            label = StickerStore.shared.stickerSet.contains(url)
                ? String(localized: "[Sticker]", bundle: .module) : String(localized: "[Image]", bundle: .module)
        case .code, .destination, .definition:
            continue
        }
        result.replaceSubrange(span.range, with: label)
    }
    return result
}

func inlineAttributed(_ content: String, multiline: Bool = false) -> AttributedString {
    let replacedContent = replaceMarkdownTags(content)
    var processedContent = replacedContent
    
    if multiline {
        let lines = replacedContent.split(separator: "\n")
        let nonEmptyLines = lines.filter { line in
            !line.trimmingCharacters(in: .whitespaces).isEmpty
        }
        processedContent = nonEmptyLines.joined(separator: "\n")
    }
    
    let options = if multiline {
        AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    } else {
        AttributedString.MarkdownParsingOptions()
    }
    
    if let attributedString = try? AttributedString(markdown: processedContent, options: options) {
        return attributedString
    }
    return AttributedString(processedContent)
}
