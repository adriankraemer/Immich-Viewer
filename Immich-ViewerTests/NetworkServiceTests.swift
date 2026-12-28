import Testing
import Foundation
@testable import Immich_Viewer

@Suite("NetworkService Tests")
@MainActor
struct NetworkServiceTests {
    
    @Test("NetworkService should initialize with empty credentials")
    func testInitialization() {
        let userManager = UserManager(storage: MockUserStorage())
        let networkService = NetworkService(userManager: userManager)
        
        #expect(networkService.baseURL.isEmpty)
        #expect(networkService.accessToken == nil)
        #expect(networkService.currentAuthType == .jwt)
    }
    
    @Test("NetworkService should clear credentials")
    func testClearCredentials() {
        let userManager = UserManager(storage: MockUserStorage())
        let networkService = NetworkService(userManager: userManager)
        
        networkService.baseURL = "https://example.com"
        networkService.accessToken = "token-123"
        networkService.currentAuthType = .apiKey
        
        networkService.clearCredentials()
        
        #expect(networkService.baseURL.isEmpty)
        #expect(networkService.accessToken == nil)
        #expect(networkService.currentAuthType == .jwt)
    }
    
    @Test("NetworkService should update credentials from current user")
    func testUpdateCredentialsFromCurrentUser() async throws {
        let storage = MockUserStorage()
        let userManager = UserManager(storage: storage)
        
        let testUser = SavedUser(
            id: "test-user-1",
            email: "test@example.com",
            name: "Test User",
            serverURL: "https://example.com",
            authType: .jwt
        )
        
        try await userManager.saveUser(testUser, token: "test-token-123")
        await MainActor.run {
            userManager.currentUser = testUser
        }
        
        let networkService = NetworkService(userManager: userManager)
        #expect(networkService.accessToken == "test-token-123")
        networkService.clearCredentials()
        networkService.updateCredentialsFromCurrentUser()

        #expect(networkService.baseURL == "https://example.com")
        #expect(networkService.accessToken == "test-token-123")
        #expect(networkService.currentAuthType == .jwt)
    }
    
    @Test("Missing credentials are a local error, not an HTTP 401")
    func testMissingCredentials() async {
        let network = NetworkService(userManager: UserManager(storage: MockUserStorage()))
        network.onUnauthorized = { Issue.record("No server response was received") }
        await #expect(throws: ImmichError.missingCredentials) {
            try await network.makeDataRequest(endpoint: "/api/users/me")
        }
    }
    
    @Test("ImmichError should have correct error descriptions")
    func testImmichErrorDescriptions() {
        let errors: [ImmichError] = [.missingCredentials, .notAuthenticated, .forbidden, .invalidURL,
                                     .networkError, .invalidResponse, .clientError(400)]
        #expect(Set(errors.compactMap(\.errorDescription)).count == errors.count)
        
        if case .serverError(let code) = ImmichError.serverError(500) {
            #expect(code == 500)
        }
        
        if case .clientError(let code) = ImmichError.clientError(404) {
            #expect(code == 404)
        }
    }
}

