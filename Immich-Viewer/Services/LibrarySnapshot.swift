import Foundation

/// The tab hierarchy and its cached services share one lifetime. Outstanding
/// requests can only populate the old snapshot after a refresh.
struct LibrarySnapshot: Identifiable {
    let id = UUID()
    let folders: FolderService
    let explore: ExploreService
    let map: MapService
    let memories: MemoriesService

    init(networkService: NetworkService) {
        folders = FolderService(networkService: networkService)
        explore = ExploreService(networkService: networkService)
        map = MapService(networkService: networkService)
        memories = MemoriesService(networkService: networkService)
    }
}
