import Foundation

enum ForumPaginationError: LocalizedError {
    case noProgress

    var errorDescription: String? {
        String(localized: "The server returned a repeated page. Pull to refresh and try again.", bundle: .module)
    }
}
