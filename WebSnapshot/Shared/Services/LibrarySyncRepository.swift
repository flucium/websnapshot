import Foundation
import SwiftData

@MainActor
enum LibrarySyncRepository {
    static func syncedPDFs(_ context: ModelContext) throws -> [SyncLocalPDF] {
        
        try context.fetch(FetchDescriptor<PDFFile>()).compactMap {
            pdfFile in
            
            guard let id = pdfFile.libraryID, let path = pdfFile.syncRelativePath else {
                return nil
            }

            return SyncLocalPDF(
                id: id,
                url: (try? pdfFile.resolveURL()) ?? pdfFile.url,
                sourceURL: pdfFile.sourceURL,
                addedAt: pdfFile.addedAt,
                tagNames: [],
                sharedHash: pdfFile.syncContentHash,
                displayFileName: pdfFile.displayFileName,
                relativePath: path
            )
            
        }
    }

    static func updateLocation(_ pdfFile: PDFFile, _ url: URL, _ path: String, _ hash: String, _ storageSettings: StorageSettings, _ context: ModelContext) throws {
        
        guard let id = pdfFile.libraryID else {
            throw SyncStoreError.invalidIndex
        }

        let bookmark = try URL.securityScopedBookmarkData(url)
        
        let changedLocation = pdfFile.syncRelativePath != path || pdfFile.syncContentHash != hash
        
        guard changedLocation || pdfFile.bookmarkData != bookmark else {
            return
        }
        
        let hadChanges = context.hasChanges
        
        let previous = (url: pdfFile.url, relativePath: pdfFile.syncRelativePath, hash: pdfFile.syncContentHash, baselineHash: pdfFile.syncBaselineContentHash, bookmark: pdfFile.bookmarkData, text: pdfFile.searchableText, fingerprint: pdfFile.contentFingerprint)
        
        let previousSync = (deviceID: storageSettings.syncDeviceID, counter: storageSettings.syncCounter, pendingChanges: storageSettings.pendingSyncChanges)
        
        do {
            if changedLocation {
                
                let location = SyncPDFLocation(relativePath: path, contentHash: hash, addedAt: pdfFile.addedAt, stamp: try nextStamp(storageSettings))
                
                try enqueue(SyncPDFRecord(id: id, location: location, tags: nil, deleted: nil), storageSettings)
                
                if pdfFile.syncContentHash != hash {
                    pdfFile.searchableText = nil
                    
                    pdfFile.contentFingerprint = nil
                }
                
                pdfFile.url = url
                
                pdfFile.syncRelativePath = path
                
                pdfFile.syncContentHash = hash
                
                pdfFile.syncBaselineContentHash = hash
            }
            
            pdfFile.bookmarkData = bookmark
            
            try context.save()
            
        } catch {
            
            if hadChanges {
            
                pdfFile.url = previous.url
                
                pdfFile.syncRelativePath = previous.relativePath
                
                pdfFile.syncContentHash = previous.hash
                
                pdfFile.syncBaselineContentHash = previous.baselineHash
                
                pdfFile.bookmarkData = previous.bookmark
                
                pdfFile.searchableText = previous.text
                
                pdfFile.contentFingerprint = previous.fingerprint
                
                storageSettings.syncDeviceID = previousSync.deviceID
               
                storageSettings.syncCounter = previousSync.counter
                
                storageSettings.pendingSyncChanges = previousSync.pendingChanges
                
            } else {
                context.rollback()
            }
            
            throw error
        }
    }

    static func localPDFs(_ pdfFiles: [PDFFile]) throws -> [SyncLocalPDF] {
        try pdfFiles.map {
            pdfFile in
            
            SyncLocalPDF(
                id: pdfFile.libraryID!,
                url: try pdfFile.resolveURL(),
                sourceURL: pdfFile.sourceURL,
                addedAt: pdfFile.addedAt,
                baselineTags: try pdfFile.syncBaselineTags.map {
                    try JSONDecoder().decode([String].self, from: $0)
                },
                tagNames: PDFTagService.tagNames(pdfFile.tags),
                sharedHash: pdfFile.syncBaselineContentHash,
                displayFileName: pdfFile.displayFileName
            )
            
        }
    }

    static func registerPDF(_ url: URL, _ context: ModelContext, _ storageSettings: StorageSettings, _ path: String, _ hash: String, _ id: UUID? = nil, _ sourceURL: URL? = nil, _ displayFileName: String? = nil) throws {
        
        let entries = try context.fetch( FetchDescriptor<PDFFile>() )
        
        let pdfFile = entries.first {
            
            $0.url.standardizedFileURL == url.standardizedFileURL
            
        } ?? PDFFile( url, nil, Date() )
        
        if pdfFile.modelContext == nil {
            
            context.insert(pdfFile)
        
        }
        
        
        pdfFile.libraryID = pdfFile.libraryID ?? id ?? UUID()

        if let sourceURL {
            pdfFile.sourceURL = sourceURL
            
            pdfFile.displayFileName = displayFileName
        }
        
        pdfFile.url = url
        
        pdfFile.bookmarkData = try URL.securityScopedBookmarkData(url)
        
        pdfFile.syncRelativePath = path
        
        pdfFile.syncContentHash = hash
        
        pdfFile.syncBaselineContentHash = pdfFile.syncContentHash
        
        pdfFile.syncBaselineTags = try JSONEncoder().encode(PDFTagService.tagNames(pdfFile.tags))
        
        pdfFile.searchableText = nil
        
        pdfFile.contentFingerprint = nil
        
        let stamp = try nextStamp(storageSettings)
        
        let metadata = SyncPDFMetadata(pdfFile.sourceURL, pdfFile.displayFileName, stamp)
        
        let record = SyncPDFRecord( id: pdfFile.libraryID!, location: SyncPDFLocation(relativePath: path, contentHash: pdfFile.syncContentHash!, addedAt: pdfFile.addedAt, stamp: stamp ), tags: SyncPDFTags(PDFTagService.tagNames(pdfFile.tags), stamp), deleted: nil, metadata: metadata)
        
        try enqueue(record, storageSettings)
        
    }

    static func queueTags(_ names: [String], previous: [String], _ pdfFile: PDFFile, _ storageSettings: StorageSettings) throws {
        guard let id = pdfFile.libraryID else {
            return
        }

        try enqueue( SyncPDFRecord( id: id, location: nil, tags: SyncPDFTags(editing: names, previous: previous, try nextStamp(storageSettings) ), deleted: nil ), storageSettings)
        
        pdfFile.syncBaselineTags = try JSONEncoder().encode(names)
        
    }

    static func remove(_ pdfFiles: [PDFFile], _ context: ModelContext, _ storageSettings: StorageSettings) throws {
        for pdfFile in pdfFiles {
            
            guard let id = pdfFile.libraryID else {
                continue
            }

            try enqueue(SyncPDFRecord(id: id, location: nil, tags: nil, deleted: try nextStamp(storageSettings)), storageSettings)
        }

        PDFFileService.remove(pdfFiles, context)
    }

    static func apply(_ syncIndex: SyncIndex, _ context: ModelContext, _ root: URL, _ localURLs: [UUID: URL]? = nil) throws {

        let entries = try context.fetch(FetchDescriptor<PDFFile>())

        var byID = Dictionary(entries.compactMap {
            pdfFile in

            pdfFile.libraryID.map {
                ($0, pdfFile)
            }
            
        }, uniquingKeysWith: {
            first, _ in first
        })

        let removedIDs = Set(syncIndex.files.filter {
            $0.isDeleted || (localURLs != nil && localURLs?[$0.id] == nil)
        }.map(\.id))

        let deleted = entries.filter {
            pdfFile in

            guard let id = pdfFile.libraryID else {
                return false
            }

            return removedIDs.contains(id)
        }

        PDFTagService.deleteTagsOrphanedByDeleting(deleted, context)

        for pdfFile in deleted {

            byID[pdfFile.libraryID!] = nil
            
            context.delete(pdfFile)

        }

        var tags = try PDFTagService.tagsByName(context).filter {
            !$0.value.isDeleted
        }

        let store = SyncFileStore(root: root)

        for record in syncIndex.files where !removedIDs.contains(record.id) {

            guard let location = record.location else {
                continue
            }

            let url = try localURLs?[record.id] ?? store.fileURL(location.relativePath)

            let pdfFile = byID[record.id] ?? PDFFile(url, nil, location.addedAt)

            if pdfFile.modelContext == nil {

                context.insert(pdfFile)

                byID[record.id] = pdfFile

            }

            if pdfFile.url != url || pdfFile.syncContentHash != location.contentHash {

                pdfFile.url = url

                pdfFile.bookmarkData = nil

                pdfFile.searchableText = nil

                pdfFile.contentFingerprint = nil
            }

            pdfFile.libraryID = record.id

            pdfFile.addedAt = location.addedAt
            
            if let sourceURL = record.metadata?.sourceURL, pdfFile.sourceURL != sourceURL {
                pdfFile.sourceURL = sourceURL
            }
            
            if let displayFileName = record.metadata?.displayFileName, pdfFile.displayFileName != displayFileName {
                pdfFile.displayFileName = displayFileName
            }

            pdfFile.syncRelativePath = localURLs == nil ? location.relativePath : nil

            pdfFile.syncContentHash = localURLs == nil ? location.contentHash : nil

            pdfFile.syncBaselineContentHash = location.contentHash

            pdfFile.syncBaselineTags = try JSONEncoder().encode(record.tags?.names ?? [])

            if pdfFile.bookmarkData == nil, FileManager.default.fileExists(atPath: url.path) {

                pdfFile.bookmarkData = try URL.securityScopedBookmarkData(url)

            }

            let selectedTags = PDFTagService.resolveTags(record.tags?.names ?? [], context, &tags)

            if pdfFile.tags.map(\.normalizedName).sorted() != selectedTags.map(\.normalizedName).sorted() {

                pdfFile.tags = selectedTags

            }
        }

        for tag in tags.values where tag.pdfFiles.isEmpty {
            context.delete(tag)
        }

    }

    static func applyRefresh(_ syncIndex: SyncIndex, _ context: ModelContext, _ root: URL, _ storageSettings: StorageSettings, _ sentData: Data?) throws {
        
        let merged = syncIndex.merging(try pendingChanges(storageSettings))

        try apply(merged, context, root)

        storageSettings.syncCounter = max(storageSettings.syncCounter, merged.counter)

        if storageSettings.pendingSyncChanges == sentData {
            storageSettings.pendingSyncChanges = nil
        }
    }

    static func pendingChanges(_ storageSettings: StorageSettings) throws -> SyncIndex {
        try storageSettings.pendingSyncChanges.map(SyncIndex.decode) ?? SyncIndex()
    }

    private static func enqueue(_ record: SyncPDFRecord, _ storageSettings: StorageSettings) throws {
        storageSettings.pendingSyncChanges = try pendingChanges(storageSettings).merging( SyncIndex( files: [record] ) ).encoded()
    }

    private static func nextStamp(_ storageSettings: StorageSettings) throws -> SyncStamp {
        
        guard storageSettings.syncCounter < Int64.max - 1 else {
            throw SyncStoreError.invalidIndex
        }
        
        if storageSettings.syncDeviceID == nil {
            storageSettings.syncDeviceID = UUID()
        }
        
        storageSettings.syncCounter += 1
        
        return SyncStamp( counter: storageSettings.syncCounter, deviceID: storageSettings.syncDeviceID!, operationID: UUID() )
    }
}
