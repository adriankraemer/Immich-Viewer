import Foundation
import UIKit

/// Service responsible for people/face recognition and thumbnails
class PeopleService: ObservableObject {
    private let networkService: NetworkService

    init(networkService: NetworkService) {
        self.networkService = networkService
    }

    private struct PeopleResponse: Decodable {
        let people: [Person]
        let hasNextPage: Bool?
    }

    func getAllPeople(withHidden: Bool = false) async throws -> [Person] {
        let size = 100
        var page = 1
        var people: [Person] = []
        var seen = Set<String>()

        while true {
            try Task.checkCancellation()
            let response = try await networkService.makeRequest(
                endpoint: "/api/people?page=\(page)&size=\(size)&withHidden=\(withHidden)",
                responseType: PeopleResponse.self
            )
            let previousCount = seen.count
            for person in response.people where seen.insert(person.id).inserted {
                if withHidden || !person.isHidden { people.append(person) }
            }

            // The v4 schema makes hasNextPage optional. Only infer it when omitted.
            guard response.hasNextPage ?? (response.people.count == size) else { return people }
            guard seen.count > previousCount else { throw ImmichError.invalidResponse }
            page += 1
        }
    }

    func loadPersonThumbnail(personId: String) async throws -> UIImage? {
        let endpoint = "/api/people/\(personId)/thumbnail"
        let data = try await networkService.makeDataRequest(endpoint: endpoint)
        return UIImage(data: data)
    }
} 
