import Foundation
import Combine
import Translation
import SwiftData

@MainActor
final class LibraryViewState:ObservableObject{

    enum TagSelection: Hashable {
        case all
        case untagged
        case tag(String)
    }
    
    
    enum AlertContent: Identifiable {
        case error(AppError)
        
        case importSummary(title: String, message: String, destination: URL?, id: UUID = UUID())

        var id: UUID {
            
            switch self {
            
            case .error(let error):
                error.id
            
            case .importSummary(_, _, _, let id):
                id
            }
        
        }
        
    }

    struct FileSource: Equatable {
        let id: PersistentIdentifier
        
        let url: URL
        
        let bookmarkData: Data?
        
        let syncRelativePath: String?

        init(_ pdfFile: PDFFile) {
            id = pdfFile.persistentModelID
        
            url = pdfFile.url
            
            bookmarkData = pdfFile.bookmarkData
            
            syncRelativePath = pdfFile.syncRelativePath
        }
    }

    struct FileLocation: Equatable {
        let source: FileSource
        
        let url: URL
        
        let availability: FileIO.Availability
    }
    
    
    struct TranslationRequest: Identifiable {
        let id = UUID()
        
        let pdfFileID: PersistentIdentifier
        
        let url: URL
        
        let pageIndex: Int
        
        let data: Data?
        
        let version: UUID
        
        let configuration: TranslationSession.Configuration
        
        var text: String?
    }

    
    @Published private(set) var fileLocations: [PersistentIdentifier: FileLocation] = [:]

    @Published private(set) var displayedPDFData: Data?

    @Published private(set) var displayedPDFVersion = UUID()
    
    @Published private(set) var translationRequest: TranslationRequest?
    
    @Published private(set) var selectedSnapshotVersionID: PersistentIdentifier?
    
    @Published var alertContent: AlertContent?

    @Published var tagEditorPDFFile: PDFFile?
    
    @Published var selectedSearchMode: LibrarySearchMode = .all

    @Published var selectedTag: TagSelection = .all
    
    @Published var errorTitle = "Library Operation Could Not Be Completed"

    @Published var pendingDeletionPDFFiles: [PDFFile] = []

    @Published var downloadingPDFs: Set<PersistentIdentifier> = []
    
    @Published var pendingSavedPDFURL: URL?
    
    @Published var searchText:String = String()
    
    @Published  var translatedText = String()
    
    @Published  var isTranslating = false
    
    @Published  var isTranslationPresented = false
    
    @Published var showSnapshotHistory = false

    @Published var showDeleteConfirmation = false
    
    @Published var showFavoritesOnly = false

    
    @Published var selectedPDFFile: PDFFile? {
        didSet {
            if oldValue?.persistentModelID != selectedPDFFile?.persistentModelID {
                cancelOpeningPDF()
                cancelTranslation()
                currentPageIndex = 0
                displayedPDFData = nil
                displayedPDFURL = nil
                displayedPDFFingerprint = nil
                displayedPDFVersion = UUID()
            }
        }
    }
    
    @Published var currentPageIndex = 0 {
        didSet {
            if oldValue != currentPageIndex, isTranslating || isTranslationPresented {
                cancelTranslation()
            }
        }
    }
    
    @Published var selectedPDFRowID: PersistentIdentifier? {
        didSet {
            if oldValue != selectedPDFRowID, selectedSnapshotVersionID != nil {
                selectedSnapshotVersionID = nil
            }
        }
    }
    
    var appError: AppError? {
        get {
            guard case .error(let error)? = alertContent else {
                return nil
            }

            return error
        }
        
        set {
            if let newValue {
                alertContent = .error(newValue)
            } else if appError != nil {
                alertContent = nil
            }
        }
    }
    
    

    private(set) var displayedPDFFingerprint: String?

    private(set) var displayedPDFURL: URL?
    
    private var openRequestID: UUID?

    var openPDFTask: Task<Void, Never>?
    
    var translationPreparationTask: Task<Void, Never>?
    
    let libraryTagEditorViewState = LibraryTagEditorViewState()
    
    func beginTranslation(_ pdfFile: PDFFile, _ translationLanguage: TranslationLanguage) -> TranslationRequest {
        cancelTranslation()
        
        let request = TranslationRequest( pdfFileID: pdfFile.persistentModelID, url: pdfFile.resolvedURL, pageIndex: currentPageIndex, data: displayedPDFData, version: displayedPDFVersion, configuration: TranslationSession.Configuration(source: translationLanguage.opposite.localeLanguage, target: translationLanguage.localeLanguage, preferredStrategy: .lowLatency ) )
        
        translationRequest = request
        
        isTranslating = true
        
        return request
    }

    func isCurrentTranslation(_ translationRequest: TranslationRequest) -> Bool {
        
        self.translationRequest?.id == translationRequest.id && selectedPDFFile?.persistentModelID == translationRequest.pdfFileID && displayedPDFVersion == translationRequest.version
        
    }

    func prepareTranslation(_ text: String,  for  translationRequest: TranslationRequest) {
        
        guard isCurrentTranslation(translationRequest) else {
            return
        }
        
        var prepared = translationRequest
        
        prepared.text = text
        
        self.translationRequest = prepared
    }

    func completeTranslation(_ text: String, for translationRequest: TranslationRequest) {
        
        guard isCurrentTranslation(translationRequest) else {
            return
        }
        
        translatedText = text
        
        isTranslationPresented = true
        
        finishTranslation(translationRequest)
    }

    func finishTranslation(_ translationRequest: TranslationRequest) {
        
        guard isCurrentTranslation(translationRequest) else {
            return
        }
        
        self.translationRequest = nil
        
        translationPreparationTask = nil
        
        isTranslating = false
    }

    func cancelTranslation() {
        
        translationPreparationTask?.cancel()
        
        translationPreparationTask = nil
        
        translationRequest = nil
        
        isTranslating = false
        
        isTranslationPresented = false
        
        translatedText = String()
    }

    func resetFilters() {
        searchText = String()

        selectedSearchMode = .all

        showFavoritesOnly = false

        selectedTag = .all
    }

    func showSavedPDF(_ url: URL) {
        cancelOpeningPDF()

        selectedPDFFile = nil

        selectedPDFRowID = nil

        resetFilters()

        pendingSavedPDFURL = url
    }

    func selectSnapshotVersion(_ pdfFile: PDFFile, matchesFilters: Bool = true) {
        
        cancelOpeningPDF()

        if !matchesFilters {
            resetFilters()
        }

        selectedPDFRowID = pdfFile.persistentModelID

        selectedSnapshotVersionID = pdfFile.persistentModelID
        
    }

    func beginOpeningPDF() -> UUID {
        cancelOpeningPDF()

        let request = UUID()

        openRequestID = request

        return request
    }

    func isCurrentOpenRequest(_ request: UUID) -> Bool {
        openRequestID == request
    }

    func completeOpeningPDF(_ pdfFile: PDFFile, for request: UUID) {
        guard isCurrentOpenRequest(request) else {
            return
        }

        finishOpeningPDF(request)

        selectedPDFRowID = pdfFile.persistentModelID

        selectedPDFFile = pdfFile
    }

    func finishOpeningPDF(_ request: UUID) {
        guard isCurrentOpenRequest(request) else {
            return
        }

        openRequestID = nil

        openPDFTask = nil

        downloadingPDFs.removeAll()
    }

    func cancelOpeningPDF() {
        openRequestID = nil

        openPDFTask?.cancel()

        openPDFTask = nil

        downloadingPDFs.removeAll()
    }

    func displayPDF(_ data: Data, _ url: URL, _ fingerprint: String) {
        guard selectedPDFFile?.resolvedURL == url else {
            return
        }

        guard displayedPDFURL != url || displayedPDFFingerprint != fingerprint else {
            return
        }

        cancelTranslation()

        displayedPDFURL = url

        displayedPDFFingerprint = fingerprint

        displayedPDFData = data

        displayedPDFVersion = UUID()
    }

    func presentTagEditor(_ pdfFile: PDFFile) {
    
        libraryTagEditorViewState.prepare(pdfFile)
        
        tagEditorPDFFile = pdfFile
    }

    func updateFileLocations(_ fileLocations: [PersistentIdentifier: FileLocation]) {
        if self.fileLocations != fileLocations {
            self.fileLocations = fileLocations
        }
    }

    func updateFileLocation(_ fileLocation: FileLocation) {
        let id = fileLocation.source.id
        
        if fileLocations[id] != fileLocation {
            fileLocations[id] = fileLocation
        }
        
    }

    func fileURL(_ pdfFile: PDFFile) -> URL {
        fileLocation(pdfFile)?.url ?? pdfFile.url
    }

    func fileAvailability(_ pdfFile: PDFFile) -> FileIO.Availability {
        fileLocation(pdfFile)?.availability ?? .unavailable
    }

    func closeTagEditor() {
    
        tagEditorPDFFile = nil
        
        libraryTagEditorViewState.clear()
    }
    
    private func fileLocation(_ pdfFile: PDFFile) -> FileLocation? {
        guard let fileLocation = fileLocations[pdfFile.persistentModelID], fileLocation.source == FileSource(pdfFile) else {
            return nil
        }

        return fileLocation
    }
    
    
}
