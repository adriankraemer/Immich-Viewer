import Foundation

/// Keep the extension's wire format and display policy testable without TVServices.
enum TopShelfSearch {
    case recent, random

    func body(size: Int) -> [String: Any] {
        var body: [String: Any] = [
            "size": size,
            "filter": AssetFilter.timeline(),
            "withExif": true
        ]
        if self == .recent {
            body["withPeople"] = false
            body["orderBy"] = ["field": "fileCreatedAt", "direction": "desc"]
        }
        return body
    }

    func photos(from data: Data) throws -> [SimpleAsset] {
        let decoder = JSONDecoder()
        let assets: [SimpleAsset]
        switch self {
        case .recent:
            assets = try decoder.decode(SimpleSearchResponse.self, from: data).assets.items
        case .random:
            assets = try decoder.decode([SimpleAsset].self, from: data)
        }
        return Array(assets.lazy.filter { $0.isTimelineImage && $0.isLandscape }.prefix(10))
    }
}

struct SimpleAsset: Decodable, Identifiable {
    let id: String
    let type: String
    let visibility: String
    let isTrashed: Bool
    let originalFileName: String
    let exifInfo: SimpleExifInfo?

    var isTimelineImage: Bool { type == "IMAGE" && visibility == "timeline" && !isTrashed }

    var isLandscape: Bool {
        guard let width = exifInfo?.exifImageWidth, let height = exifInfo?.exifImageHeight else {
            return true
        }
        return width >= height
    }
}

struct SimpleExifInfo: Decodable {
    let exifImageWidth: Int?
    let exifImageHeight: Int?
}

private struct SimpleSearchResponse: Decodable {
    struct Section: Decodable {
        let items: [SimpleAsset]
    }
    let assets: Section
}
