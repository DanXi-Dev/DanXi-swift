import SwiftUI

public extension View {
    /// On iOS 26 the system animates a dismissed menu's label back to its
    /// old position. Keep the visible label attached to the scrolling row.
    @ViewBuilder
    func keepMenuLabelInRow() -> some View {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26, *) {
            ZStack {
                self.tint(.clear).foregroundStyle(.clear)
                self.allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityHidden(true)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}
