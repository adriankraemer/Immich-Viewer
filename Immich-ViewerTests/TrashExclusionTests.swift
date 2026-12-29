import Foundation
import Testing
@testable import Immich_Viewer

@Suite("Trash exclusion")
@MainActor
struct TrashExclusionTests {
    @Test("Recent and random Top Shelf filter requests and mixed responses",
          arguments: [TopShelfSearch.recent, .random])
    func topShelf(_ search: TopShelfSearch) throws {
        let encoded = try JSONSerialization.data(withJSONObject: search.body(size: 15))
        let body = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let filter = try #require(body["filter"] as? [String: Any])
        #expect((filter["visibility"] as? [String: String])?["eq"] == "timeline")
        #expect((filter["trashedAt"] as? [String: Any])?["eq"] is NSNull)
        #expect((body["orderBy"] != nil) == (search == .recent))
        #expect(body["size"] as? Int == 15)

        func response(_ items: String) -> Data {
            Data((search == .recent ? #"{"assets":{"items":\#(items)}}"# : items).utf8)
        }
        let photos = try search.photos(from: response(ImmichStubProtocol.mixed))
        #expect(photos.map(\.id) == ["photo"])
        let hidden = """
        [\(ImmichStubProtocol.photo("trash", trashed: true)),
         {"id":"video","originalFileName":"v","type":"VIDEO","visibility":"timeline","isTrashed":false},
         {"id":"portrait","originalFileName":"p","type":"IMAGE","visibility":"timeline","isTrashed":false,
          "exifInfo":{"exifImageWidth":100,"exifImageHeight":200}}]
        """
        #expect(try search.photos(from: response(hidden)).isEmpty)
        let unknown = #"[{"id":"a","type":"IMAGE","visibility":"timeline","originalFileName":"a"}]"#
        #expect(throws: DecodingError.self) { try search.photos(from: response(unknown)) }
    }

    @Test("Memories select a valid cover and omit empty or deleted memories")
    func memories() throws {
        let assets = try JSONDecoder().decode([ImmichAsset].self, from: Data(ImmichStubProtocol.mixed.utf8))
        func memory(_ assets: [ImmichAsset], deletedAt: String? = nil) -> Memory? {
            ImmichMemoryResponse(id: "m", createdAt: "", updatedAt: "", deletedAt: deletedAt,
                                 ownerId: "owner", type: "on_this_day", data: .init(year: 2020),
                                 isSaved: false, memoryAt: "2020-01-01T00:00:00Z", seenAt: nil,
                                 showAt: nil, hideAt: nil, assets: assets).toMemory()
        }
        #expect(memory(assets)?.coverAsset?.id == "photo")
        #expect(memory(assets)?.photoCount == 1)
        #expect(memory(assets.filter(\.isTrashed)) == nil)
        #expect(memory(assets, deletedAt: "2026-01-01T00:00:00Z") == nil)
    }

    @Test("Trashed photos and videos cannot be loaded directly")
    func directMedia() async throws {
        let service = AssetService(networkService: NetworkService(userManager: UserManager(storage: MockUserStorage())))
        let json = ImmichStubProtocol.photo("deleted", trashed: true)
        let photo = try JSONDecoder().decode(ImmichAsset.self, from: Data(json.utf8))
        let video = try JSONDecoder().decode(ImmichAsset.self, from: Data(json.replacingOccurrences(of: "IMAGE", with: "VIDEO").utf8))
        #expect(try await service.loadFullImage(asset: photo) == nil)
        await #expect(throws: ImmichError.clientError(400)) { try await service.loadVideoURL(asset: video) }
        await #expect(throws: ImmichError.clientError(400)) { try await service.loadOriginalVideoURL(asset: video) }
    }

    @Test("Refreshing the library replaces all marker, folder and memory caches")
    func snapshots() {
        let network = NetworkService(userManager: UserManager(storage: MockUserStorage()))
        let first = LibrarySnapshot(networkService: network)
        let refreshed = LibrarySnapshot(networkService: network)
        #expect(first.id != refreshed.id)
        #expect(first.folders !== refreshed.folders)
        #expect(first.map !== refreshed.map)
        #expect(first.explore !== refreshed.explore)
        #expect(first.memories !== refreshed.memories)
    }

    @Test("Location stats reject pre-fix files and late results after invalidation")
    func stats() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = StatsCache(url: url)
        let generation = cache.generation
        let stats = StatsData(exploreData: .init(countries: ["France"], cities: [], states: []),
                              peopleData: .init(totalPeople: 0, namedPeople: 0, unnamedPeople: 0, favoritePeople: 0),
                              assetData: .init(images: 1, total: 1, videos: 0), cachedAt: Date())
        cache.cacheStats(stats, for: generation)
        #expect(StatsCache(url: url).getCachedStats()?.assetData.total == 1)
        var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        legacy.removeValue(forKey: "excludesTrash")
        try JSONSerialization.data(withJSONObject: legacy).write(to: url)
        #expect(StatsCache(url: url).getCachedStats() == nil)
        cache.clearCache()
        cache.cacheStats(stats, for: generation)
        #expect(cache.getCachedStats() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
