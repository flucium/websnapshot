import Foundation
import Combine

final class UpdaterViewState: ObservableObject {

    enum Step: Equatable {
        case overview

        case confirmation

        case updating

        case completed

        var title: String {
            switch self {
            
            case .overview: "Update WebSnapshot"
            
            case .confirmation: "Confirm Update"
            
            case .updating: "Update in Progress"
                
            case .completed: "Update Preview Complete"
                
            }
        }
    }

    enum ReleaseStatus {
        case loading

        case ready(UpdaterViewService.ReleaseComparison)

        case failed(AppError)
    }

    let application: ApplicationInstaller.InstalledApplication

    private let service: UpdaterViewService

    @Published private(set) var step: Step = .overview

    @Published private(set) var releaseType: GitHubReleaseClient.ReleaseType = .stable

    @Published private(set) var releaseStatus: ReleaseStatus = .loading

    @Published private(set) var updateError: AppError?

    @Published private(set) var progress: InstallationService.Progress?

    @Published private(set) var placement: ApplicationInstaller.Placement?

    var title: String {
        step == .completed && !isPreview ? "Update Complete" : step.title
    }

    var isPreview: Bool {
        service.isPreview
    }

    var comparison: UpdaterViewService.ReleaseComparison? {
        
        guard case .ready(let comparison) = releaseStatus else {
            return nil
        }

        return comparison
    }

    init(application: ApplicationInstaller.InstalledApplication, service: UpdaterViewService? = nil) {
        self.application = application
        
        self.service = service ?? UpdaterViewService()
    }

    func selectReleaseType(_ type: GitHubReleaseClient.ReleaseType) {
       
        guard step == .overview, type != releaseType else {
            return
        }

        releaseType = type
        
        releaseStatus = .loading
    }

    func loadRelease(type: GitHubReleaseClient.ReleaseType) async {
        
        guard !Task.isCancelled, type == releaseType, case .loading = releaseStatus else {
            return
        }

        let status: ReleaseStatus

        do {
            status = .ready(try await service.compare(installedVersion: application.version, type: type))
        } catch {
            status = .failed(AppError(error))
        }

        guard !Task.isCancelled, type == releaseType, case .loading = releaseStatus else {
            return
        }

        releaseStatus = status
    }

    func retryReleaseCheck() {
       
        guard case .failed = releaseStatus else {
            return
        }

        releaseStatus = .loading
    }

    func showConfirmation() {
        
        guard step == .overview, comparison?.isUpdateAvailable == true else {
            return
        }

        step = .confirmation
    }

    func goBack() {
        
        guard step == .confirmation else {
            return
        }

        updateError = nil

        step = .overview
    }

    func startUpdate() {
        
        guard step == .confirmation, comparison?.isUpdateAvailable == true else {
            return
        }

        updateError = nil

        progress = nil

        step = .updating
    }

    func performUpdate() async {
        
        guard step == .updating, let comparison, comparison.isUpdateAvailable else {
            return
        }

        do {
            if isPreview {
                try await runPreview()
            } else {
                placement = try await service.update(application, to: comparison.release) {
                    progress = $0
                }
            }

            step = .completed
        } catch {
            updateError = AppError.presentable(error)

            step = .confirmation
        }
    }

    private func runPreview() async throws {

// [Codex] DEBUG
#if DEBUG
        let testScenario = ProcessInfo.processInfo.environment["WEBSNAPSHOT_INSTALLER_UI_TEST_SCENARIO"]

        let duration: Duration = testScenario == "installed" ? .seconds(6) : .seconds(1)
// Else
#else
        let duration: Duration = .seconds(1)
#endif

        try await Task.sleep(for: duration)
    }
}
