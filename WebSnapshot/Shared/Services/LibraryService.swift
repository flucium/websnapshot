import Foundation
import PDFKit
import SwiftData
import WebSnapshotCrypto

@MainActor
enum LibraryService {
    
    private nonisolated enum PDFImportDestination: Sendable {
        case original
        case local
        case synced
    }

    static func saveSnapshot(_ data: Data, _ fileName: String, _ context: ModelContext, _ storageSettings: [StorageSettings], _ librarySyncService: LibrarySyncService, sourceURL: URL?, chooseDestination: @escaping (String) -> URL?) async throws -> URL? {
        
        try librarySyncService.requireReady()

        if let settings = try LibrarySyncSettings.settings(context), settings.encryptionEnabled {
            do {
                
                return try await saveEncryptedPDF(data, fileName, context, settings, librarySyncService, sourceURL)
            } catch is CancellationError {
                return nil
            }
        }

        return try savePDF(data, fileName, context, storageSettings, librarySyncService, sourceURL: sourceURL, chooseDestination: chooseDestination)
    }

    private static func saveEncryptedPDF(_ data: Data, _ fileName: String, _ context: ModelContext, _ settings: StorageSettings, _ librarySyncService: LibrarySyncService, _ sourceURL: URL?, importAccessID: UUID? = nil) async throws -> URL {
        
        let id = UUID()
        
        let accessID = librarySyncService.crypto.accessID

        let encrypted = try await librarySyncService.crypto.encrypt(data, id, settings, librarySyncService, importAccessID: importAccessID) {
            retry in

            try PDFPasswordPrompt.save.request(fileName, retry: retry)
        }

        try Task.checkCancellation()
        
        try librarySyncService.requireReady()

        guard librarySyncService.crypto.accessID == accessID, settings.encryptionEnabled else {
            throw CryptoConfigurationFileError.changed
        }

        let name = PDFCryptor.encryptedFileName(for: id)

        return try PDFFileStore.save(encrypted.data, name, in: encrypted.directory) {
            url in

            try update(context, "The encrypted PDF could not be added to the library.") {
                
                try PDFFileService.register(context, url, sourceURL, fileName, allowsReplacingExisting: false, fileID: id, contentID: encrypted.contentID)

                return true
            }
        }
    }

    static func savePDF(_ data: Data, _ fileName: String, _ context: ModelContext, _ storageSettings: [StorageSettings], _ librarySyncService:LibrarySyncService, sourceURL: URL? = nil, chooseDestination: ((String) -> URL?)? = nil) throws -> URL? {
        
        try librarySyncService.requireReady()

        let displayFileName = sourceURL == nil ? nil : fileName
        
        let setting = try LibrarySyncSettings.settings(context)

        guard setting?.encryptionEnabled != true else {
            throw AppError.error("This folder requires encrypted PDF saving.")
        }
        
        if let setting, setting.syncEnabled {
            let root = try LibrarySyncSettings.folderURL(setting)

            return try saveSyncedPDF(data, fileName, context, setting, root, sourceURL: sourceURL, displayFileName: displayFileName)
        }

        switch StorageSettingsService.storage(storageSettings) {
        
        case .flexibility:
            guard let destination = chooseDestination?(fileName) else {
                return nil
            }
            
            try StorageSettingsService.requireFixedOwnership(for: [destination], storageSettings.first, librarySyncService)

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
        
        try validatePDFImport(source)

        let settings = try LibrarySyncSettings.settings(context)

        guard settings?.encryptionEnabled != true else {
            throw AppError.error("Use the encrypted PDF import in Library.")
        }

        switch try importDestination(source, directory, settings, librarySyncService) {
            
        case .original:
            try registerPDF(context, source, librarySyncService)

            return source

        case .local:
            do {
                return try PDFFileStore.copy(source, to: directory) {
                    try registerPDF(context, $0, librarySyncService)
                }
            } catch {
                throw AppError(error)
            }

        case .synced:
            guard let settings else {
                throw SyncStoreError.invalidIndex
            }

            let root = try LibrarySyncSettings.folderURL(settings)

            return try saveSyncedPDF(readPDFForSync(source), source.lastPathComponent, context, settings, root)
        }
    }

    static func importPDFInBackground(_ source: URL, _ directory: URL, _ context: ModelContext, _ librarySyncService: LibrarySyncService, importAccessID: UUID? = nil) async throws -> URL {

        try Task.checkCancellation()
        
        try librarySyncService.requireReady()

        let settings = try LibrarySyncSettings.settings(context)

        let targetDirectory: URL

        if let settings, settings.syncEnabled {
            targetDirectory = try LibrarySyncSettings.folderURL(settings)
        } else {
            targetDirectory = directory
        }

        let accessingSource = source.startAccessingSecurityScopedResource()
        
        let accessingDirectory = targetDirectory.startAccessingSecurityScopedResource()

        defer {
            if accessingSource {
                source.stopAccessingSecurityScopedResource()
            }

            if accessingDirectory {
                targetDirectory.stopAccessingSecurityScopedResource()
            }
        }

        if source.pathExtension.lowercased() == PDFCryptor.encryptedFileExtension {
            
            guard let settings, settings.storage == .fixed, !settings.syncEnabled else {
            
                throw AppError.error("Choose the local Fixed folder with the original encryption settings before importing encrypted PDFs.")
                
            }

            return try await recoverPDF(source, context, settings, librarySyncService, importAccessID)
        }

        let destination = try importDestination(source, targetDirectory, settings, librarySyncService)

        if let settings, settings.encryptionEnabled {

            let data = try await Task.detached(priority: .userInitiated) {
                try readForEncryption(source)
            }.value

            try Task.checkCancellation()

            return try await saveEncryptedPDF(data, source.lastPathComponent, context, settings, librarySyncService, nil, importAccessID: importAccessID)
        }

        let id = UUID()

        let (url, hash) = try await Task.detached(priority: .userInitiated) {
            () throws -> (URL, String?) in
            
            try validatePDFImport(source)

            switch destination {
            case .original:
                return (source, nil)

            case .local:
                return (try PDFFileStore.copy(source, to: targetDirectory), nil)

            case .synced:
                let result = try SyncFileStore(root: targetDirectory).write(readPDFForSync(source), source.lastPathComponent, id)

                return (result.url, result.hash)
            }
            
        }.value

        do {
            try Task.checkCancellation()
            
            try librarySyncService.requireReady()

            switch destination {
            case .original, .local:
                try registerPDF(context, url, librarySyncService)

            case .synced:
                guard let settings, let hash else {
                    throw SyncStoreError.invalidIndex
                }

                try registerSavedSyncedPDF(url, context, settings, targetDirectory, id, hash)
            }

            return url

        } catch {
            switch destination {
            case .original:
                break

            case .local:
                PDFFileStore.restore(nil, at: url)

            case .synced:
                await Task.detached(priority: .utility) {
                    _ = try? SyncFileStore.remove(url)
                }.value
            }

            throw error
        }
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
        
        try librarySyncService.requireNoPDFImport()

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

    static func resetLocalData(_ context: ModelContext, _ librarySyncService: LibrarySyncService, moveFile: (URL) throws -> Void) throws {
        
        try resetLocalData(context, librarySyncService, trashFile: {
            url in
            
            try moveFile(url)
            
            return nil
        })
    }

    static func resetLocalData(_ context: ModelContext, _ librarySyncService: LibrarySyncService, trashFile: (URL) throws -> URL? = FileIO.trashItem) throws {
        
        try librarySyncService.resetLocalLibrary {
        
            let pdfFiles = try context.fetch(FetchDescriptor<PDFFile>())
            
            let tags = try context.fetch(FetchDescriptor<PDFTag>())
            
            let appearance = try context.fetch(FetchDescriptor<AppearanceSettings>())
            
            let storage = try context.fetch(FetchDescriptor<StorageSettings>())

            let localFiles = try pdfFiles.compactMap {
                try localPDF($0)
            }

            try StorageSettingsService.requireFixedOwnership(for: localFiles.map(\.url), storage.first, librarySyncService)
            
            var movedPaths = Set<String>()

            var movedFiles: [(originalURL: URL, trashedURL: URL?)] = []

            do {
                for file in localFiles where movedPaths.insert(file.path).inserted {
                    do {
                        
                        let trashedURL = try trashFile(file.url)

                        movedFiles.append((file.url, trashedURL))
                        
                    } catch {
                        throw AppError.invalidIO("The PDF “\(file.url.lastPathComponent)” could not be moved to Trash.", "\(file.path)\n\(AppError(error).diagnosticMessage)", error)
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
            } catch {
                let resetError = AppError(error)

                var unrestoredPaths: [String] = []

                var diagnostics = [resetError.diagnosticMessage]

                for file in movedFiles.reversed() {
                    
                    do {
                        guard let trashedURL = file.trashedURL else {
                            throw AppError.invalidIO("The Trash location could not be determined.")
                        }

                        try FileIO.restoreFromTrash(trashedURL, to: file.originalURL)
                        
                    } catch {
                        unrestoredPaths.append(file.originalURL.path)

                        let location = file.trashedURL?.path ?? file.originalURL.path

                        diagnostics.append("\(location)\n\(error.localizedDescription)")
                    }
                }

                guard !unrestoredPaths.isEmpty else {
                    throw resetError
                }

                let paths = unrestoredPaths.joined(separator: "\n")

                throw AppError.invalidIO("\(resetError.userMessage)\n\nThese PDFs could not be restored from Trash. Restore them to their original locations before trying again.\n\n\(paths)", diagnostics.joined(separator: "\n\n"), resetError)
            }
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

    static func retrySyncedFileDeletions(_ context: ModelContext, _ storageSettings: StorageSettings, _ root: URL, _ removeFile: ((URL) throws -> Void)? = nil) throws {
        
        guard let data = storageSettings.pendingSyncDeletions else {
            return
        }

        let deletions = try SyncFileStore.PendingDeletion.decode(data)

        let accessing = root.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                root.stopAccessingSecurityScopedResource()
            }
        }

        var remaining: [SyncFileStore.PendingDeletion] = []

        var firstError: Error?

        let files = SyncFileStore(root: root)

        SyncFileStore.withVersionLock {
            for deletion in deletions {
                do {
                    
                    try files.delete(deletion, removeFile)
                    
                } catch let error as SyncFileStore.PreservedFile {
                    
                    firstError = firstError ?? error
                    
                } catch {
                    remaining.append(deletion)
                    
                    firstError = firstError ?? error
                }
            }
        }

        if remaining.isEmpty || remaining != deletions {

            storageSettings.pendingSyncDeletions = remaining.isEmpty ? nil : try JSONEncoder().encode(remaining)
            
            try context.save()
        }

        if let firstError {
            throw firstError
        }
    }


    private static func importDestination(_ source: URL, _ directory: URL, _ settings: StorageSettings?, _ librarySyncService: LibrarySyncService) throws -> PDFImportDestination {

        if settings?.syncEnabled == true {
            return .synced
        }

        let sourceDirectory = source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL

        let destinationDirectory = directory.resolvingSymlinksInPath().standardizedFileURL

        if settings?.storage == .fixed {

            try librarySyncService.fixedStorageOwnership.requireOwnership(of: directory)

        } else if sourceDirectory != destinationDirectory {

            let destination = directory.appendingPathComponent(source.lastPathComponent)

            try StorageSettingsService.requireFixedOwnership(for: [destination], settings, librarySyncService)
        }

        return sourceDirectory == destinationDirectory ? .original : .local
    }
    
    // Local PDF
    static func localPDF(_ pdfFile: PDFFile) throws -> (url: URL, path: String)? {
     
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

    nonisolated static func isCloudStoragePath(_ url: URL) -> Bool {
        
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

    private static func recoverPDF(_ source: URL, _ context: ModelContext, _ settings: StorageSettings, _ sync: LibrarySyncService, _ importAccessID: UUID?) async throws -> URL {
     
        let accessID = sync.crypto.accessID

        let (data, fingerprint) = try await Task.detached(priority: .userInitiated) {
        
            try SyncFileStore.coordinatedRead(source) {
                url in

                let fingerprint = try PDFContentService.fingerprint(url)

                let data = try readLimitedPDF(url, WSPDFService.maximumPDFSize + 176)

                return (data, fingerprint)
            }
            
        }.value

        try Task.checkCancellation()

        let (header, directory) = try await sync.crypto.verifyForRecovery(data, settings, sync, importAccessID) {
            retry in

            try PDFPasswordPrompt.open.request(source.lastPathComponent, retry: retry)
        }

        try Task.checkCancellation()

        guard sync.crypto.accessID == accessID, settings.modelContext === context, !settings.isDeleted, try PDFContentService.fingerprint(source) == fingerprint else {
            
            throw CryptoConfigurationFileError.changed
            
        }

        let accessing = directory.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                directory.stopAccessingSecurityScopedResource()
            }
        }

        try sync.fixedStorageOwnership.requireOwnership(of: directory)

        let records = try context.fetch(FetchDescriptor<PDFFile>())

        guard !records.contains(where: { $0.libraryID == header.fileID }) else {
            throw AppError.error("This encrypted PDF is already in the Library.")
        }

        func register(_ url: URL) throws {
          
            try update(context, "The encrypted PDF could not be recovered.") {
                
                try PDFFileService.register(context, url, nil, nil, allowsReplacingExisting: false, fileID: header.fileID, contentID: header.contentID)

                return true
            }
            
        }

        if source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == directory.resolvingSymlinksInPath().standardizedFileURL {
            
            try register(source)

            return source
        }

        return try PDFFileStore.save(data, PDFCryptor.encryptedFileName(for: header.fileID), in: directory, register: register)
    }

    nonisolated static func readForEncryption(_ source: URL) throws -> Data {
        
        try SyncFileStore.coordinatedRead(source) {
            url in

            let data = try readLimitedPDF(url, WSPDFService.maximumPDFSize)

            guard url.pathExtension.lowercased() == "pdf", let document = PDFDocument(data: data), document.pageCount > 0 || document.isLocked else {
        
                throw AppError.invalidFileType("Choose a valid PDF file to import.")
                
            }

            return data
        }
        
    }

    private nonisolated static func readLimitedPDF(_ url: URL, _ maximumSize: Int) throws -> Data {
        
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])

        guard values.isRegularFile == true, values.isSymbolicLink == false, let size = values.fileSize else{
            
            throw AppError.invalidFileType("Choose a regular PDF file.")
            
        }

        guard size <= maximumSize else {
            throw CocoaError(.fileReadTooLarge)
        }

        let handle = try FileHandle(forReadingFrom: url)

        defer {
            try? handle.close()
        }

        guard let data = try handle.read(upToCount: size + 1), data.count == size else {
            
            throw CocoaError(.fileReadCorruptFile)
            
        }

        return data
    }

    private nonisolated static func validatePDFImport(_ source: URL) throws {
        
        guard isImportablePDF(source) else {
        
            throw AppError.invalidFileType("Choose a valid PDF file to import.")
            
        }
        
    }

     private static func saveSyncedPDF(_ data: Data, _ fileName: String, _ context: ModelContext, _ setting: StorageSettings, _ root: URL, sourceURL: URL? = nil, displayFileName: String? = nil) throws -> URL {

         let id = UUID()

         return try SyncFileStore(root: root).write(data, fileName, id) { url, hash in
             try registerSavedSyncedPDF(url, context, setting, root, id, hash, sourceURL: sourceURL, displayFileName: displayFileName)
         }
     }

     private static func registerSavedSyncedPDF(_ url: URL, _ context: ModelContext, _ setting: StorageSettings, _ root: URL, _ id: UUID, _ hash: String, sourceURL: URL? = nil, displayFileName: String? = nil) throws {
         
         try update(context, "The PDF could not be added to the library.") {
             
             try registerSyncedPDF(url, context, setting, root, id: id, hash: hash, sourceURL: sourceURL, displayFileName: displayFileName)
         
             return true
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
         
         let accessing = root.startAccessingSecurityScopedResource()

         defer {
             if accessing {
                 root.stopAccessingSecurityScopedResource()
             }
         }

         var deletions = try setting.pendingSyncDeletions.map(SyncFileStore.PendingDeletion.decode) ?? []

         var queued = Set(deletions.map(\.path))

         try SyncFileStore.withVersionLock {
             var targets: Set<String> = []

             var hashes: [String: String] = [:]

             var versions: Set<String> = []

             for pdfFile in pdfFiles {
                 let path = try pdfFile.syncRelativePath ?? files.relativePath(pdfFile.url)

                 _ = try files.fileURL(path)

                 let resolved = try? files.relativePath(pdfFile.resolveURL())

                 let target = resolved ?? path

                 targets.insert(target)

                 if let hash = pdfFile.syncContentHash {
                     hashes[target] = hash
                 }

                 if let id = pdfFile.libraryID {
                     versions.insert(SyncFileStore.versionDirectory(id))
                 }
             }

             for version in versions {
                 
                 for url in try files.deletionURLs(version) {
                 
                     let path = try files.relativePath(url)

                     if targets.insert(path).inserted {
                         hashes[path] = url.deletingLastPathComponent().lastPathComponent
                     }
                     
                 }
                 
             }

             for path in targets.sorted() where queued.insert(path).inserted {
                 let url = try files.fileURL(path)

                 if let deletion = try files.pendingDeletion(url, hashes[path], setting.moveDeletedFilesToTrash) {
                     
                     deletions.append(deletion)
                 }
             }
         }

         try update(context, "The PDF could not be removed from the library.") {
             try LibrarySyncRepository.remove(pdfFiles, context, setting)

             setting.pendingSyncDeletions = deletions.isEmpty ? nil : try JSONEncoder().encode(deletions)

             return !pdfFiles.isEmpty
         }

         do {
             try retrySyncedFileDeletions(context, setting, root, removeFile)
         } catch {
             librarySyncService.reportError(error)
             
             throw error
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
    
    private nonisolated static func readPDFForSync(_ source: URL) throws -> Data {
        try SyncFileStore.coordinatedRead(source) {
            try Data(contentsOf: $0)
        }
    }

    nonisolated static func isImportablePDF(_ url: URL) -> Bool {
        
        guard url.pathExtension.lowercased() == "pdf", let document = PDFDocument(url: url) else {
            return false
        }

        return document.pageCount > 0 || document.isLocked
    }   
}
