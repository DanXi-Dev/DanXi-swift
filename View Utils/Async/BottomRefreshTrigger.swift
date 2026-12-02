#if canImport(UIKit) && !os(watchOS)
import SwiftUI
import UIKit

/// Observes the existing scroll gesture without taking over its delegate or
/// changing content insets. Only an intentional pull past the end may refresh.
struct BottomRefreshTrigger: UIViewRepresentable {
    let enabled: Bool
    let action: (@escaping @MainActor () async -> Void) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        context.coordinator.enabled = enabled
        context.coordinator.action = action
        view.attach()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ view: Probe, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Probe: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() { super.didMoveToWindow(); attach() }
        override func didMoveToSuperview() { super.didMoveToSuperview(); attach() }
        func attach() {
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView {
                    coordinator?.attach(scroll)
                    return
                }
                ancestor = view.superview
            }
        }
    }

    @MainActor final class Coordinator: NSObject {
        var enabled = false
        var action: ((@escaping @MainActor () async -> Void) -> Void)?
        private weak var scroll: UIScrollView?
        private var armed = false

        func attach(_ view: UIScrollView) {
            guard scroll !== view else { return }
            detach()
            scroll = view
            view.panGestureRecognizer.addTarget(self, action: #selector(panChanged))
        }

        func detach() {
            scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged))
            scroll = nil
            armed = false
        }

        @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
            guard let scroll else { return }
            switch pan.state {
            case .began:
                armed = false
            case .changed:
                let end = max(-scroll.adjustedContentInset.top,
                              scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
                armed = enabled && pan.translation(in: scroll).y < 0 && scroll.contentOffset.y - end >= 72
            case .ended:
                guard armed && enabled else { return }
                armed = false
                action? { [weak scroll] in
                    // Applying an append while rubber-banding changes the scroll
                    // boundary under UIKit. Wait for the existing motion to settle.
                    var lastOffset = scroll?.contentOffset.y
                    var stableFrames = 0
                    for _ in 0..<180 {
                        guard !Task.isCancelled, let scroll, scroll.window != nil else { return }
                        try? await Task.sleep(for: .milliseconds(16))
                        if !scroll.isDragging && !scroll.isDecelerating,
                           let lastOffset, abs(scroll.contentOffset.y - lastOffset) < 0.5 {
                            stableFrames += 1
                            if stableFrames >= 3 { return }
                        } else { stableFrames = 0 }
                        lastOffset = scroll.contentOffset.y
                    }
                }
            case .cancelled, .failed:
                armed = false
            default: break
            }
        }
    }
}
#endif
