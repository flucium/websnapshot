import Foundation

class InstallationService {

    enum Destination {
        case install(ApplicationInstaller.InstallLocation)

        case update(ApplicationInstaller.InstalledApplication)
    }

    enum Progress: String {
        case downloading = "Downloading WebSnapshot…"

        case extracting = "Extracting WebSnapshot…"

        case verifying = "Checking the WebSnapshot package…"

        case placing = "Placing WebSnapshot in Applications…"
    }

    private let applicationInstaller: ApplicationInstaller

    private let githubReleaseClient: GitHubReleaseClient

    init(applicationInstaller: ApplicationInstaller? = nil, githubReleaseClient: GitHubReleaseClient? = nil) {
        
        self.applicationInstaller = applicationInstaller ?? ApplicationInstaller()

        self.githubReleaseClient = githubReleaseClient ?? GitHubReleaseClient()
    }

    func installedApplication() throws -> ApplicationInstaller.InstalledApplication? {
        try applicationInstaller.installedApplication()
    }

    // is WebSnapshot INSTALLED
    func isWebSnapshotInstalled() throws -> Bool {
        
        try installedApplication() != nil
        
    }
    
    // is update
    //  available
    // default:
    //  stable
    func isUpdateAvailable(type: GitHubReleaseClient.ReleaseType = .stable) async throws -> Bool {
    
        guard let application = try installedApplication() else {
            return false
        }

        let installedVersion = try Self.normalizedInstalledVersion(application.version)

        let release = try await latestRelease(type: type)

        return installedVersion.compare(release.version, options: .numeric) == .orderedAscending
    }

    func latestRelease(type: GitHubReleaseClient.ReleaseType = .stable) async throws -> GitHubReleaseClient.Release {
        try await githubReleaseClient.latestRelease(type: type)
    }

    func apply(_ release: GitHubReleaseClient.Release, to destination: Destination, progress: (Progress) -> Void) async throws -> ApplicationInstaller.Placement {
        
        let directoryURL: URL
        
        let previous: ApplicationInstaller.InstalledApplication?
        
        switch destination {
            
        case .install(let location):
            directoryURL = try applicationInstaller.installationDirectory(for: location)
            
            previous = nil
            
        case .update(let application):
            directoryURL = application.url.deletingLastPathComponent()
            
            previous = application
        }

        let selectedURL = try await applicationInstaller.requestAccess(to: directoryURL, canCreateDirectories: previous == nil)

        let hasScopedAccess = selectedURL.startAccessingSecurityScopedResource()
        
        defer {
            if hasScopedAccess {
                selectedURL.stopAccessingSecurityScopedResource()
            }
        }

        try applicationInstaller.checkPlacement(in: selectedURL, replacing: previous, withVersion: release.version)

        progress(.downloading)

        let archiveURL = try await githubReleaseClient.download(release.asset)

        progress(.extracting)

        let applicationURL = try await applicationInstaller.extractApplication(from: archiveURL)

        progress(.verifying)

        let package = try applicationInstaller.verifiedApplication(at: applicationURL, version: release.version)

        progress(.placing)

        return try await applicationInstaller.placeApplication(package, in: selectedURL, replacing: previous)
    }

    static func normalizedInstalledVersion(_ version: String) throws -> String {
        
        guard version.range(of: #"\A[0-9]+(?:\.[0-9]+){0,2}\z"#, options: .regularExpression) != nil else {
        
            throw AppError(kind: .invalidPackage, userMessage: "The installed WebSnapshot version is invalid.", diagnosticMessage: version)
            
        }

        let versionComponents = version.components(separatedBy: ".")

        return (versionComponents + Array(repeating: "0", count: 3 - versionComponents.count)).joined(separator: ".")
    }
}
