import SwiftUI
#if !os(watchOS)
import UIKit
#endif

public extension View {
    /// Works around an iOS 27 integrated-toolbar search bug (e.g. on iPhone Duo) where tapping the
    /// close (`X`) bar button sets `UISearchController.isActive = false` without invoking
    /// `UISearchBarDelegate.searchBarCancelButtonClicked(_:)`, causing SwiftUI to immediately
    /// re-activate search.
    @ViewBuilder
    func fixSearchDismissal(isPresented: Binding<Bool>? = nil) -> some View {
        #if !os(watchOS)
        self.background(
            SearchDismissalObserver(isPresented: isPresented)
                .frame(width: 0, height: 0)
        )
        #else
        self
        #endif
    }
}

#if !os(watchOS)
private struct SearchDismissalObserver: UIViewControllerRepresentable {
    var isPresented: Binding<Bool>?

    func makeUIViewController(context: Context) -> SearchDismissalObserverController {
        let controller = SearchDismissalObserverController()
        controller.isPresented = isPresented
        return controller
    }

    func updateUIViewController(_ uiViewController: SearchDismissalObserverController, context: Context) {
        uiViewController.isPresented = isPresented
        uiViewController.attachIfNeeded()
    }

    static func dismantleUIViewController(_ uiViewController: SearchDismissalObserverController, coordinator: ()) {
        uiViewController.detach()
    }
}

@MainActor
private final class SearchDismissalObserverController: UIViewController {
    var isPresented: Binding<Bool>?

    private weak var observedSearchController: UISearchController?
    private var activeObservation: NSKeyValueObservation?
    private var isHandlingDismiss = false

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil {
            detach()
        } else {
            attachIfNeeded()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        attachIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attachIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.attachIfNeeded()
        }
    }

    func attachIfNeeded() {
        var current: UIViewController? = parent
        while let vc = current {
            if let searchController = vc.navigationItem.searchController {
                attach(to: searchController)
                return
            }
            current = vc.parent
        }
    }

    private func attach(to searchController: UISearchController) {
        guard observedSearchController !== searchController else { return }
        detach()
        observedSearchController = searchController

        activeObservation = searchController.observe(\.isActive, options: [.old, .new]) { [weak self] sc, change in
            guard change.oldValue == true, change.newValue == false else { return }
            MainActor.assumeIsolated {
                self?.handleSearchDeactivated(sc)
            }
        }
    }

    func detach() {
        activeObservation?.invalidate()
        activeObservation = nil
        observedSearchController = nil
    }

    private func handleSearchDeactivated(_ searchController: UISearchController) {
        guard !isHandlingDismiss else { return }
        isHandlingDismiss = true
        defer { isHandlingDismiss = false }

        if let isPresented, isPresented.wrappedValue {
            isPresented.wrappedValue = false
        }
        searchController.searchBar.delegate?.searchBarCancelButtonClicked?(searchController.searchBar)
    }
}
#endif
