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
        case unlockWithTouchID
        case registerTouchID
        case removeTouchID
        case changePassword

        var id: String {
            rawValue
        }
    }

    @Published private(set) var isBusy = false

    @Published private(set) var sessionID: UUID?

    @Published private(set) var biometricState = BiometricConfigurationState()

    private(set) var accessID = UUID()

    private let authentication: BiometricAuthenticationService

    private let biometricFiles: BiometricConfigurationFileService

    private var rejectedRegistration: BiometricConfiguration?

    private var cancelAuthentication: (() -> Void)?

    private var importSession: (session: CryptoSession, configuration: CryptoConfiguration, root: URL)?

    private var session: CryptoSession?

    private var configuration: CryptoConfiguration?

    init(authentication: BiometricAuthenticationService = .live, biometricFiles: BiometricConfigurationFileService = .local) {
        
        self.authentication = authentication
        
        self.biometricFiles = biometricFiles
    }

    var isUnlocked: Bool {
        sessionID != nil
    }

    func inspect(_ settings: StorageSettings, _ sync: LibrarySyncService) async throws -> CryptoConfigurationFileState {
        let requestID = accessID

        let store = try fileService(settings, sync)

        let state = try await Task.detached(priority: .userInitiated) {
            try store.inspect()
            
        }.value

        try Task.checkCancellation()

        guard accessID == requestID, try fileService(settings, sync).root == store.root else {
            throw CryptoConfigurationFileError.changed
        }

        switch state {
            
        case .absent:
            guard !settings.encryptionEnabled, settings.cryptoLibraryID == nil, settings.cryptoKeyID == nil, settings.cryptoConfigurationRevision == nil else {
                
                throw CryptoConfigurationFileError.missing
            }

        case .available(let configuration):
            try validate(configuration, settings)
        }

        return state
    }

    @discardableResult
    func refreshBiometrics(_ configuration: CryptoConfiguration) -> BiometricConfiguration? {
        
        var state = BiometricConfigurationState()
        
        state.availability = authentication.availability

        defer {
            if state != biometricState {
                biometricState = state
            }
        }

        do {
            guard let biometric = try biometricFiles.load(configuration.cryptoLibraryID) else {
                return nil
            }

            try BiometricConfigurationService.validate(biometric, for: configuration)

            guard biometric != rejectedRegistration else {
                state.registration = .requiresRegistration
                
                return nil
            }

            state.registration = .enabled
            
            return state.canUnlock ? biometric : nil
            
        } catch CryptoError.biometricConfigurationMismatch {
            
            state.registration = .requiresRegistration
        } catch {
            state.registration = .invalid
        }

        return nil
    }

    func storageDidChange() {
        lock()
        
        rejectedRegistration = nil
        
        biometricState = BiometricConfigurationState()
    }

    func resetBiometrics() throws {
        try biometricFiles.reset()
    }

    func apply(_ action: Action, _ expected: CryptoConfigurationFileState, currentPassword: String, newPassword: String, _ context: ModelContext, _ sync: LibrarySyncService) async throws {
        
        try sync.requireReady()
        
        try sync.requireNoPDFImport()

        guard let settings = try LibrarySyncSettings.settings(context) else {
            throw CryptoConfigurationFileError.invalidLocation
        }

        let store = try fileService(settings, sync)
        
        let requestID = accessID

        isBusy = true

        defer {
            isBusy = false
        }

        guard try await inspect(settings, sync) == expected else {
            throw CryptoConfigurationFileError.changed
        }

        let candidate: CryptoConfiguration
        
        let password: String?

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

        case (.registerTouchID, .available(let existing)):
            let biometric: BiometricConfiguration

            do {
                biometric = try await authenticate {
                    [authentication] in
                
                    try await authentication.create(existing, currentPassword, "Set up Touch ID for encrypted PDFs")
                }
                
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw BiometricAuthenticationService.failure(error)
            }

            try await verifyCurrent(existing, store, settings, sync, requestID)

            do {
                try biometricFiles.save(biometric, for: existing)
            } catch {
                throw AppError.error("The Touch ID registration could not be saved on this Mac.")
            }

            rejectedRegistration = nil
            
            refreshBiometrics(existing)
            
            return

        case (.removeTouchID, .available(let existing)):
            
            try await verifyCurrent(existing, store, settings, sync, requestID)
            
            lock()

            defer {
                refreshBiometrics(existing)
            }

            do {
                try biometricFiles.remove(existing.cryptoLibraryID)
            } catch {
                throw AppError.error("The Touch ID registration could not be moved to Trash. Check the registration in Application Support.")
            }

            rejectedRegistration = nil
            return

        case (.unlockWithTouchID, .available(let existing)):
            
            candidate = existing
            
            password = nil

        case (.enable, .available(let existing)), (.disable, .available(let existing)), (.unlock, .available(let existing)):
            
            candidate = existing
            
            password = currentPassword

        default:
            throw CryptoConfigurationFileError.changed
        }

        let next = CryptoSession()

        try await next.configure(candidate)

        if let password {
            
            do {
                try await next.unlock(password: password)
            
            } catch is CancellationError {
                throw CancellationError()
            
            } catch {
                throw AppError.error("The folder could not be unlocked. Check your password and encryption settings.")
            }
            
        } else {
            
            guard try await unlockWithTouchID(next, candidate, reason: "Unlock the encrypted PDF folder") else {
                throw AppError.error("Touch ID could not unlock this folder. Use your encryption password.")
            }
        }

        let nextID = await next.sessionID

        try Task.checkCancellation()

        guard requestID == accessID, nextID != nil, try fileService(settings, sync).root == store.root else {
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

        guard requestID == accessID, try fileService(settings, sync).root == store.root else {
            
            await next.reset()
            
            throw CryptoConfigurationFileError.changed
        }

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

        refreshBiometrics(candidate)

        if action == .disable || Task.isCancelled {
            await next.reset()
            
            try Task.checkCancellation()
        } else {
            configuration = candidate
            
            session = next
            
            sessionID = nextID
        }
    }

    func lock() {
        cancelAuthentication?()
        
        endPDFImport()

        let previous = session

        accessID = UUID()
        
        sessionID = nil
        
        session = nil
        
        configuration = nil

        if let previous {
            Task {
                await previous.reset()
            }
        }
    }

    func endPDFImport() {
        guard let active = importSession else {
            return
        }

        importSession = nil

        Task {
            await active.session.reset()
        }
    }

    func encrypt(_ data: Data, _ fileID: UUID, _ settings: StorageSettings, _ sync: LibrarySyncService, verify: Bool = false, importAccessID: UUID? = nil, requestPassword: (Bool) throws -> String) async throws -> (data: Data, contentID: UUID, directory: URL) {
       
        let reason = importAccessID == nil ? "Encrypt this PDF" : "Encrypt the selected PDFs for import"

        let (encrypted, directory) = try await withPDFSession(settings, sync, requestPassword, reason: reason, importAccessID: importAccessID) {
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

    func verifyForRecovery(_ data: Data, _ settings: StorageSettings, _ sync: LibrarySyncService, _ importAccessID: UUID?, requestPassword: (Bool) throws -> String) async throws -> (WSPDFHeader, URL){
        
        try await withPDFSession(settings, sync, requestPassword, reason: "Recover encrypted PDFs", importAccessID: importAccessID) {
            active in

            _ = try await active.decryptWSPDF(data)

            return try WSPDFService.unverifiedHeader(from: data)
            
        }
    }

    func decrypt(_ pdfFile: PDFFile, _ settings: StorageSettings, _ sync: LibrarySyncService, requestPassword: (Bool) throws -> String) async throws -> (data: Data, url: URL, fingerprint: String) {
       
        guard let fileID = pdfFile.libraryID, let contentID = pdfFile.encryptedContentID else {
            throw AppError.error("The encrypted PDF is missing its library identifiers.")
        }

        let url = try pdfFile.resolveURL()

        let (result, _) = try await withPDFSession(settings, sync, requestPassword, reason: "Decrypt this PDF") {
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

    private func authenticate<Value: Sendable>(_ operation: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()

        guard cancelAuthentication == nil else {
            throw CryptoError.sessionBusy
        }

        let requestID = accessID
        
        let wasBusy = isBusy
        
        isBusy = true

        let task = Task {
            try Task.checkCancellation()
            
            return try await operation()
        }

        cancelAuthentication = {
            task.cancel()
        }

        defer {
            cancelAuthentication = nil
            isBusy = wasBusy
        }

        let result: Value

        do {
            result = try await withTaskCancellationHandler {
                
                try await task.value
                
            } onCancel: {
                task.cancel()
            }
        } catch {
          
            guard requestID == accessID, !Task.isCancelled else {
                throw CancellationError()
            }

            throw error
        }

        try Task.checkCancellation()

        guard requestID == accessID else {
            throw CancellationError()
        }

        return result
    }

    private func unlockWithTouchID(_ session: CryptoSession, _ configuration: CryptoConfiguration, reason: String) async throws -> Bool {
        
        guard let biometric = refreshBiometrics(configuration) else {
            return false
        }

        do {
            
            try await authenticate { [authentication] in
               
                try await authentication.unlock(session, biometric, reason)
            }
            
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CryptoError {
            
            switch error {
            
            case .biometricKeyUnavailable, .invalidBiometricConfiguration, .biometricConfigurationMismatch:
                rejectedRegistration = biometric
            
                biometricState.registration = .requiresRegistration
            
            case .biometryLockout:
                biometricState.availability = .lockedOut
            
            case .biometryNotEnrolled:
                biometricState.availability = .notEnrolled
            
            case .biometryUnavailable, .secureEnclaveUnavailable:
                biometricState.availability = .unavailable
            
            case .biometricAuthenticationFailed:
                break
            
            default:
                throw error
            
            }

            return false
        }

        guard try biometricFiles.load(configuration.cryptoLibraryID) == biometric else {
            throw CryptoConfigurationFileError.changed
        }

        return true
    }

    private func verifyCurrent(_ expected: CryptoConfiguration, _ store: CryptoConfigurationFileService, _ settings: StorageSettings, _ sync: LibrarySyncService, _ requestID: UUID) async throws {
        
        try Task.checkCancellation()

        let latest = try await Task.detached(priority: .userInitiated) {
            try store.load()
        }.value

        try Task.checkCancellation()

        guard requestID == accessID, latest == expected, try fileService(settings, sync).root == store.root else {
            throw CryptoConfigurationFileError.changed
        }

        try validate(latest, settings)
    }

    private func withPDFSession<Value>(_ settings: StorageSettings, _ sync: LibrarySyncService, _ requestPassword: (Bool) throws -> String, reason: String, importAccessID: UUID? = nil, _ operation: (CryptoSession) async throws -> Value) async throws -> (Value, URL) {
        
        try sync.requireReady()
        
        try Task.checkCancellation()

        let requestID = accessID

        if let importAccessID {
            
            guard sync.isImportingPDFs, requestID == importAccessID else {
                throw CancellationError()
            }
            
        }
        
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
        } else if importAccessID != nil, let active = importSession {
           
            guard active.configuration == current, active.root == store.root else {
                throw CryptoConfigurationFileError.changed
            }

            value = try await operation(active.session)
        } else {
            let temporary = CryptoSession()

            do {
                try await temporary.configure(current)

                try await unlockForPDF(temporary, current, requestID, requestPassword, reason: reason)

                try await verifyCurrent(current, store, settings, sync, requestID)

                guard !isBusy else {
                    throw CancellationError()
                }

                if importAccessID != nil {
                    
                    guard sync.isImportingPDFs else {
                        throw CancellationError()
                    }

                    importSession = (temporary, current, store.root)
                }
                
                value = try await operation(temporary)
                
            } catch {
               
                if importSession?.session !== temporary {
                    await temporary.reset()
                }
                
                throw error
            }

            if importAccessID == nil {
                await temporary.reset()
            }
        }

        try await verifyCurrent(current, store, settings, sync, requestID)

        try Task.checkCancellation()
        
        try sync.requireReady()

        return (value, store.root)
    }

    private func unlockForPDF(_ temporary: CryptoSession, _ configuration: CryptoConfiguration, _ requestID: UUID, _ requestPassword: (Bool) throws -> String, reason: String) async throws {
        
        guard requestID == accessID, !isBusy else {
            throw CancellationError()
        }

        do {
            // ===
            // Touch ID Cancel
            // (unlockWithTouchID)
            // ===
            if try await unlockWithTouchID(temporary, configuration, reason: reason) {
                return
            }
            
        } catch CryptoError.biometricAuthenticationCancelledByUser {
            try Task.checkCancellation()
        }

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
