import SwiftUI
import UIKit

@available(iOS 18, *)
struct HoleScrollView<Rows: View>: View {
    let bottomRequest: Int
    @ViewBuilder let rows: () -> Rows

    @State private var position = ScrollPosition()
    @State private var settledRequest: Int?
    @State private var host = ScrollHost()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Anchor size changes only after this jump reaches the end. A new
        // request can arrive with a different set of filtered or folded rows.
        let keepBottom = settledRequest == bottomRequest && position.edge == .bottom
        ScrollView { rows().background(ScrollProbe(host: host)) }
            .scrollPosition($position)
            .defaultScrollAnchor(keepBottom ? .bottom : nil, for: .sizeChanges)
            .onScrollGeometryChange(for: Int?.self) { geometry in
                let end = geometry.contentSize.height + geometry.contentInsets.bottom
                return geometry.visibleRect.maxY >= end - 1 ? bottomRequest : nil
            } action: { _, request in
                settledRequest = request
            }
            .onChange(of: bottomRequest) { _, _ in
                host.cancel()
                if reduceMotion {
                    position.scrollTo(edge: .bottom)
                } else if let scroll = host.scrollView,
                          scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.maxY > 2 * scroll.bounds.height {
                    host.begin(scroll) { position.scrollTo(edge: .bottom) }
                } else {
                    withAnimation {
                        position.scrollTo(edge: .bottom)
                    }
                }
            }
            .onDisappear { host.cancel() }
    }
}

@MainActor
private final class ScrollHost {
    weak var probe: UIView?

    private var link: CADisplayLink?
    private var finish: (() -> Void)?
    private var start: CFTimeInterval = 0
    private var transitioning = false

    func begin(_ scroll: UIScrollView, finish: @escaping () -> Void) {
        self.finish = finish
        start = CACurrentMediaTime()
        transitioning = false
        // Let Core Animation carry the first lines while SwiftUI lays out
        // the destination on the main thread.
        UIView.animate(withDuration: 0.09, delay: 0, options: [.curveEaseIn, .allowUserInteraction]) {
            scroll.contentOffset.y += 100
        }
        link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link?.add(to: .main, forMode: .common)
    }

    func cancel() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        finish = nil
        if transitioning { scrollView?.layer.removeAnimation(forKey: "transition") }
    }

    // Scroll only the first and last few lines. During the push, the lazy
    // stack can refine its height estimate, so recompute the end each frame.
    @objc private func step(_ sender: CADisplayLink) {
        guard let scroll = scrollView, scroll.window != nil, !scroll.isTracking, !scroll.isDragging else {
            cancel()
            return
        }
        let elapsed = sender.targetTimestamp - start
        guard elapsed >= 0.03 else { return }
        if !transitioning {
            transitioning = true
            let push = CATransition()
            push.type = .push
            push.subtype = .fromTop
            push.duration = 0.16
            push.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.15, 0.68, 0.85)
            scroll.layer.add(push, forKey: "transition")
        }
        let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        let remaining = min(1, max(0, (0.35 - elapsed) / 0.10))
        scroll.contentOffset.y = max(-scroll.adjustedContentInset.top, end - 120 * remaining * remaining)
        if elapsed >= 0.35 {
            finish?()
            cancel()
        }
    }

    var scrollView: UIScrollView? {
        var ancestor = probe?.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView { return scroll }
            ancestor = view.superview
        }
        return nil
    }
}

private struct ScrollProbe: UIViewRepresentable {
    let host: ScrollHost

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        host.probe = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
