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
        
        if LibrarySyncService.isEnabled(modelContext), storage != .fixed {
        
            throw AppError.error("Storage is fixed to iCloud Drive/websnapshot while Sync is on.")
        
        }
        
        do {
            try upsert(modelContext,storage)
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
        
        if LibrarySyncService.isEnabled(modelContext) {
            throw AppError.error("The storage folder cannot be changed while Sync is on.")
        }

        let accessing = url.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        
        do {
            
            let bookmarkData = try URL.securityScopedBookmarkData(url)

            let pdfs = try SyncMigration.fixedStoragePDFs(url, excluding: [])

            try PDFFileService.registerUntracked(pdfs, modelContext)

            try upsert(modelContext, .fixed) {
                settings in
                
                settings.storage = .fixed
                
                settings.fixedStoragePath = url.path
            
                settings.fixedStorageBookmarkData = bookmarkData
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
        
        if LibrarySyncService.isEnabled(modelContext) {
            throw AppError.error("Turn off Sync before resetting Storage.")
        }
        
        do {
            
            try upsert(modelContext,.flexibility) {
                settings in
                
                settings.storage = .flexibility
                
                settings.fixedStoragePath = nil
                
                settings.fixedStorageBookmarkData = nil
            }
            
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
enum LibrarySyncSettings {
    static func settings(_ context: ModelContext) throws -> StorageSettings? {
    
        guard context.container.schema.entities.contains(where: {
            $0.name == "StorageSettings"
        }) else {
            return nil
        }
    
        return try context.fetch(FetchDescriptor<StorageSettings>()).first
    }

    static func isEnabled(_ context: ModelContext) -> Bool {
        ( try? settings(context) )?.syncEnabled == true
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
