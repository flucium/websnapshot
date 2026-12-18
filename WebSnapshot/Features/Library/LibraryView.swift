import SwiftUI
import SwiftData
import Translation
import AppKit

struct LibraryView:View {

    @StateObject private var libraryViewState = LibraryViewState()
    
    @StateObject private var libraryPDFFileMonitor = LibraryPDFFileMonitor()

    @EnvironmentObject private var libraryContentService: LibraryContentService

    @EnvironmentObject private var librarySyncService: LibrarySyncService

    @Environment(\.modelContext) private var modelContext

    @Environment(\.openWindow) private var openWindow

    @Environment(\.requestPDFPreview) private var requestPDFPreview

    @Environment(\.showLibraryHistory) private var showLibraryHistory

    @Environment(\.showLibraryDetails) private var showLibraryDetails

    @Environment(\.showLibraryTags) private var showLibraryTags

    @Query private var pdfFiles: [PDFFile]
    
    @Query private var pdfTags: [PDFTag]

    @Query private var storageSettings: [StorageSettings]

    private var moveDeletedFilesToTrash: Bool {
        storageSettings.first?.moveDeletedFilesToTrash ?? true
    }
    
    private var libraryContentState: LibraryContentState {
        libraryContentService.state
    }

    
    private struct PDFRow: Identifiable {
        let pdfFile: PDFFile
        
        let title: String

        var id: SnapshotHistoryService.GroupID {
            SnapshotHistoryService.GroupID(pdfFile)
        }
    }

    var body: some View {
        let existingFiles = existingPDFFiles
        
        let rows = displayedPDFRows(existingFiles)

        return Group {
            if libraryViewState.selectedPDFFile == nil {
                libraryContentView(existingFiles, rows)
            } else {
                pdfView()
            }
        }
        .onDisappear {
            libraryPDFFileMonitor.stop()

            libraryViewState.cancelOpeningPDF()
            
            libraryViewState.cancelTranslation()
        }
        .onChange(of: availableTagNames) {
            _, names in
            
            if case .tag(let selectedName) = libraryViewState.selectedTag, names.contains(selectedName) == false {
                libraryViewState.selectedTag = .all
            }
            
        }
        .onChange(of: rows.map { $0.pdfFile.persistentModelID }) {
            
            if libraryViewState.selectedPDFRowID != nil, selectedPDFRow(existingFiles, rows) == nil {
                libraryViewState.selectedPDFRowID = nil
            }
            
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
            
            if showLibraryTags {
                tagSidebar()
            }

            VStack {
                searchControlsView()

                favoriteFilterView()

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

                HStack {
                    
                    // Import PDF files
                    Button("Import PDFs…") {
                        LibraryViewService.importPDFs(libraryViewState, modelContext, librarySyncService)
                    }
                    .disabled(librarySyncService.isImportingPDFs)

                    // isImportingPDFs
                    if librarySyncService.isImportingPDFs {
                        ProgressView("Importing PDFs…").controlSize(.small)
                    }

                    // Export PDF file
                    Button("Export PDF…") {
                        
                        if let selectedPDF {
                            LibraryViewService.exportPDF(libraryViewState, selectedPDF, modelContext, librarySyncService)
                        }
                        
                    }
                    .disabled(selectedPDF == nil)

                    Spacer()
                }
                .padding(.horizontal)

                pdfListView(pdfFiles, rows)
                
                // Details
                if showLibraryDetails, let selectedPDF, let snapshotHistoryViewState {
                    
                    Divider()
                    
                    pdfMetadataView(selectedPDF, snapshotHistoryViewState)
                    
                }
                
            }
            .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)

            if showLibraryHistory {
                snapshotHistorySidebar(snapshotHistoryViewState)
            }
        }
    }

    private func snapshotHistorySidebar(_ snapshotHistoryViewState: SnapshotHistoryViewState?) -> some View {
        Group {
            
            if let snapshotHistoryViewState {
            
                SnapshotHistoryView(snapshotHistoryViewState, .sidebar) {
                    pdfFile in

                    libraryViewState.selectSnapshotVersion(pdfFile)
                }
                
                
            } else {
                VStack(alignment: .leading, spacing: 8) {
                
                    Text("Version History")
                        .font(.headline)

                    Text("Select a PDF to see its version history.")
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                
            }
            
        }
        .frame(minWidth: 215, idealWidth: 250, maxWidth: 304, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        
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

    private var availableTags: [PDFTag] {
        
        let existingFileIDs = Set(existingPDFFiles.map(\.persistentModelID))

        return pdfTags.filter {
            tag in
            
            tag.pdfFiles.contains {
                existingFileIDs.contains($0.persistentModelID)
            }
            
        }
        .sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private var availableTagNames: [String] {
        availableTags.map(\.normalizedName)
    }
    
    private func displayedPDFRows(_ pdfFiles: [PDFFile]) -> [PDFRow] {
        
        SnapshotHistoryService.groups(pdfFiles).compactMap {
            versions in
            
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

            return PDFRow(pdfFile: selectedVersion ?? pdfFile, title: title)
        }
    }

    private func matchesLibraryFilters(_ pdfFile: PDFFile, _ title: String) -> Bool {

        guard !libraryViewState.showFavoritesOnly || pdfFile.isFavorite == true else {
            return false
        }

        let selectedTag = showLibraryTags ? libraryViewState.selectedTag : .all
        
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

    private func tagSidebar() -> some View {
        
        List(selection: $libraryViewState.selectedTag) {
            Section("Tags") {
        
                Label("All PDFs", systemImage: "square.stack")
                    .tag(LibraryViewState.TagSelection.all)

                Label("Untagged", systemImage: "tag.slash")
                    .tag(LibraryViewState.TagSelection.untagged)

                ForEach(availableTags) {
                    tag in
                    
                    Label(tag.name, systemImage: "tag")
                        .tag(LibraryViewState.TagSelection.tag(tag.normalizedName))
                }
                
            }
            
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(minWidth: 165, idealWidth: 205, maxWidth: 260)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func searchControlsView() -> some View {
        ViewThatFits(in: .horizontal) {
            
            HStack(spacing: 8) {
            
                searchTextFieldView()
                    .frame(minWidth: 160, maxWidth: .infinity)

                searchTextModeView()
                    .fixedSize(horizontal: true, vertical: false)
            
            }

            VStack(alignment: .leading, spacing: 8) {
                searchTextFieldView()

                searchTextModeView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.top, 10)
    }

    private func searchTextFieldView() -> some View {
        TextField("Search", text: $libraryViewState.searchText)
            .textFieldStyle(.roundedBorder)
    }

    private func searchTextModeView() -> some View {
        Picker("Search mode", selection: $libraryViewState.selectedSearchMode) {
            ForEach(LibrarySearchMode.allCases, id: \.self) {
                searchMode in
                
                Text(searchMode.title)
                    .tag(searchMode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func favoriteFilterView() -> some View {
        
        Picker("Favorite filter", selection: $libraryViewState.showFavoritesOnly) {
            Text("All").tag(false)

            Text("Favorite").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        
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
                
                pdfRowMenu(row.pdfFile)
                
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
            if libraryViewState.showFavoritesOnly, rows.isEmpty {
                Text("No favorite PDFs found.")
                    .foregroundStyle(.secondary)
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

        return VStack(alignment: .leading, spacing: 6) {
            
            HStack(spacing: 8) {
                Text(row.title)

                Spacer(minLength: 0)

                favoriteButton(pdfFile)
            }

            if libraryViewState.downloadingPDFs.contains(pdfFile.persistentModelID) {
                
                Text("Downloading from iCloud…").font(.caption).foregroundStyle(.secondary)
                
            } else if pdfFile.syncRelativePath != nil, libraryViewState.fileAvailability(pdfFile) != .available {
                
                Text("In iCloud — open or preview to download").font(.caption).foregroundStyle(.secondary)
                
            }

            if pdfFile.tags.isEmpty == false {
                HStack(spacing: 6) {
                    ForEach(rowTags(pdfFile)) {
                        tag in
                        
                        PDFTagBadge(tag.name)
                    }

                    if pdfFile.tags.count > rowTags(pdfFile).count {
                        
                        Text("+\(pdfFile.tags.count - rowTags(pdfFile).count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            
            Button("Delete", role: .destructive) {
                LibraryViewService.requestDeletion(libraryViewState, modelContext, pdfFile, librarySyncService)
            }

            Button("Copy File Path") {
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
        }
        .buttonStyle(.borderless)
        .help(action)
        .accessibilityLabel(Text(action))
    }

    @ViewBuilder
    private func pdfRowMenu(_ pdfFile: PDFFile) -> some View {
        
        Button("Open PDF") {
            LibraryViewService.openPDF(libraryViewState, modelContext, pdfFile, librarySyncService)
        }

        Button("Preview") {
            guard let requestPDFPreview else {
                return
            }

            requestPDFPreview( PDFPreviewRequest(pdfFile, storageSettings.first) )

            openWindow(id: PDFPreviewView.windowID)
        }
        .disabled(requestPDFPreview == nil)
        
        // <Edit, Export, CopyFilePath, Delete Buttons>
        Button("Edit Tags…") {
            editTags(pdfFile)
        }

        Button("Export PDF…") {
            LibraryViewService.exportPDF(libraryViewState, pdfFile, modelContext, librarySyncService)
        }

        Button("Copy File Path") {
            LibraryViewService.copyFilePath(libraryViewState, pdfFile)
        }

        Button("Delete", role: .destructive) {
            LibraryViewService.requestDeletion(libraryViewState, modelContext, pdfFile, librarySyncService)
        }
        // </Edit, Export, CopyFilePath, Delete Buttons>
    }

    func pdfView() -> some View{
        
        VStack(spacing: 8){
            if let selectedPDFFile = libraryViewState.selectedPDFFile{
                
                let snapshotHistoryViewState = SnapshotHistoryViewService.makeState(selectedPDFFile, existingPDFFiles)

                let title = displayFileName(selectedPDFFile, snapshotHistoryViewState)

                HStack {
                    // <Back, Translation Buttons>
                    Button("Back",action: {
                        LibraryViewService.closeDisplayedPDF(libraryViewState)
                    })
                    
                    Menu("Translation") {
                        Button("Japanese") {
                            LibraryViewService.startTranslation(libraryViewState,.japanese)
                        }

                        Button("English") {
                            LibraryViewService.startTranslation(libraryViewState,.english)
                        }
                    }
                    .disabled(libraryViewState.isTranslating || libraryViewState.displayedPDFData == nil)
                    // </Back, Translation Buttons>
                    
                    Text(title)
                        .lineLimit(1)
                    
                    Spacer()
                    
                    // History
                    if snapshotHistoryViewState.hasHistory {
                        
                        Button("History") {
                            libraryViewState.showSnapshotHistory = true
                        }
                        .popover(isPresented: $libraryViewState.showSnapshotHistory) {
                            SnapshotHistoryView(snapshotHistoryViewState, .popover) {
                                pdfFile in

                                SnapshotHistoryViewService.openVersion(libraryViewState, modelContext, pdfFile, librarySyncService)
                            }
                        }
                        
                    }
                    
                    // <Export, Edit Tags, Delete Buttons>
                    Button("Export PDF…") {
                        LibraryViewService.exportPDF(libraryViewState, selectedPDFFile, modelContext, librarySyncService)
                    }

                    Button("Edit Tags") {
                        editTags(selectedPDFFile)
                    }
                    
                    Button("Delete", role: .destructive,action: {
                        LibraryViewService.requestDeletion(libraryViewState, modelContext, selectedPDFFile, librarySyncService, allVersions: false)
                    })
                    // </Export, Edit Tags, Delete Buttons>
                    
                }
                .padding(.horizontal)
                .padding(.top, 8)
                
                ZStack(alignment: .trailing) {
                    
                    LibraryPDFView(selectedPDFFile.resolvedURL,libraryViewState)

                    TranslationResultView(
                        text: libraryViewState.translatedText, close: {
                            libraryViewState.isTranslationPresented = false
                        }
                    )
                    .frame(width: 500)
                    .background(.background)
                    .opacity(libraryViewState.isTranslationPresented ? 1 : 0)
                    .allowsHitTesting(libraryViewState.isTranslationPresented)
                    .accessibilityHidden(libraryViewState.isTranslationPresented == false)
                }
            }
            
        }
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
        }.prefix(5))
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

                Button("Close", action: close)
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

    LibraryView()
        .environmentObject(libraryContentService)
        .environmentObject(librarySyncService)
}
