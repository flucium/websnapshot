import Foundation
import SwiftData

@Model
final class AppearanceSettings{
    var appearance: Appearance
    
    init(_ appearance: Appearance) {
        self.appearance = appearance
    }
}

extension AppearanceSettings{
    enum Appearance: String, CaseIterable, Codable, Hashable, Identifiable {
        case light
        case dark
        case system

        var id: String {
            rawValue
        }
    }
}

@Model
final class StorageSettings {
    var storage: Storage
    
    var syncCounter: Int64 = 0

    var syncDeviceID: UUID? = nil
    
    var syncFolderBookmarkData: Data? = nil

    var previousFixedStorageBookmarkData: Data? = nil
    
    var fixedStorageBookmarkData: Data?
    
    var syncDriveBookmarkData: Data? = nil
    
    var pendingSyncChanges: Data? = nil

    var pendingSyncDeletions: Data? = nil
    
    var fixedStoragePath: String?
    
    var syncDrivePath: String? = nil
    
    var syncFolderPath: String? = nil
    
    var previousStorageRawValue: String? = nil
    
    var previousFixedStoragePath: String? = nil

    var syncEnabled: Bool = false

    var encryptionEnabled: Bool = false

    var cryptoLibraryID: UUID? = nil

    var cryptoKeyID: UUID? = nil

    var cryptoConfigurationRevision: UInt64? = nil
    
    var confirmBeforeDeleting: Bool = true

    var moveDeletedFilesToTrash: Bool = true

    init(_ storage: Storage) {
        self.storage = storage
        self.fixedStoragePath = nil
        self.fixedStorageBookmarkData = nil
    }
}

extension StorageSettings {
    enum Storage: String, CaseIterable, Codable, Hashable, Identifiable {
        case fixed
        case flexibility

        var id: String {
            rawValue
        }
    }
}
