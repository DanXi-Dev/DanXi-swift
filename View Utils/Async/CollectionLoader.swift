import Combine
import Foundation

/// Owns a page request independently of the lazy row that requested it.
@MainActor
final class CollectionLoader: ObservableObject {
    @Published private(set) var isLoading = false
    @Published private(set) var error: Error?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    func load(retry: Bool = false, action: @escaping @MainActor () async throws -> Void) {
        guard task == nil, retry || error == nil else { return }
        error = nil
        isLoading = true
        let generation = generation
        task = Task { [weak self] in
            let failure: Error?
            do {
                try Task.checkCancellation()
                try await action()
                failure = nil
            } catch {
                failure = error
            }
            guard let self, self.generation == generation else { return }
            self.task = nil
            self.isLoading = false
            // An unexpected cancellation must offer retry, not an idle spinner.
            self.error = failure
        }
    }

    func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
        isLoading = false
        error = nil
    }

    deinit { task?.cancel() }
}
