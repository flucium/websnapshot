import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    
    @State private var snapshot: LibrarySnapshot?
    
    @State private var selection: PDFSnapshotRecord.ID?
    
    @State private var isImporting = false
    
    @State private var isLoading = false
    
    @State private var loadError: String?

    var body: some View {
        Group {
            
            if let snapshot {
                
                libraryView(snapshot)
                
            } else if isLoading {
                
                ProgressView("Reading Library…")
                
            } else {
                ContentUnavailableView {
                    Label("WebSnapshot Library", systemImage: "doc.on.doc")
                } description: {
                    Text("View the PDFs and tags saved by WebSnapshot.")
                } actions: {
                    
                    Button("Load WebSnapshot Data") {
                        load(.webSnapshot)
                    }
                    .buttonStyle(.borderedProminent)
                    
                }
            }
            
        }
        .frame(minWidth: 700, minHeight: 440)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                
                if let snapshot {
                
                    Button("Reload", systemImage: "arrow.clockwise") {
                        load(snapshot.source)
                    }
                    .disabled(isLoading)

                    if snapshot.source != .webSnapshot {
                        Button("Load WebSnapshot Data", systemImage: "doc.on.doc") {
                            load(.webSnapshot)
                        }
                        .disabled(isLoading)
                    }
                    
                }

                Button("Open Snapshot…", systemImage: "folder") {
                    isImporting = true
                }
                .keyboardShortcut("o")
                .disabled(isLoading)
            
            }
        
        }
        
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data]) { result in
            switch result {
                
            case .success(let url):
                load(.backup(url))
            
            case .failure(let error):
            
                if (error as? CocoaError)?.code != .userCancelled {
                    loadError = error.localizedDescription
                }
            
            }
        }
        .alert(
            "Couldn’t Read Library",
            isPresented: Binding(
                get: {
                loadError != nil
                },
                set: {
                    if !$0 {
                        loadError = nil
                    }
                }
            ),
            
            presenting: loadError
            
        ) {
            _ in
            
            Button("OK", role: .cancel) {}
            
        } message: {
            message in
            
            Text(message)
        }
    }

    private func libraryView(_ snapshot: LibrarySnapshot) -> some View {
        NavigationSplitView {
            
            List(snapshot.records, selection: $selection) {
                record in
            
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.fileName)
                        .lineLimit(1)
                    
                    if let addedAt = record.addedAt {
                    
                        Text(addedAt, format: .dateTime.year().month().day().hour().minute())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        
                    }
                    
                }
                .tag(record.id)
                
            }
            .navigationTitle("Saved PDFs")
            .navigationSplitViewColumnWidth(min: 220, ideal: 270)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack {
                    
                    Text("\(snapshot.records.count) PDFs")
                    
                    Spacer()
                    
                    Text(snapshot.source == .webSnapshot ? "WebSnapshot" : snapshot.source.url.lastPathComponent)
                        .lineLimit(1)
                        .help(snapshot.source.url.path)
                    
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
                
            }
            
        } detail: {
            if let record = snapshot.records.first(where: {
                $0.id == selection
            }) {
                
                recordDetail(record)
                
            } else if snapshot.records.isEmpty {
                ContentUnavailableView(
                    snapshot.source == .webSnapshot ? "No Saved PDFs" : "No PDFs in This Snapshot",
                    systemImage: "doc"
                )
            } else {
                ContentUnavailableView("Select a PDF", systemImage: "doc")
            }
        }
    }

    private func recordDetail(_ record: PDFSnapshotRecord) -> some View {
        Form {
            Section("PDF") {
                
                LabeledContent("File Name", value: record.fileName)
                
                LabeledContent("Source URL", value: record.sourceURL ?? "Unavailable")
                
                LabeledContent("Added") {
                
                    if let addedAt = record.addedAt {
                        Text(addedAt, format: .dateTime.year().month().day().hour().minute())
                    } else {
                        Text("Unavailable")
                    }
                    
                }
                
                LabeledContent("Tags", value: record.tags.isEmpty ? "None" : record.tags.joined(separator: ", "))
            }
            .textSelection(.enabled)
        
        }
        .formStyle(.grouped)
        .navigationTitle(record.fileName)
        
    }

    private func load(_ source: LibrarySnapshot.Source) {

        guard !isLoading else {
            return
        }

        isLoading = true

        Task {
            defer {
                isLoading = false
            }

            do {
                
                let loaded = try await Task.detached(priority: .userInitiated) {
                    
                    try LibrarySnapshot.read(from: source)
                    
                }.value
                
                if snapshot?.source != loaded.source || !loaded.records.contains(where: {
                    $0.id == selection
                }) {
                    selection = loaded.records.first?.id
                }
                
                snapshot = loaded
                
            } catch {
                loadError = error.localizedDescription
            }
        }
    }
}

#Preview {
    HomeView()
}
