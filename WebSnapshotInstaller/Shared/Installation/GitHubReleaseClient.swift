import Foundation

final class GitHubReleaseClient {
    
    // Release type
    enum ReleaseType{
        // Stable
        case stable
        
        // Pre-release
        case prerelease
    }
    
 
    
    // Release response
    private nonisolated struct ReleaseResponse: Decodable {
        let tagName: String

        let assets: [Asset]

        let isPrerelease: Bool?

        let isDraft: Bool?

        let publishedAt: Date?

        private enum CodingKeys: String, CodingKey {
            
            case tagName = "tag_name"

            case assets

            case isPrerelease = "prerelease"

            case isDraft = "draft"

            case publishedAt = "published_at"
            
        }
    }
    
    // Release
    nonisolated struct Release: Sendable {
        let tagName: String

        let version: String

        let asset: Asset
    }

    nonisolated struct Asset: Decodable, Sendable {
        let name: String

        let downloadURL: URL

        private enum CodingKeys: String, CodingKey {
            case name

            case downloadURL = "browser_download_url"
        }
    }

    // Session
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }
    
    // Release
    //  default: stable
    func latestRelease(type: ReleaseType = .stable) async throws -> Release {
        
        // GitHub Repository
        //  api.github.com
        //      api.github.com/repos/flucium
        //          api.github.com/repos/flucium/websnapshot
        //            api.github.com/repos/flucium/websnapshot/releases
        guard let url = URL(string: "https://api.github.com/repos/flucium/websnapshot/releases") else {
            throw AppError(kind: .system, userMessage: "The GitHub release URL is invalid.")
        }

        
        let release: ReleaseResponse

        // Release type
        switch type {
            
        // Stable
        case .stable:
            let latestURL = url.appendingPathComponent("latest", isDirectory: false)

            let (data, _) = try await fetchReleaseData(from: latestURL)

            release = try decodeReleaseInformation(ReleaseResponse.self, from: data)

        // Pre-release
        case .prerelease:
            let firstPageURL = url.appending(queryItems: [URLQueryItem(name: "per_page", value: "100")])

            release = try await latestPrerelease(startingAt: firstPageURL)
        }
        
        // release
        guard release.tagName.range(of: #"\Av[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil else {
        
            throw AppError(kind: .releaseUnavailable, userMessage: "The WebSnapshot release tag is invalid.", diagnosticMessage: "Expected vX.Y.Z, found \(release.tagName).")
            
        }

        // version
        let version = String(release.tagName.dropFirst())

        // asset name
        let assetName = "websnapshot-\(version)-aarch64-macos.tar.gz"

        // asset
        guard let asset = release.assets.first(where: { $0.name == assetName }) else {
            
            throw AppError(kind: .releaseUnavailable, userMessage: "The WebSnapshot release package is unavailable.", diagnosticMessage: "Missing asset: \(assetName).")
            
        }
        
        // https
        // github.com
        guard asset.downloadURL.scheme == "https", asset.downloadURL.host == "github.com" else {
            
            throw AppError(kind: .releaseUnavailable, userMessage: "The WebSnapshot release package URL is invalid.", diagnosticMessage: asset.name)
            
        }

        return Release(tagName: release.tagName, version: version, asset: asset)
    }
    
    // Download
    func download(_ asset: Asset) async throws -> URL {
        
        // Scheme:
        //  HTTPS
        // Domain:
        //  github.com
        guard asset.downloadURL.scheme == "https", asset.downloadURL.host == "github.com" else {
        
            throw AppError(kind: .releaseUnavailable, userMessage: "The WebSnapshot release package URL is invalid.", diagnosticMessage: asset.name)
            
        }

        guard !asset.name.isEmpty, !asset.name.contains("/"), !asset.name.utf8.contains(0) else {
            throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot release package name is invalid.", diagnosticMessage: asset.name)
        }
        
        // Result
        let result: (URL, URLResponse)

        do {
            
            // Await session download
            result = try await session.download(from: asset.downloadURL)
            
        } catch {
            throw AppError(error)
        }

        let (downloadedFileURL, response) = result

        _ = try checkedHTTPResponse(response, invalidResponseMessage: "GitHub returned an invalid download response.", failureMessage: "The WebSnapshot release package could not be downloaded.")

        // FileManager
        let fileManager = FileManager.default
        
        // File name
        let fileName = "WebSnapshotInstaller-\(UUID().uuidString)-\(asset.name)"
        
        let destinationURL = fileManager.temporaryDirectory.appendingPathComponent(fileName, isDirectory: false)

        do {
            
            try fileManager.moveItem(at: downloadedFileURL, to: destinationURL)
            
        } catch {
            throw AppError(error)
        }

        return destinationURL
    }

    // Latest Pre-release
    private func latestPrerelease(startingAt firstPageURL: URL) async throws -> ReleaseResponse {
        
        var pageURL: URL? = firstPageURL

        var visitedPageURLs = Set<URL>()

        var latest: (release: ReleaseResponse, publishedAt: Date)?

        while let currentURL = pageURL {
        
            guard visitedPageURLs.insert(currentURL).inserted else {
                throw AppError(kind: .releaseUnavailable, userMessage: "GitHub returned a repeated release page.")
            }

            let (data, response) = try await fetchReleaseData(from: currentURL)

            let releases = try decodeReleaseInformation([ReleaseResponse].self, from: data)

            for release in releases {
                
                guard release.isPrerelease == true, release.isDraft == false, let publishedAt = release.publishedAt else {
                    continue
                }

                if let latest, publishedAt <= latest.publishedAt {
                    continue
                }

                latest = (release, publishedAt)
                
            }

            pageURL = try nextPageURL(from: response)
        }

        guard let latest else {
            throw AppError(kind: .releaseUnavailable, userMessage: "No published WebSnapshot prerelease was found.")
        }

        return latest.release
    }
    
    // Fetch release
    private func fetchReleaseData(from url: URL) async throws -> (Data, HTTPURLResponse) {
        
        // URL
        //  Request
        var request = URLRequest(url: url)

        // Method
        //  GET
        request.httpMethod = "GET"
        
        // Header
        //  Accept
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        // Header
        //  User-Agent
        //      :WebSnapshotInstaller
        request.setValue("WebSnapshotInstaller", forHTTPHeaderField: "User-Agent")
        
        // Result
        let result: (Data, URLResponse)
        
        
        do {
            result = try await session.data(for: request)
        } catch {
            throw AppError(error)
        }

        
        let (data, response) = result

        let httpResponse = try checkedHTTPResponse(response, invalidResponseMessage: "GitHub returned an invalid release response.", failureMessage: "The latest WebSnapshot release could not be retrieved.")

        return (data, httpResponse)
    }

    private func checkedHTTPResponse(_ response: URLResponse, invalidResponseMessage: String, failureMessage: String) throws -> HTTPURLResponse {
        // HTTP Response
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AppError(kind: .releaseUnavailable, userMessage: invalidResponseMessage)
        }

        // HTTP Status Code
        let statusCode = httpResponse.statusCode
        
        // HTTP Status Code
        //  Success(200) or error
        guard statusCode == 200 else {
            
            let isRateLimited = statusCode == 429 || (statusCode == 403 && httpResponse.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0")
            
            
            throw AppError(kind: .releaseUnavailable, userMessage: failureMessage, diagnosticMessage: "GitHub returned HTTP \(statusCode).", isRetryable: isRateLimited || (500...599).contains(statusCode))
            
        }

        return httpResponse
    }
    
    // Decode release information
    private func decodeReleaseInformation<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        
        // json decorder
        //  iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        do {
            
            return try decoder.decode(type, from: data)
            
        } catch {
            
            throw AppError(kind: .releaseUnavailable, userMessage: "The GitHub release information could not be read.", underlyingError: error)
            
        }
    }
    
    private func nextPageURL(from response: HTTPURLResponse) throws -> URL? {
        
        guard let linkHeader = response.value(forHTTPHeaderField: "Link") else {
            return nil
        }

        for link in linkHeader.split(separator: ",") {
            
            let parts = link.split(separator: ";")

            guard let address = parts.first, parts.dropFirst().contains(where: {
                $0.trimmingCharacters(in: .whitespacesAndNewlines) == #"rel="next""# }) else {
                
                continue
            }

            let reference = address.trimmingCharacters(in: .whitespacesAndNewlines)
            
            // https
            // api.github.com
            guard reference.hasPrefix("<"), reference.hasSuffix(">"), let url = URL(string: String(reference.dropFirst().dropLast())), url.scheme == "https", url.host == "api.github.com" else {
                
                throw AppError(kind: .releaseUnavailable, userMessage: "The GitHub release page URL is invalid.")
            }

            return url
        }

        return nil
    }
}
