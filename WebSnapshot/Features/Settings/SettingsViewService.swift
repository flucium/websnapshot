import AppKit
import Foundation
import SwiftData

@MainActor
final class SettingsViewService {
    static func changeSync(_ settingsViewState: SettingsViewState, _ context: ModelContext, _ enabled: Bool, _ librarySyncService: LibrarySyncService, chooseDirectory: @MainActor (URL?, String, String) -> URL? = directoryPanel) async -> Bool {
        
        do {
            try librarySyncService.requireReady()
            
            let saved = try LibrarySyncService.settings(context)
            
            guard (saved?.syncEnabled == true) != enabled else {
                return true
            }
            
            if enabled {
                try librarySyncService.requireStorageChange(context)

                if saved?.syncDriveBookmarkData != nil {
                
                    try await librarySyncService.setEnabled(true, context)
                    
                } else {
                    
                    guard let selected = chooseDirectory(SyncFileStore.defaultCloudDriveURL, "Allow Access to iCloud Drive", "Enable Sync") else {
                        
                        return false
                    }
                    
                    try await librarySyncService.setEnabled(true, context, drive: selected)
                }
                
            } else {
                
                guard let saved else {
                    return false
                }
                
                if try LibrarySyncService.localStorageURL(saved) != nil {
                    
                    try await librarySyncService.setEnabled(false, context)
                    
                } else {
                    
                    let initial = saved.previousFixedStoragePath.map {
                        URL(fileURLWithPath: $0, isDirectory: true)
                    }
                    
                    guard let selected = chooseDirectory(initial, "Choose Folder for Synced PDFs", "Copy and Turn Off Sync") else {
                        return false
                    }
                    
                    try await librarySyncService.setEnabled(false, context, localRoot: selected)
                }
            }
            
            
            clearError(settingsViewState)
            
            return true
        } catch {
            
            handle(error, "Sync Could Not Be Changed", "Change library sync", settingsViewState)
            
            return false
        }
        
    }

    static func reconnectSync(_ settingsViewState: SettingsViewState, _ context: ModelContext, _ librarySyncService: LibrarySyncService) {
        
        guard let selected = directoryPanel(SyncFileStore.defaultCloudDriveURL, "Reconnect iCloud Drive", "Reconnect") else {
            return
        }
        
        do {
            try librarySyncService.reconnect(selected, context)
            
            clearError(settingsViewState)
            
        } catch {
            handle(error, "Sync Folder Could Not Be Reconnected", "Reconnect sync folder", settingsViewState)
        }
    }
    
    @discardableResult
    static func saveAppearance(_ settingsViewState: SettingsViewState,_ modelContext: ModelContext,_ appearance: AppearanceSettings.Appearance) -> Bool {
        
        do {
            
            guard try AppearanceSettingsService.load(modelContext).appearance != appearance else {
                return true
            }

            try AppearanceSettingsService.save(modelContext, appearance)
            
            clearError(settingsViewState)
            
            return true
        } catch {
            handle(error, "Appearance Could Not Be Changed", "Save appearance setting", settingsViewState)
            
            return false
        }
    }


    static func chooseFixedStorage(_ settingsViewState: SettingsViewState,_ modelContext: ModelContext,_ fixedStoragePath: String?, _ librarySyncService: LibrarySyncService) {
        
        var selectedURL: URL?
        
        do {
            
            guard !librarySyncService.librarySyncState.isSwitching, try !LibrarySyncService.isEnabled(modelContext) else {
                return
            }
            
            let currentURL = fixedStoragePath.map {
                URL(fileURLWithPath: $0, isDirectory: true)
            }
            
            selectedURL = directoryPanel(currentURL)
            
            guard let selectedURL else {
                return
            }
            
            try StorageSettingsService.saveFixedStorage(modelContext, selectedURL, librarySyncService)
            
            clearError(settingsViewState)
        } catch {
            handle(error,"Storage Folder Could Not Be Changed","Save fixed storage folder",settingsViewState,selectedURL)
        }
    }

    static func refreshContentCache(_ settingsViewState: SettingsViewState, _ modelContext: ModelContext, _ contentService: LibraryContentService) {
        
        guard let task = contentService.refreshContentCache(modelContext) else {
            return
        }
        
        clearError(settingsViewState)

        Task {
            @MainActor in
            
            do {
                try await task.value
            } catch {
                handle(error, "Search Cache Could Not Be Refreshed", "Refresh content search cache", settingsViewState)
            }
        }
    }


    static func confirmResetWebSnapshot(_ settingsViewState: SettingsViewState, _ context: ModelContext, _ librarySyncService: LibrarySyncService, libraryContentService: LibraryContentService) {
       
        // Msg
        let message = """
        PDFs registered in the library and stored locally will be moved to Trash. Files in iCloud and iCloud Drive will be kept.

        Touch ID registrations for all WebSnapshot folders on this Mac will be moved to Trash. Keep your encryption passwords for recovery.

        WebSnapshot will erase all library entries, tags, and search data on this Mac. Its appearance, storage, deletion, and display settings will return to their defaults, and its saved iCloud connection will be cleared.
        """

        // Reset checkbox
        let ownerIDOption = NSButton(checkboxWithTitle: "Also reset this Mac’s folder owner ID", target: nil, action: nil)

        ownerIDOption.state = .off

        ownerIDOption.sizeToFit()

        guard confirmReset("Reset WebSnapshot on This Mac?", message, .warning, accessoryView: ownerIDOption) else {
            return
        }

        let resetOwnerID = ownerIDOption.state == .on
        
        var finalMessage = "Click OK to move local library PDFs and Touch ID registrations to Trash and erase the app’s local data and settings."
        
        if resetOwnerID {
            
            finalMessage += "\n\nThis Mac’s folder owner ID file will be moved from Application Support to Trash. Choose a new Fixed folder after the reset. Existing folders assigned to the old ID require an ownership transfer."
            
        }

        guard confirmReset("Are You Sure You Want to Delete This Data?", finalMessage, .critical) else {
        
            return
        }
        

        do {
            
            guard !libraryContentService.state.isRefreshingCache else {
                throw AppError.error("Wait for the search cache refresh to finish, then try again.")
            }

            try LibraryService.resetLocalData(context, librarySyncService)

            libraryContentService.libraryDidClear()

            WebSnapshotApp.resetLibraryDisplaySettings()

            clearError(settingsViewState)
            
        } catch {
            handle(error, "WebSnapshot Could Not Be Reset", "Reset WebSnapshot on this Mac", settingsViewState)
            
            return
        }

        // Reset Owner ID
        if resetOwnerID {
            do {
                try librarySyncService.fixedStorageOwnership.resetOwnerID()
            } catch {
                let appError = AppError(error)
                
                let failure = AppError.system("The local data was reset, but this Mac’s folder owner ID file could not be moved to Trash.", appError.diagnosticMessage, error)
                
                handle(failure, "Folder Owner ID Could Not Be Reset", "Reset folder owner ID", settingsViewState)
            }
        }
    }
    
    @discardableResult
    static func saveStorage(_ settingsViewState: SettingsViewState,_ modelContext: ModelContext,_ storage: StorageSettings.Storage, _ librarySyncService: LibrarySyncService) -> Bool {
        
        do {
            guard try StorageSettingsService.load(modelContext).storage != storage else {
                return true
            }

            try StorageSettingsService.save(modelContext, storage, librarySyncService)
            
            clearError(settingsViewState)
            
            return true
        } catch {
            handle(error, "Storage Could Not Be Changed", "Save storage setting", settingsViewState)
            
            return false
        }
    }

    @discardableResult
    static func saveDeletion(_ settingsViewState: SettingsViewState, _ modelContext: ModelContext, _ confirmBeforeDeleting: Bool, _ moveDeletedFilesToTrash: Bool) -> Bool {
        
        do {
            let settings = try StorageSettingsService.load(modelContext)

            guard settings.confirmBeforeDeleting != confirmBeforeDeleting || settings.moveDeletedFilesToTrash != moveDeletedFilesToTrash else {
                return true
            }

            try StorageSettingsService.saveDeletion(modelContext, confirmBeforeDeleting, moveDeletedFilesToTrash)

            clearError(settingsViewState)

            return true
        } catch {
            handle(error, "Deletion Settings Could Not Be Changed", "Save deletion settings", settingsViewState)

            return false
        }
    }
    
    @discardableResult
    static func deleteLibrary(_ settingsViewState: SettingsViewState, _ context: ModelContext, _ librarySyncService: LibrarySyncService, libraryContentService: LibraryContentService) -> Bool {
        
        guard !libraryContentService.state.isRefreshingCache else {
            return false
        }

        do {
            try LibraryService.deleteAll(context, librarySyncService)
            
            libraryContentService.libraryDidClear()
            
            clearError(settingsViewState)
            
            return true
        } catch {
            handle(error, "Library Could Not Be Deleted", "Delete all library files and tags", settingsViewState)
            return false
        }
    }

    private static func confirmReset(_ title: String, _ message: String, _ style: NSAlert.Style, accessoryView: NSView? = nil) -> Bool {
        
        let alert = NSAlert()

        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = style
        alert.accessoryView = accessoryView

        // OK | Cancel
        alert.addButton(withTitle: "OK").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"

        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func clearError(_ state: SettingsViewState) {
        
        if state.appError != nil {
            state.appError = nil
        }
        
    }

    private static func handle(_ error: Error,_ title: String,_ operation: String,_ state: SettingsViewState,_ targetURL: URL? = nil) {
        
        guard let appError = AppError.presentable(error) else {
            return
        }

        AppLogger.record(appError, operation, targetURL)
        
        state.errorTitle = title
        
        state.appError = appError
    }
}
