import Foundation
import SwiftData
import AppKit
import Translation
import WebSnapshotCrypto

@MainActor
final class LibraryViewService {

    static func toggleFavorite(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ pdfFile: PDFFile) {

        let previousValue = pdfFile.isFavorite

        pdfFile.isFavorite = previousValue != true

        do {
            
            try modelContext.save()
            
        } catch {
            pdfFile.isFavorite = previousValue

            handle(error, "Favorite Could Not Be Updated", "Update PDF favorite", libraryViewState)
        }
    }
    
    static func importPDFs(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ librarySyncService: LibrarySyncService) {

        guard !librarySyncService.isImportingPDFs, let selectedURLs = importPDFsPanel(), !selectedURLs.isEmpty else {
            return
        }

        do {
            
            // beginPDFImport
            try librarySyncService.beginPDFImport()
            
        } catch {
            handle(error, "PDFs Could Not Be Imported", "Import PDFs", libraryViewState)
            return
        }

        let accessingURLs = selectedURLs.filter {
            $0.startAccessingSecurityScopedResource()
        }

        Task {
            
            defer {
                
                // stopAccessingSecurityScopedResource
                for url in accessingURLs {
                    url.stopAccessingSecurityScopedResource()
                }

                librarySyncService.endPDFImport()
            }

            let (sourceURLs, readFailures) = await Task.detached(priority: .userInitiated) {
                Self.pdfsToImport(selectedURLs)
            }.value

            let failures = importReadFailures(readFailures)

            guard !sourceURLs.isEmpty else {
                showImportSummary(libraryViewState, 0, 0, failures)
                return
            }

            let directory: URL

            do {

                guard let destination = try importDirectory(modelContext, librarySyncService) else {
                    return
                }

                directory = destination
            } catch {
                handle(error, "PDFs Could Not Be Imported", "Import PDFs", libraryViewState)
                return
            }

            await importSelectedPDFs(libraryViewState, modelContext, sourceURLs, directory, librarySyncService, failures: failures)
        }
    }

    static func importSelectedPDFs(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ sourceURLs: [URL], _ directory: URL, _ librarySyncService: LibrarySyncService, failures: [String] = []) async {
        
        let accessID = librarySyncService.crypto.accessID

        var failures = failures
        
        var importedURLs: [URL] = []

        for sourceURL in sourceURLs {
        
            guard !Task.isCancelled, librarySyncService.crypto.accessID == accessID else {
                return
            }

            do {
                let url = try await LibraryService.importPDFInBackground(sourceURL, directory, modelContext, librarySyncService, importAccessID: accessID)

                importedURLs.append(url)
                
            } catch is CancellationError {
                
                return
            } catch {
                
                recordImportFailure(error, sourceURL, "Import PDF", &failures)
            }
        }

        showImportSummary(libraryViewState, importedURLs.count, sourceURLs.count, failures, importedURLs.last)
    }

    
    static func convertPDF(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ pdfFile: PDFFile, _ librarySyncService: LibrarySyncService) {
        
        let decrypting = pdfFile.isEncrypted

        Task {
            @MainActor in

            do {
                guard let settings = try LibrarySyncSettings.settings(modelContext), !pdfFile.isDeleted,
                      pdfFile.modelContext === modelContext, pdfFile.isEncrypted == decrypting else {
                    return
                }

                let conversion = try PDFConversionService(pdfFile, settings, librarySyncService)

                guard confirmConversion(conversion) else {
                    return
                }

                try librarySyncService.requireNoPDFImport()

                librarySyncService.convertingPDFID = pdfFile.persistentModelID

                defer {
                    librarySyncService.convertingPDFID = nil

                    if !pdfFile.isDeleted, pdfFile.modelContext != nil {
                        libraryViewState.updateFileLocation(fileLocation(pdfFile))
                    }
                }

                let prompt: PDFPasswordPrompt = decrypting ? .decrypt : .encrypt

                try await conversion.convert(pdfFile, modelContext, settings, librarySyncService) {
                    retry in

                    try prompt.request(conversion.fileName, retry: retry)
                }

                libraryViewState.appError = nil
                
            } catch is CancellationError {
                return
            } catch {
                handle(error, "PDF Conversion Needs Attention", "Convert library PDF", libraryViewState)
            }
        }
    }

    
    static func exportPDF(_ libraryViewState: LibraryViewState, _ pdfFile: PDFFile, _ modelContext: ModelContext, _ librarySyncService: LibrarySyncService) {
        
        guard !pdfFile.isEncrypted else {
            libraryViewState.appError = .error("Export is unavailable for encrypted PDFs.")
        
            return
        }

        let sourceURL = pdfFile.resolvedURL

        guard let destinationURL = exportPDFPanel(sourceURL.lastPathComponent) else {
            return
        }

        do {
            let settings = try LibrarySyncSettings.settings(modelContext)

            try StorageSettingsService.requireFixedOwnership(for: [destinationURL], settings, librarySyncService)

            try LibraryService.exportPDF(sourceURL,  destinationURL)

            libraryViewState.appError = nil

        } catch {

            handle(error, "PDF Could Not Be Exported", "Export PDF", libraryViewState, sourceURL)

        }
    }
    
    static func importPDFs(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ selectedURLs: [URL], _ destinationDirectory: URL, _ librarySyncService: LibrarySyncService) {

        guard !selectedURLs.isEmpty else {
            return
        }

        do {
            try librarySyncService.beginPDFImport()
        } catch {
            handle(error, "PDFs Could Not Be Imported", "Import PDFs", libraryViewState)
            return
        }

        let accessingURLs = selectedURLs.filter {
            $0.startAccessingSecurityScopedResource()
        }

        defer {
            for url in accessingURLs {
                url.stopAccessingSecurityScopedResource()
            }

            librarySyncService.endPDFImport()
        }

        let (sourceURLs, readFailures) = pdfsToImport(selectedURLs)

        var failures = importReadFailures(readFailures)

        var importedURLs: [URL] = []

        for sourceURL in sourceURLs {
            do {
                let url = try LibraryService.importPDF(sourceURL, destinationDirectory, modelContext, librarySyncService)

                importedURLs.append(url)
            } catch {
                recordImportFailure(error, sourceURL, "Import PDF", &failures)
            }
        }

        showImportSummary(libraryViewState, importedURLs.count, sourceURLs.count, failures, importedURLs.last)
    }
    
    static func openImportedPDF(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ destination: URL, _ librarySyncService: LibrarySyncService) {
        
        do {
            
            let url = destination.standardizedFileURL

            let pdfFile = try modelContext.fetch(FetchDescriptor<PDFFile>()).first {
                !$0.isDeleted && $0.url.standardizedFileURL == url
            }

            guard let pdfFile else {
                throw AppError.notFound("The imported PDF could not be found in the library.")
            }

            openPDF(libraryViewState, modelContext, pdfFile, librarySyncService)
            
        } catch {
            handle(error, "PDF Could Not Be Opened", "Open imported PDF", libraryViewState, destination)
        }
    }
    
    
    static func startTranslation(_ libraryViewState: LibraryViewState, _ targetLanguage: TranslationLanguage) {

        guard let selectedPDFFile = libraryViewState.selectedPDFFile, libraryViewState.displayedPDFData != nil else {
            return
        }

        libraryViewState.appError = nil

        let request = libraryViewState.beginTranslation(selectedPDFFile, targetLanguage)

        libraryViewState.translationPreparationTask = Task {
            @MainActor in

            do {
                try Task.checkCancellation()

                guard let data = request.data else {
                    return
                }

                let text = try await PDFContentService().text(data, pageIndex: request.pageIndex)

                guard !text.isEmpty else {
                    throw AppError.textRecognitionFailed("No text was found on the displayed PDF page.")
                }

                try Task.checkCancellation()

                libraryViewState.prepareTranslation(text, for: request)
            } catch {
                guard libraryViewState.isCurrentTranslation(request) else {
                    return
                }

                libraryViewState.finishTranslation(request)

                if selectedPDFFile.availability == .missing {
                    closeMissingPDF(libraryViewState)
                }

                handle(error, "Text Could Not Be Prepared", "Prepare PDF text", libraryViewState, request.url)
            }
        }
    }

    static func translate(_ libraryViewState: LibraryViewState,_ translationSession: TranslationSession,_ translationRequest: LibraryViewState.TranslationRequest) async {

        guard let text = translationRequest.text, libraryViewState.isCurrentTranslation(translationRequest), !Task.isCancelled else {
            return
        }

        do {
            let translated = try await Translation.translate(translationSession, text)

            try Task.checkCancellation()

            libraryViewState.completeTranslation(translated, for: translationRequest)
        } catch {
            guard libraryViewState.isCurrentTranslation(translationRequest) else {
                return
            }

            handle(error, "Translation Could Not Be Completed", "Translate PDF text", libraryViewState, translationRequest.url)

            libraryViewState.finishTranslation(translationRequest)
        }
    }

    static func requestDeletion(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ pdfFile: PDFFile, _ librarySyncService: LibrarySyncService, allVersions: Bool = true) {
        
        guard pdfFile.modelContext === modelContext, !pdfFile.isDeleted else {
            return
        }

        do {
            
            // settings
            let settings = try LibrarySyncSettings.settings(modelContext)

            // versions
            let versions: [PDFFile]

            if allVersions {
                let pdfFiles = try modelContext.fetch(FetchDescriptor<PDFFile>()).filter {
                    !$0.isDeleted
                }

                versions = SnapshotHistoryService.versions(pdfFile, pdfFiles).map(\.pdfFile)
            } else {
                versions = [pdfFile]
            }

            if settings?.confirmBeforeDeleting ?? true {
                libraryViewState.pendingDeletionPDFFiles = versions

                libraryViewState.showDeleteConfirmation = true
            } else {
                deleteRequestedPDFs(libraryViewState, modelContext, versions, librarySyncService)
            }
            
        } catch {
            handle(error, "PDF Could Not Be Deleted", "Prepare PDF deletion", libraryViewState, pdfFile.resolvedURL)
        }
    }

    static func confirmDeletion(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ librarySyncService: LibrarySyncService) {
        
        let pdfFiles = libraryViewState.pendingDeletionPDFFiles

        libraryViewState.pendingDeletionPDFFiles = []

        libraryViewState.showDeleteConfirmation = false

        deleteRequestedPDFs(libraryViewState, modelContext, pdfFiles, librarySyncService)
    }
    
    static func copyFilePath(_ libraryViewState: LibraryViewState, _ pdfFile: PDFFile) {

        let resolvedURL = pdfFile.resolvedURL

        do {
            if FileIO.exists(resolvedURL) == false {
                throw AppError.notFound("The PDF file could not be found.")
            }

            let pasteboard = NSPasteboard.general

            pasteboard.clearContents()

            guard pasteboard.setString(resolvedURL.path, forType: .string) else {
                throw AppError.system("The file path could not be copied.")
            }

            libraryViewState.appError = nil
        } catch {
            handle(error, "File Path Could Not Be Copied", "Copy PDF path", libraryViewState, resolvedURL)
        }
    }

    static func synchronizeLibraryFiles(_ libraryViewState: LibraryViewState,_ modelContext: ModelContext,_ libraryPDFFileMonitor: LibraryPDFFileMonitor, _ librarySyncService: LibrarySyncService, _ change: LibraryPDFFileMonitor.Change? = nil, libraryContentService: LibraryContentService? = nil) {

        do {
            let isSyncing = try librarySyncService.librarySyncState.isSwitching || LibrarySyncService.isEnabled(modelContext)
            
            if !isSyncing, let change, change.wasModified, FileIO.exists(change.url), let pdfFile = modelContext.model(for: change.fileID) as? PDFFile, pdfFile.modelContext != nil, !pdfFile.isDeleted {
                
                libraryViewState.updateFileLocation(fileLocation(pdfFile))
                
                if libraryViewState.selectedPDFFile?.persistentModelID == change.fileID {
                    refreshDisplayedPDF(libraryViewState)
                }
                
                if let libraryContentService {
                    Task {
                        await libraryContentService.index([pdfFile], modelContext, pruneFailures: false)
                    }
                }
                
                return
            }
            
            let pdfFiles = try modelContext.fetch(FetchDescriptor<PDFFile>())

            defer {
                refreshFileLocations(libraryViewState, pdfFiles.filter {
                    !$0.isDeleted && $0.modelContext != nil
                })
            }

            if isSyncing {

                libraryPDFFileMonitor.stop()

                if let selected = libraryViewState.selectedPDFFile, selected.isDeleted || selected.modelContext == nil {
                    closeMissingPDF(libraryViewState)
                }

                return
            }

            let confirmedDeletedFileIDs: Set<PersistentIdentifier>

            if let change {
                confirmedDeletedFileIDs = change.wasDeleted && FileIO.exists(change.url) == false ? [change.fileID] : []

                if let selectedPDFFile = libraryViewState.selectedPDFFile, selectedPDFFile.persistentModelID == change.fileID, selectedPDFFile.availability == .missing || confirmedDeletedFileIDs.contains(change.fileID) {

                    closeMissingPDF(libraryViewState)

                }

            } else {
                confirmedDeletedFileIDs = []

                if libraryViewState.selectedPDFFile?.availability == .missing {
                    closeMissingPDF(libraryViewState)
                }
            }

            try LibraryService.deleteMissingFiles(modelContext, pdfFiles, librarySyncService, confirmedDeletedFileIDs)

            let existingPDFFiles = pdfFiles.filter {
                !$0.isDeleted && $0.modelContext != nil
            }

            libraryPDFFileMonitor.sync(existingPDFFiles) { [weak libraryViewState, weak libraryPDFFileMonitor] change in

                guard let libraryViewState, let libraryPDFFileMonitor else {
                    return
                }

                synchronizeLibraryFiles(libraryViewState, modelContext, libraryPDFFileMonitor, librarySyncService, change, libraryContentService: libraryContentService)
            }
            
            if let selectedPDFFile = libraryViewState.selectedPDFFile,
               
                change?.fileID == selectedPDFFile.persistentModelID || (change == nil && libraryPDFFileMonitor.isMonitoring(selectedPDFFile.persistentModelID)) {
             
                refreshDisplayedPDF(libraryViewState)
            }

        } catch {
            handle(error, "Library Could Not Be Synchronized", "Synchronize PDF library", libraryViewState, change?.url)
        }
    }
    
    
    static func openPDF(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ pdfFile: PDFFile, _ librarySyncService: LibrarySyncService) {

        let request = libraryViewState.beginOpeningPDF()
        
        // isEncrypted
        if pdfFile.isEncrypted {
            libraryViewState.openPDFTask = Task {
                @MainActor in

                defer {
                    libraryViewState.finishOpeningPDF(request)
                }

                do {
                    
                    guard let settings = try LibrarySyncSettings.settings(modelContext) else {
                        throw CryptoConfigurationFileError.missing
                    }

                    let accessID = librarySyncService.crypto.accessID
                    
                    let fileName = pdfFile.displayFileName ?? pdfFile.url.lastPathComponent

                    let result = try await librarySyncService.crypto.decrypt(pdfFile, settings, librarySyncService) {
                        retry in

                        try PDFPasswordPrompt.open.request(fileName, retry: retry)
                    }

                    guard libraryViewState.isCurrentOpenRequest(request), !Task.isCancelled,
                          librarySyncService.crypto.accessID == accessID, !librarySyncService.crypto.isBusy else {
                        return
                    }

                    libraryViewState.completeOpeningPDF(pdfFile, for: request)
                    
                    libraryViewState.displayPDF(result.data, result.url, result.fingerprint)
                    
                } catch is CancellationError {
                    
                    return
                    
                } catch {
                    
                    guard libraryViewState.isCurrentOpenRequest(request), !Task.isCancelled else {
                        return
                    }

                    libraryViewState.errorTitle = "Encrypted PDF Could Not Be Opened"
                    
                    libraryViewState.appError = error as? AppError ?? .error(error.localizedDescription)
                }
            }

            return
        }

        if pdfFile.syncRelativePath != nil {

            let id = pdfFile.persistentModelID

            libraryViewState.downloadingPDFs.insert(id)

            libraryViewState.openPDFTask = Task {
                @MainActor in

                defer {
                    libraryViewState.finishOpeningPDF(request)
                }

                do {
                    try await librarySyncService.download(pdfFile, modelContext)

                    guard libraryViewState.isCurrentOpenRequest(request), !Task.isCancelled, !pdfFile.isDeleted, pdfFile.modelContext != nil, !librarySyncService.librarySyncState.isSwitching else {
                        return
                    }

                    libraryViewState.completeOpeningPDF(pdfFile, for: request)

                    refreshDisplayedPDF(libraryViewState)

                } catch {

                    guard libraryViewState.isCurrentOpenRequest(request), !Task.isCancelled else {
                        return
                    }

                    libraryViewState.errorTitle = "PDF Could Not Be Downloaded"

                    libraryViewState.appError = AppError(error)
                }

            }

            return

        }

        libraryViewState.completeOpeningPDF(pdfFile, for: request)

        refreshDisplayedPDF(libraryViewState)

    }

    static func closeDisplayedPDF(_ libraryViewState: LibraryViewState) {
        let request = libraryViewState.beginOpeningPDF()

        libraryViewState.cancelTranslation()

        Task {
            @MainActor in

            await Task.yield()

            guard libraryViewState.isCurrentOpenRequest(request) else {
                return
            }

            libraryViewState.finishOpeningPDF(request)

            libraryViewState.selectedPDFFile = nil
        }
    }

    static func synchronizeLibraryFilesAfterViewUpdate(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ libraryPDFFileMonitor: LibraryPDFFileMonitor,  _ librarySyncService: LibrarySyncService, _ libraryContentService: LibraryContentService? = nil) async {
        
        do {
            try await Task.sleep(nanoseconds: 50_000_000)
        } catch {
            return
        }

        synchronizeLibraryFiles(libraryViewState, modelContext, libraryPDFFileMonitor, librarySyncService, libraryContentService: libraryContentService)
    }

    static func refreshDisplayedPDF(_ libraryViewState: LibraryViewState) {
        guard let pdfFile = libraryViewState.selectedPDFFile else {
            return
        }

        guard !pdfFile.isDeleted, pdfFile.modelContext != nil else {
            closeMissingPDF(libraryViewState)
            return
        }

        let url = pdfFile.resolvedURL

        let accessing = url.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
        
            let fingerprint = try PDFContentService.fingerprint(url)

            guard libraryViewState.displayedPDFURL != url || libraryViewState.displayedPDFFingerprint != fingerprint else {
                return
            }

            if pdfFile.isEncrypted {
                libraryViewState.selectedPDFFile = nil
                
                throw AppError.error("This encrypted PDF changed. Open it again to verify its contents.")
            }

            let data = try Data(contentsOf: url)

            guard try PDFContentService.fingerprint(url) == fingerprint else {
                return
            }

            libraryViewState.displayPDF(data, url, fingerprint)
        } catch {
            
            if pdfFile.availability == .missing {
                closeMissingPDF(libraryViewState)
            }

            if libraryViewState.appError == nil {
                handle(error, "PDF Could Not Be Opened", "Refresh displayed PDF", libraryViewState, url)
            }
        }
    }

    private static func confirmConversion(_ conversion: PDFConversionService) -> Bool {
        let alert = NSAlert()

        alert.alertStyle = .warning
        
        alert.messageText = conversion.decrypting ? "Decrypt This PDF?" : "Encrypt This PDF?"

        let effect = conversion.decrypting
            ? "The new PDF will be readable without the folder password."
            : "The unencrypted original will remain readable in Trash."

        alert.informativeText = """
        Only this version will change. WebSnapshot will verify the new file and update the Library before moving the original to Trash.

        Original file to move to Trash:
        \(conversion.source.path)

        New file:
        \(conversion.destination.path)

        \(effect) Recovery from Trash is not guaranteed.
        """

        alert.addButton(withTitle: conversion.decrypting ? "Decrypt PDF" : "Encrypt PDF").keyEquivalent = ""
        
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"

        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func importDirectory(_ modelContext: ModelContext, _ librarySyncService: LibrarySyncService) throws -> URL? {
        
        let settings = try modelContext.fetch(FetchDescriptor<StorageSettings>())

        switch StorageSettingsService.storage(settings) {

        case .fixed:
            guard let directory = try StorageSettingsService.fixedStorageURL(settings, librarySyncService) else {
                throw AppError.error("Choose a storage folder in Settings before importing.")
            }

            return directory

        case .flexibility:
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first

            return directoryPanel(documents, "Choose Import Folder", "Import")
        }
    }

    private static func importReadFailures(_ readFailures: [(URL, any Error)]) -> [String] {
        var failures: [String] = []

        for (url, error) in readFailures {
            recordImportFailure(error, url, "Read Import Source", &failures)
        }

        return failures
    }

    private static func recordImportFailure(_ error: Error, _ url: URL, _ operation: String, _ failures: inout [String]) {

        guard let appError = AppError.presentable(error) else {
            return
        }

        AppLogger.record(appError, operation, url)

        failures.append("\(url.lastPathComponent): \(appError.userMessage)")
    }

    private static func showImportSummary(_ libraryViewState: LibraryViewState, _ importedCount: Int, _ sourceCount: Int, _ failures: [String], _ destination: URL? = nil) {

        let countMessage = importedCount == 1 ? "1 PDF was imported." : "\(importedCount) PDFs were imported."

        if failures.isEmpty {
            let message = importedCount == 0 ? "No PDFs were found in the selection." : countMessage

            libraryViewState.alertContent = .importSummary(title: "Import PDFs", message: message, destination: destination)
            return
        }

        let title: String

        if sourceCount == 1, importedCount == 0, failures.count == 1 {
            title = "PDF Could Not Be Imported"
        } else {
            title = importedCount == 0 ? "PDFs Could Not Be Imported" : "Some PDFs Could Not Be Imported"
        }

        let result = sourceCount > 1 && importedCount < sourceCount ? "\(importedCount) of \(sourceCount) PDFs were imported." : countMessage

        let message = "\(result)\n\n\(failures.joined(separator: "\n"))"

        if let destination {
            libraryViewState.alertContent = .importSummary(title: title, message: message, destination: destination)
        } else {
            libraryViewState.errorTitle = title

            libraryViewState.appError = .error(message)
        }
    }
    
    private static func deleteRequestedPDFs(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ pdfFiles: [PDFFile], _ librarySyncService: LibrarySyncService) {

        guard let pdfFile = pdfFiles.first(where: {
            $0.modelContext === modelContext && !$0.isDeleted
        }) else {
            
            return
        }

        let url = pdfFile.resolvedURL

        if let selectedID = libraryViewState.selectedPDFFile?.persistentModelID, pdfFiles.contains(where: {
            $0.persistentModelID == selectedID }) {
            
            libraryViewState.cancelTranslation()

            libraryViewState.selectedPDFFile = nil

            libraryViewState.appError = nil

            Task {
                @MainActor in

                await Task.yield()

                deletePDFs(libraryViewState, modelContext, pdfFiles, librarySyncService, url)
            }
        } else {
            deletePDFs(libraryViewState, modelContext, pdfFiles, librarySyncService, url)
        }
    }

    private static func deletePDFs(_ libraryViewState: LibraryViewState, _ modelContext: ModelContext, _ pdfFiles: [PDFFile], _ librarySyncService: LibrarySyncService, _ url: URL) {
        
        do {
            try LibraryService.deleteVersions(modelContext, pdfFiles, librarySyncService)

            libraryViewState.appError = nil
        } catch {
            handle(error, "PDF Could Not Be Deleted", "Delete PDF", libraryViewState, url)
        }
    }

    
    private static func refreshFileLocations(_ libraryViewState: LibraryViewState, _ pdfFiles: [PDFFile]) {
        let locations = Dictionary(pdfFiles.map {
            
            pdfFile in

            (pdfFile.persistentModelID, fileLocation(pdfFile))
        }, uniquingKeysWith: {
            first, _ in first
        })

        libraryViewState.updateFileLocations(locations)
    }

    private static func fileLocation(_ pdfFile: PDFFile) -> LibraryViewState.FileLocation {
        
        LibraryViewState.FileLocation(source: LibraryViewState.FileSource(pdfFile), url: pdfFile.resolvedURL, availability: pdfFile.availability)
        
    }

    private static func closeMissingPDF(_ libraryViewState: LibraryViewState) {
        libraryViewState.cancelOpeningPDF()
        
        libraryViewState.cancelTranslation()
        
        libraryViewState.selectedPDFFile = nil
    }

    private static func handle( _ error: Error, _ title: String, _ operation: String, _ libraryViewState: LibraryViewState, _ targetURL: URL? = nil ) {

        guard let appError = AppError.presentable(error), appError.isCancellation == false else {
            return
        }

        AppLogger.record(appError, operation, targetURL)

        libraryViewState.errorTitle = title

        libraryViewState.appError = appError
    }
    
    private nonisolated static func pdfsToImport(_ selectedURLs: [URL]) -> (urls: [URL], failures: [(URL, any Error)]) {

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]

        let selectedFiles = Set(selectedURLs.map {
            $0.standardizedFileURL.path
        })

        var pendingURLs = Array(selectedURLs.reversed())

        var visitedPaths: Set<String> = []

        var sourceURLs: [URL] = []

        var failures: [(URL, any Error)] = []

        while let url = pendingURLs.popLast() {
            guard visitedPaths.insert(url.standardizedFileURL.path).inserted else {
                continue
            }

            do {
                let values = try url.resourceValues(forKeys: keys)

                guard values.isSymbolicLink != true else {
                    continue
                }

                if values.isDirectory == true {
                    let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))

                    pendingURLs.append(contentsOf: children.reversed())
                    
                } else if values.isRegularFile == true,url.pathExtension.lowercased() == "pdf" || (url.pathExtension.lowercased() == PDFCryptor.encryptedFileExtension && selectedFiles.contains(url.standardizedFileURL.path)) {
                    
                    sourceURLs.append(url)
                }
            } catch {
                failures.append((url, error))
            }
        }

        return (sourceURLs, failures)
    }

}
