import Foundation
import Utils

actor Authenticator {
    static let shared = Authenticator()
    
    var refreshTask: Task<Void, any Error>? = nil
    
    func authenticate(request: URLRequest) async throws -> (Data, URLResponse) {
        // if there exists an active refresh task, it indicates that the token has expired
        // there is no point sending a request with expired token, the app must wait for the token to be refreshed
        if let refreshTask {
            try await refreshTask.value
        }
        
        // prepare request
        var authenticatedRequest = request
        guard let token = CredentialStore.shared.token else {
            throw TokenError.none
        }
        authenticatedRequest.setValue("Bearer \(token.access)", forHTTPHeaderField: "Authorization")
        
        // send request to server
        let (data, response) = try await CampusAccess.shared.data(for: authenticatedRequest, expectsJSON: true)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw LocatableError()
        }
        
        // request success, return response
        if httpResponse.statusCode != 401 {
            return (data, response)
        }
        
        // refresh token and retry
        if let refreshTask {
            try await refreshTask.value // a refreshing task is in place, wait for it to complete
        } else if token.access == CredentialStore.shared.token?.access {
            // no refreshing task is in place, create a new one
            let refreshTask = Task {
                if let token = try? await GeneralAPI.refreshToken() {
                    CredentialStore.shared.token = token
                } else {
                    throw TokenError.expired
                }
            }
            self.refreshTask = refreshTask
            defer { self.refreshTask = nil }
            try await refreshTask.value
        }
        
        // reset token and retry
        if let token = CredentialStore.shared.token {
            authenticatedRequest.setValue("Bearer \(token.access)", forHTTPHeaderField: "Authorization")
        }
        return try await CampusAccess.shared.data(for: authenticatedRequest, expectsJSON: true)
    }
}
