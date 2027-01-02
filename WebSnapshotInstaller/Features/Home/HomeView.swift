import Foundation
import SwiftUI

struct HomeView: View {

    @StateObject private var viewState: HomeViewState

    @State private var selectedDestination: HomeViewService.Destination?

    private let installerService: InstallerViewService?

    private let updaterService: UpdaterViewService?

    init(service: HomeViewService? = nil, installerService: InstallerViewService? = nil, updaterService: UpdaterViewService? = nil) {
        
        self.installerService = installerService

        self.updaterService = updaterService

        _viewState = StateObject(wrappedValue: HomeViewState(service: service))
    }

    var body: some View {
        
        Group {
            switch viewState.phase {
                
            case .checking:
                ProgressView("Checking WebSnapshot installation…")
                    .padding()

            case .ready(let detectedDestination):
                switch selectedDestination {
                    
                case .installer:
                    InstallerView(service: installerService, onClose: closeOperation)

                case .updater(let application):
                    UpdaterView(application: application, service: updaterService, onClose: closeOperation)

                case .none:
                    operationPicker(detectedDestination)
                    
                }

            case .failed(let error):
                VStack(spacing: 12) {
                   
                    Text(error.userMessage)
                        .font(.headline)

                    if let suggestion = error.recoverySuggestion {
                        Text(suggestion)
                            .foregroundStyle(.secondary)
                    }

                    Button("Try Again") {
                        viewState.retry()
                    }
                    
                }
                .multilineTextAlignment(.center)
                .padding()
                
            }
            
        }
        .task {
            viewState.checkInstallationIfNeeded()
        }
    }

    private func operationPicker(_ detectedDestination: HomeViewService.Destination) -> some View {
        
        let application: ApplicationInstaller.InstalledApplication?

        if case .updater(let installedApplication) = detectedDestination {
            application = installedApplication
        } else {
            application = nil
        }

        return VStack(alignment: .leading, spacing: 16) {
            
            Text("WebSnapshot Installer")
                .font(.title2.bold())

            if let application {
                LabeledContent("Installed version", value: application.version)

                LabeledContent("Installation location", value: application.url.path)
                    .textSelection(.enabled)

                Text("Choose Update to replace this installation.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Install WebSnapshot to enable updates.")
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Divider()

            HStack(spacing: 12) {
                
                Spacer()

                Button("Install") {
                    selectedDestination = .installer
                }

                Button("Update") {
                    selectedDestination = detectedDestination
                }
                .disabled(application == nil)
                
            }
            
        }
        .padding(24)
        .frame(minWidth: 560, minHeight: 400)
    }

    private func closeOperation(_ refreshInstallation: Bool) {
        selectedDestination = nil

        if refreshInstallation {
            viewState.retry()
        }
    }
}

// [Codex] DEBUG
#if DEBUG
#Preview {
    let installer = ApplicationInstaller(
        homeDirectory: {
            URL(fileURLWithPath: "/InstallerPreview", isDirectory: true)
        },
        
        fileAttributes: {
            _ in
            
            throw CocoaError(.fileReadNoSuchFile)
        }
    )

    let service = HomeViewService(installationService: InstallationService(applicationInstaller: installer))

    HomeView(service: service, installerService: .preview())
}
#endif
