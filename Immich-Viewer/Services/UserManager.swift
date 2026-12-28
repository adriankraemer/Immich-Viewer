import Foundation
import UIKit

/// Manages multiple user accounts and their authentication data
class UserManager: ObservableObject {
    @Published var savedUsers: [SavedUser] = []
    @Published var currentUser: SavedUser?
    
    private let storage: UserStorageWithTokens
    let session: URLSession
    
    init(storage: UserStorageWithTokens? = nil, session: URLSession = .shared) {
        self.storage = storage ?? HybridUserStorage()
        self.session = session
        loadUsers()
    }
    
    // MARK: - Core Operations
    
    /// Saves a new user account with their authentication token
    func saveUser(_ user: SavedUser, token: String) async throws {
        try storage.saveUser(user)
        try storage.saveToken(token, forUserId: user.id)
        
        await MainActor.run {
            // Update local state
            if let index = savedUsers.firstIndex(where: { $0.id == user.id }) {
                savedUsers[index] = user
            } else {
                savedUsers.append(user)
            }
            
            // Sort by creation date
            savedUsers.sort { $0.createdAt > $1.createdAt }
        }
        
        debugLog("UserManager: Saved user \(user.email) with token")
    }
    
    /// Loads all saved users from storage
    func loadUsers() {
        let users = storage.loadUsers()
        
        // Set users synchronously during initialization to ensure proper startup order
        savedUsers = users
        debugLog("UserManager: Loaded \(users.count) saved users")
        
        // Load current user immediately after savedUsers is populated
        loadCurrentUser()
    }
    
    /// Loads the current active user from storage
    /// Falls back to first saved user if no current user ID is stored
    private func loadCurrentUser() {
        if let currentUserId = getCurrentUserId(),
           let user = savedUsers.first(where: { $0.id == currentUserId }) {
            currentUser = user
            debugLog("UserManager: Loaded current user: \(user.email)")
        } else {
            // No previously saved user ID found, or user not in list - default to first user
            if let firstUser = savedUsers.first {
                currentUser = firstUser
                setCurrentUserId(firstUser.id)
                debugLog("UserManager: No current user found. Defaulted to first saved user: \(firstUser.email)")
            } else {
                currentUser = nil
                debugLog("UserManager: No users found in saved list.")
            }
        }
    }
    
    /// Switches to a different user account
    /// Returns the user's token for authentication
    /// Clears HTTP cookies to ensure clean authentication state
    func switchToUser(_ user: SavedUser) async throws -> String {
        guard let token = storage.getToken(forUserId: user.id) else {
            throw UserStorageError.tokenNotFound
        }
        
        // Clear cookies when switching users to prevent authentication conflicts
        clearHTTPCookies(for: user.serverURL)
        
        await MainActor.run {
            currentUser = user
            setCurrentUserId(user.id)
        }
        
        debugLog("UserManager: Switched to user \(user.email)")
        return token
    }
    
    /// Removes a user account and their associated data
    func removeUser(_ user: SavedUser) async throws {
        try storage.removeUser(withId: user.id)
        
        await MainActor.run {
            savedUsers.removeAll { $0.id == user.id }
            
            // Clear current user if it was the removed user
            if currentUser?.id == user.id {
                clearHTTPCookies(for: user.serverURL)
                
                // If there are other users, switch to the first one
                if let nextUser = savedUsers.first {
                    currentUser = nextUser
                    setCurrentUserId(nextUser.id)
                    debugLog("UserManager: Switched to next available user: \(nextUser.email)")
                } else {
                    // No other users available, clear current user
                    currentUser = nil
                    clearCurrentUserId()
                    debugLog("UserManager: No other users available, cleared current user")
                }
            }
        }
        
        debugLog("UserManager: Removed user \(user.email)")
    }
    
    /// Gets the authentication token for a specific user
    func getUserToken(_ user: SavedUser) -> String? {
        return storage.getToken(forUserId: user.id)
    }
    
    // MARK: - Authentication Methods
    
    /// Authenticates with username/password and saves the user
    /// Fetches user profile image and creates a SavedUser object
    func authenticateWithCredentials(serverURL: String, email: String, password: String) async throws -> String {
        // Clear existing cookies to ensure clean password authentication
        clearHTTPCookies(for: serverURL)
        
        // Perform login request to get access token
        let authResponse = try await performLogin(serverURL: serverURL, email: email, password: password)
        
        // Fetch profile image using the user ID from auth response
        let profileImageData = await fetchUserProfileImageData(serverURL: serverURL, token: authResponse.accessToken, authType: .jwt, userId: authResponse.userId)
        
        // Create user object
        let userId = generateUserIdForUser(email: email, serverURL: serverURL)
        let savedUser = SavedUser(
            id: userId,
            email: authResponse.userEmail,
            name: authResponse.name ?? authResponse.userEmail,
            serverURL: serverURL,
            authType: .jwt,
            profileImageData: profileImageData
        )
        debugLog("saving user \(authResponse.userEmail)")
        // Save user and token
        try await saveUser(savedUser, token: authResponse.accessToken)
        
        // Set as current user
        await MainActor.run {
            currentUser = savedUser
            setCurrentUserId(savedUser.id)
        }
        
        return authResponse.accessToken
    }
    
    /// Authenticates with API key and saves the user
    /// Validates API key by fetching user info, then fetches profile image
    func authenticateWithApiKey(serverURL: String, email: String, apiKey: String) async throws -> String {
        // Clear existing cookies to ensure clean API key authentication
        clearHTTPCookies(for: serverURL)
        
        // Validate API key by attempting to fetch user info
        let userInfo = try await validateApiKey(serverURL: serverURL, apiKey: apiKey)
        
        // Fetch profile image using the user ID from validation
        let profileImageData = await fetchUserProfileImageData(serverURL: serverURL, token: apiKey, authType: .apiKey, userId: userInfo.id)
        
        // Create user object
        let userId = generateUserIdForUser(email: email, serverURL: serverURL)
        let savedUser = SavedUser(
            id: userId,
            email: email,
            name: userInfo.name ?? userInfo.email,
            serverURL: serverURL,
            authType: .apiKey,
            profileImageData: profileImageData
        )
        
        debugLog("saving user \(email)")
        // Save user and API key as token
        try await saveUser(savedUser, token: apiKey)
        
        // Set as current user
        await MainActor.run {
            currentUser = savedUser
            setCurrentUserId(savedUser.id)
        }
        
        return apiKey
    }
    
    /// Loads user profile image for the current user
    func loadUserProfileImage(userId: String) async throws -> UIImage {
        guard let networkService = createNetworkServiceForCurrentUser() else {
            throw ImmichError.missingCredentials
        }
        
        let user: User = try await networkService.makeRequest(
            endpoint: "/api/users/me",
            responseType: User.self
        )
        
        let endpoint = "/api/users/\(user.id)/profile-image"
        let imageData = try await networkService.makeDataRequest(endpoint: endpoint)
        
        guard let image = UIImage(data: imageData) else {
            throw ImmichError.clientError(404)
        }
        
        return image
    }
    
    
    /// Creates a NetworkService configured for the current user
    private func createNetworkServiceForCurrentUser() -> NetworkService? {
        guard let currentUser = currentUser,
              let token = getUserToken(currentUser) else {
            return nil
        }
        
        let networkService = NetworkService(userManager: self)
        networkService.baseURL = currentUser.serverURL
        networkService.accessToken = token
        networkService.currentAuthType = currentUser.authType
        
        return networkService
    }
    
    // MARK: - Utility Methods
    
    /// Finds a user by email and server URL
    func findUser(email: String, serverURL: String) -> SavedUser? {
        return savedUsers.first { $0.email == email && $0.serverURL == serverURL }
    }
    
    /// Checks if a user already exists
    func userExists(email: String, serverURL: String) -> Bool {
        return findUser(email: email, serverURL: serverURL) != nil
    }
    
    /// Gets all users for a specific server
    func getUsersForServer(_ serverURL: String) -> [SavedUser] {
        return savedUsers.filter { $0.serverURL == serverURL }
    }
    
    /// Clears all user data (for logout/reset)
    func clearAllUsers() async throws {
        try storage.removeAllUserData()
        
        await MainActor.run {
            savedUsers.removeAll()
            currentUser = nil
            clearCurrentUserId()
        }
        
        debugLog("UserManager: Cleared all user data")
    }
    
    /// Logs out only the current user (removes them from saved users)
    func logoutCurrentUser() async throws {
        guard let currentUser = currentUser else {
            debugLog("UserManager: No current user to logout")
            return
        }
        
        debugLog("UserManager: Logging out current user: \(currentUser.email)")
        try await removeUser(currentUser)
    }
    
    // MARK: - Private Methods
    
    /// Fetches user profile image data during authentication
    private func fetchUserProfileImageData(serverURL: String, token: String, authType: SavedUser.AuthType, userId: String) async -> Data? {
        do {
            // Create a temporary NetworkService configured for this request
            let tempNetworkService = NetworkService(userManager: self)
            tempNetworkService.baseURL = serverURL
            tempNetworkService.accessToken = token
            tempNetworkService.currentAuthType = authType
            
            // Fetch profile image using the specific user ID
            let imageData = try await tempNetworkService.makeDataRequest(
                endpoint: "/api/users/\(userId)/profile-image"
            )
            
            return imageData
        } catch {
            debugLog("UserManager: Failed to fetch profile image for user \(userId): \(error)")
            return nil
        }
    }
    
    private func performLogin(serverURL: String, email: String, password: String) async throws -> AuthResponse {
        guard let loginURL = URL(string: "\(serverURL)/api/auth/login") else { throw ImmichError.invalidURL }
        var request = URLRequest(url: loginURL)
        request.httpShouldHandleCookies = false
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let loginData = [
            "email": email,
            "password": password
        ]
        
        request.httpBody = try JSONSerialization.data(withJSONObject: loginData)
        
        let (data, response) = try await session.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "UserManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid response"])
        }
        
        guard httpResponse.statusCode == 200 || httpResponse.statusCode == 201 else {
            if httpResponse.statusCode == 401 {
                throw NSError(domain: "UserManager", code: 401, userInfo: [
                    NSLocalizedDescriptionKey: String(localized: "Authentication failed. Please check your login credentials and try again.")
                ])
            }
            if httpResponse.statusCode == 403 { throw ImmichError.forbidden }
            if let errorResponse = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let message = errorResponse["message"] as? String {
                throw NSError(domain: "UserManager", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: message])
            } else {
                throw NSError(domain: "UserManager", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "Authentication failed"])
            }
        }
        
        return try NetworkService.decode(AuthResponse.self, from: data)
    }
    
    private func validateApiKey(serverURL: String, apiKey: String) async throws -> User {
        guard let userURL = URL(string: "\(serverURL)/api/users/me") else { throw ImmichError.invalidURL }
        var request = URLRequest(url: userURL)
        request.httpShouldHandleCookies = false
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        
        let (data, response) = try await session.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "UserManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid response"])
        }
        
        guard httpResponse.statusCode == 200 else {
            if httpResponse.statusCode == 401 { throw ImmichError.notAuthenticated }
            if httpResponse.statusCode == 403 { throw ImmichError.forbidden }
            if let errorResponse = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let message = errorResponse["message"] as? String {
                throw NSError(domain: "UserManager", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: message])
            } else {
                throw NSError(domain: "UserManager", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "API key validation failed"])
            }
        }
        
        return try NetworkService.decode(User.self, from: data)
    }
    
    // MARK: - Current User Persistence
    
    /// Shared UserDefaults for storing current user ID (accessible by TopShelf extension)
    private var sharedDefaults: UserDefaults {
        return UserDefaults(suiteName: AppConstants.appGroupIdentifier) ?? UserDefaults.standard
    }
    
    /// Persists the current user ID to shared storage
    private func setCurrentUserId(_ userId: String) {
        sharedDefaults.set(userId, forKey: "currentActiveUserId")
        debugLog("UserManager: Set current user ID: \(userId)")
    }
    
    /// Retrieves the current user ID from shared storage
    private func getCurrentUserId() -> String? {
        return sharedDefaults.string(forKey: "currentActiveUserId")
    }
    
    /// Clears the current user ID from shared storage
    private func clearCurrentUserId() {
        sharedDefaults.removeObject(forKey: "currentActiveUserId")
        debugLog("UserManager: Cleared current user ID")
    }
    
    // MARK: - Public Current User Methods
    
    /// Gets the current user's authentication token
    var currentUserToken: String? {
        guard let currentUser = currentUser else { return nil }
        return getUserToken(currentUser)
    }
    
    /// Gets the current user's server URL
    var currentUserServerURL: String? {
        return currentUser?.serverURL
    }
    
    /// Gets the current user's authentication type
    var currentUserAuthType: SavedUser.AuthType? {
        return currentUser?.authType
    }
    
    /// Checks if there's a currently authenticated user
    var hasCurrentUser: Bool {
        return currentUser != nil && currentUserToken != nil
    }
    
    // MARK: - HTTP Cookie Management
    
    /// Clears HTTP cookies for a specific server URL
    /// Used when switching users or authenticating to prevent cookie conflicts
    private func clearHTTPCookies(for serverURL: String) {
        guard let url = URL(string: serverURL) else { return }
        
        let cookieStorage = HTTPCookieStorage.shared
        if let cookies = cookieStorage.cookies(for: url) {
            for cookie in cookies {
                cookieStorage.deleteCookie(cookie)
                debugLog("UserManager: Deleted cookie: \(cookie.name) for \(cookie.domain)")
            }
            debugLog("UserManager: Cleared \(cookies.count) cookies for \(serverURL)")
        } else {
            debugLog("UserManager: No cookies found for \(serverURL)")
        }
    }
    
    /// Clears all HTTP cookies (use with caution)
    private func clearAllHTTPCookies() {
        let cookieStorage = HTTPCookieStorage.shared
        if let cookies = cookieStorage.cookies {
            for cookie in cookies {
                cookieStorage.deleteCookie(cookie)
            }
            debugLog("UserManager: Cleared all \(cookies.count) HTTP cookies")
        }
    }
}
