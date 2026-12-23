import Foundation
import SwiftData
import WebSnapshotCrypto

@MainActor
struct PDFConversionService {
   

    private let directory: URL

    private let fingerprint: String
    
    private let originalID: UUID?

    private let fileID: UUID

    private let contentID: UUID?

    private let accessID: UUID

    let source: URL

    let destination: URL

    let fileName: String

    let decrypting: Bool
    
    init(_ pdfFile: PDFFile, _ settings: StorageSettings, _ sync: LibrarySyncService) throws {
        
        try sync.requireReady()
        
        try sync.requireNoPDFImport()

        guard settings.encryptionEnabled, settings.storage == .fixed, !settings.syncEnabled, !pdfFile.isDeleted, pdfFile.modelContext != nil, let local = try LibraryService.localPDF(pdfFile), let root = try StorageSettingsService.fixedStorageURL([settings], sync) else {
            
            throw AppError.error("Choose a local PDF and enable PDF Encryption in a local Fixed folder.")
        }

        let accessing = root.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                root.stopAccessingSecurityScopedResource()
            }
        }

        try Self.validateDirectory(root)

        try sync.fixedStorageOwnership.requireOwnership(of: root)

        source = local.url
        
        directory = root
        
        originalID = pdfFile.libraryID
        
        fileID = pdfFile.libraryID ?? UUID()
        
        contentID = pdfFile.encryptedContentID
        
        decrypting = pdfFile.isEncrypted
        
        accessID = sync.crypto.accessID

        guard source.pathExtension.lowercased() == (decrypting ? PDFCryptor.encryptedFileExtension : "pdf"), !decrypting || (pdfFile.libraryID != nil && pdfFile.encryptedContentID != nil) else {
           
            throw AppError.invalidFileType("The file type or encryption identifiers do not match this library entry.")
        }

        fingerprint = try PDFContentService.fingerprint(source)

        if decrypting {
            
            fileName = URL.pdfFileName(pdfFile.displayFileName ?? source.deletingPathExtension().lastPathComponent, nil)
            
            destination = PDFFileStore.availableURL(root, fileName)
        } else {
            
            fileName = pdfFile.displayFileName ?? source.lastPathComponent
            
            destination = root.appendingPathComponent(PDFCryptor.encryptedFileName(for: fileID))
        }

        guard !FileIO.exists(destination) else {
            throw AppError.error("The destination already exists. No files were changed.")
        }
    }

    func convert(_ pdfFile: PDFFile, _ context: ModelContext, _ settings: StorageSettings, _ sync: LibrarySyncService, requestPassword: (Bool) throws -> String) async throws {
       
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

        try validate(pdfFile, context, settings, sync)

        let data: Data
        
        let newContentID: UUID?

        if decrypting {
            let result = try await sync.crypto.decrypt(pdfFile, settings, sync, requestPassword: requestPassword)

            guard result.url == source, result.fingerprint == fingerprint else {
                throw AppError.error("The encrypted PDF changed. Try again.")
            }

            data = result.data
            
            newContentID = nil
            
        } else {
            let original = try await Task.detached(priority: .userInitiated) { [source] in
                try SyncFileStore.coordinatedRead(source) {
                    url in

                    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])

                    guard url.standardizedFileURL == source.standardizedFileURL, values.isRegularFile == true,
                          values.isSymbolicLink == false, let size = values.fileSize, size <= WSPDFService.maximumPDFSize else {
                        
                        throw CocoaError(.fileReadTooLarge)
                        
                    }

                    return try Data(contentsOf: url)
                }
            }.value

            try Task.checkCancellation()

            let result = try await sync.crypto.encrypt(original, fileID, settings, sync, verify: true, requestPassword: requestPassword)

            guard result.directory == directory else {
                throw CryptoConfigurationFileError.changed
            }

            data = result.data
            
            newContentID = result.contentID
        }

        try validate(pdfFile, context, settings, sync)

        let staging = directory.appendingPathComponent(".\(UUID().uuidString).partial")

        let written: String

        do {
            written = try await Task.detached(priority: .userInitiated) {
                try data.write(to: staging, options: .withoutOverwriting)

                return try PDFContentService.fingerprint(staging)
            }.value
        } catch {
            if FileIO.exists(staging) {
                throw AppError.error("The original was kept. Check for an incomplete file at \(staging.path).")
            }

            throw error
        }

        var output = staging

        do {
            let verified = try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: staging, options: .mappedIfSafe) == data
            }.value

            guard verified, try PDFContentService.fingerprint(staging) == written else {
                throw AppError.invalidIO("The converted PDF could not be verified.")
            }

            try validate(pdfFile, context, settings, sync)

            guard try PDFFileStore.publish(staging, to: destination) else {
                throw AppError.error("Another file now occupies the destination. Try again.")
            }

            output = destination

            guard try PDFContentService.fingerprint(destination) == written else {
                throw AppError.invalidIO("The converted file changed before it could be added to the Library.")
            }

            try register(pdfFile, context, newContentID)
        } catch {
            do {
                
                guard try PDFContentService.fingerprint(output) == written else {
                    throw CocoaError(.fileReadUnknown)
                }

                try FileIO.moveToTrash(output)
                
            } catch {
                throw AppError.error("The original was kept. The converted file could not be moved to Trash. Check \(output.path).")
            }

            throw error
        }

        do {
            
            guard try PDFContentService.fingerprint(destination) == written, try PDFContentService.fingerprint(source) == fingerprint else {
                throw CocoaError(.fileReadUnknown)
            }

            try FileIO.moveToTrash(source)
        } catch {
            throw AppError.error("The converted PDF is in the Library, but the original could not be moved to Trash. Check \(source.path).")
        }
    }

    private func register(_ pdfFile: PDFFile, _ context: ModelContext, _ newContentID: UUID?) throws {
        let bookmark = try URL.securityScopedBookmarkData(destination)

        if context.hasChanges {
            try context.save()
        }

        pdfFile.url = destination
        
        pdfFile.bookmarkData = bookmark
        
        pdfFile.libraryID = fileID
        
        pdfFile.encryptedContentID = newContentID
        
        pdfFile.displayFileName = fileName
        
        pdfFile.searchableText = nil
        
        pdfFile.contentFingerprint = nil

        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    private func validate(_ pdfFile: PDFFile, _ context: ModelContext, _ settings: StorageSettings, _ sync: LibrarySyncService) throws {
        
        try Task.checkCancellation()
        
        try sync.requireReady()

        guard !settings.isDeleted, settings.modelContext === context, settings.encryptionEnabled, !settings.syncEnabled, settings.storage == .fixed, sync.crypto.accessID == accessID,   try StorageSettingsService.fixedStorageURL([settings], sync) == directory else {
            
            throw CryptoConfigurationFileError.changed
        }

        try Self.validateDirectory(directory)
        
        try sync.fixedStorageOwnership.requireOwnership(of: directory)

        guard !pdfFile.isDeleted, pdfFile.modelContext === context, pdfFile.libraryID == originalID, pdfFile.encryptedContentID == contentID, pdfFile.isEncrypted == decrypting,   try LibraryService.localPDF(pdfFile)?.url == source,
                try PDFContentService.fingerprint(source) == fingerprint else {
            
            throw AppError.error("The PDF changed. Select the file again.")
        }
    }

    private static func validateDirectory(_ directory: URL) throws {
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey, .isSymbolicLinkKey, .isUbiquitousItemKey])

        guard directory.isFileURL, values.isDirectory == true, values.volumeIsLocal == true, values.isSymbolicLink == false, values.isUbiquitousItem != true, !LibraryService.isCloudStoragePath(directory), !LibraryService.isCloudStoragePath(directory.resolvingSymlinksInPath()) else {
          
            throw CryptoConfigurationFileError.invalidLocation
        }
    }
}
