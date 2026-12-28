import Foundation

/// Service responsible for smart search functionality
class SearchService: ObservableObject {
    private let networkService: NetworkService

    init(networkService: NetworkService) {
        self.networkService = networkService
    }

    func searchAssets(query: String, cursor: String? = nil) async throws -> SearchResult {
        var searchRequest: [String: Any] = [
            "withExif": true,
            "language": "en-CA",
            "query": query,
            "filter": AssetFilter.timeline(),
        ]
        searchRequest["cursor"] = cursor
        
        let result: SearchResponse = try await networkService.makeRequest(
            endpoint: "/api/search/smart",
            method: .POST,
            body: searchRequest,
            responseType: SearchResponse.self
        )
        
        return result.assets
    }
}

enum AssetFilter {
    static func timeline(albumId: String? = nil, personId: String? = nil, tagId: String? = nil,
                         city: String? = nil, isFavorite: Bool = false, folderPath: String? = nil) -> [String: Any] {
        var filter: [String: Any] = ["visibility": ["eq": "timeline"]]
        if let albumId { filter["albumIds"] = ["any": [albumId]] }
        if let personId { filter["personIds"] = ["any": [personId]] }
        if let tagId { filter["tagIds"] = ["any": [tagId]] }
        if let city { filter["city"] = ["eq": city] }
        if isFavorite { filter["isFavorite"] = ["eq": true] }
        if let folderPath, !folderPath.isEmpty {
            let prefix = folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
            filter["originalPath"] = ["startsWith": prefix]
        }
        return filter
    }

    static func matchingIds(_ ids: [String]) -> [String: Any] {
        // A marker may have been archived since the map was cached.
        var filter = timeline()
        filter["or"] = ids.map { ["id": ["eq": $0]] }
        return filter
    }
}

extension NetworkService {
    /// Map and Explore share the marker endpoint's timeline scope. Propagate failed
    /// batches so a partial result isn't mistaken for a complete page.
    func searchMarkerAssets(ids: [String], withPeople: Bool = false) async throws -> [ImmichAsset] {
        var assets: [ImmichAsset] = []
        let batchSize = 100
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[start...].prefix(batchSize))
            let result = try await searchMetadata(
                filter: AssetFilter.matchingIds(batch), limit: batch.count, withPeople: withPeople
            )
            assets.append(contentsOf: result.assets)
        }
        return assets
    }

    /// Metadata cursors are opaque and are only valid for the same filters and ordering.
    func searchMetadata(filter: [String: Any], cursor: String? = nil, limit: Int? = nil,
                        direction: String = "desc", withPeople: Bool = false) async throws -> SearchResult {
        var body: [String: Any] = [
            "filter": filter,
            "orderBy": ["field": "fileCreatedAt", "direction": direction],
            "withExif": true,
            "withPeople": withPeople
        ]
        body["cursor"] = cursor
        body["size"] = limit
        let result = try await makeRequest(
            endpoint: "/api/search/metadata", method: .POST, body: body, responseType: SearchResponse.self
        )
        return result.assets
    }
}