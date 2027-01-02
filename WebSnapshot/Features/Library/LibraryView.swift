import SwiftUI
import SwiftData
import Translation
import AppKit

struct LibraryView:View {

    @ObservedObject var libraryViewState: LibraryViewState
    
    @StateObject private var libraryPDFFileMonitor = LibraryPDFFileMonitor()

    @EnvironmentObject private var libraryContentService: LibraryContentService

    @EnvironmentObject private var librarySyncService: LibrarySyncService

    @Environment(\.modelContext) private var modelContext

    @Environment(\.openWindow) private var openWindow

    @Environment(\.requestPDFPreview) private var requestPDFPreview

    @Environment(\.showLibraryHistory) private var showLibraryHistory

    @Environment(\.showLibraryDetails) private var showLibraryDetails

    @Environment(\.showLibraryTags) private var showLibraryTags

    @Query(sort: \PDFFile.addedAt, order: .reverse) private var pdfFiles: [PDFFile]
    
    @Query private var storageSettings: [StorageSettings]

    @State private var sortByTitle = false
    
    private var moveDeletedFilesToTrash: Bool {
        storageSettings.first?.moveDeletedFilesToTrash ?? true
    }
    
    private var libraryContentState: LibraryContentState {
        libraryContentService.state
    }
    
    private var monitoredPDFFiles: [LibraryViewState.FileSource]? {
        
        guard !librarySyncService.isImportingPDFs else {
            return nil
        }

        return pdfFiles.map {
            LibraryViewState.FileSource($0)
        }
        .sorted {
            $0.url.absoluteString < $1.url.absoluteString
        }
        
    }

    private var existingPDFFiles: [PDFFile] {
        pdfFiles.filter {
            libraryViewState.fileAvailability($0) != .missing
        }
    }

    @ViewBuilder
    private var translationTaskView: some View {
        if let request = libraryViewState.translationRequest, request.text != nil {
            
            Color.clear.frame(width: 0, height: 0).translationTask(request.configuration) {
                session in
                
                await LibraryViewService.translate(libraryViewState, session, request)
            }
            .id(request.id)
            
        }
    }

    
    private struct PDFRow: Identifiable {
        let pdfFile: PDFFile
        
        let title: String

        let versionCount: Int

        var id: SnapshotHistoryService.GroupID {
            SnapshotHistoryService.GroupID(pdfFile)
        }
    }

    var body: some View {
        Group {
            if libraryViewState.selectedPDFFile == nil {
                let existingFiles = existingPDFFiles

                libraryContentView(existingFiles, displayedPDFRows(existingFiles))
            } else {
                pdfView()
            }
        }
        .onDisappear {
            libraryPDFFileMonitor.stop()

            libraryViewState.cancelOpeningPDF()
            
            libraryViewState.cancelTranslation()
        }
        .task(id: monitoredPDFFiles) {
            
            guard !librarySyncService.isImportingPDFs else {
                return
            }

            while Task.isCancelled == false {
                
                await LibraryViewService.synchronizeLibraryFilesAfterViewUpdate(libraryViewState, modelContext, libraryPDFFileMonitor, librarySyncService, libraryContentService)

                if !libraryContentState.isIndexing {
                    Task(priority: .utility) {
                        await libraryContentService.index(pdfFiles, modelContext)
                    }
                }

                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    break
                }
            }
        }
        .background {
            translationTaskView
        }
        .task(id: libraryViewState.selectedPDFFile?.persistentModelID) {
            while let pdfFile = libraryViewState.selectedPDFFile, Task.isCancelled == false {
                
                if pdfFile.syncRelativePath != nil || !libraryPDFFileMonitor.isMonitoring(pdfFile.persistentModelID) {
                    LibraryViewService.refreshDisplayedPDF(libraryViewState)
                }

                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    break
                }
            
            }
            
        }
        .alert(item: $libraryViewState.alertContent) {
            alertContent in

            switch alertContent {
                
            case .error(let appError):
                return AlertModal.show(libraryViewState.errorTitle, appError)
                
            case .importSummary(let title, let message, let destination, _):
                
                if let destination {
                
                    let openButton = Alert.Button.default(Text("Open Imported PDF")) {
                        LibraryViewService.openImportedPDF(libraryViewState, modelContext, destination, librarySyncService)
                    }

                    return Alert(title: Text(title), message: Text(message), primaryButton: openButton, secondaryButton: .cancel(Text("OK")))
                }

                return Alert(title: Text(title), message: Text(message), dismissButton: .default(Text("OK")))
                
            }
        }
        .confirmationDialog(moveDeletedFilesToTrash ? "Move PDF to Trash?" : "Delete PDF?", isPresented: $libraryViewState.showDeleteConfirmation, titleVisibility: .visible) {
            
            Button(moveDeletedFilesToTrash ? "Move to Trash" : "Delete", role: .destructive) {
                LibraryViewService.confirmDeletion(libraryViewState, modelContext, librarySyncService)
            }
            
            Button("Cancel", role: .cancel) {
                libraryViewState.pendingDeletionPDFFiles = []
            }
            
        } message: {
            
            let pdfFiles = libraryViewState.pendingDeletionPDFFiles

            if let pdfFile = pdfFiles.first {
                
                let fileName = SnapshotHistoryService.displayFileName(pdfFiles, libraryViewState.fileURL) ?? pdfFile.resolvedURL.lastPathComponent

                if pdfFiles.count > 1 {
                    
                    Text(moveDeletedFilesToTrash ? "All \(pdfFiles.count) versions of \(fileName) will be moved to Trash." : "All \(pdfFiles.count) versions of \(fileName) will be permanently deleted. This cannot be undone.")
                    
                } else {
                    
                    Text(moveDeletedFilesToTrash ? "\(fileName) will be moved to Trash." : "\(fileName) will be permanently deleted. This cannot be undone.")
                    
                }
            }
            
            if storageSettings.first?.syncEnabled == true {
                Text("This deletion will also sync to your other devices.")
            }
            
        }
        .sheet(item: $libraryViewState.tagEditorPDFFile,onDismiss: libraryViewState.closeTagEditor) {
            pdfFile in
            
            LibraryTagEditorView(libraryTagEditorViewState: libraryViewState.libraryTagEditorViewState,pdfFile: pdfFile,close: libraryViewState.closeTagEditor)
        }
    }

    private func libraryContentView(_ pdfFiles: [PDFFile], _ rows: [PDFRow]) -> some View {
        
        let selectedPDF = selectedPDFRow(pdfFiles, rows)?.pdfFile
        
        let snapshotHistoryViewState = selectedPDF.map {
            
            SnapshotHistoryViewService.makeState($0, pdfFiles)
            
        }

        return HSplitView {
            VStack(spacing: 0) {
                listHeader(rows)

                Divider()

                if librarySyncService.isImportingPDFs {
                    ProgressView("Importing PDFs…")
                        .controlSize(.small)
                        .padding(8)
                }

                if libraryContentState.pendingCount > 0 {
                    
                    HStack {
                        
                        ProgressView().controlSize(.small)
                    
                        Text("Preparing content search… (\(libraryContentState.pendingCount) PDFs remaining)")
                            .font(.caption)
                        
                        Spacer()
                        
                    }
                    .padding(.horizontal)
                    
                } else if libraryContentState.failedCount > 0 {
                    
                    HStack {
                        Text("Content search is unavailable for some PDFs.")
                            .font(.caption)
                    
                        Button("Retry") {
                            libraryContentService.retry()

                            Task {
                                await libraryContentService.index(pdfFiles, modelContext)
                            }
                        }
                        
                        Spacer()
                        
                    }
                    .padding(.horizontal)
                }

                ScrollViewReader {
                    proxy in

                    pdfListView(pdfFiles, rows)
                        .onChange(of: rows.map { $0.pdfFile.persistentModelID }, initial: true) {
                            if let destination = libraryViewState.pendingSavedPDFURL {
                                let url = destination.standardizedFileURL

                                if let file = pdfFiles.first(where: { $0.url.standardizedFileURL == url }) {
                                    libraryViewState.selectSnapshotVersion(file)

                                    proxy.scrollTo(SnapshotHistoryService.GroupID(file), anchor: .center)
                                } else {
                                    libraryViewState.appError = .notFound("The saved PDF could not be found in the library.")
                                }

                                libraryViewState.pendingSavedPDFURL = nil
                            } else if libraryViewState.selectedPDFRowID != nil, selectedPDFRow(pdfFiles, rows) == nil {
                                libraryViewState.selectedPDFRowID = nil
                            }
                        }
                }

                if showLibraryDetails.wrappedValue, let selectedPDF, let snapshotHistoryViewState {
                    
                    Divider()
                    
                    pdfMetadataView(selectedPDF, snapshotHistoryViewState)
                    
                }
                
            }
            .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)

            if showLibraryHistory.wrappedValue {
                snapshotHistorySidebar(snapshotHistoryViewState)
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .principal) {
                searchControlsView()
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button("Import", systemImage: "tray.and.arrow.down") {
                    LibraryViewService.importPDFs(libraryViewState, modelContext, librarySyncService)
                }
                .labelStyle(.titleAndIcon)
                .disabled(librarySyncService.isImportingPDFs)
                .help("Import PDFs…")

                documentActions(selectedPDF)

                Toggle("Details", systemImage: "info.circle", isOn: showLibraryDetails)
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help("Show or hide PDF details")

                Toggle("Version History", systemImage: "clock.arrow.circlepath", isOn: showLibraryHistory)
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help("Show or hide version history")
            }
        }
    }

    private func snapshotHistorySidebar(_ snapshotHistoryViewState: SnapshotHistoryViewState?) -> some View {
        Group {
            
            if let snapshotHistoryViewState {
            
                SnapshotHistoryView(snapshotHistoryViewState, .sidebar) {
                    pdfFile in

                    let versions = snapshotHistoryViewState.versions.map(\.pdfFile)

                    let title = SnapshotHistoryService.displayFileName(versions, libraryViewState.fileURL) ?? pdfFile.url.lastPathComponent

                    libraryViewState.selectSnapshotVersion(pdfFile, matchesFilters: matchesLibraryFilters(pdfFile, title))
                }
                
                
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Version History", systemImage: "clock.arrow.circlepath")
                        .font(.headline)

                    Text("Select a PDF to see its version history.")
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                
            }
            
        }
        .frame(minWidth: 215, idealWidth: 250, maxWidth: 304, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .topTrailing) {
            Button("Close History", systemImage: "xmark") {
                showLibraryHistory.wrappedValue = false
            }
            .buttonStyle(.plain)
            .labelStyle(.iconOnly)
            .help("Close version history")
            .padding(12)
        }
        
    }


   

    private func displayedPDFRows(_ pdfFiles: [PDFFile]) -> [PDFRow] {
        
        let rows = SnapshotHistoryService.groups(pdfFiles).compactMap {
            versions -> PDFRow? in
            guard let title = SnapshotHistoryService.displayFileName(versions, libraryViewState.fileURL) else {
                return nil
            }

            guard let pdfFile = versions.first(where: {
                matchesLibraryFilters($0, title)
            }) else {
                return nil
            }

            let selectedVersion = libraryViewState.selectedSnapshotVersionID.flatMap {
                id in

                versions.first {
                    $0.persistentModelID == id && matchesLibraryFilters($0, title)
                }
            }

            return PDFRow(pdfFile: selectedVersion ?? pdfFile, title: title, versionCount: versions.count)
        }

        if sortByTitle {
            return rows.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }

        return rows
    }

    private func matchesLibraryFilters(_ pdfFile: PDFFile, _ title: String) -> Bool {

        guard !libraryViewState.showFavoritesOnly || pdfFile.isFavorite == true else {
            return false
        }

        let selectedTag = showLibraryTags.wrappedValue ? libraryViewState.selectedTag : .all
        
        let matchesSelectedTag = switch selectedTag {

        case .all:
            true

        case .untagged:
            pdfFile.tags.isEmpty

        case .tag(let name):
            pdfFile.tags.contains {
                $0.normalizedName == name
            }
        }

        return matchesSelectedTag && LibrarySearch.matches(pdfFile, libraryViewState.searchText, libraryViewState.selectedSearchMode, title: title, alternateTitle: libraryViewState.fileURL(pdfFile).lastPathComponent)
        
    }

    private func selectedPDFRow(_ pdfFiles: [PDFFile], _ rows: [PDFRow]) -> PDFRow? {
        
        guard let selectedID = libraryViewState.selectedPDFRowID, let selectedPDF = pdfFiles.first(where: {
            $0.persistentModelID == selectedID }) else {
            return nil
        }

        let id = SnapshotHistoryService.GroupID(selectedPDF)

        return rows.first {
            $0.id == id
        }
    }

    private func searchControlsView() -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .accessibilityHidden(true)

            TextField("Search PDFs", text: $libraryViewState.searchText)
                .textFieldStyle(.plain)

            if !libraryViewState.searchText.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") {
                    libraryViewState.searchText = String()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .help("Clear search")
            }

            Menu {
                Picker("Search in", selection: $libraryViewState.selectedSearchMode) {
                    ForEach(LibrarySearchMode.allCases, id: \.self) {
                        mode in

                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.inline)

                Divider()

                Toggle("Favorites Only", systemImage: "star", isOn: $libraryViewState.showFavoritesOnly)

                Toggle("Show Tags", systemImage: "tag", isOn: showLibraryTags)
            } label: {
                if libraryViewState.selectedSearchMode == .all {
                    Image(systemName: "chevron.down")
                } else {
                    Text(libraryViewState.selectedSearchMode.title)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Search and filter options")
            .help("Search and filter options")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minWidth: 150, idealWidth: 300, maxWidth: 520)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func listTitle(_ rows: [PDFRow]) -> String {
        if !libraryViewState.searchText.isEmpty {
            return "Search Results"
        }

        if libraryViewState.showFavoritesOnly {
            return "Favorites"
        }

        if showLibraryTags.wrappedValue {
            switch libraryViewState.selectedTag {
            case .all:
                break
            case .untagged:
                return "Untagged"
            case .tag(let name):
                return rows.first?.pdfFile.tags.first(where: { $0.normalizedName == name })?.name ?? name
            }
        }

        return "All PDFs"
    }

    private func listHeader(_ rows: [PDFRow]) -> some View {
        HStack(spacing: 10) {
            Text(listTitle(rows))
                .font(.headline)
                .lineLimit(1)

            if libraryViewState.showFavoritesOnly || !libraryViewState.searchText.isEmpty || (showLibraryTags.wrappedValue && libraryViewState.selectedTag != .all) {
                Button("Clear Filters") {
                    libraryViewState.resetFilters()
                }
                .buttonStyle(.link)
                .fixedSize()
            }

            Spacer()

            Picker("Sort by", selection: $sortByTitle) {
                Text("Date Added").tag(false)

                Text("Title").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private func documentActions(_ pdfFile: PDFFile?) -> some View {
        Group {
            Button("Export PDF…", systemImage: "tray.and.arrow.up") {
                if let pdfFile {
                    LibraryViewService.exportPDF(libraryViewState, pdfFile, modelContext, librarySyncService)
                }
            }
            .help("Export PDF…")
            .disabled(pdfFile?.isEncrypted == true)

            Button("Edit Tags…", systemImage: "tag") {
                if let pdfFile {
                    editTags(pdfFile)
                }
            }
            .help("Edit tags…")
        }
        .labelStyle(.iconOnly)
        .disabled(pdfFile == nil)
    }

    private func pdfListView(_ pdfFiles: [PDFFile], _ rows: [PDFRow]) -> some View{
        
        let selection = Binding<SnapshotHistoryService.GroupID?> {
            selectedPDFRow(pdfFiles, rows)?.id
        } set: { id in
            libraryViewState.selectedPDFRowID = rows.first(where: {
                $0.id == id
            })?.pdfFile.persistentModelID
        }

        return List(selection: selection) {
            ForEach(rows) {
                row in
                
                pdfRow(row)
                    .tag(row.id)
                
            }
        }
        .contextMenu(forSelectionType: SnapshotHistoryService.GroupID.self) {
            selection in

            if let id = selection.first, let row = rows.first(where: {
                $0.id == id
            }) {
                
                pdfRowMenu(row)
                
            }
            
        } primaryAction: {
            selection in

            guard let id = selection.first, let row = rows.first(where: {
                $0.id == id
            }) else {
                
                return
                
            }

            LibraryViewService.openPDF(libraryViewState, modelContext, row.pdfFile, librarySyncService)
        }
        .onExitCommand {
            libraryViewState.selectedPDFRowID = nil
        }
        .overlay {
            if rows.isEmpty {
                if pdfFiles.isEmpty {
                    ContentUnavailableView("No PDFs Yet", systemImage: "books.vertical", description: Text("Save a webpage in Fetch or import a PDF."))
                } else if !libraryViewState.searchText.isEmpty {
                    ContentUnavailableView.search(text: libraryViewState.searchText)
                } else if libraryViewState.showFavoritesOnly && (!showLibraryTags.wrappedValue || libraryViewState.selectedTag == .all) {
                    ContentUnavailableView("No Favorites Yet", systemImage: "star", description: Text("Click the star beside a PDF to add it to Favorites."))
                } else {
                    ContentUnavailableView("No Matching PDFs", systemImage: "line.3.horizontal.decrease.circle", description: Text("Clear the filters to see all PDFs."))
                }
            }
        }
    }

    // Details
    private func pdfMetadataView(_ pdfFile: PDFFile, _ snapshotHistoryViewState: SnapshotHistoryViewState) -> some View {
        let path = libraryViewState.fileURL(pdfFile).path

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                // Details
                Text("Details")
                    .font(.headline)

                Spacer()

                Button {
                    libraryViewState.selectedPDFRowID = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .help("Clear selection")
                .accessibilityLabel("Clear selection")
                
            }

            // Version
            if let version = snapshotHistoryViewState.versions.first(where: snapshotHistoryViewState.isSelected) {
                Text(version.label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            // Date Added
            if let addedAt = pdfFile.addedAt {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Date Added")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(addedAt, format: .dateTime.year().month().day())
                        .font(.subheadline)
                }
            }

            // File Path
            VStack(alignment: .leading, spacing: 3) {
                Text("File Path")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(path)
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .help(path)
            }
            
            // Original URL
            if let sourceURL = pdfFile.sourceURL?.absoluteString {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Original URL")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(sourceURL)
                        .font(.subheadline)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .help(sourceURL)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func pdfRow(_ row: PDFRow) -> some View {
        
        let pdfFile = row.pdfFile

        let tags = rowTags(pdfFile)

        return HStack(spacing: 14) {
            PDFThumbnailView(pdfFile: pdfFile, storageSettings: storageSettings.first, isAvailable: libraryViewState.fileAvailability(pdfFile) == .available)
                .id(libraryViewState.fileURL(pdfFile))

            VStack(alignment: .leading, spacing: 6) {
                Text(row.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.title)

                HStack(spacing: 6) {
                    if let host = pdfFile.sourceURL?.host {
                        Text(host)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    if let addedAt = pdfFile.addedAt {
                        Text(addedAt, format: .dateTime.year().month().day().hour().minute())
                            .lineLimit(1)
                    }

                    if row.versionCount > 1 {
                        Label("\(row.versionCount)", systemImage: "clock.arrow.circlepath")
                            .accessibilityLabel("\(row.versionCount) versions")
                            .fixedSize()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if librarySyncService.convertingPDFID == pdfFile.persistentModelID {
                   
                    HStack {
                        ProgressView().controlSize(.small)

                        Text(pdfFile.isEncrypted ? "Decrypting PDF…" : "Encrypting PDF…")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    
                } else if libraryViewState.downloadingPDFs.contains(pdfFile.persistentModelID) {
                    Label("Downloading from iCloud…", systemImage: "icloud.and.arrow.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if pdfFile.syncRelativePath != nil, libraryViewState.fileAvailability(pdfFile) != .available {
                    Label("Open or preview to download", systemImage: "icloud")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !tags.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(tags) {
                            tag in

                            PDFTagBadge(tag.name)
                        }

                        if pdfFile.tags.count > tags.count {
                            Text("+\(pdfFile.tags.count - tags.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }

            Spacer(minLength: 0)

            favoriteButton(pdfFile)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            
            deleteButton(row)

            Button("Copy File Path", systemImage: "doc.on.doc") {
                LibraryViewService.copyFilePath(libraryViewState, pdfFile)
            }
            
        }
    }

    private func favoriteButton(_ pdfFile: PDFFile) -> some View {

        let isFavorite = pdfFile.isFavorite == true

        let action = isFavorite ? "Remove from Favorites" : "Add to Favorites"

        return Button {
            
            LibraryViewService.toggleFavorite(libraryViewState, modelContext, pdfFile)
            
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.title3)
                .foregroundStyle(isFavorite ? Color.orange : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help(action)
        .accessibilityLabel(Text(action))
    }

    private func deleteButton(_ row: PDFRow) -> some View {
        Button(row.versionCount > 1 ? "Delete All Versions" : "Delete PDF", systemImage: "trash", role: .destructive) {
            LibraryViewService.requestDeletion(libraryViewState, modelContext, row.pdfFile, librarySyncService)
        }
        .disabled(librarySyncService.convertingPDFID != nil)
    }

    @ViewBuilder
    private func pdfRowMenu(_ row: PDFRow) -> some View {
        let pdfFile = row.pdfFile

        Button("Open PDF", systemImage: "doc") {
            LibraryViewService.openPDF(libraryViewState, modelContext, pdfFile, librarySyncService)
        }

        Button("Preview", systemImage: "eye") {
            guard let requestPDFPreview else {
                return
            }

            requestPDFPreview( PDFPreviewRequest(pdfFile, storageSettings.first) )

            openWindow(id: PDFPreviewView.windowID)
        }
        .disabled(requestPDFPreview == nil || pdfFile.isEncrypted)
        
        // ===
        // storage settings
        //  encrypt...
        if let settings = storageSettings.first, settings.encryptionEnabled, settings.storage == .fixed, !settings.syncEnabled, pdfFile.syncRelativePath == nil, !LibraryService.isCloudStoragePath(libraryViewState.fileURL(pdfFile)) {
            
            Button(pdfFile.isEncrypted ? "Decrypt PDF…" : "Encrypt PDF…", systemImage: pdfFile.isEncrypted ? "lock.open" : "lock") {
                LibraryViewService.convertPDF(libraryViewState, modelContext, pdfFile, librarySyncService)
            }
            .disabled(librarySyncService.convertingPDFID != nil || librarySyncService.isImportingPDFs ||
                      librarySyncService.librarySyncState.isSwitching || libraryViewState.fileAvailability(pdfFile) != .available)
            
        }
        
        Divider()

        Button("Edit Tags…", systemImage: "tag") {
            editTags(pdfFile)
        }

        Button("Export PDF…", systemImage: "tray.and.arrow.up") {
            LibraryViewService.exportPDF(libraryViewState, pdfFile, modelContext, librarySyncService)
        }
        .disabled(pdfFile.isEncrypted)

        Button("Copy File Path", systemImage: "doc.on.doc") {
            LibraryViewService.copyFilePath(libraryViewState, pdfFile)
        }

        Divider()

        deleteButton(row)
    }

   
    
    private func displayFileName(_ pdfFile: PDFFile, _ snapshotHistoryViewState: SnapshotHistoryViewState) -> String {
        
        let versions = snapshotHistoryViewState.versions.drop(while: {
            !snapshotHistoryViewState.isSelected($0)
        }).map(\.pdfFile)

        return SnapshotHistoryService.displayFileName(versions, libraryViewState.fileURL) ?? pdfFile.resolvedURL.lastPathComponent
    }

    private func editTags(_ pdfFile: PDFFile) {
        libraryViewState.presentTagEditor(pdfFile)
    }

    private func rowTags(_ pdfFile: PDFFile) -> [PDFTag] {
        Array(pdfFile.tags.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }.prefix(3))
    }

    @ViewBuilder
    private func pdfView() -> some View {
        if let selectedPDFFile = libraryViewState.selectedPDFFile {
            let snapshotHistoryViewState = SnapshotHistoryViewService.makeState(selectedPDFFile, existingPDFFiles)

            let title = displayFileName(selectedPDFFile, snapshotHistoryViewState)

            ZStack(alignment: .trailing) {
                LibraryPDFView(selectedPDFFile.resolvedURL, libraryViewState)

                TranslationResultView(text: libraryViewState.translatedText) {
                    libraryViewState.isTranslationPresented = false
                }
                .frame(width: 500)
                .background(.background)
                .opacity(libraryViewState.isTranslationPresented ? 1 : 0)
                .allowsHitTesting(libraryViewState.isTranslationPresented)
                .accessibilityHidden(!libraryViewState.isTranslationPresented)
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("Back", systemImage: "chevron.backward") {
                        LibraryViewService.closeDisplayedPDF(libraryViewState)
                    }
                    .labelStyle(.iconOnly)
                    .help("Back to Library")
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    if libraryViewState.isTranslating {
                        ProgressView("Translating…")
                            .controlSize(.small)
                    }

                    Menu("Translate", systemImage: "character.bubble") {
                        Button("Japanese") {
                            LibraryViewService.startTranslation(libraryViewState, .japanese)
                        }

                        Button("English") {
                            LibraryViewService.startTranslation(libraryViewState, .english)
                        }
                    }
                    .labelStyle(.titleAndIcon)
                    .disabled(libraryViewState.isTranslating || libraryViewState.displayedPDFData == nil)
                    .help("Translate the current page")

                    if snapshotHistoryViewState.hasHistory {
                        Button("Version History", systemImage: "clock.arrow.circlepath") {
                            libraryViewState.showSnapshotHistory.toggle()
                        }
                        .labelStyle(.iconOnly)
                        .help("Version history")
                        .popover(isPresented: $libraryViewState.showSnapshotHistory) {
                            SnapshotHistoryView(snapshotHistoryViewState, .popover) {
                                pdfFile in

                                SnapshotHistoryViewService.openVersion(libraryViewState, modelContext, pdfFile, librarySyncService)
                            }
                        }
                    }

                    documentActions(selectedPDFFile)

                    Menu("More", systemImage: "ellipsis.circle") {
                        Button("Copy File Path", systemImage: "doc.on.doc") {
                            LibraryViewService.copyFilePath(libraryViewState, selectedPDFFile)
                        }

                        Divider()

                        Button("Delete This Version", systemImage: "trash", role: .destructive) {
                            LibraryViewService.requestDeletion(libraryViewState, modelContext, selectedPDFFile, librarySyncService, allVersions: false)
                        }
                    }
                    .labelStyle(.iconOnly)
                    .menuIndicator(.hidden)
                    .help("More actions")
                }
            }
        }
    }

}

struct LibrarySidebar: View {
    @ObservedObject var libraryViewState: LibraryViewState

    @Environment(\.showLibraryTags) private var showLibraryTags

    @Query private var pdfTags: [PDFTag]

    private var availableTags: [PDFTag] {
        pdfTags.filter {
            tag in

            tag.pdfFiles.contains {
                !$0.isDeleted && libraryViewState.fileAvailability($0) != .missing
            }
        }
        .sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        let tags = availableTags

        Section("Library") {
            sidebarButton("All PDFs", "square.stack", !libraryViewState.showFavoritesOnly && (!showLibraryTags.wrappedValue || libraryViewState.selectedTag == .all)) {
                libraryViewState.resetFilters()
            }

            sidebarButton("Favorites", "star", libraryViewState.showFavoritesOnly) {
                libraryViewState.showFavoritesOnly.toggle()
            }

            if showLibraryTags.wrappedValue {
                tagButton("Untagged", "tag.slash", .untagged)
            }
        }

        if showLibraryTags.wrappedValue {
            Section("Tags") {
                ForEach(tags) {
                    tag in

                    tagButton(tag.name, "tag", .tag(tag.normalizedName))
                }
            }
            .onChange(of: tags.map(\.normalizedName), initial: true) {
                _, names in

                if case .tag(let name) = libraryViewState.selectedTag, !names.contains(name) {
                    libraryViewState.selectedTag = .all
                }
            }
        }
    }

    private func tagButton(_ title: String, _ symbol: String, _ tag: LibraryViewState.TagSelection) -> some View {
        let isSelected = libraryViewState.selectedTag == tag

        return sidebarButton(title, symbol, isSelected) {
            libraryViewState.selectedTag = isSelected ? .all : tag
        }
    }

    private func sidebarButton(_ title: String, _ symbol: String, _ isSelected: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: symbol)
                    .lineLimit(1)

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .selectionDisabled()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct PDFThumbnailView: View {
    
    @State private var thumbnail: CGImage?
    
    let pdfFile: PDFFile

    let storageSettings: StorageSettings?

    let isAvailable: Bool

    var body: some View {
        ZStack {
                
            // PDFThumbnailView
            // isEncrypted
            if pdfFile.isEncrypted {
                
                Image(systemName: "lock.doc")
                    .font(.title)
                    .foregroundStyle(.secondary)
                
            } else if isAvailable, let thumbnail {
                
                Image(decorative: thumbnail, scale: 2)
                    .resizable()
                    .scaledToFit()
                
            } else {
                
                Image(systemName: "doc.richtext")
                    .font(.title)
                    .foregroundStyle(.secondary)
                
            }
            
        }
        .frame(width: 56, height: 70)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay {
            RoundedRectangle(cornerRadius: 3)
                .stroke(.quaternary)
        }
        .accessibilityHidden(true)
        .task(id: isAvailable && !pdfFile.isEncrypted ? pdfFile.contentFingerprint ?? "" : nil) {
            guard isAvailable, !pdfFile.isEncrypted else {
                thumbnail = nil
                return
            }

            try? await Task.sleep(for: .milliseconds(100))

            guard !Task.isCancelled else {
                return
            }

            let request = PDFPreviewRequest(pdfFile, storageSettings)

            guard !request.needsDownload, let url = try? request.url.get() else {
                thumbnail = nil
                return
            }

            let image = try? await PDFThumbnailStore.shared.thumbnail(url, request.syncFolder)

            if !Task.isCancelled {
                thumbnail = image
            }
        }
    }
}

private struct TranslationResultView: View {
    
    let text: String
    
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            
            HStack {
                Text("Translation").font(.headline)

                Spacer()

                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .help("Close translation")
            }
            .padding()

            Divider()

            ReadOnlyTextView(text: text)
        }
    }
}

private struct ReadOnlyTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
      
        let textView = NSTextView()

        textView.isEditable = false
        
        textView.isSelectable = true
        
        textView.isRichText = false
        
        textView.font = .preferredFont(forTextStyle: .body)
        
        textView.textContainerInset = NSSize(width: 12, height: 12)
        
        textView.autoresizingMask = [.width]
        
        textView.isVerticallyResizable = true
        
        textView.isHorizontallyResizable = false
        
        textView.textContainer?.widthTracksTextView = true

        let scrollView = NSScrollView()

        scrollView.hasVerticalScroller = true
        
        scrollView.autohidesScrollers = true
        
        scrollView.documentView = textView

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else {
            return
        }

        textView.string = text
    }
    
}

private struct PDFTagBadge: View {
    
    let name: String

    init(_ name: String) {
        self.name = name
    }

    var body: some View {
        Label(name, systemImage: "tag")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.quaternary, in: Capsule())
    }
}

#Preview {
    let librarySyncService = LibrarySyncService()
    
    let libraryContentService = LibraryContentService(librarySyncService)

    LibraryView(libraryViewState: LibraryViewState())
        .environmentObject(libraryContentService)
        .environmentObject(librarySyncService)
}
