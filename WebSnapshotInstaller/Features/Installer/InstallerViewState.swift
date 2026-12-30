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

    func loadRelease() async {
        
        guard step == .confirmation, releaseStatus == nil else {
            return
        }

        do {
            let release = try await service.latestRelease()

            if !Task.isCancelled {
                releaseStatus = .success(release)
            }
        } catch {
            if !Task.isCancelled, let failure = AppError.presentable(error) {
                releaseStatus = .failure(failure)
            }
        }
    }

    func retryRelease() {
        releaseStatus = nil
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
            installationError = AppError.presentable(error)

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
