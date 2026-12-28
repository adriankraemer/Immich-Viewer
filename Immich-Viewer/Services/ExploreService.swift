import Foundation
import Combine

class ExploreService: ObservableObject {
    private let networkService: NetworkService
    
    /// Cache for location summaries
    private var cachedSummaries: [LocationSummary]?
    private var summaryCacheTime: Date?
    
    /// Cache for map markers
    private var cachedMarkers: [MapMarker]?
    private var markersCacheTime: Date?
    
    private let cacheValidityDuration: TimeInterval = 300 // 5 minutes
    
    /// Cancellables for notification subscriptions
    private var cancellables = Set<AnyCancellable>()
    
    init(networkService: NetworkService) {
        self.networkService = networkService
        
        // Listen for user switch notifications to invalidate cache
        NotificationCenter.default.publisher(for: NSNotification.Name(NotificationNames.refreshAllTabs))
            .sink { [weak self] _ in
                self?.invalidateCache()
                debugLog("ExploreService: Cache invalidated due to user switch")
            }
            .store(in: &cancellables)
    }
    
    /// Fetch lightweight location summaries using the map markers API (FAST)
    /// This uses /api/map/markers which returns only location metadata, not full assets
    func fetchLocationSummaries() async throws -> [LocationSummary] {
        // Check cache first
        if let cached = cachedSummaries,
           let cacheTime = summaryCacheTime,
           Date().timeIntervalSince(cacheTime) < cacheValidityDuration {
            debugLog("ExploreService: Returning \(cached.count) cached location summaries")
            return cached
        }
        
        // Use the map markers endpoint - much faster than fetching all assets
        let markers = try await fetchMapMarkers()
        
        // Count markers per country and track representatives
        var countryCounts: [String: Int] = [:]
        var countryRepresentatives: [String: String] = [:]
        
        for marker in markers {
            guard let country = marker.country, !country.isEmpty else { continue }
            
            countryCounts[country, default: 0] += 1
            
            // Keep first marker as representative
            if countryRepresentatives[country] == nil {
                countryRepresentatives[country] = marker.id
            }
        }
        
        // Convert to LocationSummary array
        let summaries = countryCounts.map { country, count in
            LocationSummary(
                country: country,
                count: count,
                representativeAssetId: countryRepresentatives[country]
            )
        }
        
        // Cache the results
        cachedSummaries = summaries
        summaryCacheTime = Date()
        
        debugLog("ExploreService: Built \(summaries.count) location summaries from \(markers.count) markers")
        return summaries
    }
    
    /// Fetch map markers from the dedicated endpoint (with caching)
    private func fetchMapMarkers() async throws -> [MapMarker] {
        // Check cache first
        if let cached = cachedMarkers,
           let cacheTime = markersCacheTime,
           Date().timeIntervalSince(cacheTime) < cacheValidityDuration {
            return cached
        }
        
        let data = try await networkService.makeDataRequest(endpoint: "/api/map/markers")
        
        var markers: [MapMarker]
        
        // Try to decode as array first
        if let decoded = try? JSONDecoder().decode([MapMarker].self, from: data) {
            markers = decoded
        } else {
            // Try as MapMarkersResponse object
            let response = try JSONDecoder().decode(MapMarkersResponse.self, from: data)
            markers = response.markers ?? []
        }
        
        // Cache the results
        cachedMarkers = markers
        markersCacheTime = Date()
        
        return markers
    }
    
    /// Fetch all assets with location data (used for stats calculation)
    /// Note: This is a heavier operation than fetchLocationSummaries and should be used sparingly
    func fetchAllLocationAssets() async throws -> [ImmichAsset] {
        var allAssets: [ImmichAsset] = []
        var cursor: String?
        repeat {
            let result = try await networkService.searchMetadata(cursor: cursor, limit: 1000)
            
            // Filter assets that have country information in EXIF
            let assetsWithCountry = result.assets.filter { asset in
                guard let exifInfo = asset.exifInfo,
                      let country = exifInfo.country,
                      !country.isEmpty else {
                    return false
                }
                return true
            }
            
            allAssets.append(contentsOf: assetsWithCountry)
            
            cursor = result.nextCursor
        } while cursor != nil
        
        return allAssets
    }
    
    /// Get asset IDs for a specific country from cached map markers
    func getAssetIdsForCountry(_ countryName: String) async throws -> [String] {
        let markers = try await fetchMapMarkers()
        
        let normalizedSearchCountry = countryName.lowercased().trimmingCharacters(in: .whitespaces)
        
        // Filter markers that match this country
        let matchingIds = markers.compactMap { marker -> String? in
            guard let country = marker.country, !country.isEmpty else { return nil }
            
            let normalizedMarkerCountry = country.lowercased().trimmingCharacters(in: .whitespaces)
            let canonicalMarkerCountry = ContinentMapper.getCanonicalCountryName(from: normalizedMarkerCountry, original: country)
            
            if canonicalMarkerCountry.lowercased() == normalizedSearchCountry ||
               normalizedMarkerCountry == normalizedSearchCountry ||
               country.lowercased() == normalizedSearchCountry {
                return marker.id
            }
            return nil
        }
        
        return matchingIds
    }
    
    /// The country provider supplies one page of IDs at a time.
    func fetchAssetsByIds(_ ids: [String]) async throws -> [ImmichAsset] {
        guard !ids.isEmpty else { return [] }
        return try await networkService.searchMetadata(
            filter: AssetFilter.matchingIds(ids), limit: ids.count, withPeople: true
        ).assets
    }
    
    /// Invalidate the cache (e.g., on user switch)
    func invalidateCache() {
        cachedSummaries = nil
        summaryCacheTime = nil
        cachedMarkers = nil
        markersCacheTime = nil
    }
}