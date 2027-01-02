//
//  WrappingHStack.swift
//  LayoutPlayground
//
//  Created by Konstantin Semianov on 11/30/22.
//

import SwiftUI

/// A view that arranges its subviews in horizontal line and wraps them to the next lines if necessary.
public struct WrappingHStack: Layout {
    /// The guide for aligning the subviews in this stack. This guide has the same screen coordinate for every subview.
    public var alignment: Alignment

    /// The distance between adjacent subviews in a row or `nil` if you want the stack to choose a default distance.
    public var horizontalSpacing: CGFloat?

    /// The distance between consequtive rows or`nil` if you want the stack to choose a default distance.
    public var verticalSpacing: CGFloat?

    /// Determines if the width of the stack should adjust to fit its content.
    ///
    /// If set to `true`, the stack's width will be based on its content rather than filling the available width.
    /// If set to `false` (default), it will occupy the full available width.
    public var fitContentWidth: Bool

    /// Creates a wrapping horizontal stack with the given spacings and alignment.
    ///
    /// - Parameters:
    ///   - alignment: The guide for aligning the subviews in this stack. This guide has the same screen coordinate for every subview.
    ///   - horizontalSpacing: The distance between adjacent subviews in a row or `nil` if you want the stack to choose a default distance.
    ///   - verticalSpacing: The distance between consequtive rows or`nil` if you want the stack to choose a default distance.
    ///   - fitContentWidth: Determines if the width of the stack should adjust to fit its content.
    ///   - content: A view builder that creates the content of this stack.
    @inlinable public init(alignment: Alignment = .center,
                           horizontalSpacing: CGFloat? = nil,
                           verticalSpacing: CGFloat? = nil,
                           fitContentWidth: Bool = false) {
        self.alignment = alignment
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
        self.fitContentWidth = fitContentWidth
    }

    public static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .horizontal

        return properties
    }

    /// A shared computation between `sizeThatFits` and `placeSubviews`.
    public struct Cache {

        /// The minimal size of the view.
        var minSize: CGSize

        /// The cached rows.
        var rows: (Int, [Row])?
    }

    public func makeCache(subviews: Subviews) -> Cache {
        Cache(minSize: minSize(subviews: subviews))
    }

    public func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.minSize = minSize(subviews: subviews)
    }

    public func sizeThatFits(proposal: ProposedViewSize,
                             subviews: Subviews,
                             cache: inout Cache) -> CGSize {
        let rows = arrangeRows(proposal: proposal, subviews: subviews, cache: &cache)

        if rows.isEmpty { return cache.minSize }

        var width: CGFloat = rows.map { $0.width }.reduce(.zero) { max($0, $1) }

        if !fitContentWidth, let proposalWidth = proposal.width, proposalWidth.isFinite {
            width = max(width, proposalWidth)
        }

        var height: CGFloat = .zero
        if let lastRow = rows.last {
            height = lastRow.yOffset + lastRow.height
        }

        return CGSize(width: width, height: height)
    }

    public func placeSubviews(in bounds: CGRect,
                              proposal: ProposedViewSize,
                              subviews: Subviews,
                              cache: inout Cache) {
        let layoutProposal = ProposedViewSize(width: bounds.width, height: proposal.height)
        let rows = arrangeRows(proposal: layoutProposal, subviews: subviews, cache: &cache)

        let anchor = UnitPoint(alignment)

        for row in rows {
            for element in row.elements {
                let x: CGFloat = element.xOffset + anchor.x * (bounds.width - row.width)
                let y: CGFloat = row.yOffset + anchor.y * (row.height - element.size.height)
                let point = CGPoint(x: x + bounds.minX, y: y + bounds.minY)
                
                let subviewProposal = ProposedViewSize(element.size)
                subviews[element.index].place(at: point, anchor: .topLeading, proposal: subviewProposal)
            }
        }
    }
}

extension WrappingHStack {
    struct Row {
        var elements: [(index: Int, size: CGSize, xOffset: CGFloat)] = []
        var yOffset: CGFloat = .zero
        var width: CGFloat = .zero
        var height: CGFloat = .zero
    }

    private func arrangeRows(proposal: ProposedViewSize,
                             subviews: Subviews,
                             cache: inout Cache) -> [Row] {
        if subviews.isEmpty {
            return []
        }

        if cache.minSize.width > proposal.width ?? .infinity,
           cache.minSize.height > proposal.height ?? .infinity {
            return []
        }

        let sizes = subviews.map { $0.sizeThatFits(proposal) }
        let streches = subviews.map { $0[Streched.self] }

        let hash = computeHash(proposal: proposal, sizes: sizes, streches: streches)
        if let (oldHash, oldRows) = cache.rows,
           oldHash == hash {
            return oldRows
        }

        var currentX = CGFloat.zero
        var currentRow = Row()
        var rows = [Row]()

        for index in subviews.indices {
            var spacing = CGFloat.zero
            if let previousIndex = currentRow.elements.last?.index {
                spacing = horizontalSpacing(subviews[previousIndex], subviews[index])
            }

            var size = sizes[index]
            let strech = streches[index]

            if let strech = strech {
                if let proposalWidth = proposal.width, proposalWidth.isFinite {
                    let effectiveStretch = min(strech, proposalWidth)
                    if currentX + effectiveStretch + spacing > proposalWidth,
                       !currentRow.elements.isEmpty {
                        currentRow.width = currentX
                        rows.append(currentRow)
                        currentRow = Row()
                        spacing = .zero
                        currentX = .zero
                    }
                    let remain = max(.zero, proposalWidth - currentX - spacing)
                    size.width = max(effectiveStretch, remain)
                    currentRow.width = currentX + spacing + size.width
                } else {
                    size.width = max(strech, size.width)
                    currentRow.width = currentX + spacing + size.width
                }
                currentRow.elements.append((index, size, currentX + spacing))

                rows.append(currentRow)
                currentRow = Row()
                spacing = .zero
                currentX = .zero

                continue
            }

            if let proposalWidth = proposal.width, proposalWidth.isFinite {
                if currentX + size.width + spacing > proposalWidth,
                   !currentRow.elements.isEmpty {
                    currentRow.width = currentX
                    rows.append(currentRow)
                    currentRow = Row()
                    spacing = .zero
                    currentX = .zero
                }
                size.width = min(size.width, proposalWidth)
            }

            currentRow.elements.append((index, size, currentX + spacing))
            currentX += size.width + spacing
        }

        if !currentRow.elements.isEmpty {
            currentRow.width = currentX
            rows.append(currentRow)
        }

        var currentY = CGFloat.zero
        var previousMaxHeightIndex: Int?

        for index in rows.indices {
            let maxHeightIndex = rows[index].elements
                .max { $0.size.height < $1.size.height }!
                .index

            let size = sizes[maxHeightIndex]

            var spacing = CGFloat.zero
            if let previousMaxHeightIndex {
                spacing = verticalSpacing(subviews[previousMaxHeightIndex], subviews[maxHeightIndex])
            }

            rows[index].yOffset = currentY + spacing
            currentY += size.height + spacing
            rows[index].height = size.height
            previousMaxHeightIndex = maxHeightIndex
        }

        cache.rows = (hash, rows)

        return rows
    }

    private func computeHash(proposal: ProposedViewSize, sizes: [CGSize], streches: [CGFloat?]) -> Int {
        let proposal = proposal.replacingUnspecifiedDimensions(by: .infinity)

        var hasher = Hasher()

        for size in [proposal] + sizes {
            hasher.combine(size.width)
            hasher.combine(size.height)
        }

        for (index, strech) in streches.enumerated() {
            hasher.combine(index)
            if let strech = strech {
                hasher.combine(strech)
            }
        }

        return hasher.finalize()
    }

    private func minSize(subviews: Subviews) -> CGSize {
        subviews
            .map { $0.sizeThatFits(.zero) }
            .reduce(CGSize.zero) { CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height)) }
    }

    private func horizontalSpacing(_ lhs: LayoutSubview, _ rhs: LayoutSubview) -> CGFloat {
        if let horizontalSpacing { return horizontalSpacing }

        return lhs.spacing.distance(to: rhs.spacing, along: .horizontal)
    }

    private func verticalSpacing(_ lhs: LayoutSubview, _ rhs: LayoutSubview) -> CGFloat {
        if let verticalSpacing { return verticalSpacing }

        return lhs.spacing.distance(to: rhs.spacing, along: .vertical)
    }
}

private extension CGSize {
    static var infinity: Self {
        .init(width: CGFloat.infinity, height: CGFloat.infinity)
    }
}

private extension UnitPoint {
    init(_ alignment: Alignment) {
        switch alignment {
        case .leading:
            self = .leading
        case .topLeading:
            self = .topLeading
        case .top:
            self = .top
        case .topTrailing:
            self = .topTrailing
        case .trailing:
            self = .trailing
        case .bottomTrailing:
            self = .bottomTrailing
        case .bottom:
            self = .bottom
        case .bottomLeading:
            self = .bottomLeading
        default:
            self = .center
        }
    }
}

private struct Streched: LayoutValueKey {
    static let defaultValue: CGFloat? = nil
}

extension View {
    /// Allow content inside a ``WrappingHStack`` to take all available space of current row.
    /// - Parameter minWidth: The minimum width the view need. If there are not that much space, the view will be placed to the next row.
    public func layoutStreched(minWidth: CGFloat?) -> some View {
        layoutValue(key: Streched.self, value: minWidth)
    }
}

