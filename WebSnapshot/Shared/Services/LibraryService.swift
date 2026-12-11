import Foundation
import PDFKit
import SwiftData

@MainActor
enum LibraryService {
    static func savePDF(_ data: Data, _ fileName: String, _ context: ModelContext, _ storageSettings: [StorageSettings], _ librarySyncService:LibrarySyncService, sourceURL: URL? = nil, chooseDestination: ((String) -> URL?)? = nil) throws -> URL? {
        
        try librarySyncService.requireReady()

        let displayFileName = sourceURL == nil ? nil : fileName
        
        let setting = try LibrarySyncSettings.settings(context)
        
        if let setting, setting.syncEnabled {
            return try saveSyncedPDF(data, fileName, context, setting, sourceURL: sourceURL, displayFileName: displayFileName)
        }

        switch StorageSettingsService.storage(storageSettings) {
        
        case .flexibility:
            guard let destination = chooseDestination?(fileName) else {
                return nil
            }
            
            try StorageSettingsService.requireFixedOwnership(for: [destination], storageSettings.first, librarySyncService)

            try refreshLocations(context,  librarySyncService)

            let selectedFileName = sourceURL == nil ? nil : destination.lastPathComponent
            
            try PDFFileStore.write(data, to: destination, allowsReplacingExisting: false) {
                try registerPDF(context, $0, librarySyncService, sourceURL: sourceURL, displayFileName: selectedFileName, allowsReplacingExisting: false)
            }
            
            return destination
            
        case .fixed:
            guard let directory = try StorageSettingsService.fixedStorageURL(storageSettings, librarySyncService) else {
                throw AppError.error("Choose a storage folder in Settings before saving.")
            }
            
            let accessing = directory.startAccessingSecurityScopedResource()
            
            defer {
                if accessing {
                    directory.stopAccessingSecurityScopedResource()
                }
            }

            try librarySyncService.fixedStorageOwnership.requireOwnership(of: directory)
            
            try refreshLocations(context, librarySyncService)
            
            return try PDFFileStore.save(data, fileName, in: directory) {
                try registerPDF(context, $0, librarySyncService, sourceURL: sourceURL, displayFileName: displayFileName)
            }
            
        }
        
    }

    static func registerPDF(_ context: ModelContext, _ url: URL, _ librarySyncService: LibrarySyncService, sourceURL: URL? = nil, displayFileName: String? = nil, allowsReplacingExisting: Bool = true) throws {
        
        try librarySyncService.requireReady()
        
        let setting = try LibrarySyncSettings.settings(context)
        
        try update(context, "The PDF could not be added to the library.") {
            
            if let setting, setting.syncEnabled {
                let root = try LibrarySyncSettings.folderURL(setting)
                
                try registerSyncedPDF(url, context, setting, root, sourceURL: sourceURL, displayFileName: displayFileName)
            } else {
                try PDFFileService.register(context, url, sourceURL, displayFileName, allowsReplacingExisting: allowsReplacingExisting)
            }
            
            return true
        }
        
    }

    static func importPDF(_ source: URL, _ directory: URL, _ context: ModelContext, _ librarySyncService: LibrarySyncService ) throws -> URL {
        
        try librarySyncService.requireReady()
        
        let accessingSource = source.startAccessingSecurityScopedResource()
        
        let accessingDirectory = directory.startAccessingSecurityScopedResource()
        
        defer {
            if accessingSource {
                source.stopAccessingSecurityScopedResource()
            }
            
            if accessingDirectory {
                directory.stopAccessingSecurityScopedResource()
            }
            
        }
        
        guard isImportablePDF(source) else {
            throw AppError.invalidFileType("Choose a valid PDF file to import.")
        }
        
        let settings = try LibrarySyncSettings.settings(context)
        
        if let settings, settings.syncEnabled {
            let data = try SyncFileStore.coordinatedRead(source) {
                try Data(contentsOf: $0)
            }
            
            
            return try saveSyncedPDF(data, source.lastPathComponent, context, settings)
        }

        let sourceDirectory = source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL

        let destinationDirectory = directory.resolvingSymlinksInPath().standardizedFileURL

        if settings?.storage == .fixed {
            
            try librarySyncService.fixedStorageOwnership.requireOwnership(of: directory)
            
        } else if sourceDirectory != destinationDirectory {
            
            let destination = directory.appendingPathComponent(source.lastPathComponent)

            try StorageSettingsService.requireFixedOwnership(for: [destination], settings, librarySyncService)
        }
        
        if sourceDirectory == destinationDirectory {
            try registerPDF(context, source, librarySyncService)
            
            return source
        }
        
        do {
            
            return try PDFFileStore.copy(source, to: directory) {
                try registerPDF(context, $0, librarySyncService)
            }
            
        } catch {
            throw AppError(error)
        }
    }

    nonisolated static func isImportablePDF(_ url: URL) -> Bool {
        
        guard url.pathExtension.lowercased() == "pdf", let document = PDFDocument(url: url) else {
            return false
        }

        return document.pageCount > 0 || document.isLocked
    }

    static func exportPDF(_ source: URL, _ destination: URL) throws {
        do {
            try PDFFileStore.export(source, to: destination)
        } catch {
            throw AppError(error)
        }
    }

    static func delete(_ context: ModelContext, _ url: URL, _ resolvedURL: URL, _ librarySyncService: LibrarySyncService, _ removeFile: ((URL) throws -> Void)? = nil ) throws {
        
        try librarySyncService.requireReady()
        
        let settings = try LibrarySyncSettings.settings(context)
        
        if settings?.syncEnabled == true {
            try removePDFRecords(context, url, librarySyncService, removeFile)
            return
        }

        try StorageSettingsService.requireFixedOwnership(for: [resolvedURL], settings, librarySyncService)

        try (removeFile ?? ((settings?.moveDeletedFilesToTrash ?? true) ? FileIO.moveToTrash : FileIO.delete))(resolvedURL)
        
        do {
            try removePDFRecords(context, url, librarySyncService)
        } catch {
            AppLogger.recordDiagnostic("The file was deleted, but its library entry could not be removed. Automatic synchronization will retry the cleanup.", "Delete PDF library entry", resolvedURL)
            
            throw error
            
        }
    }

    static func deleteVersions(_ context: ModelContext, _ pdfFiles: [PDFFile], _ librarySyncService: LibrarySyncService) throws {
        try librarySyncService.requireReady()

        if try LibrarySyncService.isEnabled(context) {
            
            let registeredPDFs = pdfFiles.filter {
                $0.modelContext === context && !$0.isDeleted
            }

            guard !registeredPDFs.isEmpty else {
                return
            }

            try removeSyncedPDFRecords(context, registeredPDFs, librarySyncService, nil)
            return
        }

        var firstError: Error?

        for pdfFile in pdfFiles where pdfFile.modelContext === context && !pdfFile.isDeleted {
            
            do {
                try deleteLocalPDF(context, pdfFile, librarySyncService, nil)
            } catch {
                firstError = firstError ?? error
            }
            
        }

        if let firstError {
            throw firstError
        }
    }

    static func deleteAll(_ context: ModelContext, _ librarySyncService: LibrarySyncService, _ removeFile: ((URL) throws -> Void)? = nil) throws {
        
        try librarySyncService.requireReady()

        let pdfFiles = try context.fetch(FetchDescriptor<PDFFile>())

        if try LibrarySyncService.isEnabled(context) {
            try removeSyncedPDFRecords(context, pdfFiles, librarySyncService, removeFile)
        } else {
            for pdfFile in pdfFiles where pdfFile.modelContext != nil && !pdfFile.isDeleted {
                try deleteLocalPDF(context, pdfFile, librarySyncService, removeFile)
            }
        }

        try update(context, "The library's tags could not be deleted.") {
            let tags = try context.fetch(FetchDescriptor<PDFTag>())
            
            for tag in tags {
                context.delete(tag)
            }
            return !tags.isEmpty
        }
    }

    static func resetLocalData(_ context: ModelContext, _ librarySyncService: LibrarySyncService, moveFile: (URL) throws -> Void = FileIO.moveToTrash) throws {
        
        try librarySyncService.resetLocalLibrary {
        
            let pdfFiles = try context.fetch(FetchDescriptor<PDFFile>())
            
            let tags = try context.fetch(FetchDescriptor<PDFTag>())
            
            let appearance = try context.fetch(FetchDescriptor<AppearanceSettings>())
            
            let storage = try context.fetch(FetchDescriptor<StorageSettings>())

            let localFiles = try pdfFiles.compactMap {
                try localPDFForReset($0)
            }

            try StorageSettingsService.requireFixedOwnership(for: localFiles.map(\.url), storage.first, librarySyncService)
            
            var movedPaths = Set<String>()

            for file in localFiles {
            
                guard movedPaths.insert(file.path).inserted else {
                    continue
                }

                do {
                    try moveFile(file.url)
                } catch {
                    
                    throw AppError.invalidIO("The PDF “\(file.url.lastPathComponent)” could not be moved to Trash. Fix the file access and try the reset again.", "\(file.path)\n\(error.localizedDescription)", error)
                    
                }
            }

            try update(context, "WebSnapshot’s local data could not be reset.") {
                
                for pdfFile in pdfFiles {
                    context.delete(pdfFile)
                }

                for tag in tags {
                    context.delete(tag)
                }

                for setting in appearance {
                    context.delete(setting)
                }

                for setting in storage {
                    context.delete(setting)
                }

                return true
            }
        }
    }

    private static func localPDFForReset(_ pdfFile: PDFFile) throws -> (url: URL, path: String)? {
     
        guard pdfFile.syncRelativePath == nil else {
            return nil
        }

        let url: URL

        do {
            
            url = try pdfFile.resolveURL()
            
        } catch {
            
            if isCloudStoragePath(pdfFile.url) {
                return nil
            }

            if let bookmarkData = pdfFile.bookmarkData, URL.bookmarkTargetIsMissing(bookmarkData, error), FileIO.availability(pdfFile.url) == .missing {
                
                return nil
            }
            

            throw error
        }

        guard url.isFileURL, !isCloudStoragePath(url) else {
            return nil
        }

        let accessing = url.startAccessingSecurityScopedResource()

        defer {
            
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
            
        }

        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        
        let fileManager = FileManager.default

        guard !isCloudStoragePath(resolved), !fileManager.isUbiquitousItem(at: url), !fileManager.isUbiquitousItem(at: url.deletingLastPathComponent()) else {
            
            return nil
        }

        switch FileIO.availability(url) {
            
        case .missing:
            return nil
        
        case .unavailable:
            throw AppError.invalidIO("The PDF “\(url.lastPathComponent)” could not be accessed.", url.path)
        
        case .available:
            break
        
        }

        let values = try url.resourceValues( forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .volumeIsLocalKey] )

        guard values.volumeIsLocal == true else {
            return nil
        }

        guard values.isRegularFile == true, values.isSymbolicLink == false else {
            throw AppError.invalidIO("The item “\(url.lastPathComponent)” is no longer a regular file.", url.path)
        }

        return (url, resolved.path)
    }

    private static func isCloudStoragePath(_ url: URL) -> Bool {
        
        let components = url.standardizedFileURL.pathComponents.map {
            $0.lowercased()
        }

        return components.contains("com~apple~clouddocs") || zip(components, components.dropFirst()).contains {
            parent, child in
            
            parent == "library" && (child == "mobile documents" || child == "cloudstorage")
            
        }
        
    }

    private static func deleteLocalPDF(_ context: ModelContext, _ pdfFile: PDFFile, _ librarySyncService: LibrarySyncService, _ removeFile: ((URL) throws -> Void)?) throws {
        
        if pdfFile.availability == .missing {
            try removePDFRecords(context, pdfFile.url, librarySyncService)
        } else {
            try delete(context, pdfFile.url, pdfFile.resolveURL(), librarySyncService, removeFile)
        }
        
    }

    static func removePDFRecords(_ context: ModelContext, _ url: URL, _ librarySyncService: LibrarySyncService, _ removeFile: ((URL) throws -> Void)? = nil) throws {
        
        try librarySyncService.requireReady()
        
        if try LibrarySyncService.isEnabled(context) {
            try removeSyncedPDFRecords(context, url, librarySyncService, removeFile)
            return
        }
        
        try update(context, "The PDF could not be removed from the library.") {
            
            let matched = try PDFFileService.entries(context, matching: url)
        
            PDFFileService.remove(matched, context)
            
            return !matched.isEmpty
        }
    }

    static func replaceTags(_ names: [String], _ pdfFile: PDFFile, _ context: ModelContext,_ librarySyncService: LibrarySyncService) throws {
        
        try librarySyncService.requireReady()
        
        guard pdfFile.modelContext != nil, !pdfFile.isDeleted else {
            throw AppError.error("This PDF is no longer in the library.")
        }
        
        let previous = PDFTagService.tagNames(pdfFile.tags)
        
        let setting = try LibrarySyncSettings.settings(context)
        
        try update(context, "The tags could not be saved.") {
        
            try PDFTagService.replaceTags(names, pdfFile, context)
            
            if let setting, setting.syncEnabled {
                try LibrarySyncRepository.queueTags(PDFTagService.tagNames(pdfFile.tags), previous: previous, pdfFile, setting)
            }
            
            return true
        }
    }

    static func refreshLocations(_ context: ModelContext, _ librarySyncService: LibrarySyncService) throws {
        try librarySyncService.requireReady()
        
        guard try !LibrarySyncService.isEnabled(context) else {
            return
        }
        
        try update(context, "The library's file locations could not be updated before saving.") {
            try PDFFileService.refreshLocations(context)
        }
    }

    static func deleteMissingFiles(_ context: ModelContext, _ pdfFiles: [PDFFile], _ librarySyncService: LibrarySyncService,_ confirmedDeletedIDs: Set<PersistentIdentifier> = []) throws {
        
        guard !librarySyncService.librarySyncState.isSwitching, try !LibrarySyncService.isEnabled(context) else {
            return
        }
        
        try update(context, "The library could not be synchronized.") {
            PDFFileService.deleteMissingFiles(context, pdfFiles, confirmedDeletedIDs)
        }
    }

    private static func saveSyncedPDF(_ data: Data, _ fileName: String, _ context: ModelContext, _ setting: StorageSettings, sourceURL: URL? = nil, displayFileName: String? = nil) throws -> URL {

        let root = try LibrarySyncSettings.folderURL(setting)
        
        let id = UUID()

        return try SyncFileStore(root: root).write(data, fileName, id) { url, hash in
            try update(context, "The PDF could not be added to the library.") {
                
                try registerSyncedPDF(url, context, setting, root, id: id, hash: hash, sourceURL: sourceURL, displayFileName: displayFileName)
                
                return true
            }
        }
    }

    private static func registerSyncedPDF(_ url: URL, _ context: ModelContext, _ setting: StorageSettings, _ root: URL, id: UUID? = nil, hash: String? = nil, sourceURL: URL? = nil, displayFileName: String? = nil) throws {
        
        let accessing = root.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                root.stopAccessingSecurityScopedResource()
            }
        }

        let path = try SyncFileStore(root: root).relativePath(url)
        
        let contentHash = try hash ?? SyncFileStore.contentHash(url)

        try LibrarySyncRepository.registerPDF(url, context, setting, path, contentHash, id, sourceURL, displayFileName)
    }

    private static func removeSyncedPDFRecords(_ context: ModelContext, _ url: URL, _ librarySyncService: LibrarySyncService, _ removeFile: ((URL) throws -> Void)?) throws {
        
        let pdfs = try PDFFileService.entries(context, matching: url).filter {
            $0.libraryID != nil
        }
        
        try removeSyncedPDFRecords(context, pdfs, librarySyncService, removeFile)
    }

    private static func removeSyncedPDFRecords(_ context: ModelContext, _ pdfFiles: [PDFFile], _ librarySyncService: LibrarySyncService, _ removeFile: ((URL) throws -> Void)?) throws {
        
        guard let setting = try LibrarySyncSettings.settings(context), setting.syncEnabled else {
            return
        }

        let root = try LibrarySyncSettings.folderURL(setting)
        
        let files = SyncFileStore(root: root)
        
        var paths = Set(try setting.pendingSyncDeletions.map {
            try JSONDecoder().decode([String].self, from: $0)
        } ?? [])

        try update(context, "The PDF could not be removed from the library.") {
            for pdfFile in pdfFiles {
                
                let path = try pdfFile.syncRelativePath ?? files.relativePath(pdfFile.url)
                
                _ = try files.fileURL(path)

                paths.insert(path)

                if let url = try? pdfFile.resolveURL(), let resolvedPath = try? files.relativePath(url) {
                    paths.insert(resolvedPath)
                }

                if let id = pdfFile.libraryID {
                    paths.insert(SyncFileStore.versionDirectory(id))
                }
            }

            try LibrarySyncRepository.remove(pdfFiles, context, setting)

            setting.pendingSyncDeletions = paths.isEmpty ? nil : try JSONEncoder().encode(paths.sorted())

            return !pdfFiles.isEmpty
        }

        do {
            try retrySyncedFileDeletions(context, setting, root, removeFile)
        } catch {
            librarySyncService.reportError(error)
            throw error
        }
    }

    static func retrySyncedFileDeletions(_ context: ModelContext, _ storageSettings: StorageSettings, _ root: URL, _ removeFile: ((URL) throws -> Void)? = nil) throws {
        
        guard let data = storageSettings.pendingSyncDeletions else {
            return
        }

        let paths = try JSONDecoder().decode([String].self, from: data)

        let accessing = root.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                root.stopAccessingSecurityScopedResource()
            }
        }

        var remaining: [String] = []

        var firstError: Error?

        let files = SyncFileStore(root: root)

        SyncFileStore.withVersionLock {
            var removed: Set<URL> = []

            for path in paths {
                do {
                    
                    for url in try files.deletionURLs(path) where !removed.contains(url) {
                    
                        if let removeFile {
                            
                            try removeFile(url)
                            
                        } else if try SyncFileStore.isPresent(url) {
                        
                            if storageSettings.moveDeletedFilesToTrash {
                            
                                try SyncFileStore.coordinatedWrite(url) {
                                
                                    if FileIO.exists($0) {
                                        try FileIO.moveToTrash($0)
                                    }
                                    
                                }
                                
                            } else {
                                try SyncFileStore.remove(url)
                            }
                        }

                        removed.insert(url)
                    }
                } catch {
                    remaining.append(path)
                    firstError = firstError ?? error
                }
            }
        }

        if remaining != paths {
            
            storageSettings.pendingSyncDeletions = remaining.isEmpty ? nil : try JSONEncoder().encode(remaining)
            
            try context.save()
        }

        if let firstError {
            throw firstError
        }
    }

    private static func update(_ context: ModelContext, _ message: String,_ operation: () throws -> Bool) throws {
        
        do {
            
            if try operation(), context.hasChanges {
                try context.save()
            }
            
        } catch {
            context.rollback()
            
            if let error = error as? AppError {
                throw error
            }
            
            throw AppError.system(message, error.localizedDescription, error)
        }
    }
}
