import Foundation
import SwiftUI

struct UpdaterView: View {

    @Environment(\.dismiss) private var dismiss

    @StateObject private var viewState: UpdaterViewState

    private let onClose: ((Bool) -> Void)?

    init(application: ApplicationInstaller.InstalledApplication, service: UpdaterViewService? = nil, onClose: ((Bool) -> Void)? = nil) {
        
        self.onClose = onClose
        
        _viewState = StateObject( wrappedValue: UpdaterViewState(application: application, service: service) )
        
    }

    var body: some View {
        
        VStack(alignment: .leading, spacing: 16) {
        
            Text(viewState.title)
                .font(.title2.bold())

            stepContent

            Spacer(minLength: 0)

            Divider()

            navigation
        }
        .padding(24)
        .frame(minWidth: 560, minHeight: 400)
        
    }

    @ViewBuilder
    private func comparisonStatus(_ result: ComparisonResult) -> some View {
        switch result {
            
        case .orderedAscending:
            Text("An update is available.")

        case .orderedSame:
            Text("WebSnapshot is up to date for this release type.")
                .foregroundStyle(.secondary)

        case .orderedDescending:
            Text("The installed version is newer than this release.")
                .foregroundStyle(.secondary)
            
        }
    }

    @ViewBuilder
    private var releaseDetails: some View {
        
        switch viewState.releaseStatus {
            
        case .loading:
            ProgressView("Checking for the latest release…")
                .task(id: viewState.releaseType) {
                    [type = viewState.releaseType] in
                    
                    await viewState.loadRelease(type: type)
                }

        case .ready(let comparison):
            LabeledContent("Latest Release") {
                Text(verbatim: comparison.release.version)
                    .accessibilityIdentifier("updater-latest-release-version")
            }

            comparisonStatus(comparison.result)

        case .failed(let error):
            Text(error.userMessage)
                .foregroundStyle(.secondary)

            Button("Try Again", action: viewState.retryReleaseCheck)
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        
        switch viewState.step {
            
        case .overview:
            releasePicker

            LabeledContent("Installed version") {
                Text(verbatim: viewState.application.version)
                    .accessibilityIdentifier("updater-installed-version")
            }

            releaseDetails

        case .confirmation:
            if let comparison = viewState.comparison {
                
                LabeledContent("Installed version", value: viewState.application.version)

                LabeledContent("Update to") {
                    Text(verbatim: comparison.release.version)
                        .accessibilityIdentifier("updater-confirmation-version")
                }

                LabeledContent("Release type", value: comparison.type == .stable ? "Stable" : "Prerelease")

                LabeledContent("Installation location", value: viewState.application.url.path)

                Text(viewState.isPreview ? "Selecting Update runs the update preview." : "Quit WebSnapshot, then select its Applications folder when asked for access.")
                    .foregroundStyle(.secondary)
            }

            if let error = viewState.updateError {
                Text(error.userMessage)
                    .foregroundStyle(.secondary)
            }

        case .updating:
            ProgressView(viewState.isPreview ? "Running the update preview…" : viewState.progress?.rawValue ?? "Waiting for access to the Applications folder…")
                .task {
                    await viewState.performUpdate()
                }

        case .completed:
            if let placement = viewState.placement {
                LabeledContent("Installed version", value: placement.application.version)

                if let backupURL = placement.backupURL {
                    LabeledContent("Previous version backup", value: backupURL.path)
                        .textSelection(.enabled)
                }
            } else if let comparison = viewState.comparison {
                LabeledContent("Preview version") {
                    Text(verbatim: comparison.release.version)
                        .accessibilityIdentifier("updater-preview-version")
                }
            }

            LabeledContent("Installation location", value: viewState.application.url.path)
        
        }
        
    }

    private var releasePicker: some View {
        
        let releaseType = Binding(get: {
            viewState.releaseType
        }, set: {
            viewState.selectReleaseType($0)
        })

        return Picker("Release type", selection: releaseType) {
            
            Text("Stable")
                .tag(GitHubReleaseClient.ReleaseType.stable)

            Text("Prerelease")
                .tag(GitHubReleaseClient.ReleaseType.prerelease)
            
        }
        .pickerStyle(.segmented)
    }

  
    private var navigation: some View {
        
        HStack(spacing: 12) {
        
            switch viewState.step {
                
            case .overview:
                Button("Close", action: close)
                    .keyboardShortcut(.cancelAction)

                Spacer()

                if viewState.comparison?.isUpdateAvailable == true {
                    Button("Continue", action: viewState.showConfirmation)
                        .keyboardShortcut(.defaultAction)
                }

            case .confirmation:
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Back", action: viewState.goBack)
                
                Button("Update", action: viewState.startUpdate)
                    .keyboardShortcut(.defaultAction)

            case .updating:
                Spacer()

            case .completed:
                Spacer()

                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
            
            }
        
        }
        
    }

    private func close() {
        if let onClose {
            onClose(viewState.step == .completed && !viewState.isPreview)
        } else {
            dismiss()
        }
    }
}

// [Codex] DEBUG
#if DEBUG
#Preview {
    
    UpdaterView(
        
        application: .init(
            
            url: URL(fileURLWithPath: "/Applications/WebSnapshot.app", isDirectory: true),
            
            bundleIdentifier: "flucium.WebSnapshot",
        
            version: "2.2.1"
        ),
        
        service:.preview()
    )
    
}
#endif
