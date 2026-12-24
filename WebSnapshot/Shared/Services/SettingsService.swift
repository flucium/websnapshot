import Foundation
import SwiftData


enum AppearanceSettingsService {
    
    static func appearance(_ appearanceSettings: [AppearanceSettings]) -> AppearanceSettings.Appearance {
        appearanceSettings.first?.appearance ?? .system
    }
    
    static func title(_ appearance: AppearanceSettings.Appearance) -> String {
        switch appearance {
        case .light:
            return "Light"
            
        case .dark:
            return "Dark"
        
        case .system:
            return "System"
        }
    }
    
    static func save(_ modelContext:ModelContext, _ appearance: AppearanceSettings.Appearance) throws  {
        do {
            
            try upsert( modelContext, appearance)
            
        } catch let error as AppError {
            modelContext.rollback()
            
            throw error
        } catch {
            modelContext.rollback()
            throw AppError.system("The appearance setting could not be saved.",error.localizedDescription,error)
        }
    }
    
    static func load(_ modelContext: ModelContext)throws -> AppearanceSettings {
        do{
            let settings = try fetch(modelContext)
            
            return settings.first ?? AppearanceSettings(.system)
            
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.system("The appearance setting could not be loaded.",error.localizedDescription,error)
        }
        
    }
    
    static func reset(_ modelContext: ModelContext) throws{
        do {
            
            try upsert(modelContext,.system)
            
        } catch let error as AppError {
            
            modelContext.rollback()
            
            throw error
        } catch {
            modelContext.rollback()
            
            throw AppError.system("The appearance setting could not be reset.",error.localizedDescription,error)
        }
    }
    
    private static func upsert(_ modelContext:ModelContext,_ appearance: AppearanceSettings.Appearance) throws{
        let settings = try fetch(modelContext)
        
        let current = settings.first ?? AppearanceSettings(appearance)
        
        if settings.isEmpty {
            modelContext.insert(current)
        } else {
            current.appearance = appearance
        }
        
        for duplicated in settings.dropFirst() {
            modelContext.delete(duplicated)
        }
        
        try modelContext.save()
    }
    
    
    private static func fetch(_ modelContext:ModelContext) throws -> [AppearanceSettings] {
        return try modelContext.fetch(FetchDescriptor<AppearanceSettings>())
    }
    
}

enum StorageSettingsService {

    static func storage(_ storageSettings: [StorageSettings]) -> StorageSettings.Storage {
        
        if storageSettings.first?.syncEnabled == true {
            
            return .fixed
        
        }
        
        return storageSettings.first?.storage ?? .flexibility
    }

    static func fixedStoragePath(_ storageSettings: [StorageSettings]) -> String? {
        
        if storageSettings.first?.syncEnabled == true {
            
            return storageSettings.first?.syncFolderPath
        
        }
        
        return storageSettings.first?.fixedStoragePath
    }

    static func fixedStorageURL(_ storageSettings: [StorageSettings], _ librarySyncService: LibrarySyncService) throws -> URL? {
        
        if let setting = storageSettings.first, setting.syncEnabled {
        
            return try librarySyncService.folderURL(setting)
        
        }
        
        guard let bookmarkData = storageSettings.first?.fixedStorageBookmarkData else {
            return nil
        }

        var isStale = false
        
        let url: URL

        do {
            
            url = try URL.resolveSecurityScopedBookmarkData(bookmarkData, &isStale)
            
        } catch {
            
            guard URL.bookmarkTargetIsMissing(bookmarkData, error), let path = storageSettings.first?.fixedStoragePath else {
                throw error
            }

            return URL(fileURLWithPath: path, isDirectory: true)
        }

        if FileIO.isInTrash(url) {
            
            return storageSettings.first?.fixedStoragePath.map {
                URL(fileURLWithPath: $0, isDirectory: true)
            }
            
        }

        if isStale {
            AppLogger.recordDiagnostic("The fixed storage bookmark is stale.","Resolve fixed storage folder",url)
        }

        return url
    }

    static func requireFixedOwnership(for files: [URL], _ setting: StorageSettings?, _ librarySyncService: LibrarySyncService) throws {
        
        guard !files.isEmpty, let setting, !setting.syncEnabled else {
            return
        }

        let savedDirectory = setting.fixedStoragePath.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        
        let directory = (try? fixedStorageURL([setting], librarySyncService)) ?? savedDirectory

        guard let directory else {
            return
        }

        let path = directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        
        guard files.contains(where: {
            
            let parent = $0.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL

            return parent.pathComponents.starts(with: path)
            
        }) else {
            return
        }

        try librarySyncService.fixedStorageOwnership.requireOwnership(of: directory)
    }

    static func title(_ storage: StorageSettings.Storage) -> String {
        switch storage {
            
        case .fixed:
            return "Fixed"
            
        case .flexibility:
            return "Flexibility"
        }
        
    }

    static func save(_ modelContext: ModelContext,_ storage: StorageSettings.Storage, _ librarySyncService: LibrarySyncService) throws {
        
        try librarySyncService.requireReady()
        
        try librarySyncService.requireNoPDFImport()
        
        if storage != .fixed {
            try librarySyncService.requireStorageChange(modelContext)
        }

        if try LibrarySyncService.isEnabled(modelContext), storage != .fixed {
        
            throw AppError.error("Storage is fixed to iCloud Drive/websnapshot while Sync is on.")
        
        }
        
        do {
            let previous = try LibrarySyncSettings.settings(modelContext)?.storage

            try upsert(modelContext,storage)

            if previous != storage {
                librarySyncService.crypto.storageDidChange()
            }
            
        } catch let error as AppError {
            modelContext.rollback()
            
            throw error
        } catch {
            modelContext.rollback()
            throw AppError.system("The storage setting could not be saved.",error.localizedDescription,error)
        }
    }

    static func saveFixedStorage(_ modelContext: ModelContext,_ url: URL, _ librarySyncService: LibrarySyncService) throws {
        
        try librarySyncService.requireReady()
        
        try librarySyncService.requireNoPDFImport()
        
        if try LibrarySyncService.isEnabled(modelContext) {
            throw AppError.error("The storage folder cannot be changed while Sync is on.")
        }

        try librarySyncService.requireStorageChange(modelContext)

        let accessing = url.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        
        do {
            
            let bookmarkData = try URL.securityScopedBookmarkData(url)

            try librarySyncService.fixedStorageOwnership.claim(url)

            let pdfs = try SyncMigration.fixedStoragePDFs(url, excluding: [])

            try PDFFileService.registerUntracked(pdfs, modelContext)

            var folderChanged = false

            try upsert(modelContext, .fixed) {
                settings in
                
                settings.storage = .fixed
                
                if settings.fixedStoragePath != url.path {
                    folderChanged = true
                    
                    settings.cryptoLibraryID = nil
                    
                    settings.cryptoKeyID = nil
                    
                    settings.cryptoConfigurationRevision = nil
                }

                settings.fixedStoragePath = url.path
            
                settings.fixedStorageBookmarkData = bookmarkData
            }

            if folderChanged {
                librarySyncService.crypto.storageDidChange()
            }
            
        } catch let error as AppError {
            modelContext.rollback()
            
            throw error
        } catch {
            modelContext.rollback()
            
            throw AppError.system("The fixed storage folder could not be saved.",error.localizedDescription,error)
        }
    }

    static func load(_ modelContext: ModelContext) throws -> StorageSettings {
        do {
            
            let settings = try fetch(modelContext)

            return settings.first ?? StorageSettings(.flexibility)
            
        } catch let error as AppError {
            
            throw error
            
        } catch {
            throw AppError.system("The storage setting could not be loaded.",error.localizedDescription,error)
        }
    }

    static func saveDeletion(_ modelContext: ModelContext, _ confirmBeforeDeleting: Bool, _ moveDeletedFilesToTrash: Bool) throws {
        do {
            let settings = try load(modelContext)

            guard settings.confirmBeforeDeleting != confirmBeforeDeleting || settings.moveDeletedFilesToTrash != moveDeletedFilesToTrash else {
                return
            }

            if settings.modelContext == nil {
                modelContext.insert(settings)
            }

            settings.confirmBeforeDeleting = confirmBeforeDeleting

            settings.moveDeletedFilesToTrash = moveDeletedFilesToTrash

            try modelContext.save()
        } catch let error as AppError {
            modelContext.rollback()
            throw error
        } catch {
            modelContext.rollback()
            throw AppError.system("The deletion settings could not be saved.",error.localizedDescription,error)
        }
    }

    static func reset(_ modelContext: ModelContext, _ librarySyncService: LibrarySyncService) throws {
        try librarySyncService.requireReady()
        try librarySyncService.requireStorageChange(modelContext)
        
        if try LibrarySyncService.isEnabled(modelContext) {
            throw AppError.error("Turn off Sync before resetting Storage.")
        }
        
        do {
            
            try upsert(modelContext,.flexibility) {
                settings in
                
                settings.storage = .flexibility
                
                settings.fixedStoragePath = nil
                
                settings.fixedStorageBookmarkData = nil

                settings.cryptoLibraryID = nil
                
                settings.cryptoKeyID = nil
                
                settings.cryptoConfigurationRevision = nil
            }

            librarySyncService.crypto.storageDidChange()
            
        } catch let error as AppError {
            modelContext.rollback()
            
            throw error
        } catch {
            modelContext.rollback()
            
            throw AppError.system("The storage setting could not be reset.",error.localizedDescription,error)
        }
    }

    private static func upsert(_ modelContext: ModelContext,_ storage: StorageSettings.Storage,_ update: ((StorageSettings) -> Void)? = nil) throws {
        
        let settings = try fetch(modelContext)
        
        let current = settings.first ?? StorageSettings(storage)
        
        if settings.isEmpty {
            
            modelContext.insert(current)
        } else {
            current.storage = storage
        }

        update?(current)

        for duplicated in settings.dropFirst() {
            modelContext.delete(duplicated)
        }

        try modelContext.save()
    }

    private static func fetch(_ modelContext: ModelContext) throws -> [StorageSettings] {
        try modelContext.fetch(FetchDescriptor<StorageSettings>())
    }
}

@MainActor
final class FixedStorageOwnership {
    
    private nonisolated struct Marker: Codable {
        let version: Int
        let ownerID: UUID
    }
    
    private let readOwnerID: @MainActor () throws -> UUID?
    
    private let deleteOwnerID: @MainActor () throws -> Void

    private let createOwnerID: @MainActor (UUID) throws -> Bool
    
    static let shared = FixedStorageOwnership()
    
    init(readOwnerID: @escaping @MainActor () throws -> UUID? = {
        try FixedStorageOwnerFile.local.read()
    },
         createOwnerID: @escaping @MainActor (UUID) throws -> Bool = {
        try FixedStorageOwnerFile.local.create($0)
    },
         deleteOwnerID: @escaping @MainActor () throws -> Void = {
        try FixedStorageOwnerFile.local.reset()
    }) {
        
        self.readOwnerID = readOwnerID
        
        self.createOwnerID = createOwnerID
        
        self.deleteOwnerID = deleteOwnerID
        
    }
    

    func requireOwnership(of directory: URL) throws {
        let marker = try Self.readMarker(in: directory)
        
        _ = try Self.verify(marker?.ownerID, against: readOwnerID())
    }

    func resetOwnerID() throws {
        try deleteOwnerID()
    }

    
    
    @discardableResult
    nonisolated static func verify(_ folderOwner: UUID?, against owner: @autoclosure () throws -> UUID?) throws -> UUID {
        
        guard let folderOwner else {
            throw AppError.error("Choose this Fixed folder again in Settings before changing its files.")
        }

        guard folderOwner == (try owner()) else {
            throw AppError.error("This folder is assigned to another Mac. Choose a different folder.")
        }

        return folderOwner
    }
    
    
    // UUID
    @discardableResult
    func claim(_ directory: URL) throws -> UUID {
        let url = Self.markerURL(directory)

        return try SyncFileStore.coordinatedWrite(url) {
            markerURL in
            
            if let owner = try Self.readMarker(at: markerURL)?.ownerID {
                return try Self.verify(owner, against: readOwnerID())
            }

            let owner: UUID
            
            if let existing = try readOwnerID() {
                
                owner = existing
            } else {
                
                let candidate = UUID()
                
                if try createOwnerID(candidate) {
                    owner = candidate
                } else if let existing = try readOwnerID() {
                    owner = existing
                } else {
                    throw AppError.error("The folder owner ID could not be read. Choose the folder again to retry.")
                }
            }

            do {
                let data = try JSONEncoder().encode(Marker(version: 1, ownerID: owner))
                
                try data.write(to: markerURL, options: .withoutOverwriting)
                
                return owner
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                return try Self.verify(Self.readMarker(at: markerURL)?.ownerID, against: owner)
            }
        }
    }

    nonisolated static func requireOwnership(of directory: URL, ownerID: UUID) throws {
        _ = try verify(readMarker(in: directory)?.ownerID, against: ownerID)
    }

    private nonisolated static func markerURL(_ directory: URL) -> URL {
        directory.appendingPathComponent("sync_off.txt")
    }

    private nonisolated static func readMarker(in directory: URL) throws -> Marker? {
        let accessing = directory.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                directory.stopAccessingSecurityScopedResource()
            }
        }

        let url = markerURL(directory)
        
        guard try markerIsPresent(at: url) else {
            return nil
        }

        return try SyncFileStore.coordinatedRead(url) {
            try readMarker(at: $0)
        }
    }

    private nonisolated static func markerIsPresent(at url: URL) throws -> Bool {
        do {
            _ = try url.resourceValues(forKeys: [.isRegularFileKey])
            
            return true
            
        } catch where FileIO.isMissingFileError(error) {
            let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")

            do {
                
                _ = try placeholder.resourceValues(forKeys: [.isRegularFileKey])
                
            } catch where FileIO.isMissingFileError(error) {
                return false
            }

            throw AppError.error("The folder owner file has not downloaded. Wait for iCloud Drive and try again.")
        }
    }

    private nonisolated static func readMarker(at url: URL) throws -> Marker? {
        
        guard try markerIsPresent(at: url) else {
            return nil
        }

        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey])

        guard values.ubiquitousItemDownloadingStatus != .notDownloaded else {
            throw AppError.error("The folder owner file has not downloaded. Wait for iCloud Drive and try again.")
        }

        guard NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty != false else {
            throw AppError.error("The folder owner file has conflicting versions. Resolve the conflict before using this folder.")
        }

        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= 4_096,
              
              let marker = try? JSONDecoder().decode(Marker.self, from: Data(contentsOf: url)), marker.version == 1 else {
            
            throw AppError.error("The folder owner file is invalid. Choose a different folder in Settings.")
        }

        return marker
    }
    
    
}

@MainActor
struct FixedStorageOwnerFile {

    private nonisolated struct Record: Codable {
        let version: Int
        let ownerID: UUID
    }

    static let local = FixedStorageOwnerFile(directory: URL.applicationSupportDirectory.appendingPathComponent("WebSnapshot", isDirectory: true))

    let directory: URL

    func read() throws -> UUID? {
        do {
            
            guard let file = try existingFile() else {
                return nil
            }

            guard file.size > 0, file.size <= 4_096 else {
                throw AppError.error("This Mac’s folder owner ID file is invalid.")
            }

            let data = try Data(contentsOf: file.url)

            guard let record = try? JSONDecoder().decode(Record.self, from: data), record.version == 1 else {
                throw AppError.error("This Mac’s folder owner ID file is invalid.")
            }

            return record.ownerID
            
        } catch let error as AppError {
            throw error
        } catch {
            
            throw AppError.system("This Mac’s folder owner ID could not be read from Application Support.", error.localizedDescription, error)
            
        }
    }

    func create(_ id: UUID) throws -> Bool {
        
        do {
            
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            var url = try fileURL()

            let data = try JSONEncoder().encode(Record(version: 1, ownerID: id))

            do {
                
                try data.write(to: url, options: .withoutOverwriting)
                
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                return false
            }

            var values = URLResourceValues()
            
            values.isExcludedFromBackup = true

            do {
                try url.setResourceValues(values)
            } catch {
                AppLogger.recordDiagnostic(error.localizedDescription, "Exclude folder owner ID from backup", url)
            }

            return true
            
        } catch let error as AppError {
            throw error
        } catch {
            
            throw AppError.system("This Mac’s folder owner ID could not be saved in Application Support.", error.localizedDescription, error)
            
        }
    }

    func reset() throws {
        
        guard let file = try existingFile() else {
            return
        }

        try FileIO.moveToTrash(file.url)
    }

    private func fileURL() throws -> URL {
        
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey])

        guard values.isDirectory == true, values.isSymbolicLink != true, values.isUbiquitousItem != true else {
            throw AppError.error("The folder owner ID must be stored in a local Application Support directory.")
        }

        return directory.appendingPathComponent("folder_owner.json")
    }

    private func existingFile() throws -> (url: URL, size: Int)? {
        do {
            
            let url = try fileURL()

            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .fileSizeKey])

            guard values.isRegularFile == true, values.isSymbolicLink != true, values.isUbiquitousItem != true, let size = values.fileSize else {
                
                throw AppError.error("This Mac’s folder owner ID file is invalid.")
                
            }

            return (url, size)
            
        } catch where FileIO.isMissingFileError(error) {
            return nil
        }
    }
}

@MainActor
enum LibrarySyncSettings {
    
    static func settings(_ context: ModelContext, checkForSyncedPDFs: Bool = true) throws -> StorageSettings? {
        
        guard context.container.schema.entities.contains(where: {
            $0.name == "StorageSettings"
        }) else {
            return nil
        }
        
        var descriptor = FetchDescriptor<StorageSettings>()
        descriptor.fetchLimit = 1
        
        if let setting = try context.fetch(descriptor).first {
            return setting
        }
        
        if checkForSyncedPDFs, context.container.schema.entities.contains(where: {
            $0.name == "PDFFile"
        }) {
            
            var syncedPDFs = FetchDescriptor<PDFFile>(predicate: #Predicate {
                $0.syncRelativePath != nil
            })
            syncedPDFs.fetchLimit = 1
            
            if try !context.fetch(syncedPDFs).isEmpty {
                throw AppError.error("The library contains synced PDFs, but its Sync settings are missing.")
            }
            
        }
        
        return nil
    }

    static func isEnabled(_ context: ModelContext) throws -> Bool {
        try settings(context)?.syncEnabled == true
    }

    static func localStorageURL(_ storageSettings: StorageSettings) throws -> URL? {
        
        guard storageSettings.previousStorageRawValue == StorageSettings.Storage.fixed.rawValue, let bookmark = storageSettings.previousFixedStorageBookmarkData else {
            
            return nil
            
        }
        
        guard let url = try? resolveBookmarkedURL(bookmark), !FileIO.isInTrash(url) else {
            return nil
        }

        let accessing = url.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == true else {
            return nil
        }

        return url
    }

    static func folderURL(_ storageSettings: StorageSettings) throws -> URL {
        
        guard let bookmark = storageSettings.syncFolderBookmarkData else {
        
            throw AppError.permissionDenied("Reconnect the websnapshot folder in Settings to resume Sync.")
        
        }
        
        
        var stale = false
        
        let root = try URL.resolveSecurityScopedBookmarkData(bookmark, &stale)
        
        guard root.lastPathComponent == "websnapshot", let savedPath = storageSettings.syncFolderPath, root.resolvingSymlinksInPath().standardizedFileURL == URL(fileURLWithPath: savedPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL else {
            
            throw AppError.permissionDenied("Reconnect iCloud Drive/websnapshot in Settings to resume Sync.")
            
        }
        
        return root
    }

    static func driveURL(_ storageSettings: StorageSettings) throws -> URL {
        guard let bookmark = storageSettings.syncDriveBookmarkData, let savedPath = storageSettings.syncDrivePath else {
            throw AppError.permissionDenied("Allow access to iCloud Drive in Settings to turn on Sync.")
        }
        
        var stale = false
        
        let drive = try URL.resolveSecurityScopedBookmarkData(bookmark, &stale)
        
        _ = try SyncFileStore.cloudDrive(drive)
        
        guard drive.resolvingSymlinksInPath().standardizedFileURL == URL(fileURLWithPath: savedPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL else {
            
            throw AppError.permissionDenied("Reconnect iCloud Drive in Settings to turn on Sync.")
            
        }
        
        return drive
    }

    static func reconnect(_ selected: URL, _ context: ModelContext) throws {
        let accessing = selected.startAccessingSecurityScopedResource()

        defer {

            if accessing {
                selected.stopAccessingSecurityScopedResource()
            }
        }

        guard let setting = try Self.settings(context) else {
            return
        }

        let drive = try SyncFileStore.cloudDrive(selected)

        let folder = try SyncFileStore.cloudFolder(drive)

        if let savedPath = setting.syncDrivePath, URL(fileURLWithPath: savedPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL != drive.resolvingSymlinksInPath().standardizedFileURL {

            throw SyncStoreError.wrongDrive

        }

        setting.syncDriveBookmarkData = try URL.securityScopedBookmarkData(drive)

        setting.syncDrivePath = drive.path

        if FileManager.default.fileExists(atPath: folder.path) {
            let bookmark = try URL.securityScopedBookmarkData(folder)

            setting.syncFolderBookmarkData = bookmark

            if setting.syncEnabled { setting.fixedStorageBookmarkData = bookmark }
        }

        try context.save()

    }
}
