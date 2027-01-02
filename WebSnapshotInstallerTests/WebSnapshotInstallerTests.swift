import Foundation
import Testing
@testable import WebSnapshotInstaller

@MainActor
struct WebSnapshotInstallerTests {

    private let homeURL = URL(fileURLWithPath: "/Users/WebSnapshotInstallerTests", isDirectory: true)

    private let systemApplicationPath = "/Applications/WebSnapshot.app"

    private let userApplicationPath = "/Users/WebSnapshotInstallerTests/Applications/WebSnapshot.app"

    @Test func prefersSystemInstallationAndReturnsBundleInformation() throws {
        let installer = makeInstaller(systemInfo: try applicationInfo(version: "2.2.1"), userInfo: try applicationInfo(version: "2.3.0"))

        let installedApplication = try installer.installedApplication()

        let application = try #require(installedApplication)

        #expect(application.url.path == systemApplicationPath)
        #expect(application.bundleIdentifier == "flucium.WebSnapshot")
        #expect(application.version == "2.2.1")
    }

    @Test func usesUserInstallationWhenSystemInstallationIsMissing() throws {
        let installer = makeInstaller(userInfo: try applicationInfo(version: "2.3.0"))

        let installedApplication = try installer.installedApplication()

        let application = try #require(installedApplication)

        #expect(application.url.path == userApplicationPath)
        #expect(application.version == "2.3.0")
    }

    @Test func returnsNilWhenNeitherInstallationExists() throws {
        let installer = makeInstaller()

        let application = try installer.installedApplication()

        #expect(application == nil)
    }

    @Test func rejectsAnUnexpectedBundleIdentifier() throws {
        let installer = makeInstaller(systemInfo: try applicationInfo(bundleIdentifier: "example.OtherApp"), userInfo: try applicationInfo())

        try expectError(.verificationFailed, from: installer)
    }

    @Test func rejectsAMissingBundleVersion() throws {
        let installer = makeInstaller(systemInfo: try applicationInfo(version: nil))

        try expectError(.invalidPackage, from: installer)
    }

    @Test func reportsInsufficientPermissions() throws {
        let installer = ApplicationInstaller(fileAttributes: { _ in
            throw CocoaError(.fileReadNoPermission)
        })

        try expectError(.permissionDenied, from: installer)
    }

    @Test func reportsInstalledWebSnapshot() throws {
        let installer = makeInstaller(systemInfo: try applicationInfo())

        let service = InstallationService(applicationInstaller: installer)

        let isInstalled = try service.isWebSnapshotInstalled()

        #expect(isInstalled)
    }

    @Test func reportsMissingWebSnapshot() throws {
        let installer = makeInstaller()

        let service = InstallationService(applicationInstaller: installer)

        let isInstalled = try service.isWebSnapshotInstalled()

        #expect(!isInstalled)
    }

    @Test func propagatesInstallationCheckError() {
        let expectedError = AppError(kind: .permissionDenied, userMessage: "Could not access the Applications folder.")

        let installer = ApplicationInstaller(fileAttributes: { _ in
            throw expectedError
        })

        let service = InstallationService(applicationInstaller: installer)

        #expect(throws: expectedError) {
            try service.isWebSnapshotInstalled()
        }
    }

    @Test func selectsHighestInstallableStableVersionByDefault() async throws {
        let session = makeReleaseSession()

        defer {
            session.invalidateAndCancel()
        }

        let client = GitHubReleaseClient(session: session)

        let release = try await client.latestRelease()

        #expect(release.tagName == "v2.2.1")
        #expect(release.version == "2.2.1")
        #expect(release.asset.name == "websnapshot-2.2.1-aarch64-macos.tar.gz")
    }

    @Test func selectsHighestInstallablePrereleaseVersionAcrossPages() async throws {
        let session = makeReleaseSession()

        defer {
            session.invalidateAndCancel()
        }

        let client = GitHubReleaseClient(session: session)

        let release = try await client.latestRelease(type: .prerelease)

        #expect(release.tagName == "v2.10.0")
        #expect(release.version == "2.10.0")
        #expect(release.asset.name == "websnapshot-2.10.0-aarch64-macos.tar.gz")
    }

    @Test func reportsMissingStablePackageWhenOnlyPrereleaseIsInstallable() async throws {
        let session = makeReleaseSession(using: PrereleaseOnlyURLProtocol.self)

        defer {
            session.invalidateAndCancel()
        }

        let client = GitHubReleaseClient(session: session)

        do {
            _ = try await client.latestRelease(type: .stable)

            Issue.record("Expected an unavailable stable release.")
        } catch let error as AppError {
            #expect(error.kind == .releaseUnavailable)
            #expect(error.userMessage.contains("stable release"))
        }
    }

    @Test func reportsUpdateWhenReleaseIsNewer() async throws {
        let updateAvailable = try await checkUpdate(installedVersion: "2.2.1", type: .prerelease)

        #expect(updateAvailable)
    }

    @Test func reportsNoUpdateWhenReleaseVersionMatches() async throws {
        let updateAvailable = try await checkUpdate(installedVersion: "2.2.1")

        #expect(!updateAvailable)
    }

    @Test func reportsNoUpdateWhenReleaseIsOlder() async throws {
        let updateAvailable = try await checkUpdate(installedVersion: "2.10.0")

        #expect(!updateAvailable)
    }

    @Test func reportsNoUpdateWhenWebSnapshotIsMissing() async throws {
        let updateAvailable = try await checkUpdate(installedVersion: nil)

        #expect(!updateAvailable)
    }

    @Test func savesDownloadedReleaseAssetAndReturnsFileURL() async throws {
        let session = makeReleaseSession()

        defer {
            session.invalidateAndCancel()
        }

        let client = GitHubReleaseClient(session: session)

        let asset = try makeDownloadAsset(version: "2.2.1")

        let fileURL = try await client.download(asset)

        let temporaryDirectory = FileManager.default.temporaryDirectory.standardizedFileURL

        print("Download test temporary directory: \(temporaryDirectory.path)")
        print("Download test file: \(fileURL.path)")

        try #require(fileURL.isFileURL)
        try #require(fileURL.deletingLastPathComponent().standardizedFileURL.path == temporaryDirectory.path)

        let prefix = "WebSnapshotInstaller-"

        let suffix = "-\(asset.name)"

        let fileName = fileURL.lastPathComponent

        try #require(fileName.hasPrefix(prefix) && fileName.hasSuffix(suffix))

        let identifier = String(fileName.dropFirst(prefix.count).dropLast(suffix.count))

        #expect(UUID(uuidString: identifier) != nil)

        let data = try Data(contentsOf: fileURL)

        #expect(data == GitHubReleaseURLProtocol.archiveData)
    }

    @Test func reportsHTTPErrorWhenReleaseAssetDownloadFails() async throws {
        let session = makeReleaseSession()

        defer {
            session.invalidateAndCancel()
        }

        let client = GitHubReleaseClient(session: session)

        let asset = try makeDownloadAsset(version: "2.2.0")

        do {
            _ = try await client.download(asset)

            Issue.record("Expected the release asset download to fail with HTTP 404.")
        } catch let error as AppError {
            #expect(error.kind == .releaseUnavailable)
            #expect(error.diagnosticMessage == "GitHub returned HTTP 404.")
        }
    }

    @Test func selectsInstallerScreenWhenHomeCheckFindsNoInstallation() {
        let installer = makeInstaller()

        let phase = homePhase(afterChecking: installer)

        guard case .ready(.installer) = phase else {
            Issue.record("Expected the installer screen when WebSnapshot is missing.")
            return
        }
    }

    @Test func selectsUpdaterScreenWhenHomeCheckFindsInstallation() throws {
        let installer = makeInstaller(systemInfo: try applicationInfo())

        let phase = homePhase(afterChecking: installer)

        guard case .ready(.updater) = phase else {
            Issue.record("Expected the updater screen when WebSnapshot is installed.")
            return
        }
    }

    @Test func showsErrorWhenHomeInstallationCheckFails() {
        let expectedError = AppError(kind: .permissionDenied, userMessage: "Could not access the Applications folder.")

        let installer = ApplicationInstaller(fileAttributes: { _ in
            throw expectedError
        })

        let phase = homePhase(afterChecking: installer)

        guard case .failed(let error) = phase else {
            Issue.record("Expected the home screen to show the installation check error.")
            return
        }

        #expect(error == expectedError)
    }

    @Test func returnsExtractedApplicationURLFromReleaseArchive() async throws {
        let data = try #require(Data(base64Encoded: "H4sIAAAAAAAAEytPTSrOSywozsgv0TXSM9Iz1E1MLErOMDPRzU1Mzi/WZ6ACMDAwMDA3NQXTBgYG6DQm29DYyMyMQcGUGpYTAqXFJYlFDAYG9LBrEIJyAvEfnpoUDJXXSywoICs9kB7/ZsYGRqPxPwpGwSgYBbQEAF4rKmwACAAA"))

        let archiveURL = try writeExtractionArchive(data, named: "valid")

        let applicationURL = try await ApplicationInstaller().extractApplication(from: archiveURL)

        try #require(applicationURL.isFileURL)
        try #require(applicationURL.lastPathComponent == "WebSnapshot.app")

        let packageURL = applicationURL.deletingLastPathComponent()

        let extractionDirectory = packageURL.deletingLastPathComponent()

        #expect(packageURL.lastPathComponent == "websnapshot-2.2.1-aarch64-macos")
        try #require(extractionDirectory.lastPathComponent.hasPrefix("WebSnapshotInstaller-Extraction-"))
        try #require(extractionDirectory.deletingLastPathComponent().standardizedFileURL.path == FileManager.default.temporaryDirectory.standardizedFileURL.path)

        let values = try applicationURL.resourceValues(forKeys: [.isDirectoryKey])

        #expect(values.isDirectory == true)

        print("Extraction test output directory: \(extractionDirectory.path)")
        print("Extraction test application: \(applicationURL.path)")
    }

    @Test func reportsErrorForCorruptReleaseArchive() async throws {
        let archiveURL = try writeExtractionArchive(Data([0x1f, 0x8b, 0x08]), named: "corrupt")

        do {
            _ = try await ApplicationInstaller().extractApplication(from: archiveURL)

            Issue.record("Expected the corrupt release archive to fail extraction.")
        } catch let error as AppError {
            #expect(error.kind == .io)
            #expect(error.diagnosticMessage.hasPrefix("tar exited with status "))

            print("Extraction test error: \(error.diagnosticMessage)")
        }
    }

    @Test func reportsErrorWhenReleaseArchiveDoesNotContainWebSnapshot() async throws {
        let data = try #require(Data(base64Encoded: "H4sIAAAAAAAAEytPTSrOSywozsgv0TXSM9Iz1E1MLErOMDPRzU1Mzi/WZ6ACMDAwMDA3NQXTBgYG6DQm29DYyMyMQcGUGpYTAqXFJYlFDAYG9LBrEIJyAvHv4+ns6hfsSpEdoEg1MzHBHf+Gpmjxb2JkZs6gQJc4GeHxH5JaXKKQlllRUlqUyjXQjhkFo2AUjIJRQDcAABqLEqoACgAA"))

        let archiveURL = try writeExtractionArchive(data, named: "missing-app")

        do {
            _ = try await ApplicationInstaller().extractApplication(from: archiveURL)

            Issue.record("Expected the release archive without WebSnapshot.app to be rejected.")
        } catch let error as AppError {
            #expect(error.kind == .invalidPackage)
            try #require(error.diagnosticMessage.hasSuffix("/websnapshot-2.2.1-aarch64-macos/WebSnapshot.app"))

            let expectedApplicationURL = URL(fileURLWithPath: error.diagnosticMessage, isDirectory: true)

            let extractionDirectory = expectedApplicationURL.deletingLastPathComponent().deletingLastPathComponent()

            print("Extraction test output directory: \(extractionDirectory.path)")
        }
    }

    @Test func rejectsApplicationWhenVersionDoesNotMatchRelease() throws {
        
        let directoryURL = try makePlacementDirectory()

        let packageURL = try writeApplication(version: "2.2.1", in: directoryURL)

        do {
            _ = try ApplicationInstaller().verifiedApplication(at: packageURL, version: "2.3.0")

            Issue.record("Expected a package with the wrong version to be rejected.")
        } catch let error as AppError {
            #expect(error.kind == .verificationFailed)
        }
    }

    @Test func acceptsApplicationWithOwnerExecutePermission() throws {
        let directory = try makePlacementDirectory()

        let url = try writeApplication(version: "2.3.0", in: directory, permissions: 0o755)

        let installer = ApplicationInstaller()

        let application = try installer.verifiedApplication(at: url, version: "2.3.0")

        #expect(application.url == url)
    }

    @Test func rejectsMissingAndNonExecutableApplicationFiles() throws {
        let directory = try makePlacementDirectory()

        let installer = ApplicationInstaller()

        for permissions in [nil, 0o644, 0o655] as [Int?] {
            let package = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)

            let url = try writeApplication(version: "2.3.0", in: package, permissions: permissions)

            #expect(throws: AppError.self) {
                try installer.verifiedApplication(at: url, version: "2.3.0")
            }
        }
    }

    @Test func rejectsInvalidExecutableAttributes() throws {
        let directory = try makePlacementDirectory()

        let url = try writeApplication(version: "2.3.0", in: directory)

        let executable = url.appendingPathComponent("Contents/MacOS/WebSnapshot", isDirectory: false)

        let invalidAttributes: [(FileAttributeKey, Any?)] = [
            (.size, NSNumber(value: 0)),
            (.type, FileAttributeType.typeSymbolicLink),
            (.posixPermissions, nil),
            (.posixPermissions, NSNumber(value: 0o644))
        ]

        for (key, value) in invalidAttributes {
            let installer = ApplicationInstaller(fileAttributes: { path in
                var attributes = try FileManager.default.attributesOfItem(atPath: path)

                if path == executable.path {
                    attributes[key] = value
                }

                return attributes
            })

            #expect(throws: AppError.self) {
                try installer.verifiedApplication(at: url, version: "2.3.0")
            }
        }
    }

    @Test func installsVerifiedApplicationAndPreservesExistingDestinationOnRetry() async throws {
        
        let directoryURL = try makePlacementDirectory()

        let packageDirectoryURL = directoryURL.appendingPathComponent("Package", isDirectory: true)

        let applicationsURL = directoryURL.appendingPathComponent("Applications", isDirectory: true)

        try FileManager.default.createDirectory(at: applicationsURL, withIntermediateDirectories: false)

        let installer = ApplicationInstaller()

        let firstPackageURL = try writeApplication(version: "2.2.1", in: packageDirectoryURL)

        let firstPackage = try installer.verifiedApplication(at: firstPackageURL, version: "2.2.1")

        let placement = try await installer.placeApplication(firstPackage, in: applicationsURL, replacing: nil)

        let applicationURL = applicationsURL.appendingPathComponent("WebSnapshot.app", isDirectory: true)

        #expect(placement.application.url.path == applicationURL.path)
        #expect(placement.backupURL == nil)

        let laterPackageURL = try writeApplication(version: "2.3.0", in: packageDirectoryURL)

        let laterPackage = try installer.verifiedApplication(at: laterPackageURL, version: "2.3.0")

        do {
            _ = try await installer.placeApplication(laterPackage, in: applicationsURL, replacing: nil)

            Issue.record("Expected an install at an occupied location to fail.")
        } catch let error as AppError {
            #expect(error.kind == .io)
        }

        #expect(try installer.installedApplication(at: applicationURL)?.version == "2.2.1")
    }

    @Test func updatesVerifiedApplicationAndRetainsPreviousVersion() async throws {
        
        let directoryURL = try makePlacementDirectory()

        let applicationsURL = directoryURL.appendingPathComponent("Applications", isDirectory: true)

        let packageDirectoryURL = directoryURL.appendingPathComponent("Package", isDirectory: true)

        let originalURL = try writeApplication(version: "2.2.1", in: applicationsURL)

        let packageURL = try writeApplication(version: "2.3.0", in: packageDirectoryURL)

        let installer = ApplicationInstaller(isApplicationRunning: { _ in false })

        let installed = try installer.installedApplication(at: originalURL)

        let original = try #require(installed)

        let package = try installer.verifiedApplication(at: packageURL, version: "2.3.0")

        let placement = try await installer.placeApplication(package, in: applicationsURL, replacing: original)

        let backupURL = try #require(placement.backupURL)

        #expect(placement.application.url.path == originalURL.path)
        #expect(backupURL.deletingLastPathComponent().path == applicationsURL.path)
        #expect(try installer.installedApplication(at: originalURL)?.version == "2.3.0")
        #expect(try installer.installedApplication(at: backupURL)?.version == "2.2.1")
    }

    @Test func leavesRunningApplicationInPlace() async throws {
        
        let directoryURL = try makePlacementDirectory()

        let applicationsURL = directoryURL.appendingPathComponent("Applications", isDirectory: true)

        let packageDirectoryURL = directoryURL.appendingPathComponent("Package", isDirectory: true)

        let originalURL = try writeApplication(version: "2.2.1", in: applicationsURL)

        let packageURL = try writeApplication(version: "2.3.0", in: packageDirectoryURL)

        let installer = ApplicationInstaller(isApplicationRunning: { _ in true })

        let installed = try installer.installedApplication(at: originalURL)

        let original = try #require(installed)

        let package = try installer.verifiedApplication(at: packageURL, version: "2.3.0")

        do {
            _ = try await installer.placeApplication(package, in: applicationsURL, replacing: original)

            Issue.record("Expected the running application to block the update.")
        } catch let error as AppError {
            #expect(error.isRetryable)
        }

        #expect(try installer.installedApplication(at: originalURL)?.version == "2.2.1")
        #expect(try installer.installedApplication(at: packageURL)?.version == "2.3.0")
    }

    private func makePlacementDirectory() throws -> URL {
        
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WebSnapshotInstaller-PlacementTest-\(UUID().uuidString)", isDirectory: true)

        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: false)

        print("Placement test directory: \(directoryURL.path)")

        return directoryURL
    }

    private func writeApplication(version: String, in directoryURL: URL, permissions: Int? = 0o755) throws -> URL {
        
        let applicationURL = directoryURL.appendingPathComponent("WebSnapshot.app", isDirectory: true)

        let contentsURL = applicationURL.appendingPathComponent("Contents", isDirectory: true)

        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)

        let infoURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)

        try applicationInfo(version: version).write(to: infoURL, options: .withoutOverwriting)

        if let permissions {
            let directory = contentsURL.appendingPathComponent("MacOS", isDirectory: true)

            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let executable = directory.appendingPathComponent("WebSnapshot")

            try #require(FileManager.default.createFile(atPath: executable.path, contents: Data("fixture".utf8), attributes: [.posixPermissions: permissions]))
        }

        return applicationURL
    }

    private func writeExtractionArchive(_ data: Data, named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory

        let fileName = "WebSnapshotInstaller-ExtractionTest-\(UUID().uuidString)-\(name).tar.gz"

        let archiveURL = directory.appendingPathComponent(fileName, isDirectory: false)

        try data.write(to: archiveURL, options: .withoutOverwriting)

        print("Extraction test temporary directory: \(directory.path)")
        print("Extraction test archive: \(archiveURL.path)")

        return archiveURL
    }

    private func homePhase(afterChecking installer: ApplicationInstaller) -> HomeViewState.Phase {
        let session = makeReleaseSession()

        defer {
            session.invalidateAndCancel()
        }

        let installationService = InstallationService(applicationInstaller: installer, githubReleaseClient: GitHubReleaseClient(session: session))

        let service = HomeViewService(installationService: installationService)

        let viewState = HomeViewState(service: service)

        viewState.checkInstallationIfNeeded()

        return viewState.phase
    }

    private func makeDownloadAsset(version: String) throws -> GitHubReleaseClient.Asset {
        let name = "websnapshot-\(version)-aarch64-macos.tar.gz"

        let url = try #require(URL(string: "https://github.com/flucium/websnapshot/releases/download/v\(version)/\(name)"))

        return GitHubReleaseClient.Asset(name: name, downloadURL: url)
    }

    private func checkUpdate(installedVersion: String?, type: GitHubReleaseClient.ReleaseType = .stable) async throws -> Bool {
        let session = makeReleaseSession()

        defer {
            session.invalidateAndCancel()
        }

        let info = try installedVersion.map { try applicationInfo(version: $0) }

        let installer = makeInstaller(systemInfo: info)

        let releaseClient = GitHubReleaseClient(session: session)

        let service = InstallationService(applicationInstaller: installer, githubReleaseClient: releaseClient)

        return try await service.isUpdateAvailable(type: type)
    }

    private func makeReleaseSession(using protocolClass: URLProtocol.Type = GitHubReleaseURLProtocol.self) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral

        configuration.protocolClasses = [protocolClass]

        return URLSession(configuration: configuration)
    }

    private func makeInstaller(systemInfo: Data? = nil, userInfo: Data? = nil) -> ApplicationInstaller {
        let infoByApplicationPath = [
            systemApplicationPath: systemInfo,
            userApplicationPath: userInfo
        ].compactMapValues { $0 }

        return ApplicationInstaller(
            homeDirectory: { [homeURL] in homeURL },
            fileAttributes: { path in
                guard infoByApplicationPath[path] != nil else {
                    throw CocoaError(.fileReadNoSuchFile)
                }

                return [.type: FileAttributeType.typeDirectory]
            },
            readInfoPlist: { url in
                let contentsURL = url.deletingLastPathComponent()

                let applicationURL = contentsURL.deletingLastPathComponent()

                guard url.lastPathComponent == "Info.plist", contentsURL.lastPathComponent == "Contents", let info = infoByApplicationPath[applicationURL.path] else {
                    throw CocoaError(.fileReadNoSuchFile)
                }

                return info
            }
        )
    }

    private func applicationInfo(bundleIdentifier: String = "flucium.WebSnapshot", version: String? = "2.2.1") throws -> Data {
        var info = ["CFBundleIdentifier": bundleIdentifier, "CFBundleExecutable": "WebSnapshot"]

        info["CFBundleShortVersionString"] = version

        return try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    }

    private func expectError(_ kind: AppError.Kind, from installer: ApplicationInstaller) throws {
        do {
            _ = try installer.installedApplication()

            Issue.record("Expected an application installer error.")
        } catch let error as AppError {
            #expect(error.kind == kind)
        }
    }
}

private nonisolated class GitHubReleaseURLProtocol: URLProtocol, @unchecked Sendable {

    static let archiveData = Data([0x1f, 0x8b, 0x00, 0xff])

    private static let secondPageURL = "https://api.github.com/repositories/123/releases?per_page=100&page=2"

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, (request.httpMethod ?? "GET") == "GET" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        do {
            let fixture = try Self.responseFixture(for: url)

            var headers = fixture.headers

            headers["Content-Length"] = String(fixture.data.count)

            guard let response = HTTPURLResponse(url: url, statusCode: fixture.statusCode, httpVersion: "HTTP/1.1", headerFields: headers) else {
                throw URLError(.badServerResponse)
            }

            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: fixture.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private class func responseFixture(for url: URL) throws -> (statusCode: Int, headers: [String: String], data: Data) {
        if let release = fixture(for: url) {
            var headers = ["Content-Type": "application/json"]

            headers["Link"] = release.link

            return (200, headers, try JSONSerialization.data(withJSONObject: release.body))
        }

        switch url.absoluteString {
        case "https://github.com/flucium/websnapshot/releases/download/v2.2.1/websnapshot-2.2.1-aarch64-macos.tar.gz":
            return (200, ["Content-Type": "application/octet-stream"], archiveData)

        case "https://github.com/flucium/websnapshot/releases/download/v2.2.0/websnapshot-2.2.0-aarch64-macos.tar.gz":
            return (404, ["Content-Type": "text/plain"], Data("Not Found".utf8))

        default:
            throw URLError(.unsupportedURL)
        }
    }

    class func fixture(for url: URL) -> (body: Any, link: String?)? {
        guard url.scheme == "https", url.host == "api.github.com" else {
            return nil
        }

        switch url.path {
        case "/repos/flucium/websnapshot/releases":
            let releases = [
                release(tagName: "v3.1.0", publishedAt: "2026-06-01T12:00:00Z", prerelease: false, hasPackage: false),
                release(tagName: "v3.0.0", publishedAt: "2026-05-31T12:00:00Z", prerelease: true, hasPackage: false),
                release(tagName: "v2.9.0", publishedAt: "2026-05-25T12:00:00Z", prerelease: true),
                release(tagName: "v2.2.0", publishedAt: "2026-05-24T12:00:00Z", prerelease: false)
            ]

            return (releases, "<\(secondPageURL)>; rel=\"next\"")

        case "/repositories/123/releases":
            guard url.absoluteString == secondPageURL else {
                return nil
            }

            let releases = [
                release(tagName: "v2.10.0", publishedAt: "2026-05-23T12:00:00Z", prerelease: true),
                release(tagName: "v2.2.1", publishedAt: "2026-05-18T12:00:00Z", prerelease: false),
                release(tagName: "v4.0.0-beta", publishedAt: "2026-05-17T12:00:00Z", prerelease: true),
                release(tagName: "v3.2.0", publishedAt: "2026-06-02T12:00:00Z", prerelease: true, draft: true)
            ]

            return (releases, nil)

        default:
            return nil
        }
    }

    static func release(tagName: String, publishedAt: String, prerelease: Bool, draft: Bool = false, hasPackage: Bool = true) -> [String: Any] {
        let assetName = "websnapshot-\(tagName.dropFirst())-aarch64-macos.tar.gz"

        return [
            "tag_name": tagName,
            "published_at": publishedAt,
            "prerelease": prerelease,
            "draft": draft,
            "assets": hasPackage ? [
                [
                    "name": assetName,
                    "browser_download_url": "https://github.com/flucium/websnapshot/releases/download/\(tagName)/\(assetName)"
                ]
            ] : []
        ]
    }
}

private nonisolated final class PrereleaseOnlyURLProtocol: GitHubReleaseURLProtocol, @unchecked Sendable {

    override class func fixture(for url: URL) -> (body: Any, link: String?)? {
        let releases = [
            release(tagName: "v2.1.1", publishedAt: "2026-05-18T12:00:00Z", prerelease: false, hasPackage: false),
            release(tagName: "v2.2.0", publishedAt: "2026-05-20T12:00:00Z", prerelease: true)
        ]

        return (releases, nil)
    }
}
