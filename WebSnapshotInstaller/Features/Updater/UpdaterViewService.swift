import Foundation

final class UpdaterViewService {

    typealias ReleaseLoader = @MainActor (GitHubReleaseClient.ReleaseType) async throws -> GitHubReleaseClient.Release

    struct ReleaseComparison {
        
        let type: GitHubReleaseClient.ReleaseType

        let release: GitHubReleaseClient.Release

        let result: ComparisonResult

        var isUpdateAvailable: Bool {
            result == .orderedAscending
        }
    }

    private let loadLatestRelease: ReleaseLoader

    private let installationService: InstallationService?

    var isPreview: Bool {
        installationService == nil
    }

    init(githubReleaseClient: GitHubReleaseClient? = nil) {
        
        let service = InstallationService(githubReleaseClient: githubReleaseClient)

        installationService = service

        loadLatestRelease = {
            type in
            
            try await service.latestRelease(type: type)
        }
    }

    init(loadLatestRelease: @escaping ReleaseLoader) {
        self.loadLatestRelease = loadLatestRelease

        installationService = nil
    }

    func update(_ application: ApplicationInstaller.InstalledApplication, to release: GitHubReleaseClient.Release, progress: (InstallationService.Progress) -> Void) async throws -> ApplicationInstaller.Placement {
        
        guard let installationService else {
            throw AppError(kind: .system, userMessage: "Updating is unavailable in the preview.")
        }

        return try await installationService.apply(release, to: .update(application), progress: progress)
    }

    func compare(installedVersion: String, type: GitHubReleaseClient.ReleaseType) async throws -> ReleaseComparison {
        
        let normalizedVersion = try InstallationService.normalizedInstalledVersion(installedVersion)

        let release = try await loadLatestRelease(type)

        let result = normalizedVersion.compare(release.version, options: .numeric)

        return ReleaseComparison(type: type, release: release, result: result)
        
    }
}

// [Codex] DEBUG
#if DEBUG
extension UpdaterViewService {

    static func preview() -> UpdaterViewService {
        
        UpdaterViewService(loadLatestRelease: {
            type in
            
            // version
            let version = type == .stable ? "2.2.1" : "2.3.0"

            // name
            let name = "websnapshot-\(version)-aarch64-macos.tar.gz"

            // url
            let url = URL(fileURLWithPath: "/UpdaterPreview/\(name)", isDirectory: false)
            
            return GitHubReleaseClient.Release( tagName: "v\(version)", version: version, asset: .init(name: name, downloadURL: url) )
        })
    }
}
#endif
