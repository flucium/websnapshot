import Combine
import Foundation
import SwiftData
import XCTest
@testable import WebSnapshot

@MainActor
final class SettingsViewServiceTests: XCTestCase {
    @MainActor private lazy var sync = LibrarySyncService()

    func testChangingFixedFolderClearsOnlyTheActiveTouchIDState() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.register()
        try await library.apply(.disable)

        let crypto = library.sync.crypto
        let previous = crypto.accessID
        let id = try XCTUnwrap(library.settings.cryptoLibraryID)
        let other = library.root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try StorageSettingsService.saveFixedStorage(library.context, other, library.sync)

        XCTAssertNotEqual(crypto.accessID, previous)
        XCTAssertFalse(crypto.isUnlocked)
        XCTAssertEqual(crypto.biometricState.registration, .disabled)
        XCTAssertNil(library.settings.cryptoLibraryID)
        XCTAssertNotNil(try library.files.load(id))

        try StorageSettingsService.saveFixedStorage(library.context, library.directory, library.sync)
        try await library.apply(.unlockWithTouchID, password: "")
        XCTAssertTrue(crypto.isUnlocked)
        XCTAssertEqual(library.settings.cryptoLibraryID, id)
    }

    func testFixedStorageAcceptsOnlyTheMatchingOwnerID() throws {
        let owner = UUID()

        XCTAssertEqual(try FixedStorageOwnership.verify(owner, against: owner), owner)
        XCTAssertThrowsError(try FixedStorageOwnership.verify(owner, against: UUID()))
        XCTAssertThrowsError(try FixedStorageOwnership.verify(owner, against: nil))
        XCTAssertThrowsError(try FixedStorageOwnership.verify(nil, against: owner))
    }

    func testFixedStorageOwnerFilePersistsWithoutReplacingTheOwnerOrMarker() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Fixed", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileIO.moveToTrash(root) }

        let file = FixedStorageOwnerFile(directory: root.appendingPathComponent("WebSnapshot", isDirectory: true))
        let ownership = FixedStorageOwnership(readOwnerID: file.read, createOwnerID: file.create, deleteOwnerID: file.reset)

        XCTAssertNil(try file.read())
        let owner = try ownership.claim(folder)
        let marker = folder.appendingPathComponent("sync_off.txt")
        let original = try Data(contentsOf: marker)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])

        XCTAssertEqual(record["version"] as? Int, 1)
        XCTAssertEqual(record["ownerID"] as? String, owner.uuidString)
        XCTAssertFalse(try file.create(UUID()))
        XCTAssertEqual(try FixedStorageOwnerFile(directory: file.directory).read(), owner)
        XCTAssertEqual(try ownership.claim(folder), owner)

        let other = FixedStorageOwnerFile(directory: root.appendingPathComponent("Other", isDirectory: true))
        let otherOwnership = FixedStorageOwnership(readOwnerID: other.read, createOwnerID: other.create, deleteOwnerID: other.reset)

        XCTAssertThrowsError(try otherOwnership.claim(folder))
        XCTAssertNil(try other.read())
        XCTAssertEqual(try Data(contentsOf: marker), original)
    }

    func testInvalidLocalOwnerFilePreventsClaimingAFixedFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Fixed", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileIO.moveToTrash(root) }

        let file = FixedStorageOwnerFile(directory: root)
        let url = root.appendingPathComponent("folder_owner.json")
        let invalid = Data("invalid".utf8)
        try invalid.write(to: url, options: .withoutOverwriting)
        let ownership = FixedStorageOwnership(readOwnerID: file.read, createOwnerID: file.create, deleteOwnerID: file.reset)

        XCTAssertThrowsError(try ownership.claim(folder))
        XCTAssertEqual(try Data(contentsOf: url), invalid)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("sync_off.txt").path))
    }

    func testResetFolderOwnerIDOnlyCallsTheDeleteOperation() throws {
        var deletions = 0
        let ownership = FixedStorageOwnership(readOwnerID: {
            XCTFail("Reset must not read or create an owner ID")
            return nil
        }, createOwnerID: { _ in
            XCTFail("Reset must not create an owner ID")
            return false
        }, deleteOwnerID: {
            deletions += 1
        })

        try ownership.resetOwnerID()

        XCTAssertEqual(deletions, 1)
    }

    func testUnchangedDefaultsDoNotCreateSettingsOrPublish() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let state = SettingsViewState()
        var publicationCount = 0
        let subscription = state.objectWillChange.sink {
            publicationCount += 1
        }
        defer { subscription.cancel() }

        XCTAssertTrue(SettingsViewService.saveAppearance(state, context, .system))
        XCTAssertTrue(SettingsViewService.saveStorage(state, context, .flexibility, sync))
        XCTAssertTrue(SettingsViewService.saveDeletion(state, context, true, true))

        XCTAssertTrue(try context.fetch(FetchDescriptor<AppearanceSettings>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<StorageSettings>()).isEmpty)
        XCTAssertFalse(context.hasChanges)
        XCTAssertNil(state.appError)
        XCTAssertEqual(publicationCount, 0)
    }

    func testUnchangedExistingValuesPreserveErrorAndDoNotSavePendingChanges() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let appearance = AppearanceSettings(.dark)
        let storage = StorageSettings(.fixed)
        context.insert(appearance)
        context.insert(storage)
        try context.save()

        storage.fixedStoragePath = "/tmp/pending-storage-folder"
        XCTAssertTrue(context.hasChanges)

        let state = SettingsViewState()
        let previousError = AppError.error("Previous failure")
        state.appError = previousError
        var publicationCount = 0
        let subscription = state.objectWillChange.sink {
            publicationCount += 1
        }
        defer { subscription.cancel() }

        XCTAssertTrue(SettingsViewService.saveAppearance(state, context, .dark))
        XCTAssertTrue(SettingsViewService.saveStorage(state, context, .fixed, sync))
        XCTAssertTrue(SettingsViewService.saveDeletion(state, context, true, true))

        XCTAssertTrue(context.hasChanges)
        XCTAssertEqual(state.appError, previousError)
        XCTAssertEqual(publicationCount, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<AppearanceSettings>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<StorageSettings>()).count, 1)

        let readContext = ModelContext(container)
        let savedStorage = try XCTUnwrap(
            readContext.fetch(FetchDescriptor<StorageSettings>()).first
        )
        XCTAssertNil(savedStorage.fixedStoragePath)
    }

    func testAppearanceChangesPersistOneRecordWithoutPublishingAnEmptyError() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let state = SettingsViewState()
        var publicationCount = 0
        let subscription = state.objectWillChange.sink {
            publicationCount += 1
        }
        defer { subscription.cancel() }

        XCTAssertTrue(SettingsViewService.saveAppearance(state, context, .dark))
        XCTAssertTrue(SettingsViewService.saveAppearance(state, context, .light))

        let readContext = ModelContext(container)
        let settings = try readContext.fetch(FetchDescriptor<AppearanceSettings>())
        XCTAssertEqual(settings.count, 1)
        XCTAssertEqual(settings.first?.appearance, .light)
        XCTAssertFalse(context.hasChanges)
        XCTAssertNil(state.appError)
        XCTAssertEqual(publicationCount, 0)
    }

    func testStorageChangesPersistOneRecordWithoutPublishingAnEmptyError() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let state = SettingsViewState()
        var publicationCount = 0
        let subscription = state.objectWillChange.sink {
            publicationCount += 1
        }
        defer { subscription.cancel() }

        XCTAssertTrue(SettingsViewService.saveStorage(state, context, .fixed, sync))
        XCTAssertTrue(SettingsViewService.saveStorage(state, context, .flexibility, sync))

        let readContext = ModelContext(container)
        let settings = try readContext.fetch(FetchDescriptor<StorageSettings>())
        XCTAssertEqual(settings.count, 1)
        XCTAssertEqual(settings.first?.storage, .flexibility)
        XCTAssertFalse(context.hasChanges)
        XCTAssertNil(state.appError)
        XCTAssertEqual(publicationCount, 0)
    }

    func testSuccessfulAppearanceChangeClearsExistingErrorOnce() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let state = SettingsViewState()
        state.appError = .error("Previous appearance failure")
        var publicationCount = 0
        let subscription = state.objectWillChange.sink {
            publicationCount += 1
        }
        defer { subscription.cancel() }

        XCTAssertTrue(SettingsViewService.saveAppearance(state, context, .dark))

        XCTAssertNil(state.appError)
        XCTAssertEqual(publicationCount, 1)
        let readContext = ModelContext(container)
        let settings = try readContext.fetch(FetchDescriptor<AppearanceSettings>())
        XCTAssertEqual(settings.first?.appearance, .dark)
    }

    func testSuccessfulStorageChangeClearsExistingErrorOnce() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let state = SettingsViewState()
        state.appError = .error("Previous storage failure")
        var publicationCount = 0
        let subscription = state.objectWillChange.sink {
            publicationCount += 1
        }
        defer { subscription.cancel() }

        XCTAssertTrue(SettingsViewService.saveStorage(state, context, .fixed, sync))

        XCTAssertNil(state.appError)
        XCTAssertEqual(publicationCount, 1)
        let readContext = ModelContext(container)
        let settings = try readContext.fetch(FetchDescriptor<StorageSettings>())
        XCTAssertEqual(settings.first?.storage, .fixed)
    }

    func testDeletionChangesPersistWithoutChangingStorageOrSyncSettings() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let storage = StorageSettings(.fixed)
        storage.fixedStoragePath = "/tmp/storage"
        storage.fixedStorageBookmarkData = Data([1, 2])
        storage.syncEnabled = true
        storage.syncDrivePath = "/tmp/drive"
        storage.syncDriveBookmarkData = Data([3, 4])
        storage.syncFolderPath = "/tmp/drive/websnapshot"
        storage.syncFolderBookmarkData = Data([5, 6])
        storage.pendingSyncDeletions = Data("[]".utf8)
        context.insert(storage)
        try context.save()
        let state = SettingsViewState()
        state.appError = .error("Previous failure")

        for confirmBeforeDeleting in [false, true] {
            for moveDeletedFilesToTrash in [true, false] {
                XCTAssertTrue(SettingsViewService.saveDeletion(state, context, confirmBeforeDeleting, moveDeletedFilesToTrash))

                let settings = try ModelContext(container).fetch(FetchDescriptor<StorageSettings>())
                let saved = try XCTUnwrap(settings.first)
                XCTAssertEqual(settings.count, 1)
                XCTAssertEqual(saved.confirmBeforeDeleting, confirmBeforeDeleting)
                XCTAssertEqual(saved.moveDeletedFilesToTrash, moveDeletedFilesToTrash)
                XCTAssertEqual(saved.storage, .fixed)
                XCTAssertEqual(saved.fixedStoragePath, "/tmp/storage")
                XCTAssertEqual(saved.fixedStorageBookmarkData, Data([1, 2]))
                XCTAssertTrue(saved.syncEnabled)
                XCTAssertEqual(saved.syncDrivePath, "/tmp/drive")
                XCTAssertEqual(saved.syncDriveBookmarkData, Data([3, 4]))
                XCTAssertEqual(saved.syncFolderPath, "/tmp/drive/websnapshot")
                XCTAssertEqual(saved.syncFolderBookmarkData, Data([5, 6]))
                XCTAssertEqual(saved.pendingSyncDeletions, Data("[]".utf8))
                XCTAssertFalse(context.hasChanges)
                XCTAssertNil(state.appError)
            }
        }
    }

    func testDeletionChangesCreateOneRecordAndSurviveStorageChanges() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let state = SettingsViewState()

        XCTAssertTrue(SettingsViewService.saveDeletion(state, context, false, true))
        XCTAssertTrue(SettingsViewService.saveStorage(state, context, .fixed, sync))
        try StorageSettingsService.reset(context, sync)

        let settings = try ModelContext(container).fetch(FetchDescriptor<StorageSettings>())
        XCTAssertEqual(settings.count, 1)
        XCTAssertFalse(try XCTUnwrap(settings.first).confirmBeforeDeleting)
        XCTAssertTrue(try XCTUnwrap(settings.first).moveDeletedFilesToTrash)
        XCTAssertEqual(settings.first?.storage, .flexibility)
    }

    private func makeContainer() throws -> ModelContainer {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: AppearanceSettings.self,
            StorageSettings.self,
            configurations: configuration
        )
        container.mainContext.autosaveEnabled = false
        return container
    }
}
