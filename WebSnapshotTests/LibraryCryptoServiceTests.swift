import CryptoKit
import Foundation
import SwiftData
import WebSnapshotCrypto
import XCTest
@testable import WebSnapshot

@MainActor
final class TestBiometricAuthentication {
    var availabilityError: CryptoError?

    var beforeUnlock: (@MainActor () async throws -> Void)?

    private(set) var unlockCount = 0

    var service: BiometricAuthenticationService {
        BiometricAuthenticationService(
            checkAvailability: {
                if let error = self.availabilityError {
                    throw error
                }
            },
            create: { configuration, password, reason in
                XCTAssertFalse(reason.isEmpty)
                _ = try CryptoConfigurationService.unlock(configuration, password: password)
                return try makeBiometricRegistration(configuration)
            },
            unlock: { session, _, reason in
                XCTAssertFalse(reason.isEmpty)
                self.unlockCount += 1
                try await self.beforeUnlock?()
                try await session.unlock(password: "password")
            }
        )
    }
}

@MainActor
final class BiometricTestLibrary {
    let root: URL
    let directory: URL
    let container: ModelContainer
    let sync: LibrarySyncService
    let authentication: TestBiometricAuthentication
    let files: BiometricConfigurationFileService
    let settings: StorageSettings

    var context: ModelContext {
        container.mainContext
    }

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let directory = root.appendingPathComponent("Fixed", isDirectory: true)
        let files = BiometricConfigurationFileService(directory: root.appendingPathComponent("Biometrics", isDirectory: true))
        let authentication = TestBiometricAuthentication()
        let crypto = LibraryCryptoService(authentication: authentication.service, biometricFiles: files)
        let owner = UUID()
        let ownership = FixedStorageOwnership(readOwnerID: { owner })
        let sync = LibrarySyncService(fixedStorageOwnership: ownership, crypto: crypto)
        let container = try ModelContainer(for: PDFFile.self, PDFTag.self, StorageSettings.self, AppearanceSettings.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        do {
            try StorageSettingsService.saveFixedStorage(container.mainContext, directory, sync)
            settings = try XCTUnwrap(LibrarySyncSettings.settings(container.mainContext))
        } catch {
            try? FileIO.moveToTrash(root)
            throw error
        }

        self.root = root
        self.directory = directory
        self.container = container
        self.files = files
        self.authentication = authentication
        self.sync = sync
    }

    func apply(_ action: LibraryCryptoService.Action, password: String = "password", newPassword: String = "") async throws {
        let expected = try await sync.crypto.inspect(settings, sync)
        try await sync.crypto.apply(action, expected, currentPassword: password, newPassword: newPassword, context, sync)
    }

    func register() async throws {
        try await apply(.create, newPassword: "password")
        sync.crypto.lock()
        try await apply(.registerTouchID)
    }
}

@MainActor
final class LibraryCryptoServiceTests: XCTestCase {
    private let pdf = Data("%PDF-1.7\n%%EOF".utf8)

    func testRegistrationUnlockAndRemovalKeepPasswordAccess() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        let crypto = library.sync.crypto
        try await library.register()

        let id = try XCTUnwrap(library.settings.cryptoLibraryID)
        let original = try XCTUnwrap(library.files.load(id))
        XCTAssertTrue(crypto.biometricState.canUnlock)
        XCTAssertFalse(crypto.isUnlocked)

        do {
            try await library.apply(.registerTouchID, password: "incorrect")
            XCTFail("Registration accepted an incorrect password")
        } catch is AppError {}

        XCTAssertEqual(try library.files.load(id), original)
        try await library.apply(.unlockWithTouchID, password: "")
        XCTAssertTrue(crypto.isUnlocked)
        _ = try await crypto.encrypt(pdf, UUID(), library.settings, library.sync) { _ in
            XCTFail("Unexpected password request")
            throw CancellationError()
        }
        XCTAssertEqual(library.authentication.unlockCount, 1)

        try await library.apply(.removeTouchID, password: "")
        XCTAssertNil(try library.files.load(id))
        XCTAssertFalse(crypto.isUnlocked)
        XCTAssertEqual(crypto.biometricState.registration, .disabled)
        try await library.apply(.unlock)
        XCTAssertTrue(crypto.isUnlocked)
    }

    func testPasswordChangeRequiresRegistrationAndDisablingEncryptionPreservesIt() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.register()
        let crypto = library.sync.crypto

        try await library.apply(.disable)
        XCTAssertFalse(library.settings.encryptionEnabled)
        XCTAssertTrue(crypto.biometricState.canUnlock)
        try await library.apply(.unlockWithTouchID, password: "")
        XCTAssertTrue(crypto.isUnlocked)

        try await library.apply(.changePassword, newPassword: "replacement")
        crypto.lock()
        XCTAssertEqual(crypto.biometricState.registration, .requiresRegistration)

        do {
            try await library.apply(.unlockWithTouchID, password: "")
            XCTFail("An outdated registration unlocked the new configuration")
        } catch is AppError {}

        XCTAssertFalse(crypto.isUnlocked)
        XCTAssertEqual(library.authentication.unlockCount, 1)
        try await library.apply(.registerTouchID, password: "replacement")
        XCTAssertTrue(crypto.biometricState.canUnlock)
    }

    func testTemporaryUnlockAndPasswordFallbackKeepFolderLocked() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.register()
        let crypto = library.sync.crypto
        var prompts = 0

        func encrypt() async throws {
            _ = try await crypto.encrypt(pdf, UUID(), library.settings, library.sync) { retry in
                XCTAssertFalse(retry)
                prompts += 1
                return "password"
            }
            XCTAssertFalse(crypto.isUnlocked)
        }

        try await encrypt()
        XCTAssertEqual(prompts, 0)
        library.authentication.availabilityError = .biometryLockout
        try await encrypt()
        XCTAssertEqual(crypto.biometricState.availability, .lockedOut)
        XCTAssertEqual(library.authentication.unlockCount, 1)
        XCTAssertEqual(prompts, 1)

        library.authentication.availabilityError = nil
        library.authentication.beforeUnlock = { throw CryptoError.biometricKeyUnavailable }
        try await encrypt()
        XCTAssertEqual(crypto.biometricState.registration, .requiresRegistration)
        XCTAssertEqual(prompts, 2)
    }

    func testCancellingTouchIDRequestsPasswordForAPDFOperation() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.register()
        let crypto = library.sync.crypto
        library.authentication.beforeUnlock = { throw CryptoError.biometricAuthenticationCancelledByUser }
        var prompts = 0

        _ = try await crypto.encrypt(pdf, UUID(), library.settings, library.sync) { retry in
            XCTAssertFalse(retry)
            prompts += 1
            return "password"
        }

        XCTAssertEqual(prompts, 1)
        XCTAssertFalse(crypto.isUnlocked)

        do {
            _ = try await crypto.encrypt(pdf, UUID(), library.settings, library.sync) { retry in
                XCTAssertFalse(retry)
                prompts += 1
                throw CancellationError()
            }
            XCTFail("Cancelling password entry continued the PDF operation")
        } catch is CancellationError {}

        XCTAssertEqual(prompts, 2)
        XCTAssertFalse(crypto.isUnlocked)
        XCTAssertFalse(crypto.isBusy)
        XCTAssertEqual(crypto.biometricState.registration, .enabled)
    }

    func testCancellingTouchIDInSettingsAllowsPasswordUnlock() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.register()
        let crypto = library.sync.crypto
        library.authentication.beforeUnlock = { throw CryptoError.biometricAuthenticationCancelledByUser }

        do {
            try await library.apply(.unlockWithTouchID, password: "")
            XCTFail("Cancelling Touch ID unlocked the folder")
        } catch CryptoError.biometricAuthenticationCancelledByUser {}

        XCTAssertFalse(crypto.isUnlocked)
        XCTAssertFalse(crypto.isBusy)
        XCTAssertEqual(crypto.biometricState.registration, .enabled)

        try await library.apply(.unlock)
        XCTAssertTrue(crypto.isUnlocked)
        XCTAssertEqual(library.authentication.unlockCount, 1)
    }

    func testCancelledAndSupersededAuthenticationCannotUnlockOrPromptForPassword() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.register()
        let crypto = library.sync.crypto
        library.authentication.beforeUnlock = { throw CancellationError() }

        do {
            _ = try await crypto.encrypt(pdf, UUID(), library.settings, library.sync) { _ in
                XCTFail("Cancellation requested a password")
                throw CancellationError()
            }
            XCTFail("Cancelled authentication encrypted a PDF")
        } catch is CancellationError {}

        library.authentication.beforeUnlock = { [weak crypto] in
            crypto?.lock()
            throw CryptoError.biometricAuthenticationCancelledByUser
        }
        do {
            try await library.apply(.unlockWithTouchID, password: "")
            XCTFail("An invalidated request unlocked the folder")
        } catch is CancellationError {}

        XCTAssertFalse(crypto.isUnlocked)
        XCTAssertFalse(crypto.isBusy)
        XCTAssertNil(crypto.sessionID)
    }
}
