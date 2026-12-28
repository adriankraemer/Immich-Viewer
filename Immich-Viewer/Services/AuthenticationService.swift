import Foundation

/// Service responsible for authentication and user management
@MainActor
class AuthenticationService: ObservableObject {
    @Published var isAuthenticated = false
    @Published var currentUser: Owner?
    private(set) var signInReason: ImmichError?
    
    private let networkService: NetworkService
    private let userManager: UserManager
    
    // Public access to network service properties
    var baseURL: String {
        return networkService.baseURL
    }
    
    var accessToken: String? {
        return networkService.accessToken
    }
    
    /// Returns the appropriate authentication headers based on current user's auth type
    func getAuthHeaders() -> [String: String] {
        guard let accessToken = networkService.accessToken else {
            return [:]
        }
        
        // Check current user's auth type through userManager
        let isApiKey = userManager.currentUser?.authType == .apiKey
        
        if isApiKey {
            return ["x-api-key": accessToken]
        } else {
            return ["Authorization": "Bearer \(accessToken)"]
        }
    }
    
    init(networkService: NetworkService, userManager: UserManager) {
        self.networkService = networkService
        self.userManager = userManager
        networkService.onUnauthorized = { [weak self] in
            // Reauthenticate in place. A rejected request is not a request to delete an account.
            self?.signInReason = .notAuthenticated
            self?.clearCredentials()
        }
        guard userManager.currentUser != nil else { return }
        guard !baseURL.isEmpty, accessToken?.isEmpty == false else {
            signInReason = .missingCredentials
            return
        }
        isAuthenticated = true
        Task {
            do {
                try await fetchUserInfo()
            } catch {
                // The transport handles 401. Permission, transport and decoding errors
                // must not erase the account or prevent access to other features.
                debugLog("AuthenticationService: Startup validation failed: \(error)")
            }
        }
    }
    
    // MARK: - Authentication
    func signIn(serverURL: String, email: String, password: String, completion: @escaping (Bool, String?) -> Void) {
        Task {
            do {
                _ = try await userManager.authenticateWithCredentials(
                    serverURL: serverURL,
                    email: email,
                    password: password
                )
                
                try await activateCurrentUser()
                completion(true, nil)
            } catch {
                completion(false, error.localizedDescription)
            }
        }
    }
    
    func signInWithApiKey(serverURL: String, email: String, apiKey: String, completion: @escaping (Bool, String?) -> Void) {
        Task {
            do {
                _ = try await userManager.authenticateWithApiKey(
                    serverURL: serverURL,
                    email: email,
                    apiKey: apiKey
                )
                
                try await activateCurrentUser()
                completion(true, nil)
            } catch {
                completion(false, error.localizedDescription)
            }
        }
    }
    
    /// Internal sign out method - logs out current user and switches to next available user if any exist
    /// For UI-initiated logout, use UserManager.logoutCurrentUser() directly
    /// Handles multi-user scenarios by automatically switching to another user if available
    func signOut() {
        debugLog("AuthenticationService: Signing out user")
        
        Task {
            do {
                // Logout current user from UserManager (switches to another user if available)
                try await userManager.logoutCurrentUser()
                
                if userManager.hasCurrentUser {
                    try await activateCurrentUser()
                } else {
                    clearCredentials()
                }
            } catch {
                debugLog("AuthenticationService: Error during signout: \(error)")
            }
        }
    }
    
    func switchUser(_ user: SavedUser) async throws {
        _ = try await userManager.switchToUser(user)
        try await activateCurrentUser()
    }

    private func activateCurrentUser() async throws {
        networkService.updateCredentialsFromCurrentUser()
        guard let user = userManager.currentUser, !baseURL.isEmpty, accessToken?.isEmpty == false else {
            signInReason = .missingCredentials
            clearCredentials()
            throw ImmichError.missingCredentials
        }
        signInReason = nil
        // Use the saved profile if user.read is unavailable or the server is offline.
        currentUser = Owner(id: user.id, email: user.email, name: user.name,
                            profileImagePath: nil, profileChangedAt: "", avatarColor: "primary")
        let version = networkService.credentialVersion
        do {
            try await fetchUserInfo()
        } catch ImmichError.notAuthenticated {
            throw ImmichError.notAuthenticated
        } catch {
            debugLog("AuthenticationService: Using saved profile: \(error)")
        }
        guard version == networkService.credentialVersion else { throw CancellationError() }
        isAuthenticated = true
    }

    
    // MARK: - User Management
    
    /// Updates network credentials from current user
    func updateCredentialsFromCurrentUser() {
        networkService.updateCredentialsFromCurrentUser()
    }
    
    /// Clears network credentials
    func clearCredentials() {
        networkService.clearCredentials()
        currentUser = nil
        isAuthenticated = false
    }
    
    func fetchUserInfo() async throws {
        let version = networkService.credentialVersion
        debugLog("AuthenticationService: Fetching user info from server")
        let user: User = try await networkService.makeRequest(
            endpoint: "/api/users/me",
            responseType: User.self
        )
        
        guard version == networkService.credentialVersion else { throw CancellationError() }
        let owner = Owner(
            id: user.id,
            email: user.email,
            name: user.name ?? user.email,
            profileImagePath: user.profileImagePath,
            profileChangedAt: user.profileChangedAt,
            avatarColor: user.avatarColor
        )
        
        debugLog("AuthenticationService: Updating currentUser to \(owner.email)")
        self.currentUser = owner
    }
    
} 
