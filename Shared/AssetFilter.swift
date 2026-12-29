import Foundation

enum AssetFilter {
    static func timeline(albumId: String? = nil, personId: String? = nil, tagId: String? = nil,
                         city: String? = nil, isFavorite: Bool = false, folderPath: String? = nil) -> [String: Any] {
        // Structured search includes trash by default, independently of visibility.
        var filter: [String: Any] = [
            "visibility": ["eq": "timeline"],
            "trashedAt": ["eq": NSNull()]
        ]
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
        // Top-level conditions apply to every ID, including stale map markers.
        var filter = timeline()
        filter["or"] = ids.map { ["id": ["eq": $0]] }
        return filter
    }
}
