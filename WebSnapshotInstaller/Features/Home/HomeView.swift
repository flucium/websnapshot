import Foundation
import SwiftUI

struct HomeView: View {

    @StateObject private var viewState: HomeViewState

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

            case .ready(.installer):
                InstallerView(service: installerService)

            case .ready(.updater(let application)):
                UpdaterView(application: application, service: updaterService)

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
