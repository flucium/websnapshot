import SwiftUI
import SwiftData
import WebKit

struct FetchView: View {
    
    @Environment(\.modelContext) private var modelContext

    @EnvironmentObject private var librarySyncService: LibrarySyncService
    
    @StateObject private var fetchViewState = FetchViewState()

    let showInLibrary: (URL) -> Void

    var body: some View {
        
        VStack(spacing: 0) {
        
            if fetchViewState.isSaving {
            
                exportProgressView()
            
            } else if let savedURL = fetchViewState.savedPDFURL {
            
                savedPDFView(savedURL)
            
            }

            if fetchViewState.isLoading {
                
                // Fetch website
                //  progress
                ProgressView(value: fetchViewState.webPage.estimatedProgress)
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Loading webpage")
                
            }

            webView()
            
        }
        .navigationTitle("WebSnapshot")
        .toolbar {
            ToolbarItem(placement: .principal) {
                
                searchToolView()
                
            }

            ToolbarItem(placement: .primaryAction) {
                
                // Fetch website
                //  Save button
                Button("Save PDF", systemImage: "arrow.down.doc") {
                    FetchViewService.saveWebPage(fetchViewState, modelContext, librarySyncService)
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.borderedProminent)
                .disabled(!fetchViewState.canSave)
                .help("Save the displayed webpage as a PDF")
                
            }
        }
        .alert(item: $fetchViewState.appError) {
            appError in

            AlertModal.show(fetchViewState.failedOperation?.errorTitle ?? "Operation Could Not Be Completed", appError) {
                FetchViewService.retryFailedOperation(fetchViewState, modelContext, librarySyncService)
            }
        }
        .onChange(of: fetchViewState.webPage.url) {
            _, url in
            
            guard let url, url.isSupportedWebURL else {
                return
            }

            fetchViewState.savedPDFURL = nil

            fetchViewState.searchText = url.absoluteString
        }
        .onDisappear {
            fetchViewState.cancelLoad()
        }
    }
    
    private func searchToolView() -> some View {
        let isEmpty = fetchViewState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return HStack(spacing: 8) {
            Image(systemName: "globe")
                .accessibilityHidden(true)
            
            // Fetch website
            //  enter a url...
            TextField("Enter a URL", text: $fetchViewState.searchText)
                .textFieldStyle(.plain)
                .onSubmit {
                    if !isEmpty {
                        FetchViewService.loadWebPage(fetchViewState)
                    }
                }

            
            // Fetch website
            //  clear button: image - xmark.circle.fill
            if !fetchViewState.searchText.isEmpty || fetchViewState.webPage.url != nil {
            
                Button("Clear", systemImage: "xmark.circle.fill") {
                    fetchViewState.clear()
                }
                .help("Clear the address and webpage")
                
            }
            
            // Fetch website
            //  load button: image - arrow.right.circle.fill
            Button("Load", systemImage: "arrow.right.circle.fill") {
                FetchViewService.loadWebPage(fetchViewState)
            }
            .disabled(isEmpty)
            .help("Load webpage")
        }
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minWidth: 200, idealWidth: 400, maxWidth: 680)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .disabled(fetchViewState.isSaving)
    }
    
    // Saved pdf view
    private func savedPDFView(_ url: URL) -> some View {
        HStack(spacing: 8) {
            
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityHidden(true)

            Text("Saved")
                .fontWeight(.medium)

            Text(url.lastPathComponent)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(url.path)

            Button("Show in Library") {
                showInLibrary(url)
            }
            .buttonStyle(.link)
            .fixedSize()

            Spacer()

            Button("Dismiss", systemImage: "xmark") {
                fetchViewState.savedPDFURL = nil
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color.green.opacity(0.07))
    }

    // Export view
    private func exportProgressView() -> some View {
        HStack(spacing: 12) {
            
            ProgressView()
                .controlSize(.small)

            VStack(alignment: .leading, spacing: 3) {
                Text(fetchViewState.isCancellingSave ? "Cancelling…" : fetchViewState.exportState?.title ?? "Preparing Page")
                    .font(.callout.weight(.medium))

                if let progress = fetchViewState.exportState {
                    
                    Text(progress.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    
                }
            }

            Spacer()

            Button("Cancel", systemImage: "xmark.circle") {
                fetchViewState.cancelSave()
            }
            .disabled(fetchViewState.isCancellingSave)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        
    }
    
    // Website view
    @ViewBuilder
    private func webView() -> some View {
        if fetchViewState.webPage.url != nil {
            
            WebView(fetchViewState.webPage)
                .disabled(fetchViewState.isSaving)
                .allowsHitTesting(!fetchViewState.isSaving)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            
        } else if fetchViewState.isLoading {
            ProgressView("Loading webpage…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Save a Webpage", systemImage: "globe", description: Text("Enter a URL above and press Return to preview the page."))
        }
    }
}


#Preview {
    FetchView { _ in }
        .environmentObject(LibrarySyncService())
}
