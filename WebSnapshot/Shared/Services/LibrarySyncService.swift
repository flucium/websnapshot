import Combine
import Foundation
import SwiftData

@MainActor
final class LibrarySyncService: ObservableObject {
    @Published private(set) var librarySyncState = LibrarySyncState()

    @Published private(set) var isImportingPDFs = false

    @Published var convertingPDFID: PersistentIdentifier?

    
    private var indexCache = SyncIndexStore.Cache()

    private var idleContinuation: CheckedContinuation<Void, Never>?

    private var backgroundRefreshAfter: ContinuousClock.Instant?
    
    private var modeGeneration: UInt64 = 0
    
    private var activeDownloads = 0

    private var isRefreshing = false

    let fixedStorageOwnership: FixedStorageOwnership

    let crypto: LibraryCryptoService
    
    init(fixedStorageOwnership: FixedStorageOwnership? = nil, crypto: LibraryCryptoService? = nil) {
        
        self.fixedStorageOwnership = fixedStorageOwnership ?? .shared
        
        self.crypto = crypto ?? LibraryCryptoService()
    }

    static func settings(_ context: ModelContext) throws -> StorageSettings? {
        try LibrarySyncSettings.settings(context)
    }

    static func isEnabled(_ context: ModelContext) throws -> Bool {
        try LibrarySyncSettings.isEnabled(context)
    }

    static func localStorageURL(_ storageSettings: StorageSettings) throws -> URL? {
        
        guard let directory = try LibrarySyncSettings.localStorageURL(storageSettings) else {
            return nil
        }

        guard storageSettings.syncEnabled else {
            return directory
        }

        let root = try LibrarySyncSettings.folderURL(storageSettings)

        return try SyncFileStore(root: root).containsDirectory(directory) ? nil : directory
    }

    
    func requireReady() throws {
        guard !crypto.isBusy else {
            throw AppError.error("Wait for the encryption settings to finish updating.")
        }

        if librarySyncState.isSwitching {
            throw AppError.error("Wait for the library migration to finish before making changes.")
        }
    }

    func requireStorageChange(_ context: ModelContext) throws {
        
        guard try Self.settings(context)?.encryptionEnabled != true, !crypto.isUnlocked else {
            throw AppError.error("Turn off PDF Encryption and lock the folder before changing Storage or Sync.")
        }

        guard try !LibraryCryptoService.hasEncryptedPDFs(context) else {
            throw AppError.error("Storage and Sync cannot change while the library contains encrypted PDFs.")
        }
        
    }

    func requireNoPDFImport() throws {
        guard convertingPDFID == nil else {
            throw AppError.error("Wait for the PDF conversion to finish, then try again.")
        }

        
        guard !isImportingPDFs else {
            throw AppError.error("Wait for the PDF import to finish, then try again.")
        }
        
    }

    func beginPDFImport() throws {
        
        try requireReady()
        
        try requireNoPDFImport()

        isImportingPDFs = true
        
    }

    func endPDFImport() {
        crypto.endPDFImport()
        
        isImportingPDFs = false
    }

    func resetLocalLibrary(_ reset: () throws -> Void) throws {
        
        try requireReady()
        
        try requireNoPDFImport()

        guard !isRefreshing, activeDownloads == 0 else {
            throw AppError.error("Wait for the current library sync or download to finish, then try again.")
        }

        librarySyncState.isSwitching = true

        defer {
            librarySyncState.isSwitching = false
        }

        try reset()

        crypto.storageDidChange()

        modeGeneration &+= 1
        
        indexCache = SyncIndexStore.Cache()
        
        backgroundRefreshAfter = nil
        
        librarySyncState.lastError = nil

        do {
            try crypto.resetBiometrics()
        } catch {
            throw AppError.system("The library was reset, but some Touch ID registrations could not be moved to Trash.", error.localizedDescription, error)
        }
    }

    
    func setEnabled(_ enabled: Bool, _ context: ModelContext, drive: URL? = nil, localRoot: URL? = nil) async throws {
        
        try requireReady()
        
        try requireNoPDFImport()
        
        guard try Self.isEnabled(context) != enabled else {
            return
        }

        if enabled {
            try requireStorageChange(context)
        }
        
        librarySyncState.isSwitching = true
        
        defer {
            librarySyncState.isSwitching = false
        }
        
        if isRefreshing || activeDownloads > 0 {
            
            await withCheckedContinuation {
                continuation in
                
                if isRefreshing || activeDownloads > 0 {
                    
                    idleContinuation = continuation
                    
                } else {
                    continuation.resume()
                }
                
            }
        }
        
        try Task.checkCancellation()
        
        modeGeneration &+= 1
        
        indexCache = SyncIndexStore.Cache()
        
        backgroundRefreshAfter = nil
        
        librarySyncState.lastError = nil
        
        do {
            
            try context.save()
            
            if enabled {
                try await LibrarySyncMigration.enable(context, drive)
            }
            
            else {
                try await LibrarySyncMigration.disable(context, localRoot, fixedStorageOwnership)
            }

            crypto.storageDidChange()
            
        } catch {
            context.rollback()
            
            librarySyncState.lastError = AppError(error)
            
            throw error
        }
    }

    func reconnect(_ selected: URL, _ context: ModelContext) throws {
        do {
            try requireReady()
            
            try LibrarySyncSettings.reconnect(selected, context)
            
            indexCache = SyncIndexStore.Cache()
            
            backgroundRefreshAfter = nil
        } catch {
            context.rollback()
            throw error
        }
    }

    func refresh(_ context: ModelContext, background: Bool = false) async {
        
        guard !librarySyncState.isSwitching, !isRefreshing, !Task.isCancelled else {
            return
        }
        
        let generation = modeGeneration
        
        isRefreshing = true
        
        defer {
            isRefreshing = false
            
            resumeWhenIdle()
        }
        
        var needsRollback = false
        
        do {
            
            guard let setting = try LibrarySyncSettings.settings(context, checkForSyncedPDFs: false), setting.syncEnabled else {
                return
            }
            
            let sentData = setting.pendingSyncChanges
            
            let idle = sentData == nil && setting.pendingSyncDeletions == nil
            
            let now = ContinuousClock().now
            
            if background, idle, let backgroundRefreshAfter, now < backgroundRefreshAfter {
                return
            }
            
            backgroundRefreshAfter = idle ? now + .seconds(8) : nil
        
            let root = try folderURL(setting)
            
            let accessing = root.startAccessingSecurityScopedResource()
            
            defer {
                
                if accessing {
                    
                    root.stopAccessingSecurityScopedResource()
                
                }
            
            }
            
            let pending = try LibrarySyncRepository.pendingChanges(setting)

            let pdfFiles = try LibrarySyncRepository.syncedPDFs(context)

            let deviceID = setting.syncDeviceID ?? UUID()

            let counter = setting.syncCounter

            let savedCache = indexCache
            
            let (index, cache) = try await Task.detached(priority: .utility) {
                
                let store = SyncIndexStore(root: root)

                var cache = savedCache
                
                try store.publish(pending)
                
                var index = try store.load(&cache)

                if !pending.files.isEmpty {
                    index = index.merging(pending)
                }

                let changes = try SyncMigration(root: root).reconcile(index, pdfFiles, deviceID, counter, &cache)

                try store.publish(changes)

                if !changes.files.isEmpty {
                    index = index.merging(changes)
                }
                
                try store.writeSnapshot(index, &cache)
            
                return (index, cache)
            }.value
            
            
            
            guard generation == modeGeneration, setting.modelContext === context, !setting.isDeleted, setting.syncEnabled, !Task.isCancelled else {
                
                return
            }

            indexCache = cache
            
            needsRollback = true

            setting.syncDeviceID = deviceID
            
            
            
            try LibrarySyncRepository.applyRefresh(index, context, root, setting, sentData)

            if context.hasChanges {
                try context.save()
            }

            try LibraryService.retrySyncedFileDeletions(context, setting, root)
            
            librarySyncState.lastError = nil
            
        } catch {
            
            if needsRollback {
                context.rollback()
            }
            
            guard generation == modeGeneration, !Task.isCancelled else {
                return
            }
            
            backgroundRefreshAfter = nil
            
            let error = AppError(error)
            
            if librarySyncState.lastError?.diagnosticMessage != error.diagnosticMessage {
                AppLogger.record(error, "Sync iCloud Drive library")
            }
            
            librarySyncState.lastError = error
            
        }
        
    }

    func download(_ pdfFile: PDFFile, _ context: ModelContext) async throws {
        
        try Task.checkCancellation()

        try requireReady()
        
        guard let setting = try Self.settings(context), setting.syncEnabled else {
            return
        }

        activeDownloads += 1

        defer {
            activeDownloads -= 1
            
            resumeWhenIdle()
        }
        
        let generation = modeGeneration
        
        let root = try folderURL(setting)
        
        let accessing = root.startAccessingSecurityScopedResource()
        
        defer {
            
            if accessing {
                
                root.stopAccessingSecurityScopedResource()
            
            }
        
        }
        
        let storedURL = pdfFile.url

        let url = try pdfFile.resolveURL()

        let previousHash = pdfFile.syncContentHash

        let id = pdfFile.libraryID

        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()

            try SyncFileStore.download(url)

            try Task.checkCancellation()

            let hash = try SyncFileStore.contentHash(url)

            try Task.checkCancellation()

            let currentURL: URL

            if let id, previousHash != hash {
                currentURL = try SyncFileStore(root: root).versionedURL(id, url, hash)
            } else {
                currentURL = url
            }

            return (currentURL, hash)
        }

        let (currentURL, hash) = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }

        try Task.checkCancellation()

        guard generation == modeGeneration, setting.modelContext === context, !setting.isDeleted, setting.syncEnabled, pdfFile.modelContext === context, !pdfFile.isDeleted, pdfFile.url == storedURL, try pdfFile.resolveURL() == url else {
            
            throw AppError.error("The library changed during the download. Open the PDF again.")
            
        }
        
        try LibrarySyncRepository.updateLocation(pdfFile, currentURL, SyncFileStore(root: root).relativePath(currentURL), hash, setting, context)
    }
    
    
    func folderURL(_ storageSettings: StorageSettings) throws -> URL {
        try LibrarySyncSettings.folderURL(storageSettings)
    }

    func reportError(_ error: Error) {
        librarySyncState.lastError = AppError(error)
    }
    
    private func resumeWhenIdle() {
        
        guard !isRefreshing, activeDownloads == 0, let idleContinuation else {
            return
        }
        
        self.idleContinuation = nil
        
        idleContinuation.resume()
    }

}

@MainActor
enum LibrarySyncMigration {
    static func enable(_ context: ModelContext, _ selectedDrive: URL?) async throws {
        
        let setting = try LibrarySyncSettings.settings(context) ?? StorageSettings(.flexibility)
        
        if setting.modelContext == nil {
            context.insert(setting)
        }
        
        let drive = try selectedDrive.map(SyncFileStore.cloudDrive) ?? LibrarySyncSettings.driveURL(setting)
      
        let accessing = drive.startAccessingSecurityScopedResource()
        
        defer {
            
            if accessing {
                
                drive.stopAccessingSecurityScopedResource()
            
            }
        
        }
        
        let root = try SyncFileStore.prepareCloudFolder(drive)
        
        setting.syncDriveBookmarkData = try URL.securityScopedBookmarkData(drive)
        
        setting.syncDrivePath = drive.path
        
        let bookmark = try URL.securityScopedBookmarkData(root)
        
        let pdfFiles = try context.fetch(FetchDescriptor<PDFFile>())
        
        for pdfFile in pdfFiles where pdfFile.libraryID == nil {
            pdfFile.libraryID = UUID()
        }
        
        if setting.syncDeviceID == nil {
            setting.syncDeviceID = UUID()
        }
        
        
        try context.save()
        
        let local = try LibrarySyncRepository.localPDFs(pdfFiles)
        
        let deviceID = setting.syncDeviceID!
        
        let counter = setting.syncCounter
        
        let index = try await Task.detached(priority: .userInitiated) {
        
            try SyncMigration(root: root).prepareEnable(local, deviceID, counter)
        
        }.value
        
        try Task.checkCancellation()
        
        try LibrarySyncRepository.apply(index, context, root)
        
        setting.previousStorageRawValue = setting.storage.rawValue
        
        setting.previousFixedStoragePath = setting.fixedStoragePath
        
        setting.previousFixedStorageBookmarkData = setting.fixedStorageBookmarkData
        
        setting.syncFolderBookmarkData = bookmark
        
        setting.syncFolderPath = root.path
        
        setting.fixedStoragePath = root.path
        
        setting.fixedStorageBookmarkData = bookmark
        
        setting.storage = .fixed
        
        setting.syncCounter = max(setting.syncCounter, index.counter)
        
        setting.syncEnabled = true
        
        setting.pendingSyncChanges = nil
        
        try context.save()
    }

    static func disable(_ context: ModelContext, _ localRoot: URL?, _ fixedStorageOwnership: FixedStorageOwnership) async throws {
        
        guard let setting = try LibrarySyncSettings.settings(context) else {
            return
        }
        
        let root = try LibrarySyncSettings.folderURL(setting)
        
        let accessing = root.startAccessingSecurityScopedResource()
        
        defer {
        
            if accessing {
                root.stopAccessingSecurityScopedResource()
            }
            
        }
        
        guard let destination = try localRoot ?? LibrarySyncSettings.localStorageURL(setting) else {
            throw AppError.error("Choose a storage folder before turning Sync off.")
        }

        guard !FileIO.isInTrash(destination) else {
            throw AppError.error("Choose a storage folder outside the Trash before turning Sync off.")
        }

        guard try !SyncFileStore(root: root).containsDirectory(destination) else {
            throw AppError.error("Choose a storage folder outside the synced WebSnapshot folder before turning Sync off.")
        }
        
        let accessingDestination = destination.startAccessingSecurityScopedResource()
        
        defer {
            if accessingDestination {
                destination.stopAccessingSecurityScopedResource()
            }
        }
        
        let storage = StorageSettings.Storage(rawValue: setting.previousStorageRawValue ?? "") ?? .flexibility
        
        let destinationBookmark = try storage == .fixed ? URL.securityScopedBookmarkData(destination) : nil

        let ownerID = try storage == .fixed ? fixedStorageOwnership.claim(destination) : nil

        let pending = try LibrarySyncRepository.pendingChanges(setting)

        try LibraryService.retrySyncedFileDeletions(context, setting, root)

        let pdfFiles = try LibrarySyncRepository.syncedPDFs(context)

        let deviceID = setting.syncDeviceID ?? UUID()

        let counter = setting.syncCounter
        
        let importFixedStoragePDFs = storage == .fixed

        let (index, urls, localPDFs) = try await Task.detached(priority: .userInitiated) {
            
            let (index, urls) = try SyncMigration(root: root).prepareDisable(pending, destination, pdfFiles, deviceID, counter, ownerID: ownerID)
            
            let localPDFs = try importFixedStoragePDFs ? SyncMigration.fixedStoragePDFs(destination, excluding: Set(urls.values)) : []
            
            return (index, urls, localPDFs)
        }.value
        
        try Task.checkCancellation()
        
        let knownIDs = Set(index.files.map(\.id))
        
        let cached = try context.fetch(FetchDescriptor<PDFFile>())
        
        guard cached.allSatisfy({
            $0.syncRelativePath == nil || $0.libraryID.map(knownIDs.contains) == true
        }) else {
            throw SyncStoreError.invalidIndex
        }
        
        try LibrarySyncRepository.apply(index, context,  root, urls)
        
        try PDFFileService.registerUntracked(localPDFs, context)
        
        setting.storage = storage
        
        if storage == .fixed, destination.path != setting.previousFixedStoragePath {
            setting.cryptoLibraryID = nil

            setting.cryptoKeyID = nil

            setting.cryptoConfigurationRevision = nil
        }

        setting.fixedStoragePath = storage == .fixed ? destination.path : setting.previousFixedStoragePath
        
        setting.fixedStorageBookmarkData = destinationBookmark ?? setting.previousFixedStorageBookmarkData
        
        setting.previousStorageRawValue = nil
        
        setting.previousFixedStoragePath = nil
        
        setting.previousFixedStorageBookmarkData = nil
        
        setting.pendingSyncChanges = nil
        
        setting.syncEnabled = false
        
        setting.syncCounter = max(setting.syncCounter, index.counter)
        
        try context.save()
    }
}

nonisolated struct SyncMigration: Sendable {
    var root: URL

    func reconcile(_ index: SyncIndex, _ pdfs: [SyncLocalPDF], _ deviceID: UUID, _ counter: Int64, _ cache: inout SyncIndexStore.Cache) throws -> SyncIndex {
        
        let known = Dictionary(pdfs.map {
            ($0.id, $0)
        }, uniquingKeysWith: {
            first, _ in first
        })

        let store = SyncFileStore(root: root)

        var next = max(index.counter, counter)

        var changes = SyncIndex()

        for record in index.files where !record.isDeleted {
            guard let location = record.location else {
                continue
            }

            let pdfFile = known[record.id]

            let preferred = pdfFile?.relativePath == location.relativePath && pdfFile?.sharedHash == location.contentHash ? pdfFile?.url : nil

            var current = try store.currentLocation(location, preferredURL: preferred, cache: &cache).flatMap {
               
                $0.relativePath != location.relativePath || $0.contentHash != location.contentHash ? $0 : nil
                
            }
            
            let sourceURL = record.metadata == nil ? pdfFile?.sourceURL : nil
            
            let displayFileName = record.metadata == nil ? pdfFile?.displayFileName : nil
            
            guard current != nil || sourceURL != nil || displayFileName != nil else {
                continue
            }

            guard next < Int64.max - 1 else {
                throw SyncStoreError.invalidIndex
            }

            next += 1
            
            let stamp = SyncStamp(counter: next, deviceID: deviceID, operationID: UUID())
            
            if var updated = current {
                
                if updated.contentHash != location.contentHash {
                    let source = try store.fileURL(updated.relativePath)
                
                    let destination = try store.versionedURL(record.id, source, updated.contentHash)
                    
                    updated.relativePath = try store.relativePath(destination)
                    
                }
                
                updated.stamp = stamp
                
                current = updated
            }
            
            let metadata = SyncPDFMetadata(sourceURL, displayFileName, stamp)
            
            changes.files.append(SyncPDFRecord(id: record.id, location: current, tags: nil, deleted: nil, metadata: metadata))
        }

        return changes
    }

    func prepareEnable(_ syncLocalPDFFiles: [SyncLocalPDF], _ deviceID: UUID,  _ counter: Int64) throws -> SyncIndex {
        
        try FileManager.default.createDirectory( at: root, withIntermediateDirectories: true)
        
        var index = try SyncIndexStore(root: root).load()

        var cache = SyncIndexStore.Cache()

        var changes = try reconcile(index, [], deviceID, counter, &cache)

        index = index.merging(changes)
        
        var next = max(counter, index.counter)
        
        for pdfFile in syncLocalPDFFiles {
            
            let existing = index.files.first {
            
                $0.id == pdfFile.id
            
            }
            
            if existing?.isDeleted == true {
                
                continue
            
            }
            
            let hash = try SyncFileStore.contentHash(pdfFile.url)
            
            guard next < Int64.max - 1 else {
                
                throw SyncStoreError.invalidIndex
            
            }
            
            next += 1
            
            let stamp = SyncStamp( counter: next, deviceID: deviceID, operationID: UUID() )
            
            
            var location: SyncPDFLocation
            
            if let current = existing?.location, current.contentHash == hash || pdfFile.sharedHash == hash {
            
                location = current
                
                if current.contentHash == hash {
                    try SyncFileStore.copy(pdfFile.url, to: SyncFileStore(root: root).fileURL(current.relativePath), expectedHash: hash)
                }
                
            } else {
                
                let path = SyncFileStore.relativePath(pdfFile.id, hash, pdfFile.url.lastPathComponent)
                
                let destination = try SyncFileStore(root: root).fileURL(path)
                
                try SyncFileStore.copy(pdfFile.url, to: destination, expectedHash: hash)
                
                location = SyncPDFLocation( relativePath: path, contentHash: hash, addedAt: pdfFile.addedAt, stamp: stamp)
                
            }
            
            
            var tags: SyncPDFTags
            
            if let current = existing?.tags, let baseline = pdfFile.baselineTags {
                
                tags = pdfFile.tagNames == baseline ? current : SyncPDFTags( editing: pdfFile.tagNames, previous: baseline, stamp)
                
            } else {
                
                tags = SyncPDFTags( pdfFile.tagNames,  stamp)
                
            }
            
            
            tags.stamp = stamp
            
            let metadata = existing?.metadata == nil ? SyncPDFMetadata(pdfFile.sourceURL, pdfFile.displayFileName, stamp) : nil
            
            let record = SyncPDFRecord( id: pdfFile.id, location: location, tags: tags, deleted: nil, metadata: metadata)
            
            changes = changes.merging(SyncIndex(files: [record]))
            
            index = index.merging( SyncIndex( files: [record] ) )
            
        }
        
        
        try SyncIndexStore(root: root).publish(changes)
        
        try SyncIndexStore(root: root).writeSnapshot(index)
        
        return index
    }

    func prepareDisable(_ pending: SyncIndex, _ localRoot: URL, _ syncLocalPDFFiles: [SyncLocalPDF] = [], _ deviceID: UUID = UUID(), _ counter: Int64 = 0, ownerID: UUID? = nil) throws -> (SyncIndex, [UUID: URL]) {
        
        try SyncIndexStore(root: root).publish(pending)
        
        var index = try SyncIndexStore(root: root).load().merging(pending)

        var cache = SyncIndexStore.Cache()

        let changes = try reconcile(index, syncLocalPDFFiles, deviceID, counter, &cache)

        try SyncIndexStore(root: root).publish(changes)

        index = index.merging(changes)

        if !changes.files.isEmpty {
            try SyncIndexStore(root: root).writeSnapshot(index)
        }

        if let ownerID {
            try FixedStorageOwnership.requireOwnership(of: localRoot, ownerID: ownerID)
        }
        
        var destinations: [UUID: URL] = [:]

        var usedDestinations: Set<URL> = []
        
        for (offset, record) in index.files.enumerated() where !record.isDeleted {
        
            guard var location = record.location else {
                throw SyncStoreError.invalidIndex
            }
            
            let source = try SyncFileStore(root: root).fileURL(location.relativePath)

            guard try SyncFileStore.isPresent(source) else {
                throw SyncStoreError.unavailableFile
            }
            
            do {
                location.contentHash = try SyncFileStore.contentHash(source)
            } catch where FileIO.isMissingFileError(error) {
                throw SyncStoreError.unavailableFile
            }
            
            index.files[offset].location = location
            
            var destination = localRoot.appendingPathComponent(source.lastPathComponent)
            
            var suffix = 2
            
            while try SyncFileStore.isPresent(destination) {
                let canonical = destination.resolvingSymlinksInPath().standardizedFileURL

                let values = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])

                if !usedDestinations.contains(canonical), values.isRegularFile == true, values.isSymbolicLink != true,
                   try SyncFileStore.contentHash(destination) == location.contentHash {
                    
                    break
                }

                destination = localRoot.appendingPathComponent(URL.pdfFileName(source.lastPathComponent, nil, " \(suffix)"))
                suffix += 1
            }
            
            try SyncFileStore.copy(source, to: destination, expectedHash: location.contentHash)
            
            destinations[record.id] = destination

            usedDestinations.insert(destination.resolvingSymlinksInPath().standardizedFileURL)
            
        }
        
        return (index, destinations)
        
    }

    static func fixedStoragePDFs(_ directory: URL, excluding copied: Set<URL>) throws -> [URL] {
        
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        
        let copiedPaths = Set(copied.map(\.standardizedFileURL))
        
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])

        return try files.filter {
            url in
            
            guard url.pathExtension.lowercased() == "pdf", !copiedPaths.contains(url.standardizedFileURL) else {
                return false
            }

            let values = try url.resourceValues(forKeys: keys)
        
            return values.isRegularFile == true && values.isSymbolicLink != true && LibraryService.isImportablePDF(url)
        }
    }
}
