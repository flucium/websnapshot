import Foundation

final class InstallerViewService {

    enum Document: String, CaseIterable, Identifiable {
        case termsOfUse = "TERMSOFUSE"

        case license = "LICENSE"

        case thirdPartyLicenses = "LICENSE_THIRDPARTY"

        var id: String {
            rawValue
        }

        var title: String {
            
            switch self {
            
            case .termsOfUse: "Terms of Use"
            
            case .license: "License"
            
            case .thirdPartyLicenses: "Third-Party Licenses"
                
            }
        
        }
    }

    private let bundle: Bundle

    private let installationService: InstallationService

    private let previewRelease: ((GitHubReleaseClient.ReleaseType) -> GitHubReleaseClient.Release)?

    var isPreview: Bool {
        previewRelease != nil
    }

    init(bundle: Bundle = .main, installationService: InstallationService? = nil, previewRelease: ((GitHubReleaseClient.ReleaseType) -> GitHubReleaseClient.Release)? = nil) {
        
        self.bundle = bundle

        self.installationService = installationService ?? InstallationService()

        self.previewRelease = previewRelease
        
    }

    func readDocument(_ document: Document) throws -> String {
        
        guard let url = bundle.url(forResource: document.rawValue, withExtension: nil) else {

            throw AppError(kind: .notFound, userMessage: "The selected document is unavailable.", diagnosticMessage: document.rawValue)
            
        }

        return try String(contentsOf: url, encoding: .utf8)
    }

    func latestRelease(type: GitHubReleaseClient.ReleaseType) async throws -> GitHubReleaseClient.Release {
        
        if let previewRelease {
            return previewRelease(type)
        }

        return try await installationService.latestRelease(type: type)
    }

    func install(_ release: GitHubReleaseClient.Release, at location: ApplicationInstaller.InstallLocation, progress: (InstallationService.Progress) -> Void) async throws -> ApplicationInstaller.Placement {
        
        guard !isPreview else {
            throw AppError(kind: .system, userMessage: "Installation is unavailable in the preview.")
        }

        return try await installationService.apply(release, to: .install(location), progress: progress)
    }
}

