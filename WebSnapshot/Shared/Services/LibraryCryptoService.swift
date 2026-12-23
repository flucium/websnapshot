import Combine
import CryptoKit
import Foundation
import SwiftData
import WebSnapshotCrypto

@MainActor
final class LibraryCryptoService: ObservableObject {
    nonisolated enum Action: String, Identifiable, Sendable {
        case create
        case enable
        case disable
        case unlock
        case changePassword

        var id: String {
            rawValue
        }
    }

    @Published private(set) var isBusy = false

    @Published private(set) var sessionID: UUID?

    private(set) var accessID = UUID()

    private var session: CryptoSession?

    private var configuration: CryptoConfiguration?

    var isUnlocked: Bool {
        sessionID != nil
    }

    func inspect(_ settings: StorageSettings, _ sync: LibrarySyncService) async throws -> CryptoConfigurationFileState {
        let store = try fileService(settings, sync)

        let state = try await Task.detached(priority: .userInitiated) {
            try store.inspect()
        }.value

        switch state {
        case .absent:
            guard !settings.encryptionEnabled, settings.cryptoLibraryID == nil,
                  settings.cryptoKeyID == nil, settings.cryptoConfigurationRevision == nil else {
                throw CryptoConfigurationFileError.missing
            }

        case .available(let configuration):
            try validate(configuration, settings)
        }

        return state
    }

    func apply(_ action: Action, _ expected: CryptoConfigurationFileState, currentPassword: String, newPassword: String, _ context: ModelContext, _ sync: LibrarySyncService) async throws {
        
        try sync.requireReady()
        
        try sync.requireNoPDFImport()

        guard let settings = try LibrarySyncSettings.settings(context) else {
            throw CryptoConfigurationFileError.invalidLocation
        }

        let store = try fileService(settings, sync)

        isBusy = true

        defer {
            isBusy = false
        }

        guard try await inspect(settings, sync) == expected else {
            throw CryptoConfigurationFileError.changed
        }

        let candidate: CryptoConfiguration
        
        let password: String

        switch (action, expected) {
        case (.create, .absent):
            
            guard try !Self.hasEncryptedPDFs(context) else {
                throw CryptoConfigurationFileError.missing
            }

            candidate = try await Task.detached(priority: .userInitiated) {
                try CryptoConfigurationService.create(password: newPassword)
            }.value

            password = newPassword

        case (.changePassword, .available(let previous)):
            do {
                candidate = try await Task.detached(priority: .userInitiated) {
                    try CryptoConfigurationService.changePassword(previous, currentPassword: currentPassword, newPassword: newPassword)
                }.value
            } catch {
                throw AppError.error("Check your current password and encryption settings.")
            }

            password = newPassword

        case (.enable, .available(let existing)), (.disable, .available(let existing)), (.unlock, .available(let existing)):
            candidate = existing
            password = currentPassword

        default:
            throw CryptoConfigurationFileError.changed
        }

        let next = CryptoSession()

        try await next.configure(candidate)

        do {
            try await next.unlock(password: password)
        } catch {
            throw AppError.error("The folder could not be unlocked. Check your password and encryption settings.")
        }

        try Task.checkCancellation()

        guard try fileService(settings, sync).root == store.root else {
            throw CryptoConfigurationFileError.changed
        }

        try await Task.detached(priority: .userInitiated) {
            
            switch (action, expected) {
            
            case (.create, .absent):
                try store.create(candidate)

            case (.changePassword, .available(let previous)):
                try store.update(candidate, expected: previous)

            default:
                guard try store.load() == candidate else {
                    throw CryptoConfigurationFileError.changed
            
                }
            
            }
        }.value

        lock()

        settings.cryptoLibraryID = candidate.cryptoLibraryID
       
        settings.cryptoKeyID = candidate.keyEncryption.keyID
        
        settings.cryptoConfigurationRevision = candidate.revision

        if action == .enable || action == .create {
            settings.encryptionEnabled = true
            
        } else if action == .disable {
            
            settings.encryptionEnabled = false
        }

        do {
            if context.hasChanges {
                try context.save()
            }
        } catch {
            context.rollback()
            
            await next.reset()

            throw AppError.error("The encryption file was verified, but the app settings could not be saved. Reopen Settings and unlock with the latest password.")
        }

        if action == .disable {
            await next.reset()
        } else {
            configuration = candidate
            session = next
            sessionID = await next.sessionID
        }
    }

    func lock() {
        let previous = session

        accessID = UUID()
        sessionID = nil
        session = nil
        configuration = nil

        Task {
            await previous?.reset()
        }
    }

    func encrypt(_ data: Data, _ fileID: UUID, _ settings: StorageSettings, _ sync: LibrarySyncService, verify: Bool = false, requestPassword: (Bool) throws -> String) async throws -> (data: Data, contentID: UUID, directory: URL) {
       
        let (encrypted, directory) = try await withPDFSession(settings, sync, requestPassword) {
            active in

            let result = try await active.encryptWSPDF(data, fileID: fileID)

            if verify {
                let restored = try await active.decryptWSPDF(result, expectedFileID: fileID)

                guard restored == data else {
                    throw AppError.invalidIO("The encrypted PDF did not match the original.")
                }
            }

            return result
        }

        guard settings.encryptionEnabled else {
            throw CryptoConfigurationFileError.changed
        }

        let header = try WSPDFService.unverifiedHeader(from: encrypted)

        return (encrypted, header.contentID, directory)
    }

    func decrypt(_ pdfFile: PDFFile, _ settings: StorageSettings, _ sync: LibrarySyncService, requestPassword: (Bool) throws -> String) async throws -> (data: Data, url: URL, fingerprint: String) {
       
        guard let fileID = pdfFile.libraryID, let contentID = pdfFile.encryptedContentID else {
            throw AppError.error("The encrypted PDF is missing its library identifiers.")
        }

        let url = try pdfFile.resolveURL()

        let (result, _) = try await withPDFSession(settings, sync, requestPassword) {
            active in

            let (data, fingerprint) = try await Task.detached(priority: .userInitiated) {
                
                let accessing = url.startAccessingSecurityScopedResource()

                defer {
                    if accessing {
                        url.stopAccessingSecurityScopedResource()
                    }
                }

                let fingerprint = try PDFContentService.fingerprint(url)
                
                let data = try Data(contentsOf: url, options: .mappedIfSafe)

                return (data, fingerprint)
            }.value

            try Task.checkCancellation()

            let pdf = try await active.decryptWSPDF(data, expectedFileID: fileID, expectedContentID: contentID)

            return (data: pdf, url: url, fingerprint: fingerprint)
        }

        guard !pdfFile.isDeleted, pdfFile.modelContext != nil, pdfFile.libraryID == fileID, pdfFile.encryptedContentID == contentID, try pdfFile.resolveURL() == url, try PDFContentService.fingerprint(url) == result.fingerprint else {
          
            throw CancellationError()
        }

        return result
    }

    static func hasEncryptedPDFs(_ context: ModelContext) throws -> Bool {
        
        guard context.container.schema.entities.contains(where: {
            $0.name == "PDFFile"
        }) else {
        
            return false
        }

        var descriptor = FetchDescriptor<PDFFile>(predicate: #Predicate {
            $0.encryptedContentID != nil
        })

        descriptor.fetchLimit = 1

        return try !context.fetch(descriptor).isEmpty
    }

    private func withPDFSession<Value>(_ settings: StorageSettings, _ sync: LibrarySyncService, _ requestPassword: (Bool) throws -> String, _ operation: (CryptoSession) async throws -> Value) async throws -> (Value, URL) {
        
        try sync.requireReady()
        
        try Task.checkCancellation()

        let requestID = accessID
        
        let store = try fileService(settings, sync)
        
        let current: CryptoConfiguration

        do {
            current = try await Task.detached(priority: .userInitiated) {
                try store.load()
            }.value

            guard requestID == accessID, !isBusy, configuration == nil || configuration == current else {
                throw CryptoConfigurationFileError.changed
            }

            try validate(current, settings)
        } catch {
            if requestID == accessID, isUnlocked, !isBusy {
                lock()
            }

            throw error
        }

        try Task.checkCancellation()

        let value: Value

        if let session, isUnlocked {
            
            value = try await operation(session)
            
        } else {
            let temporary = CryptoSession()

            do {
                try await temporary.configure(current)

                try await unlockForPDF(temporary, requestID, requestPassword)

                try Task.checkCancellation()

                guard requestID == accessID, !isBusy else {
                    throw CancellationError()
                }

                value = try await operation(temporary)
            } catch {
                await temporary.reset()
                
                throw error
            }

            await temporary.reset()

            let latest = try await Task.detached(priority: .userInitiated) {
                try store.load()
            }.value

            guard latest == current else {
                throw CryptoConfigurationFileError.changed
            }
        }

        try Task.checkCancellation()
        
        try sync.requireReady()

        guard requestID == accessID, try fileService(settings, sync).root == store.root else {
            throw CryptoConfigurationFileError.changed
        }

        return (value, store.root)
    }

    private func unlockForPDF(_ temporary: CryptoSession, _ requestID: UUID, _ requestPassword: (Bool) throws -> String) async throws {
        var retry = false

        while true {
            try Task.checkCancellation()

            guard requestID == accessID, !isBusy else {
                throw CancellationError()
            }

            let password = try requestPassword(retry)

            guard !password.isEmpty else {
                retry = true
                continue
            }

            do {
                try await temporary.unlock(password: password)
                
                return
            } catch CryptoKitError.authenticationFailure {
                retry = true
            }
        }
    }

    private func validate(_ configuration: CryptoConfiguration, _ settings: StorageSettings) throws {
       
        if let libraryID = settings.cryptoLibraryID, libraryID != configuration.cryptoLibraryID {
            throw CryptoConfigurationFileError.changed
        }

        if let keyID = settings.cryptoKeyID, keyID != configuration.keyEncryption.keyID {
            throw CryptoConfigurationFileError.changed
        }

        if let revision = settings.cryptoConfigurationRevision, revision > configuration.revision {
        
            throw CryptoConfigurationFileError.changed
        }
    }

    private func fileService(_ settings: StorageSettings, _ sync: LibrarySyncService) throws -> CryptoConfigurationFileService {
      
        guard !settings.isDeleted, !settings.syncEnabled, settings.storage == .fixed,
              let root = try StorageSettingsService.fixedStorageURL([settings], sync) else {
        
            throw CryptoConfigurationFileError.invalidLocation
        }

        let accessing = root.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                root.stopAccessingSecurityScopedResource()
            }
        }

        try sync.fixedStorageOwnership.requireOwnership(of: root)

        return CryptoConfigurationFileService(root: root)
    }
}
