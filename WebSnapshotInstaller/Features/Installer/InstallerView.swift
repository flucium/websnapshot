import SwiftUI

struct InstallerView: View {

    @Environment(\.dismiss) private var dismiss

    @StateObject private var viewState: InstallerViewState

    private let onClose: ((Bool) -> Void)?

    init(service: InstallerViewService? = nil, onClose: ((Bool) -> Void)? = nil) {
        self.onClose = onClose

        _viewState = StateObject(wrappedValue: InstallerViewState(service: service))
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
    private var stepContent: some View {
        
        switch viewState.step {
        
        // Welcome
        case .welcome:
            Text("Review the documents and choose where to install WebSnapshot.")
        
        // Docs
        case .documents:
            documents
        
        // Destination
        //  System or UserHome directory
        case .destination:
        
            Picker("Installation location", selection: $viewState.destination) {
            
                ForEach(InstallerViewState.Destination.allCases) {
                    destination in
                    
                    Text(verbatim: destination.rawValue)
                        .tag(destination)
                
                }
            
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            releasePicker
        
        // Confirm
        case .confirmation:
            
            LabeledContent("Installation location") {
            
                Text(verbatim: viewState.destination.rawValue)
                    .accessibilityIdentifier("installer-confirmation-location")
                
            }

            LabeledContent("Release type", value: viewState.releaseType == .stable ? "Stable" : "Prerelease")

            switch viewState.releaseStatus {
                
            case .none:
                ProgressView("Checking for the latest release…")
                    .task(id: viewState.releaseType) {
                        [type = viewState.releaseType] in
                        
                        await viewState.loadRelease(type: type)
                    }
                
            case .some(.success(let release)):
                LabeledContent("Install version") {
                    Text(verbatim: release.version)
                        .accessibilityIdentifier("installer-confirmation-version")
                }

                if viewState.installationError == nil {
                    Text(viewState.isPreview ? "Selecting Install runs the installation preview." : "Select the chosen Applications folder when asked for access.")
                        .foregroundStyle(.secondary)
                }
                
            case .some(.failure(let error)):
                Text(error.userMessage)
                    .foregroundStyle(.secondary)

                Button("Try Again", action: viewState.retryRelease)
            }

            if let error = viewState.installationError {
                VStack(alignment: .leading, spacing: 4) {
                    Text(error.userMessage)
                        .fontWeight(.medium)

                    Text(verbatim: viewState.installationErrorDetails(for: error))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityIdentifier("installer-confirmation-error")
            }
        
        // Install progress
        case .installing:
            
            ProgressView(viewState.isPreview ? "Running the installation preview…" : viewState.progress?.rawValue ?? "Waiting for access to the Applications folder…")
                .task {
                    await viewState.performInstallation()
                }
        
        // Completed
        case .completed:
            if let placement = viewState.placement {
                LabeledContent("Installed version", value: placement.application.version)
                
                LabeledContent("Installation location", value: placement.application.url.path)
                    .textSelection(.enabled)
            } else {
                LabeledContent("Selected location", value: viewState.destination.rawValue)
            }
            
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
    
    // Docs view
    private var documents: some View {
        
        VStack(alignment: .leading, spacing: 12) {
            
            Picker("Document", selection: $viewState.selectedDocument) {
            
                ForEach(InstallerViewService.Document.allCases) {
                    document in
                
                    Text(document.title)
                        .tag(document)
                    
                }
                
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView {
                
                Group {
                
                    switch viewState.documents[viewState.selectedDocument] {
                    
                    case .some(.success(let text)):
                        Text(verbatim: text)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("installer-document-\(viewState.selectedDocument.rawValue)")

                    case .some(.failure(let error)):
                        Text(error.userMessage)
                            .foregroundStyle(.secondary)

                    case .none:
                        ProgressView()
                    }
                    
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                
            }
            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .layoutPriority(1)
            
        }
        .task(id: viewState.selectedDocument) {
            
            viewState.loadDocument(viewState.selectedDocument)
            
        }
    }

    private var navigation: some View {
        
        HStack(spacing: 12) {
        
            switch viewState.step {
            
            case .welcome, .documents, .destination, .confirmation:
            
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)

                Spacer()

                if viewState.step != .welcome {
                    Button("Back", action: viewState.goBack)
                }

                Button(viewState.step == .confirmation ? "Install" : "Next", action: viewState.advance)
                    .keyboardShortcut(.defaultAction)
                    .disabled(viewState.step == .confirmation && !viewState.canInstall)

            case .installing:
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
    InstallerView(service: .preview())
}
#endif
