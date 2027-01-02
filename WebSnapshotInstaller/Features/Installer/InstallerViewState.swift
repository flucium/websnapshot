import Foundation
import Combine

final class InstallerViewState: ObservableObject {

    enum Step: Int {
        case welcome

        case documents

        case destination

        case confirmation

        case installing

        case completed

        var title: String {
            switch self {
            case .welcome: "Install WebSnapshot"
                
            case .documents: "Review Documents"
            
            case .destination: "Choose an Installation Location"
            
            case .confirmation: "Confirm Installation"
            
            case .installing: "Installation in Progress"
            
            case .completed: "Installation Preview Complete"
            
            }
        }
    }

    typealias Destination = ApplicationInstaller.InstallLocation

    private let service: InstallerViewService

    @Published private(set) var documents: [InstallerViewService.Document: Result<String, AppError>] = [:]
    
    @Published private(set) var step: Step = .welcome
    
    @Published var destination: Destination = .systemApplications

    @Published var selectedDocument: InstallerViewService.Document = .termsOfUse

    // GitHub Release
    //  default: Stable
    @Published private(set) var releaseType: GitHubReleaseClient.ReleaseType = .stable

    @Published private(set) var releaseStatus: Result<GitHubReleaseClient.Release, AppError>?

    @Published private(set) var installationError: AppError?

    @Published private(set) var progress: InstallationService.Progress?

    @Published private(set) var placement: ApplicationInstaller.Placement?

    var title: String {
        step == .completed && !isPreview ? "Installation Complete" : step.title
    }

    var isPreview: Bool {
        service.isPreview
    }

    var canInstall: Bool {
        if case .success = releaseStatus {
            return true
        }

        return false
    }

    init(service: InstallerViewService? = nil) {
        self.service = service ?? InstallerViewService()
    }

    func advance() {
        
        guard step != .installing, let next = Step(rawValue: step.rawValue + 1) else {
            return
        }

        if next == .installing {
            
            guard canInstall else {
                return
            }

            installationError = nil
            
            progress = nil
        }

        step = next
    }

    func goBack() {
        
        guard step.rawValue <= Step.confirmation.rawValue, let previous = Step(rawValue: step.rawValue - 1) else {
            return
        }

        installationError = nil

        step = previous
    }

    func loadDocument(_ document: InstallerViewService.Document) {
        
        guard documents[document] == nil else {
            return
        }

        do {
            documents[document] = .success( try service.readDocument(document) )
            
        } catch {
            documents[document] = .failure(AppError(error))
        }
    }

    func selectReleaseType(_ type: GitHubReleaseClient.ReleaseType) {
        
        guard step == .destination, type != releaseType else {
            return
        }

        releaseType = type

        releaseStatus = nil
    }

    func loadRelease(type: GitHubReleaseClient.ReleaseType) async {
        
        guard !Task.isCancelled, step == .confirmation, type == releaseType, releaseStatus == nil else {
            return
        }

        let status: Result<GitHubReleaseClient.Release, AppError>

        do {
            status = .success(try await service.latestRelease(type: type))
        } catch {
            guard let failure = AppError.presentable(error) else {
                return
            }

            status = .failure(failure)
        }

        guard !Task.isCancelled, step == .confirmation, type == releaseType, releaseStatus == nil else {
            return
        }

        releaseStatus = status
    }

    func retryRelease() {
        releaseStatus = nil
    }

    func installationErrorDetails(for error: AppError) -> String {

        let stage: String = switch progress {
        case .none: "Applications folder access"

        case .downloading: "Package download"

        case .extracting: "Package extraction"

        case .verifying: "Application verification"

        case .placing: "Application placement"
        }

        guard let underlyingError = error.underlyingError else {
            return "\(stage) · \(error.kind.rawValue)"
        }

        let systemError = underlyingError as NSError

        let details = "\(stage) · \(systemError.domain) (\(systemError.code))"

        if let cause = systemError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return "\(details) · \(cause.domain) (\(cause.code))"
        }

        return details
    }

    func performInstallation() async {
        
        guard step == .installing, case .success(let release) = releaseStatus else {
            return
        }

        do {
            if isPreview {
                try await runPreview()
            } else {
                placement = try await service.install(release, at: destination) {
                    progress = $0
                }
            }

            step = .completed
        } catch {
            installationError = AppError(error)

            step = .confirmation
        }
    }

    private func runPreview() async throws {

// [Codex] DEBUG
#if DEBUG
        let testScenario = ProcessInfo.processInfo.environment["WEBSNAPSHOT_INSTALLER_UI_TEST_SCENARIO"]

        let duration: Duration = testScenario == "notInstalled" ? .seconds(6) : .seconds(1)
// Else
#else
        let duration: Duration = .seconds(1)
#endif

        try await Task.sleep(for: duration)
    }
}
