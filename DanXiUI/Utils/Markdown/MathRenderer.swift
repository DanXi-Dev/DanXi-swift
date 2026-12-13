import CoreText
import Foundation
import MathJaxSwift
import SwiftDraw

struct RenderedMath {
    let image: CGImage
    let scale: CGFloat
    let baseline: CGFloat
}

/// A single executor owns JavaScriptCore, conversion and rasterization. Nothing waits on it
/// synchronously from a View body. No UIKit views or live trait collections are used here.
actor MathRenderer {
    static let shared = MathRenderer()
    private var engine: MathJax?
    private var svgCache: [MathExpression: String] = [:]
    private var svgOrder: [MathExpression] = []
    private var svgBytes = 0
    private let images = NSCache<NSString, CachedImage>()

    private final class CachedImage {
        let value: RenderedMath
        init(_ value: RenderedMath) { self.value = value }
    }

    private init() {
        images.totalCostLimit = 32 * 1024 * 1024
        images.countLimit = 256
    }

    func preload(_ expressions: [MathExpression]) {
        // SVGs are independent of display scale, theme and Dynamic Type.
        for expression in expressions {
            guard !Task.isCancelled else { return }
            _ = try? svg(for: expression)
        }
    }

    func renderAll(_ expressions: Set<MathExpression>, fontSize: CGFloat,
                   displayScale: CGFloat, dark: Bool) async throws -> [MathExpression: RenderedMath] {
        var result: [MathExpression: RenderedMath] = [:]
        for expression in expressions {
            try Task.checkCancellation()
            do {
                result[expression] = try render(expression, fontSize: fontSize,
                                                displayScale: displayScale, dark: dark)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A failed formula has a final source-text fallback; do not retry from the view.
            }
            await Task.yield()
        }
        try Task.checkCancellation()
        return result
    }

    func render(_ expression: MathExpression, fontSize: CGFloat,
                displayScale: CGFloat, dark: Bool) throws -> RenderedMath {
        try Task.checkCancellation()
        let key = "\(fontSize)|\(displayScale)|\(dark)|\(expression.display)|\(expression.tex)" as NSString
        if let cached = images.object(forKey: key) { return cached.value }
        let raw = try svg(for: expression)
        let geometry = try MathSVGGeometry(raw)
        guard fontSize.isFinite, fontSize > 0, displayScale.isFinite, displayScale > 0,
              let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil) else {
            throw MathRenderError.tooLarge
        }
        let xHeight = CTFontGetXHeight(font)
        let size = CGSize(width: geometry.width * xHeight, height: geometry.height * xHeight)
        // Bound texture allocations, including pathological but valid TeX.
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              size.width <= 16_384, size.height <= 4096,
              ceil(size.width * displayScale) * ceil(size.height * displayScale) <= 8_000_000 else {
            throw MathRenderError.tooLarge
        }
        // SwiftDraw's root viewport uses integer lengths. Express it in device pixels
        // so a sub-point stroke or glyph never gets a zero-sized viewport.
        let width = Int(ceil(size.width * displayScale))
        let height = Int(ceil(size.height * displayScale))
        // Resolve only inherited currentColor. Explicit TeX fill/stroke colors are preserved.
        var svg = raw
        svg.replaceSubrange(geometry.rootRange, with: geometry.root
            .replacingOccurrences(of: geometry.widthAttribute, with: "width=\"\(width)\"")
            .replacingOccurrences(of: geometry.heightAttribute, with: "height=\"\(height)\"")
            .replacingOccurrences(of: "<svg ", with: "<svg color=\"\(dark ? "#ffffff" : "#000000")\" "))
        guard let drawing = SwiftDraw.SVG(data: Data(svg.utf8)) else {
            throw MathRenderError.invalidSVG
        }
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MathRenderError.tooLarge
        }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(drawing)
        guard let image = context.makeImage() else { throw MathRenderError.invalidSVG }
        let rendered = RenderedMath(image: image, scale: displayScale, baseline: geometry.baseline * xHeight)
        images.setObject(CachedImage(rendered), forKey: key, cost: image.bytesPerRow * image.height)
        return rendered
    }

    private func svg(for expression: MathExpression) throws -> String {
        if let cached = svgCache[expression] { return cached }
        guard expression.tex.utf8.count <= 16_384 else { throw MathRenderError.tooLarge }
        if engine == nil { engine = try MathJax(preferredOutputFormat: .svg) }
        let input = TeXInputProcessorOptions()
        // The wrapper's default decimal separator matches any character, including TeX commands.
        input.digits = #"^(?:[0-9]+(?:\{,\}[0-9]{3})*(?:\.[0-9]*)?|\.[0-9]+)"#
        // Keep the offline package set used by tree-hole posts. colorv2 redefines \color.
        input.loadPackages = TeXInputProcessorOptions.Packages.all.filter {
            !["noerrors", "noundefined", "html", "colorv2", "require", "autoload", "setoptions", "physics"].contains($0)
        }
        let output = SVGOutputProcessorOptions(fontCache: SVGOutputProcessorOptions.FontCaches.none,
                                               internalSpeechTitles: false,
                                               unknownFamily: "Helvetica")
        let tex = expression.tex.contains(#"\bm"#) ? #"\let\bm\boldsymbol "# + expression.tex : expression.tex
        func convert(_ body: String) throws -> String {
            try engine!.tex2svg(body, styles: false,
                                conversionOptions: ConversionOptions(display: expression.display),
                                inputOptions: input, outputOptions: output)
        }
        var result = try convert(tex)
        // Top-level equation labels use nested SVGs and width="100%". Inside
        // gathered, MathJax lays out both the formula and its labels in one viewBox.
        if result.contains(#"<svg data-labels="true""#) {
            let hasEnvironment = tex.range(of: #"\\begin\{(?:equation|align|alignat|flalign|gather|multline)\*?\}"#,
                                           options: .regularExpression) != nil
            let body = hasEnvironment ? tex : "\\begin{equation}\n\(tex)\n\\end{equation}"
            result = try convert("\\begin{gathered}\n\(body)\n\\end{gathered}")
        }
        guard !result.contains("data-mml-node=\"merror\"") else { throw MathRenderError.invalidTeX }
        let bytes = result.utf8.count
        while !svgOrder.isEmpty && (svgOrder.count >= 256 || svgBytes + bytes > 8 * 1024 * 1024) {
            let oldest = svgOrder.removeFirst()
            svgBytes -= svgCache.removeValue(forKey: oldest)?.utf8.count ?? 0
        }
        if bytes <= 8 * 1024 * 1024 {
            svgOrder.append(expression)
            svgCache[expression] = result
            svgBytes += bytes
        }
        return result
    }
}

enum MathRenderError: Error { case invalidSVG, invalidTeX, tooLarge }

/// MathJax reports dimensions and vertical-align in ex units; the latter is negative
/// for descenders and must also be applied to inline Text attachments.
struct MathSVGGeometry {
    let rootRange: Range<String.Index>
    let root: String
    let widthAttribute: String
    let heightAttribute: String
    let width: CGFloat
    let height: CGFloat
    let baseline: CGFloat

    init(_ svg: String) throws {
        guard let range = svg.range(of: #"<svg\b[^>]*>"#, options: .regularExpression) else {
            throw MathRenderError.invalidSVG
        }
        rootRange = range
        let root = String(svg[range])
        self.root = root
        func attribute(_ name: String) throws -> (String, CGFloat) {
            let regex = try NSRegularExpression(pattern: "\\b" + name + "=\"([0-9.eE+-]+)ex\"")
            guard let match = regex.firstMatch(in: root, range: NSRange(root.startIndex..., in: root)),
                  let whole = Range(match.range, in: root), let value = Range(match.range(at: 1), in: root),
                  let number = Double(root[value]) else { throw MathRenderError.invalidSVG }
            return (String(root[whole]), CGFloat(number))
        }
        let w = try attribute("width")
        let h = try attribute("height")
        widthAttribute = w.0
        width = w.1
        heightAttribute = h.0
        height = h.1
        let regex = try NSRegularExpression(pattern: #"vertical-align:\s*([0-9.eE+-]+)ex"#)
        if let match = regex.firstMatch(in: root, range: NSRange(root.startIndex..., in: root)),
           let value = Range(match.range(at: 1), in: root), let number = Double(root[value]) {
            baseline = CGFloat(number)
        } else { baseline = 0 }
    }
}
