final class HomeViewService {

    enum Destination {
        case installer

        case updater(ApplicationInstaller.InstalledApplication)
    }

    private let installationService: InstallationService

    init(installationService: InstallationService? = nil) {
        self.installationService = installationService ?? InstallationService()
    }

    func destination() throws -> Destination {
        guard let application = try installationService.installedApplication() else {
            return .installer
        }

        return .updater(application)
    }
}
