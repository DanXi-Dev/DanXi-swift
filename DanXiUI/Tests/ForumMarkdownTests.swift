import CoreGraphics
import DanXiKit
import XCTest
@testable import DanXiUI
@testable import MarkdownUI

final class ForumMarkdownTests: XCTestCase {
    func testForumPreviewsDecodeNestedFloors() {
        let hole: Hole = decodePreviewData(filename: "hole", directory: "forum")
        let holes: [Hole] = decodePreviewData(filename: "holes", directory: "forum")
        let divisions: [Division] = decodePreviewData(filename: "divisions", directory: "forum")
        XCTAssertEqual(hole.firstFloor.holeId, hole.id)
        XCTAssertFalse(holes.isEmpty)
        XCTAssertFalse(divisions.flatMap(\.pinned).isEmpty)
    }

    func testStickerSizesPreserveAspectRatioWithoutUpscaling() {
        let source = CGSize(width: 240, height: 120)
        XCTAssertEqual(StickerLayout.inlineSize(source, fontSize: 16), CGSize(width: 32, height: 16))
        XCTAssertEqual(StickerLayout.size(source, maximumDimension: 160), CGSize(width: 160, height: 80))
        let small = CGSize(width: 12, height: 24)
        XCTAssertEqual(StickerLayout.inlineSize(small, fontSize: 16), small)
        XCTAssertEqual(StickerLayout.inlineSize(.zero, fontSize: 16), .zero)
    }

    func testMixedFloorPreservesQuoteAndReferenceDestinations() async throws {
        let floor: Floor = decodePreviewData(filename: "floor", directory: "forum")
        let reference = "##\(floor.id)"
        let source = """
        > **前文 \(reference) 后文** $a_b$ ![](dx_heart)
        > ![图片][photo]

        [\(reference)](https://example.org) `\(reference)` \\\(reference)

        [photo]: https://example.org/plot.png
        """
        let content = FloorContent(source, floors: [floor])
        XCTAssertNil(content.leadingMention)
        XCTAssertEqual(content.replyTo, floor.id)
        XCTAssertEqual(content.imageURLs.map(\.absoluteString), ["https://example.org/plot.png"])
        let document = try XCTUnwrap(content.document)
        let prepared = await document.prepared.value
        XCTAssertEqual(prepared.expressions.values.map(\.tex), ["a_b"])
        let quote = try XCTUnwrap(prepared.content.childContent)
        let markdown = quote.renderMarkdown()
        XCTAssertTrue(markdown.contains("danxi-mention://floor/\(floor.id)"))
        XCTAssertTrue(markdown.contains("dx_heart"))
        XCTAssertTrue(markdown.contains("plot.png"))
        XCTAssertEqual(document.source.components(separatedBy: "danxi-mention:").count, 2)

        let reply = FloorContent("\(reference)中文![](dx_heart)", floors: [floor])
        XCTAssertEqual(reply.leadingMention?.floorId, floor.id)
        XCTAssertEqual(reply.document?.source, "中文![](dx_heart)")
    }

    func testDelimitersRespectCodeCurrencyAndContainers() {
        let source = #"""
        价格 \$5 和 $10，另需 $20，公式 \(x_1\)。
        相邻公式 $u$$v$。
        > ~~~
        > $literal$ ![](dx_heart)

        段落续行
            $a$

            $indentedCode$

        > \[
        > \frac{1}{2}
        > \]
        """#
        let expressions = MarkdownSource(source).attachingMath().expressions.values
        XCTAssertEqual(Set(expressions.map(\.tex)), ["x_1", "u", "v", "a", "\n\\frac{1}{2}\n"])
        XCTAssertEqual(expressions.filter(\.display).count, 1)
        XCTAssertEqual(replaceMarkdownTags("`![](dx_heart)`"), "`![](dx_heart)`")
    }

    func testTablePipesStayInsideMathAndPhotoDestinationIsResolved() async {
        let source = """
        | 范数 | 图片 |
        | --- | --- |
        | $|x|$ | ![图][photo] |

        [photo]: https://example.org/p(1).png
        """
        let prepared = await MarkdownDocument(source).prepared.value
        XCTAssertEqual(prepared.expressions.values.map(\.tex), ["|x|"])
        guard case .table(_, let rows) = prepared.content.blocks.first else {
            return XCTFail("Expected a Markdown table")
        }
        XCTAssertEqual(rows.map { $0.cells.count }, [2, 2])
        XCTAssertEqual(rows.last?.cells.last?.content.first?.imageData?.source, "https://example.org/p(1).png")
    }

    func testChineseGlyphsAreVisibleInBothAppearances() async throws {
        let expression = MathExpression(source: "", tex: #"\text{中文}"#, display: false)
        for dark in [false, true] {
            let image = try await MathRenderer.shared.render(expression, fontSize: 16,
                                                             displayScale: 2, dark: dark).image
            // Composite the glyphs over the corresponding background. Dimensions alone
            // cannot tell us if the fallback font drew anything or used the wrong color.
            let canvas = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                                                 bitsPerComponent: 8, bytesPerRow: image.width,
                                                 space: CGColorSpaceCreateDeviceGray(),
                                                 bitmapInfo: CGImageAlphaInfo.none.rawValue))
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            canvas.setFillColor(gray: dark ? 0 : 1, alpha: 1)
            canvas.fill(rect)
            canvas.draw(image, in: rect)
            let pixels = try XCTUnwrap(canvas.data).assumingMemoryBound(to: UInt8.self)
            for half in 0..<2 {
                let columns = (image.width * half / 2)..<(image.width * (half + 1) / 2)
                XCTAssertTrue((0..<image.height).contains { y in
                    columns.contains { x in
                        let value = pixels[y * canvas.bytesPerRow + x]
                        return dark ? value > 128 : value < 128
                    }
                })
            }
        }
    }

    func testMathJaxRendersWithTheProductionOptionsAfterAnError() async throws {
        let renderer = MathRenderer.shared
        do {
            _ = try await renderer.render(MathExpression(source: "", tex: #"\danxiUnknownCommand"#, display: false),
                                          fontSize: 16, displayScale: 2, dark: false)
            XCTFail("Invalid TeX should fall back to source")
        } catch {}
        for tex in [#"10^{200} + 2\cdot 3\times4"#, #"\bm{x}"#,
                    #"\begin{pmatrix}1&2\\3&4\end{pmatrix}"#, #"\color{teal}{\text{中文}}"#,
                    #"\int_0^1 x^2\,dx=\frac13\tag{1}"#, #"x^2 \tag*{中文}"#,
                    #"\begin{align}x&=a\tag{1}\\y&=b\tag{2}\end{align}"#] {
            let expression = MathExpression(source: tex, tex: tex, display: true)
            for dark in [false, true] {
                let result = try await renderer.render(expression, fontSize: 16, displayScale: 2, dark: dark)
                XCTAssertGreaterThan(result.image.width, 0)
                XCTAssertGreaterThan(result.image.height, 0)
            }
        }
    }
}
