import Foundation

/// A protocol that represents any Markdown content.
public protocol MarkdownContentProtocol {
  var _markdownContent: MarkdownContent { get }
}

/// A Markdown content value.
///
/// A Markdown content value consists of a sequence of blocks – structural elements like paragraphs, blockquotes, lists,
/// headings, thematic breaks, and code blocks. Some blocks, like blockquotes and list items, contain other blocks; others,
/// like headings and paragraphs, have inline text, links, emphasized text, etc.
///
/// You can create a Markdown content value by passing a Markdown-formatted string to ``init(_:)``.
///
/// ```swift
/// let content = MarkdownContent("You can try **CommonMark** [here](https://spec.commonmark.org/dingus/).")
/// ```
///
/// Alternatively, you can build a Markdown content value using a domain-specific language for blocks and inline text.
///
/// ```swift
/// let content = MarkdownContent {
///   Paragraph {
///     "You can try "
///     Strong("CommonMark")
///     SoftBreak()
///     InlineLink("here", destination: URL(string: "https://spec.commonmark.org/dingus/")!)
///     "."
///   }
/// }
/// ```
///
/// Once you have created a Markdown content value, you can display it using a ``Markdown`` view.
///
/// ```swift
/// var body: some View {
///   Markdown(self.content)
/// }
/// ```
///
/// A Markdown view also offers initializers that take a Markdown-formatted string ``Markdown/init(_:baseURL:imageBaseURL:)-63py1``,
/// or a Markdown content builder ``Markdown/init(baseURL:imageBaseURL:content:)``, so you don't need to create a
/// Markdown content value before displaying it.
///
/// ```swift
/// var body: some View {
///   VStack {
///     Markdown("You can try **CommonMark** [here](https://spec.commonmark.org/dingus/).")
///     Markdown {
///       Paragraph {
///         "You can try "
///         Strong("CommonMark")
///         SoftBreak()
///         InlineLink("here", destination: URL(string: "https://spec.commonmark.org/dingus/")!)
///         "."
///       }
///     }
///   }
/// }
/// ```
public struct MarkdownContent: Equatable, MarkdownContentProtocol {
  /// Returns a Markdown content value with the sum of the contents of all the container blocks
  /// present in this content.
  ///
  /// You can use this property to access the contents of a blockquote or a list. Returns `nil` if
  /// there are no container blocks.
  public var childContent: MarkdownContent? {
    let children = self.blocks.map(\.children).flatMap { $0 }
    return children.isEmpty ? nil : .init(blocks: children)
  }

  public var _markdownContent: MarkdownContent { self }
  let blocks: [BlockNode]

  init(blocks: [BlockNode] = []) {
    self.blocks = blocks
  }

  init(block: BlockNode) {
    self.init(blocks: [block])
  }

  init(_ components: [MarkdownContentProtocol]) {
    self.init(blocks: components.map(\._markdownContent).flatMap(\.blocks))
  }

  /// Creates a Markdown content value from a Markdown-formatted string.
  /// - Parameter markdown: A Markdown-formatted string.
  public init(_ markdown: String) {
    self.init(blocks: .init(markdown: markdown))
  }

  /// Creates a Markdown content value composed of any number of blocks.
  /// - Parameter content: A Markdown content builder that returns the blocks that form the Markdown content.
  public init(@MarkdownContentBuilder content: () -> MarkdownContent) {
    self.init(blocks: content().blocks)
  }

  /// Separates opaque block attachments after parsing, including inside lists and quotes.
  /// Inline attachments remain part of the original paragraph and its text styles.
  public func separatingImages(where isBlockImage: (String) -> Bool) -> MarkdownContent {
    .init(blocks: self.blocks.rewrite { (block: BlockNode) -> [BlockNode] in
      guard case .paragraph(let content) = block else { return [block] }
      let segments = imageSegments(content, where: isBlockImage)
      guard segments.contains(where: { if case .image = $0 { return true }; return false }) else {
        return [block]
      }
      func whitespace(_ inline: InlineNode) -> Bool {
        switch inline {
        case .softBreak, .lineBreak: return true
        case .text(let text): return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: return false
        }
      }
      return segments.compactMap { segment in
        switch segment {
        case .image(let image): return .paragraph(content: [image])
        case .text(let inlines):
          let trimmed = inlines.drop(while: whitespace).reversed().drop(while: whitespace).reversed()
          return trimmed.isEmpty ? nil : .paragraph(content: Array(trimmed))
        }
      }
    })
  }

  /// Renders this Markdown content value as a Markdown-formatted text.
  public func renderMarkdown() -> String {
    let result = self.blocks.renderMarkdown()
    return result.hasSuffix("\n") ? String(result.dropLast()) : result
  }

  /// Renders this Markdown content value as plain text.
  public func renderPlainText() -> String {
    let result = self.blocks.renderPlainText()
    return result.hasSuffix("\n") ? String(result.dropLast()) : result
  }

  /// Renders this Markdown content value as HTML code.
  public func renderHTML() -> String {
    self.blocks.renderHTML()
  }
}

private enum ImageSegment {
  case text([InlineNode])
  case image(InlineNode)
}

/// Split style and link wrappers at a block image, preserving the wrapper on
/// both adjoining text runs and the destination of a linked image.
private func imageSegments(_ inlines: [InlineNode], where isBlock: (String) -> Bool) -> [ImageSegment] {
  var segments: [ImageSegment] = []
  var text: [InlineNode] = []
  func appendImage(_ image: InlineNode) {
    if !text.isEmpty {
      segments.append(.text(text))
      text = []
    }
    segments.append(.image(image))
  }

  for inline in inlines {
    switch inline {
    case .image(let url, _) where isBlock(url):
      appendImage(inline)
    case .emphasis, .strong, .strikethrough, .link:
      for segment in imageSegments(inline.children, where: isBlock) {
        switch segment {
        case .text(let children):
          var wrapper = inline
          wrapper.children = children
          text.append(wrapper)
        case .image(let image):
          if case .link(let destination, _) = inline {
            appendImage(.link(destination: destination, children: [image]))
          } else {
            appendImage(image)
          }
        }
      }
    default:
      text.append(inline)
    }
  }
  if !text.isEmpty { segments.append(.text(text)) }
  return segments
}
