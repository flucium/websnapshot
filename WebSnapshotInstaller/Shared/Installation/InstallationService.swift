import Foundation

class InstallationService {

    private let applicationInstaller: ApplicationInstaller

    private let githubReleaseClient: GitHubReleaseClient

    init(applicationInstaller: ApplicationInstaller? = nil, githubReleaseClient: GitHubReleaseClient? = nil) {
        
        self.applicationInstaller = applicationInstaller ?? ApplicationInstaller()

        self.githubReleaseClient = githubReleaseClient ?? GitHubReleaseClient()
    }

    // is WebSnapshot INSTALLED
    func isWebSnapshotInstalled() throws -> Bool {
        
        try applicationInstaller.installedApplication() != nil
        
    }
    
    // is update
    //  available
    // default:
    //  stable
    func isUpdateAvailable(type: GitHubReleaseClient.ReleaseType = .stable) async throws -> Bool {
    
        guard let application = try applicationInstaller.installedApplication() else {
            return false
        }

        guard application.version.range(of: #"\A[0-9]+(?:\.[0-9]+){0,2}\z"#, options: .regularExpression) != nil else {
            
            throw AppError(kind: .invalidPackage, userMessage: "The installed WebSnapshot version is invalid.", diagnosticMessage: application.version)
            
        }

        let versionComponents = application.version.components(separatedBy: ".")

        let installedVersion = (versionComponents + Array(repeating: "0", count: 3 - versionComponents.count)).joined(separator: ".")

        let release = try await githubReleaseClient.latestRelease(type: type)

        return installedVersion.compare(release.version, options: .numeric) == .orderedAscending
    }
}
