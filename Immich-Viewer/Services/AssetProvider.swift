import Foundation

/// Factory for creating appropriate AssetProvider instances
/// Chooses between AlbumAssetProvider (for albums), OnDemandCountryAssetProvider (for countries),
/// and GeneralAssetProvider (for other filters)
struct AssetProviderFactory {
    static func createProvider(
        albumId: String? = nil,
        personId: String? = nil,
        tagId: String? = nil,
        city: String? = nil,
        countryName: String? = nil,
        isAllPhotos: Bool = false,
        isFavorite: Bool = false,
        folderPath: String? = nil,
        assetService: AssetService,
        albumService: AlbumService? = nil,
        exploreService: ExploreService? = nil
    ) -> AssetProvider {
        
        // Use specialized provider for albums (handles caching and sorting)
        if let albumId = albumId, albumService != nil {
            return AlbumAssetProvider(assetService: assetService, albumId: albumId)
        }
        
        // Use specialized provider for country-based filtering
        if let countryName = countryName, let exploreService = exploreService {
            return OnDemandCountryAssetProvider(countryName: countryName, exploreService: exploreService)
        }
        
        // Use general provider for other filters (person, tag, city, favorites, etc.)
        return GeneralAssetProvider(
            assetService: assetService,
            personId: personId,
            tagId: tagId,
            city: city,
            isAllPhotos: isAllPhotos,
            isFavorite: isFavorite,
            folderPath: folderPath
        )
    }
}

/// Protocol for fetching assets with pagination and random selection
/// Different implementations handle different data sources (albums, search, etc.)
protocol AssetProvider {
    func fetchAssets(cursor: String?, limit: Int) async throws -> SearchResult
    func fetchRandomAssets(limit: Int) async throws -> SearchResult
}

// Cached collections use an offset as their own cursor. Server cursors are never parsed.
private func localRange(cursor: String?, limit: Int, count: Int) throws -> Range<Int> {
    guard let start = Int(cursor ?? "0"), (0...count).contains(start) else {
        throw ImmichError.invalidResponse
    }
    return start..<(start + min(max(limit, 1), count - start))
}

/// Asset provider for album assets with client-side pagination and caching
/// Fetches full album once, then paginates locally for better performance
class AlbumAssetProvider: AssetProvider {
    private let assetService: AssetService
    private let albumId: String
    /// Cached album assets to avoid refetching on pagination
    private var cachedAssets: [ImmichAsset]?
    
    private enum SortOrder {
        case newestFirst
        case oldestFirst
    }
    
    private static let isoFormatterWithFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    
    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    init(assetService: AssetService, albumId: String) {
        self.assetService = assetService
        self.albumId = albumId
    }

    /// Loads album assets, using cache if available
    /// Pages through search/metadata filtered by album and caches the full list.
    private func loadAlbumAssets() async throws -> [ImmichAsset] {
        if let cachedAssets {
            return cachedAssets
        }

        var allAssets: [ImmichAsset] = []
        var cursor: String?
        repeat {
            let result = try await assetService.fetchAssets(cursor: cursor, limit: 500, albumId: albumId)
            allAssets.append(contentsOf: result.assets)
            cursor = result.nextCursor
        } while cursor != nil

        cachedAssets = allAssets
        return allAssets
    }
    
    /// Fetches a page of assets from the album with client-side pagination
    /// Sorts assets before paginating to ensure consistent ordering
    func fetchAssets(cursor: String?, limit: Int) async throws -> SearchResult {
        // Keep a stable snapshot only for the duration of this pagination run.
        if cursor == nil { cachedAssets = nil }
        let assets = try await loadAlbumAssets()
        let sortedAssets = sortAssets(assets)
        let range = try localRange(cursor: cursor, limit: limit, count: sortedAssets.count)
        return SearchResult(
            assets: Array(sortedAssets[range]),
            nextCursor: range.upperBound < sortedAssets.count ? String(range.upperBound) : nil
        )
    }
    
    func fetchRandomAssets(limit: Int) async throws -> SearchResult {
        let assets = try await loadAlbumAssets()
        guard !assets.isEmpty else {
            return SearchResult(assets: [], nextCursor: nil)
        }

        let sampleCount = min(limit, assets.count)
        let shuffledAssets = Array(assets.shuffled().prefix(sampleCount))

        return SearchResult(assets: shuffledAssets, nextCursor: nil)
    }
    
    private func sortAssets(_ assets: [ImmichAsset]) -> [ImmichAsset] {
        let sortOrder = currentSortOrder()
        return assets.sorted { lhs, rhs in
            let lhsDate = captureDate(for: lhs)
            let rhsDate = captureDate(for: rhs)
            
            if lhsDate == rhsDate {
                return lhs.id < rhs.id
            }
            
            switch sortOrder {
            case .newestFirst:
                return lhsDate > rhsDate
            case .oldestFirst:
                return lhsDate < rhsDate
            }
        }
    }
    
    private func currentSortOrder() -> SortOrder {
        let storedValue = UserDefaults.standard.string(forKey: UserDefaultsKeys.assetSortOrder) ?? "desc"
        return storedValue.lowercased() == "asc" ? .oldestFirst : .newestFirst
    }
    
    private func captureDate(for asset: ImmichAsset) -> Date {
        if let date = parseDate(asset.exifInfo?.dateTimeOriginal) {
            return date
        }
        if let date = parseDate(asset.fileCreatedAt) {
            return date
        }
        if let date = parseDate(asset.fileModifiedAt) {
            return date
        }
        if let date = parseDate(asset.updatedAt) {
            return date
        }
        
        return .distantPast
    }
    
    private func parseDate(_ value: String?) -> Date? {
        guard let value = value else { return nil }
        if let date = AlbumAssetProvider.isoFormatterWithFractional.date(from: value) {
            return date
        }
        return AlbumAssetProvider.isoFormatter.date(from: value)
    }
}

/// Asset provider that fetches assets for a country on-demand with pagination
/// Optimized for performance: uses map markers to get asset IDs first (fast),
/// then fetches full asset data in batches as needed
class OnDemandCountryAssetProvider: AssetProvider {
    private let countryName: String
    private let exploreService: ExploreService
    
    /// Asset IDs for this country (from map markers - fast to get, cached after first fetch)
    private var assetIds: [String]?
    /// Cached fetched assets keyed by ID to avoid refetching
    private var fetchedAssets: [String: ImmichAsset] = [:]
    
    private enum SortOrder {
        case newestFirst
        case oldestFirst
    }
    
    private static let isoFormatterWithFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    
    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    
    init(countryName: String, exploreService: ExploreService) {
        self.countryName = countryName
        self.exploreService = exploreService
    }
    
    /// Gets asset IDs for this country (uses cached map markers - very fast)
    /// Caches IDs after first fetch to avoid repeated API calls
    private func getAssetIds() async throws -> [String] {
        if let ids = assetIds {
            return ids
        }
        
        let ids = try await exploreService.getAssetIdsForCountry(countryName)
        assetIds = ids
        debugLog("OnDemandCountryAssetProvider: Found \(ids.count) assets for \(countryName)")
        return ids
    }
    
    /// Fetches a page of assets with smart caching
    /// Only fetches asset details for IDs not already cached
    func fetchAssets(cursor: String?, limit: Int) async throws -> SearchResult {
        if cursor == nil {
            assetIds = nil
            fetchedAssets.removeAll()
        }
        return try await SearchResult.visiblePage(cursor: cursor) { token in
            try await fetchCountryPage(cursor: token, limit: limit)
        }
    }

    private func fetchCountryPage(cursor: String?, limit: Int) async throws -> SearchResult {
        let ids = try await getAssetIds()
        
        let range = try localRange(cursor: cursor, limit: limit, count: ids.count)
        let pageIds = ids[range]
        
        // Check which assets we already have cached vs need to fetch
        let assetsToFetch = pageIds.filter { fetchedAssets[$0] == nil }
        
        // Fetch only missing assets to minimize API calls
        if !assetsToFetch.isEmpty {
            let result = try await exploreService.fetchAssetsByIds(assetsToFetch)
            for asset in result {
                fetchedAssets[asset.id] = asset
            }
        }
        
        // Build final page assets in original ID order
        var pageAssets: [ImmichAsset] = []
        for id in pageIds {
            if let asset = fetchedAssets[id] {
                pageAssets.append(asset)
            }
        }
        
        // Sort the page before returning
        let sortedAssets = sortAssets(pageAssets)
        
        return SearchResult(
            assets: sortedAssets,
            nextCursor: range.upperBound < ids.count ? String(range.upperBound) : nil
        )
    }
    
    func fetchRandomAssets(limit: Int) async throws -> SearchResult {
        let ids = try await getAssetIds()
        
        guard !ids.isEmpty else {
            return SearchResult(assets: [], nextCursor: nil)
        }
        
        // Shuffle and take a sample of IDs
        let sampleCount = min(limit, ids.count)
        let sampleIds = Array(ids.shuffled().prefix(sampleCount))
        
        // Fetch these specific assets
        let result = try await exploreService.fetchAssetsByIds(sampleIds)
        
        // Cache them
        for asset in result {
            fetchedAssets[asset.id] = asset
        }
        
        return SearchResult(assets: result, nextCursor: nil)
    }
    
    private func sortAssets(_ assets: [ImmichAsset]) -> [ImmichAsset] {
        let sortOrder = currentSortOrder()
        return assets.sorted { lhs, rhs in
            let lhsDate = captureDate(for: lhs)
            let rhsDate = captureDate(for: rhs)
            
            if lhsDate == rhsDate {
                return lhs.id < rhs.id
            }
            
            switch sortOrder {
            case .newestFirst:
                return lhsDate > rhsDate
            case .oldestFirst:
                return lhsDate < rhsDate
            }
        }
    }
    
    private func currentSortOrder() -> SortOrder {
        let storedValue = UserDefaults.standard.string(forKey: UserDefaultsKeys.assetSortOrder) ?? "desc"
        return storedValue.lowercased() == "asc" ? .oldestFirst : .newestFirst
    }
    
    private func captureDate(for asset: ImmichAsset) -> Date {
        if let date = parseDate(asset.exifInfo?.dateTimeOriginal) {
            return date
        }
        if let date = parseDate(asset.fileCreatedAt) {
            return date
        }
        if let date = parseDate(asset.fileModifiedAt) {
            return date
        }
        if let date = parseDate(asset.updatedAt) {
            return date
        }
        
        return .distantPast
    }
    
    private func parseDate(_ value: String?) -> Date? {
        guard let value = value else { return nil }
        if let date = OnDemandCountryAssetProvider.isoFormatterWithFractional.date(from: value) {
            return date
        }
        return OnDemandCountryAssetProvider.isoFormatter.date(from: value)
    }
}

/// General asset provider that delegates to AssetService for server-side filtering
/// Used for person, tag, city, favorites, and folder-based asset queries
class GeneralAssetProvider: AssetProvider {
    private let assetService: AssetService
    private let personId: String?
    private let tagId: String?
    private let city: String?
    private let isAllPhotos: Bool
    private let isFavorite: Bool
    private let folderPath: String?
    
    init(assetService: AssetService, personId: String? = nil, tagId: String? = nil, city: String? = nil, isAllPhotos: Bool = false, isFavorite: Bool = false, folderPath: String? = nil) {
        self.assetService = assetService
        self.personId = personId
        self.tagId = tagId
        self.city = city
        self.isAllPhotos = isAllPhotos
        self.isFavorite = isFavorite
        self.folderPath = folderPath
    }
    
    func fetchAssets(cursor: String?, limit: Int) async throws -> SearchResult {
        return try await assetService.fetchAssets(
            cursor: cursor,
            limit: limit,
            albumId: nil,
            personId: personId,
            tagId: tagId,
            city: city,
            isAllPhotos: isAllPhotos,
            isFavorite: isFavorite,
            folderPath: folderPath
        )
    }
    
    func fetchRandomAssets(limit: Int) async throws -> SearchResult {
        return try await assetService.fetchRandomAssets(
            filter: AssetFilter.timeline(personId: personId, tagId: tagId, city: city,
                                         isFavorite: isFavorite, folderPath: folderPath),
            limit: limit
        )
    }
}
