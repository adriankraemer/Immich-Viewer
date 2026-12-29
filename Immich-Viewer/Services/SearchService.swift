import Foundation

/// Service responsible for smart search functionality
class SearchService: ObservableObject {
    private let networkService: NetworkService

    init(networkService: NetworkService) {
        self.networkService = networkService
    }

    func searchAssets(query: String, cursor: String? = nil) async throws -> SearchResult {
        let searchRequest: [String: Any] = [
            "withExif": true,
            "language": "en-CA",
            "query": query,
            "filter": AssetFilter.timeline(),
        ]
        return try await networkService.searchPage(
            endpoint: "/api/search/smart", body: searchRequest, cursor: cursor
        )
    }
}

extension SearchResult {
    /// A page can become empty after filtering or resolving stale marker IDs.
    /// Advance to the next usable page so grids and single-item covers don't stop early.
    static func visiblePage(cursor: String?, fetch: (String?) async throws -> SearchResult) async throws -> SearchResult {
        var cursor = cursor
        var seen = Set<String>()
        while true {
            try Task.checkCancellation()
            if let cursor, !seen.insert(cursor).inserted { throw ImmichError.invalidResponse }
            let page = try await fetch(cursor)
            let visible = page.assets.filter(\.isOnTimeline)
            if !visible.isEmpty || page.nextCursor == nil {
                return SearchResult(assets: visible, nextCursor: page.nextCursor)
            }
            cursor = page.nextCursor
        }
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
        body["size"] = limit
        return try await searchPage(endpoint: "/api/search/metadata", body: body, cursor: cursor)
    }

    fileprivate func searchPage(endpoint: String, body: [String: Any], cursor: String?) async throws -> SearchResult {
        try await SearchResult.visiblePage(cursor: cursor) { token in
            var request = body
            request["cursor"] = token
            let result = try await makeRequest(
                endpoint: endpoint, method: .POST, body: request, responseType: SearchResponse.self
            )
            return result.assets
        }
    }
}