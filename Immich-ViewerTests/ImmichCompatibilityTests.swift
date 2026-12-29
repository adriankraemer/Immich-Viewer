import AVFoundation
import Combine
import Foundation
import MapKit
import Testing
import UIKit
@testable import Immich_Viewer

/// Route by request, not a shared mutable handler: Swift Testing runs tests concurrently.
final class ImmichStubProtocol: URLProtocol {
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ImmichStubProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let (status, json) = response(for: url)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func requestBody() -> [String: Any]? {
        if let data = request.httpBody {
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        return try? JSONSerialization.jsonObject(with: stream) as? [String: Any]
    }

    // Check the serialized request: omitting `eq` isn't equivalent to sending null.
    private func timelineBody() -> [String: Any]? {
        guard let body = requestBody(), body["withDeleted"] == nil,
              let filter = body["filter"] as? [String: Any],
              (filter["visibility"] as? [String: String])?["eq"] == "timeline",
              (filter["trashedAt"] as? [String: Any])?["eq"] is NSNull else { return nil }
        return body
    }

    static func photo(_ id: String, trashed: Bool = false, visibility: String = "timeline") -> String {
        """
        {"id":"\(id)","ownerId":"id","type":"IMAGE","originalPath":"/a","originalFileName":"a.jpg",
         "fileModifiedAt":"date","fileCreatedAt":"date","localDateTime":"date","updatedAt":"date",
         "isFavorite":true,"isArchived":false,"isOffline":false,"isTrashed":\(trashed),"checksum":"abc",
         "hasMetadata":true,"visibility":"\(visibility)","duration":null,
         "exifInfo":{"latitude":48.86,"longitude":2.35,"country":"France"},
         "people":[{"id":"face","name":null,"thumbnailPath":null,"isHidden":false}]}
        """
    }

    static let mixed = "[\(photo("trash", trashed: true)),\(photo("archive", visibility: "archive")),\(photo("photo"))]"

    private func response(for url: URL) -> (Int, String) {
        guard !request.httpShouldHandleCookies else { return (400, "{}") }
        if url.path == "/api/auth/login" {
            if url.host == "example.com" { return (401, "{}") }
            return (201, """
                {"accessToken":"session","userId":"id","userEmail":"test@example.com","name":null,
                 "profileImagePath":null,"isAdmin":false,"shouldChangePassword":false,"isOnboarded":true}
                """)
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer session"
                || request.value(forHTTPHeaderField: "x-api-key") == "key" else { return (401, "{}") }
        switch url.path {
        case "/api/people":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            func value(_ name: String) -> String? { query?.first { $0.name == name }?.value }
            guard value("size") == "100", value("withHidden") == (url.host == "stats.test" ? "true" : "false")
            else { return (400, "{}") }
            let first = (1...100).map { #"{"id":"\#($0)","isHidden":false}"# }.joined(separator: ",")
            switch value("page") {
            case "1":
                let flag = url.host == "implicit.test" ? "" : #","hasNextPage":true"#
                return (200, #"{"people":[\#(first)]\#(flag)}"#)
            case "2" where url.host == "repeat.test":
                return (200, #"{"people":[\#(first)],"hasNextPage":true}"#)
            case "2" where url.host == "failed.test":
                return (503, "{}")
            case "2":
                return (200, """
                    {"people":[{"id":"100","isHidden":false},{"id":"101","isHidden":false},
                               {"id":"102","isHidden":true}],"hasNextPage":true}
                    """)
            case "3":
                return (200, #"{"people":[{"id":"103","isHidden":false}],"hasNextPage":false}"#)
            default: return (400, "{}")
            }
        case "/api/users/me":
            return (200, """
                {"id":"id","email":"test@example.com","name":null,"profileImagePath":null,
                 "profileChangedAt":"date","avatarColor":"blue","createdAt":"date","updatedAt":"date",
                 "isAdmin":false,"shouldChangePassword":false,"status":"active","oauthId":null}
                """)
        case "/api/map/markers" where url.host == "country.test":
            return (200, """
                [{"id":"trash","lat":48.86,"lon":2.35,"country":"France"},
                 {"id":"photo","lat":48.86,"lon":2.35,"country":"France"}]
                """)
        case "/api/search/random":
            guard let body = timelineBody(), body["size"] as? Int == 5,
                  body["folderPath"] == nil, body["originalPath"] == nil, body["visibility"] == nil,
                  let filter = body["filter"] as? [String: Any],
                  (filter["city"] as? [String: String])?["eq"] == "Paris",
                  (filter["isFavorite"] as? [String: Bool])?["eq"] == true,
                  (filter["originalPath"] as? [String: String])?["startsWith"] == "/photos/2026/",
                  (filter["personIds"] as? [String: [String]])?["any"] == ["person"],
                  (filter["tagIds"] as? [String: [String]])?["any"] == ["tag"] else { return (400, "{}") }
            return (200, Self.mixed)
        case "/api/search/metadata", "/api/search/smart":
            guard let body = timelineBody(), body["page"] == nil, body["order"] == nil,
                  body["visibility"] == nil, body["isVisible"] == nil,
                  let filter = body["filter"] as? [String: Any] else { return (400, "{}") }
            if url.path == "/api/search/metadata", body["orderBy"] == nil { return (400, "{}") }
            if url.host == "country.test" {
                guard let branches = filter["or"] as? [[String: [String: String]]],
                      let id = branches.first?["id"]?["eq"] else { return (400, "{}") }
                let item = Self.photo(id, trashed: id == "trash")
                return (200, #"{"assets":{"items":[\#(item)],"nextCursor":null}}"#)
            }
            if url.host == "markers.test" {
                guard body["id"] == nil, filter["id"] == nil,
                      let branches = filter["or"] as? [[String: [String: String]]],
                      branches.count == body["size"] as? Int, (1...100).contains(branches.count),
                      branches.allSatisfy({ $0["id"]?["eq"] != nil }) else { return (400, "{}") }
                if branches.first?["id"]?["eq"] == "failed" { return (503, "{}") }
            }
            let cursor = body["cursor"] as? String
            if url.host == "before.test" || url.host == "after.test" {
                let previous = Self.photo("a", trashed: url.host == "after.test")
                let items = "[\(previous),\(Self.photo("b")),\(Self.photo("c"))]"
                return (200, #"{"assets":{"items":\#(items),"nextCursor":null}}"#)
            }
            if (url.host == "skipped.test" && cursor == nil) || url.host == "loop.test" {
                let trash = Self.photo("trash", trashed: true)
                return (200, #"{"assets":{"items":[\#(trash)],"nextCursor":"skip/+=="}}"#)
            }
            if url.host == "skipped.test", cursor == "skip/+==" {
                return (200, #"{"assets":{"items":[\#(Self.photo("photo"))],"nextCursor":"c+A/="}}"#)
            }
            if let cursor {
                guard cursor == "c+A/=" else { return (400, "{}") }
                return (200, #"{"assets":{"count":0,"nextCursor":null,"items":[]}}"#)
            }
            return (200, #"{"assets":{"count":3,"nextCursor":"c+A/=","items":\#(Self.mixed)}}"#)
        case "/api/search/statistics":
            guard let filter = timelineBody()?["filter"] as? [String: Any],
                  (filter["isFavorite"] as? [String: Bool])?["eq"] == true else { return (400, "{}") }
            return url.host == "restricted.test" ? (403, "{}") : (200, #"{"total":412}"#)
        case "/api/invalid": return (200, "{}")
        case "/api/expired": return (401, "{}")
        case "/api/denied": return (403, "{}")
        case "/api/bad-request": return (400, "{}")
        default: return (404, "{}")
        }
    }
}

@Suite("Immich v4 API")
@MainActor
struct ImmichCompatibilityTests {
    private func makeAccount(host: String = "viewer.test", token: String? = "key",
                             authType: SavedUser.AuthType = .apiKey) throws -> (UserManager, NetworkService) {
        let storage = MockUserStorage()
        let user = SavedUser(id: "viewer", email: "test@example.com", name: "Test",
                             serverURL: "https://\(host)", authType: authType)
        try storage.saveUser(user)
        if let token { try storage.saveToken(token, forUserId: user.id) }
        let manager = UserManager(storage: storage, session: ImmichStubProtocol.session())
        return (manager, NetworkService(userManager: manager))
    }

    private func videoFixture() throws -> ImmichAsset {
        let data = Data("""
            {"id":"video","ownerId":"id","type":"VIDEO","originalPath":"/a","originalFileName":"a.mp4",
             "fileModifiedAt":"date","fileCreatedAt":"date","localDateTime":"date","updatedAt":"date",
             "isFavorite":false,"isArchived":false,"isOffline":false,"isTrashed":false,"checksum":"abc",
             "hasMetadata":true,"visibility":"timeline","duration":90001}
            """.utf8)
        return try JSONDecoder().decode(ImmichAsset.self, from: data)
    }

    @Test("People follow page flags, preserve order and include hidden faces only for statistics",
          arguments: ["viewer.test", "implicit.test", "stats.test"])
    func peoplePagination(host: String) async throws {
        let (_, network) = try makeAccount(host: host)
        let service = PeopleService(networkService: network)
        let people = host == "stats.test"
            ? try await service.getAllPeople(withHidden: true)
            : try await service.getAllPeople()
        let expected = (1...103).filter { $0 != 102 || host == "stats.test" }
        #expect(people.map(\.id) == expected.map { String($0) })
    }

    @Test("People reject repeated pages and propagate later failures")
    func peoplePageErrors() async throws {
        let (_, repeated) = try makeAccount(host: "repeat.test")
        await #expect(throws: ImmichError.invalidResponse) {
            try await PeopleService(networkService: repeated).getAllPeople()
        }
        let (_, failed) = try makeAccount(host: "failed.test")
        await #expect(throws: ImmichError.serverError(503)) {
            try await PeopleService(networkService: failed).getAllPeople()
        }
    }

    @Test("Video duration is decoded in milliseconds without requiring people")
    func videoDuration() throws {
        let video = try videoFixture()
        #expect(video.duration == 90_001)
        #expect(video.people == nil)
    }

    @Test("AVPlayer gets credential-free playback and original URLs", arguments: [true, false])
    func videoURLs(apiKey: Bool) async throws {
        let (manager, network) = try makeAccount(token: apiKey ? "key" : "session", authType: apiKey ? .apiKey : .jwt)
        let auth = AuthenticationService(networkService: network, userManager: manager)
        let model = SimpleVideoPlayerViewModel(asset: try videoFixture(), assetService: AssetService(networkService: network),
                                               authenticationService: auth)
        let playback = try await model.makeVideoAsset(useOriginal: false)
        let original = try await model.makeVideoAsset(useOriginal: true)
        #expect(playback.url.absoluteString == "https://viewer.test/api/assets/video/video/playback")
        #expect(original.url.absoluteString == "https://viewer.test/api/assets/video/original")
    }

    @Test("v4 metadata and smart search accept unnamed people and keep page tokens")
    func search() async throws {
        let (_, network) = try makeAccount()
        let assetService = AssetService(networkService: network)
        let searchService = SearchService(networkService: network)
        let metadata = try await assetService.fetchAssets()
        let smart = try await searchService.searchAssets(query: "lake")
        for result in [metadata, smart] {
            #expect(result.assets.map(\.id) == ["photo"])
            #expect(result.nextCursor == "c+A/=")
            let person = try #require(result.assets.first?.people?.first)
            #expect(person.name.isEmpty)
            #expect(person.primaryTitle == String(localized: "Unknown Person", bundle: .main))
            #expect(person.thumbnailPath == nil)
        }
        let lastMetadata = try await assetService.fetchAssets(cursor: metadata.nextCursor)
        let lastSmart = try await searchService.searchAssets(query: "lake", cursor: smart.nextCursor)
        #expect(lastMetadata.nextCursor == nil)
        #expect(lastSmart.nextCursor == nil)
    }

    @Test("Metadata filters use structured conditions and a path boundary")
    func filters() {
        let filter = AssetFilter.timeline(albumId: "album", personId: "person", tagId: "tag",
                                          city: "Paris", isFavorite: true, folderPath: "/photos/2026")
        #expect((filter["trashedAt"] as? [String: Any])?["eq"] is NSNull)
        #expect((filter["isFavorite"] as? [String: Bool])?["eq"] == true)
        #expect((filter["albumIds"] as? [String: [String]])?["any"] == ["album"])
        #expect((filter["personIds"] as? [String: [String]])?["any"] == ["person"])
        #expect((filter["tagIds"] as? [String: [String]])?["any"] == ["tag"])
        #expect((filter["city"] as? [String: String])?["eq"] == "Paris")
        #expect((filter["originalPath"] as? [String: String])?["startsWith"] == "/photos/2026/")
        let ids = AssetFilter.matchingIds(["a", "b"])["or"] as? [[String: [String: String]]]
        #expect(ids?.compactMap { $0["id"]?["eq"] } == ["a", "b"])
    }

    @Test("Random playback keeps all selected filters and exactly one folder boundary")
    func randomPlayback() async throws {
        let (_, network) = try makeAccount()
        let provider = GeneralAssetProvider(assetService: AssetService(networkService: network),
                                            personId: "person", tagId: "tag", city: "Paris",
                                            isFavorite: true, folderPath: "/photos/2026/")
        let result = try await provider.fetchRandomAssets(limit: 5)
        #expect(result.assets.map(\.id) == ["photo"])
        #expect(result.nextCursor == nil)
    }

    @Test("Trash-only pages do not hide valid later results or single-item covers")
    func skipsTrashOnlyPages() async throws {
        let (_, network) = try makeAccount(host: "skipped.test")
        let service = AssetService(networkService: network)
        let metadata = try await service.fetchAssets(limit: 1)
        let smart = try await SearchService(networkService: network).searchAssets(query: "lake")
        for result in [metadata, smart] {
            #expect(result.assets.map(\.id) == ["photo"])
            #expect(result.nextCursor == "c+A/=")
        }
        let summary = try await service.fetchFavoritesSummary()
        #expect(summary.thumbnailId == "photo")
        #expect(summary.total == 412)
        let album = AlbumAssetProvider(assetService: service, albumId: "album")
        #expect(try await album.fetchAssets(cursor: nil, limit: 5).assets.map(\.id) == ["photo"])
        #expect(try await album.fetchRandomAssets(limit: 5).assets.map(\.id) == ["photo"])
    }

    @Test("An invalid repeated trash-only cursor fails instead of looping")
    func repeatedCursor() async throws {
        let (_, network) = try makeAccount(host: "loop.test")
        await #expect(throws: ImmichError.invalidResponse) {
            try await AssetService(networkService: network).fetchAssets()
        }
    }

    @Test("Album pages share a snapshot until refresh, including shuffle")
    func albumRefresh() async throws {
        let (_, network) = try makeAccount(host: "before.test")
        let album = AlbumAssetProvider(assetService: AssetService(networkService: network), albumId: "album")
        let first = try await album.fetchAssets(cursor: nil, limit: 1)
        #expect(first.assets.map(\.id) == ["a"])
        // Switch the stub response, not the provider, to simulate moving a photo to trash.
        network.baseURL = "https://after.test"
        let next = try await album.fetchAssets(cursor: first.nextCursor, limit: 1)
        #expect(next.assets.map(\.id) == ["b"])
        let refreshed = try await album.fetchAssets(cursor: nil, limit: 3)
        #expect(refreshed.assets.map(\.id) == ["b", "c"])
        #expect(refreshed.nextCursor == nil)
        let shuffled = try await album.fetchRandomAssets(limit: 3)
        #expect(shuffled.assets.map(\.id).sorted() == ["b", "c"])
    }

    @Test("A slideshow skips a trashed starting image and releases the queue on cleanup", .timeLimit(.minutes(1)))
    func slideshowRefresh() async throws {
        final class ImageService: AssetService {
            override func loadFullImage(asset: ImmichAsset) async throws -> UIImage? { UIImage() }
        }
        let (_, network) = try makeAccount(host: "after.test")
        let model = SlideshowViewModel(assetService: ImageService(networkService: network),
                                       albumService: nil, startingAssetId: "a", isAllPhotos: true)
        model.settings.enableShuffle = false
        model.settings.slideInterval = 60
        model.startSlideshow()
        for await loading in model.$isLoading.values where !loading { break }
        #expect(model.currentAsset?.id == "b")
        #expect(model.queueSize == 1)
        model.cleanup()
        #expect(model.currentAsset == nil)
        #expect(model.queueSize == 0)
    }

    @Test("A country grid skips stale marker pages")
    func staleMarker() async throws {
        let (_, network) = try makeAccount(host: "country.test")
        let provider = OnDemandCountryAssetProvider(countryName: "France", exploreService: ExploreService(networkService: network))
        let page = try await provider.fetchAssets(cursor: nil, limit: 1)
        #expect(page.assets.map(\.id) == ["photo"])
        #expect(page.nextCursor == nil)
    }

    @Test("Map fallback, region and location statistics only search the timeline")
    func locationSearches() async throws {
        let (_, network) = try makeAccount()
        let map = MapService(networkService: network)
        let explore = ExploreService(networkService: network)
        let region = MKCoordinateRegion(center: .init(latitude: 48.86, longitude: 2.35),
                                        span: .init(latitudeDelta: 1, longitudeDelta: 1))
        // The stub returns 404 for /map/markers and rejects unscoped metadata requests.
        #expect(try await map.fetchMapMarkers().map(\.id) == ["photo"])
        #expect(try await map.fetchAssetsInRegion(region).map(\.id) == ["photo"])
        #expect(try await map.fetchGeodata().map(\.id) == ["photo"])
        #expect(try await explore.fetchAllLocationAssets().map(\.id) == ["photo"])
    }

    @Test("Marker details use timeline ID batches and propagate a failed second batch")
    func markerDetails() async throws {
        let (_, network) = try makeAccount(host: "markers.test")
        let map = MapService(networkService: network)
        let explore = ExploreService(networkService: network)
        #expect(try await map.fetchAssetsById(ids: []).isEmpty)
        #expect(try await explore.fetchAssetsByIds([]).isEmpty)
        #expect(try await map.fetchAssetsById(ids: ["photo"]).first?.id == "photo")
        #expect(try await explore.fetchAssetsByIds(["photo"]).first?.id == "photo")
        let ids = (0..<100).map { String($0) } + ["failed"]
        await #expect(throws: ImmichError.serverError(503)) { try await map.fetchAssetsById(ids: ids) }
        await #expect(throws: ImmichError.serverError(503)) { try await explore.fetchAssetsByIds(ids) }
    }

    @Test("Favorites uses the matching total or hides it without losing the cover",
          arguments: ["viewer.test", "restricted.test"])
    func favorites(host: String) async throws {
        let (_, network) = try makeAccount(host: host)
        let summary = try await AssetService(networkService: network).fetchFavoritesSummary()
        #expect(summary.thumbnailId == "photo")
        #expect(summary.total == (host == "restricted.test" ? nil : 412))
    }

    @Test("A shared album can contain a user with no display name or profile image")
    func sharedAlbum() throws {
        let data = Data("""
            {"id":"album","albumName":"Travel","description":null,"createdAt":"date","updatedAt":"date",
             "assetCount":2,"shared":true,"hasSharedLink":false,"isActivityEnabled":false,
             "albumUsers":[{"role":"owner","user":{"id":"id","email":"owner@example.com","name":null,
             "profileImagePath":null,"profileChangedAt":"date","avatarColor":"blue"}}]}
            """.utf8)
        let album = try JSONDecoder().decode(ImmichAlbum.self, from: data)
        #expect(album.sharingText == "owner@example.com")
        #expect(album.itemCount == 2)
    }

    @Test("Password and API-key login accept v4 nulls without sending cookies", arguments: [true, false])
    func login(apiKey: Bool) async throws {
        let manager = UserManager(storage: MockUserStorage(), session: ImmichStubProtocol.session())
        let network = NetworkService(userManager: manager)
        let auth = AuthenticationService(networkService: network, userManager: manager)
        let success = await withCheckedContinuation { continuation in
            let completion: (Bool, String?) -> Void = { ok, _ in continuation.resume(returning: ok) }
            if apiKey {
                auth.signInWithApiKey(serverURL: "https://viewer.test", email: "test@example.com", apiKey: "key", completion: completion)
            } else {
                auth.signIn(serverURL: "https://viewer.test", email: "test@example.com", password: "test", completion: completion)
            }
        }
        #expect(success && auth.isAuthenticated)
        #expect(manager.currentUser?.name == "test@example.com")
        #expect(auth.currentUser?.name == "test@example.com")
        #expect(auth.currentUser?.id == "id")
    }

    @Test("Validation, decoding and permission errors preserve the active account")
    func nonAuthErrors() async throws {
        let (manager, network) = try makeAccount()
        let auth = AuthenticationService(networkService: network, userManager: manager)
        for (path, error) in [("denied", ImmichError.forbidden), ("bad-request", .clientError(400)), ("invalid", .invalidResponse)] {
            await #expect(throws: error) {
                try await network.makeRequest(endpoint: "/api/\(path)", responseType: User.self)
            }
            #expect(auth.isAuthenticated)
            #expect(auth.accessToken == "key")
        }
    }

    @Test("A 401 during browsing requests reauthentication without deleting accounts")
    func reauthentication() async throws {
        let (manager, network) = try makeAccount()
        let other = SavedUser(id: "other", email: "other@example.com", name: "Other", serverURL: "https://other.test")
        try await manager.saveUser(other, token: "other-session")
        let auth = AuthenticationService(networkService: network, userManager: manager)
        await #expect(throws: ImmichError.notAuthenticated) {
            try await network.makeDataRequest(endpoint: "/api/expired")
        }
        #expect(!auth.isAuthenticated)
        #expect(auth.signInReason == .notAuthenticated)
        #expect(auth.accessToken == nil)
        #expect(manager.savedUsers.count == 2)
        #expect(manager.getUserToken(other) == "other-session")
        #expect(manager.currentUser?.id == "viewer")
        let form = SignInViewModel(authService: auth, userManager: manager)
        #expect(form.showApiKeyLogin)
        #expect(form.apiKey.isEmpty && form.password.isEmpty)
        #expect(form.serverURL == "https://viewer.test")
        #expect(form.email == "test@example.com")
    }

    @Test("Startup distinguishes a missing key from a rejected one", .timeLimit(.minutes(1)))
    func startup() async throws {
        let (manager, network) = try makeAccount(token: nil)
        let missing = AuthenticationService(networkService: network, userManager: manager)
        #expect(!missing.isAuthenticated)
        #expect(missing.signInReason == .missingCredentials)

        let (saved, transport) = try makeAccount(token: "revoked")
        let rejected = AuthenticationService(networkService: transport, userManager: saved)
        for await value in rejected.$isAuthenticated.values {
            if !value { break }
        }
        #expect(rejected.signInReason == .notAuthenticated)
        #expect(saved.savedUsers.count == 1)
    }
}
