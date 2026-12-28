import Foundation
import UIKit

/// Service responsible for album operations
class AlbumService: ObservableObject {
    private let networkService: NetworkService

    init(networkService: NetworkService) {
        self.networkService = networkService
    }

    func fetchAlbums() async throws -> [ImmichAlbum] {
        // Omitting isShared returns both personal and shared albums.
        try await networkService.makeRequest(
            endpoint: "/api/albums",
            responseType: [ImmichAlbum].self
        )
    }

    func getAlbumInfo(albumId: String) async throws -> ImmichAlbum {
        try await networkService.makeRequest(
            endpoint: "/api/albums/\(albumId)",
            responseType: ImmichAlbum.self
        )
    }

    func loadAlbumThumbnail(albumId: String, thumbnailAssetId: String, size: String = "thumbnail") async throws -> UIImage? {
        let endpoint = "/api/assets/\(thumbnailAssetId)/thumbnail?size=\(size)"
        let data = try await networkService.makeDataRequest(endpoint: endpoint)
        return UIImage(data: data)
    }
} 
