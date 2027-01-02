import Foundation
import SwiftData
import XCTest
@testable import WebSnapshot

@MainActor
final class LibraryDeletionTests: XCTestCase {
    @MainActor private lazy var sync = LibrarySyncService()

    func testDeletesRegisteredFilesAcrossFoldersAndAllTagsWhilePreservingSettings() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let otherDirectory = directory.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: otherDirectory, withIntermediateDirectories: true)
        let urls = [directory.appendingPathComponent("First.pdf"), otherDirectory.appendingPathComponent("Second.pdf")]
        let unrelated = directory.appendingPathComponent("Unregistered.pdf")
        try Data("keep".utf8).write(to: unrelated)
        let container = try makeContainer()
        let context = container.mainContext
        let storage = StorageSettings(.fixed)
        storage.fixedStoragePath = directory.path
        context.insert(storage)
        context.insert(AppearanceSettings(.dark))
        for url in urls {
            try Data("fixture".utf8).write(to: url)
            try LibraryService.registerPDF(context, url, sync)
        }
        for pdf in try context.fetch(FetchDescriptor<PDFFile>()) {
            try LibraryService.replaceTags(["Shared"], pdf, context, sync)
            pdf.searchableText = "cached content"
            pdf.contentFingerprint = "fingerprint"
        }
        let duplicate = PDFFile(urls[0])
        context.insert(duplicate)
        context.insert(PDFTag("Unused", normalizedName: "unused"))
        try context.save()

        try LibraryService.deleteAll(context, sync)

        try assertEmpty(container)
        XCTAssertTrue(urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(try Data(contentsOf: unrelated), Data("keep".utf8))
        let saved = ModelContext(container)
        XCTAssertEqual(try saved.fetch(FetchDescriptor<AppearanceSettings>()).first?.appearance, .dark)
        XCTAssertEqual(try saved.fetch(FetchDescriptor<StorageSettings>()).first?.fixedStoragePath, directory.path)
    }

    func testDeletesRenamedBookmarkedFilesAndRemovesMissingEntries() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("Original.pdf")
        let renamed = directory.appendingPathComponent("Renamed.pdf")
        let missing = directory.appendingPathComponent("Missing.pdf")
        let container = try makeContainer()
        let context = container.mainContext
        for url in [original, missing] {
            try Data("fixture".utf8).write(to: url)
            try LibraryService.registerPDF(context, url, sync)
        }
        try FileManager.default.moveItem(at: original, to: renamed)
        try FileManager.default.removeItem(at: missing)

        try LibraryService.deleteAll(context, sync)

        try assertEmpty(container)
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamed.path))
    }

    func testFileDeletionFailurePreservesTheFileAndItsTags() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Keep.pdf")
        try Data("fixture".utf8).write(to: url)
        let container = try makeContainer()
        let context = container.mainContext
        let pdf = PDFFile(url)
        context.insert(pdf)
        try LibraryService.replaceTags(["Keep"], pdf, context, sync)

        XCTAssertThrowsError(try LibraryService.deleteAll(context, sync) { _ in
            throw CocoaError(.fileWriteNoPermission)
        })

        let saved = ModelContext(container)
        XCTAssertEqual(try saved.fetchCount(FetchDescriptor<PDFFile>()), 1)
        XCTAssertEqual(try saved.fetch(FetchDescriptor<PDFTag>()).first?.name, "Keep")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testClearsOrphanedTagsWithoutFilesAndCanRunAgain() throws {
        let container = try makeContainer()
        container.mainContext.insert(PDFTag("Unused", normalizedName: "unused"))
        try container.mainContext.save()

        try LibraryService.deleteAll(container.mainContext, sync)
        try LibraryService.deleteAll(container.mainContext, sync)

        try assertEmpty(container)
    }

    func testSyncedDeletionRemovesEveryFileAndReachesAnotherDevice() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let drive = directory.appendingPathComponent("Mobile Documents/com~apple~CloudDocs")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let container = try makeContainer()
        let context = container.mainContext
        try await sync.setEnabled(true, context, drive: drive)
        var urls: [URL] = []
        for name in ["First.pdf", "Second.pdf"] {
            urls.append(try XCTUnwrap(LibraryService.savePDF(Data(name.utf8), name, context, [], sync)))
        }
        for pdf in try context.fetch(FetchDescriptor<PDFFile>()) {
            try LibraryService.replaceTags(["Shared"], pdf, context, sync)
        }
        await sync.refresh(context)
        let other = try makeContainer()
        let otherSync = LibrarySyncService()
        try await otherSync.setEnabled(true, other.mainContext, drive: drive)
        XCTAssertEqual(try other.mainContext.fetchCount(FetchDescriptor<PDFFile>()), 2)

        try LibraryService.deleteAll(context, sync)

        try assertEmpty(container)
        XCTAssertTrue(urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        let setting = try XCTUnwrap(LibrarySyncService.settings(context))
        let pending = try LibrarySyncRepository.pendingChanges(setting)
        XCTAssertEqual(pending.files.filter(\.isDeleted).count, 2)
        await sync.refresh(context)
        await otherSync.refresh(other.mainContext)
        try assertEmpty(other)
        XCTAssertNil(sync.librarySyncState.lastError)
        XCTAssertNil(otherSync.librarySyncState.lastError)
        XCTAssertTrue(setting.syncEnabled)
    }

    func testFailedSyncedFileDeletionsAreAllQueuedAndRetriedWhenLibraryIsEmpty() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let drive = directory.appendingPathComponent("Mobile Documents/com~apple~CloudDocs")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let container = try makeContainer()
        let context = container.mainContext
        try await sync.setEnabled(true, context, drive: drive)
        try StorageSettingsService.saveDeletion(context, true, false)
        var urls: [URL] = []
        for name in ["First.pdf", "Second.pdf"] {
            urls.append(try XCTUnwrap(LibraryService.savePDF(Data(name.utf8), name, context, [], sync)))
        }

        let records = try context.fetch(FetchDescriptor<PDFFile>())
        let expectedPaths = records.compactMap(\.syncRelativePath)

        XCTAssertThrowsError(try LibraryService.deleteAll(context, sync) { _ in
            throw CocoaError(.fileWriteNoPermission)
        })

        let saved = ModelContext(container)
        saved.autosaveEnabled = false
        let setting = try XCTUnwrap(LibrarySyncService.settings(saved))
        let paths = try SyncFileStore.PendingDeletion.decode(XCTUnwrap(setting.pendingSyncDeletions)).map(\.path)
        XCTAssertEqual(Set(paths), Set(expectedPaths))
        XCTAssertTrue(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        try LibraryService.deleteAll(saved, LibrarySyncService())

        try assertEmpty(container)
        XCTAssertNil(setting.pendingSyncDeletions)
        XCTAssertTrue(urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testSyncedDeletionPreservesPDFMovedOutsideSyncFolder() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let drive = directory.appendingPathComponent("Mobile Documents/com~apple~CloudDocs")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let container = try makeContainer()
        let context = container.mainContext
        try await sync.setEnabled(true, context, drive: drive)

        let data = Data("fixture".utf8)
        let original = try XCTUnwrap(LibraryService.savePDF(data, "Article.pdf", context, [], sync))
        let pdf = try XCTUnwrap(context.fetch(FetchDescriptor<PDFFile>()).first)
        let id = try XCTUnwrap(pdf.libraryID)
        let moved = directory.appendingPathComponent("Moved.pdf")
        try FileManager.default.moveItem(at: original, to: moved)
        XCTAssertEqual(try pdf.resolveURL().standardizedFileURL, moved.standardizedFileURL)

        var removalURLs: [URL] = []
        try LibraryService.delete(context, pdf.url, pdf.resolvedURL, sync) { removalURLs.append($0) }

        XCTAssertTrue(removalURLs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: moved), data)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PDFFile>()), 0)
        let setting = try XCTUnwrap(LibrarySyncService.settings(context))
        XCTAssertTrue(try LibrarySyncRepository.pendingChanges(setting).files.contains { $0.id == id && $0.isDeleted })
    }

    func testSettingsDeletionClearsCacheResultsAndPreviousError() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Article.pdf")
        try Data("fixture".utf8).write(to: url)
        let container = try makeContainer()
        let context = container.mainContext
        context.insert(PDFFile(url))
        try context.save()
        let content = LibraryContentService(sync, { _ in "searchable text" })
        try await XCTUnwrap(content.refreshContentCache(context)).value
        XCTAssertNotNil(content.state.cacheRefreshResult)
        let state = SettingsViewState()
        state.appError = .error("Previous failure")

        XCTAssertTrue(SettingsViewService.deleteLibrary(state, context, sync, libraryContentService: content))

        try assertEmpty(container)
        XCTAssertNil(state.appError)
        XCTAssertNil(content.state.cacheRefreshResult)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testSettingsDeletionReportsUnresolvableBookmarkWithoutRemovingEntry() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Keep.pdf")
        try Data("keep".utf8).write(to: url)
        let container = try makeContainer()
        let context = container.mainContext
        context.insert(PDFFile(url, Data([0, 1])))
        try context.save()
        let state = SettingsViewState()

        XCTAssertFalse(SettingsViewService.deleteLibrary(state, context, sync, libraryContentService: LibraryContentService(sync)))

        XCTAssertNotNil(state.appError)
        XCTAssertEqual(state.errorTitle, "Library Could Not Be Deleted")
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<PDFFile>()), 1)
        XCTAssertEqual(try Data(contentsOf: url), Data("keep".utf8))
    }

    func testDeletionRequestWaitsForConfirmationAndPreservesDisplayedPDF() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Keep.pdf")
        try Data("keep".utf8).write(to: url)
        let container = try makeContainer()
        let context = container.mainContext
        let pdf = PDFFile(url)
        context.insert(pdf)
        try context.save()
        let state = LibraryViewState()
        state.selectedPDFFile = pdf
        state.currentPageIndex = 3

        LibraryViewService.requestDeletion(state, context, pdf, sync)

        XCTAssertTrue(state.showDeleteConfirmation)
        XCTAssertEqual(state.pendingDeletionPDFFiles.map(\.persistentModelID), [pdf.persistentModelID])
        XCTAssertEqual(state.selectedPDFFile?.persistentModelID, pdf.persistentModelID)
        XCTAssertEqual(state.currentPageIndex, 3)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<PDFFile>()), 1)
        XCTAssertEqual(try Data(contentsOf: url), Data("keep".utf8))
    }

    func testConfirmingDeletionRemovesOnlyTheRequestedPDF() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = ["Delete.pdf", "Keep.pdf"].map { directory.appendingPathComponent($0) }
        let container = try makeContainer()
        let context = container.mainContext
        for url in urls {
            try Data("fixture".utf8).write(to: url)
            context.insert(PDFFile(url))
        }
        try context.save()
        let pdf = try XCTUnwrap(context.fetch(FetchDescriptor<PDFFile>()).first { $0.url == urls[0] })
        let state = LibraryViewState()
        LibraryViewService.requestDeletion(state, context, pdf, sync)

        LibraryViewService.confirmDeletion(state, context, sync)

        XCTAssertFalse(state.showDeleteConfirmation)
        XCTAssertTrue(state.pendingDeletionPDFFiles.isEmpty)
        XCTAssertNil(state.appError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: urls[0].path))
        XCTAssertEqual(try Data(contentsOf: urls[1]), Data("fixture".utf8))
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<PDFFile>()), 1)
    }

    func testConfirmingDeletionRemovesAllVersionsOfTheRequestedPage() throws {
        let directory = FileManager.default.temporaryDirectory
        let sourceURL = try XCTUnwrap(URL(string: "https://example.com/article"))
        let otherURL = try XCTUnwrap(URL(string: "https://example.com/other"))
        let older = PDFFile(directory.appendingPathComponent("\(UUID()).pdf"), nil, Date(timeIntervalSince1970: 1), sourceURL)
        let latest = PDFFile(directory.appendingPathComponent("\(UUID()).pdf"), nil, Date(timeIntervalSince1970: 2), sourceURL)
        let other = PDFFile(directory.appendingPathComponent("\(UUID()).pdf"), nil, nil, otherURL)
        let imported = PDFFile(directory.appendingPathComponent("\(UUID()).pdf"))
        let container = try makeContainer()
        let context = container.mainContext

        for pdfFile in [older, latest, other, imported] {
            context.insert(pdfFile)
        }
        try context.save()

        let state = LibraryViewState()
        let survivingIDs = Set([other.persistentModelID, imported.persistentModelID])
        LibraryViewService.requestDeletion(state, context, older, sync)

        XCTAssertTrue(state.showDeleteConfirmation)
        XCTAssertEqual(state.pendingDeletionPDFFiles.map(\.persistentModelID), [latest.persistentModelID, older.persistentModelID])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PDFFile>()), 4)

        LibraryViewService.confirmDeletion(state, context, sync)

        XCTAssertFalse(state.showDeleteConfirmation)
        XCTAssertTrue(state.pendingDeletionPDFFiles.isEmpty)
        XCTAssertNil(state.appError)
        let remaining = try ModelContext(container).fetch(FetchDescriptor<PDFFile>())
        XCTAssertEqual(Set(remaining.map(\.persistentModelID)), survivingIDs)
    }

    func testDisablingConfirmationDeletesWithoutPresentingDialog() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Delete.pdf")
        try Data("fixture".utf8).write(to: url)
        let container = try makeContainer()
        let context = container.mainContext
        let pdf = PDFFile(url)
        context.insert(pdf)
        try context.save()
        try StorageSettingsService.saveDeletion(context, false, false)
        let state = LibraryViewState()

        LibraryViewService.requestDeletion(state, context, pdf, sync)

        XCTAssertFalse(state.showDeleteConfirmation)
        XCTAssertTrue(state.pendingDeletionPDFFiles.isEmpty)
        XCTAssertNil(state.appError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try assertEmpty(container)
    }

    func testRetryKeepsOriginalTrashChoiceAndPreservesAReplacement() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileIO.moveToTrash(directory) }
        let drive = directory.appendingPathComponent("Mobile Documents/com~apple~CloudDocs")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let container = try makeContainer()
        let context = container.mainContext
        try await sync.setEnabled(true, context, drive: drive)
        let data = Data("original".utf8)
        let url = try XCTUnwrap(LibraryService.savePDF(data, "Saved.pdf", context, [], sync))

        XCTAssertThrowsError(try LibraryService.delete(context, url, url, sync) { _ in
            throw CocoaError(.fileWriteNoPermission)
        })

        try StorageSettingsService.saveDeletion(context, true, false)
        let setting = try XCTUnwrap(LibrarySyncService.settings(context))
        let pending = try SyncFileStore.PendingDeletion.decode(XCTUnwrap(setting.pendingSyncDeletions))
        XCTAssertEqual(pending.map(\.moveToTrash), [true])

        try FileManager.default.moveItem(at: url, to: directory.appendingPathComponent("Original.pdf"))
        try data.write(to: url, options: .withoutOverwriting)
        let root = try LibrarySyncSettings.folderURL(setting)
        XCTAssertThrowsError(try LibraryService.retrySyncedFileDeletions(context, setting, root) { _ in
            XCTFail("A replacement must not be deleted")
        })
        XCTAssertNil(setting.pendingSyncDeletions)
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testDeletionPreservesChangedContentDirectoriesAndLegacyTargets() throws {
        let directory = try temporaryDirectory()
        defer { try? FileIO.moveToTrash(directory) }
        let store = SyncFileStore(root: directory)
        let url = directory.appendingPathComponent("Saved.pdf")
        try Data("before".utf8).write(to: url)
        let deletion = try XCTUnwrap(store.pendingDeletion(url, nil, false))

        try Data("after".utf8).write(to: url)
        XCTAssertThrowsError(try store.delete(deletion) { _ in XCTFail("The contents changed") })

        let legacy = try SyncFileStore.PendingDeletion.decode(JSONEncoder().encode(["Saved.pdf"]))
        XCTAssertThrowsError(try store.delete(XCTUnwrap(legacy.first)) { _ in XCTFail("The original identity is unknown") })

        try FileManager.default.moveItem(at: url, to: directory.appendingPathComponent("Moved.pdf"))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.delete(deletion) { _ in XCTFail("The target is a directory") })
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testTrashRetryClearsPendingDeletionForAnAlreadyMissingFile() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try makeContainer()
        let context = container.mainContext
        let storage = StorageSettings(.fixed)
        storage.moveDeletedFilesToTrash = true
        storage.pendingSyncDeletions = try JSONEncoder().encode(["Missing.pdf"])
        context.insert(storage)
        try context.save()

        try LibraryService.retrySyncedFileDeletions(context, storage, directory)

        XCTAssertNil(storage.pendingSyncDeletions)
        XCTAssertNil(try ModelContext(container).fetch(FetchDescriptor<StorageSettings>()).first?.pendingSyncDeletions)
    }

    func testResetClearsLocalDataAndOnlyMovesLocalPDFsToTrash() throws {
        let directory = try temporaryDirectory()
        defer { try? FileIO.moveToTrash(directory) }
        let files = BiometricConfigurationFileService(directory: directory.appendingPathComponent("Biometrics", isDirectory: true))
        let sync = LibrarySyncService(crypto: LibraryCryptoService(biometricFiles: files))
        try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: false)
        let first = files.directory.appendingPathComponent(UUID().uuidString + ".json")
        let second = files.directory.appendingPathComponent(UUID().uuidString + ".json")
        let unrelated = files.directory.appendingPathComponent("other.json")

        for url in [first, second, unrelated] {
            try Data("fixture".utf8).write(to: url, options: .withoutOverwriting)
        }

        let cloudDirectory = directory.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        try FileManager.default.createDirectory(at: cloudDirectory, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent("Drive")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: cloudDirectory)

        let local = directory.appendingPathComponent("Local.pdf")
        let synced = directory.appendingPathComponent("Synced.pdf")
        let cloud = cloudDirectory.appendingPathComponent("Cloud.pdf")
        for url in [local, synced, cloud] {
            try Data("fixture".utf8).write(to: url)
        }

        let container = try makeContainer()
        let context = container.mainContext
        let storage = StorageSettings(.fixed)
        storage.syncEnabled = true
        storage.pendingSyncDeletions = try JSONEncoder().encode(["Synced.pdf"])
        context.insert(storage)
        context.insert(AppearanceSettings(.dark))
        context.insert(PDFTag("Unused", normalizedName: "unused"))

        let localPDF = PDFFile(local)
        localPDF.searchableText = "cached content"
        context.insert(localPDF)
        context.insert(PDFFile(local))
        context.insert(PDFFile(cloud))
        context.insert(PDFFile(link.appendingPathComponent("Cloud.pdf")))
        let syncedPDF = PDFFile(synced)
        syncedPDF.syncRelativePath = "Synced.pdf"
        context.insert(syncedPDF)
        try context.save()

        var moved: [String] = []
        try LibraryService.resetLocalData(context, sync) { url in
            moved.append(url.path)
        }

        XCTAssertEqual(moved, [local.path])
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        try assertEmpty(container)
        let saved = ModelContext(container)
        XCTAssertEqual(try saved.fetchCount(FetchDescriptor<AppearanceSettings>()), 0)
        XCTAssertEqual(try saved.fetchCount(FetchDescriptor<StorageSettings>()), 0)
    }

    func testResetPreservesLocalRecordsWhenTrashMoveFails() throws {
        let directory = try temporaryDirectory()
        defer { try? FileIO.moveToTrash(directory) }
        let files = BiometricConfigurationFileService(directory: directory.appendingPathComponent("Biometrics", isDirectory: true))
        let sync = LibrarySyncService(crypto: LibraryCryptoService(biometricFiles: files))
        try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: false)
        let registration = files.directory.appendingPathComponent(UUID().uuidString + ".json")
        try Data("fixture".utf8).write(to: registration, options: .withoutOverwriting)

        let url = directory.appendingPathComponent("Local.pdf")
        try Data("fixture".utf8).write(to: url)
        let container = try makeContainer()
        let context = container.mainContext
        context.insert(PDFFile(url))
        context.insert(PDFTag("Keep", normalizedName: "keep"))
        context.insert(AppearanceSettings(.dark))
        context.insert(StorageSettings(.fixed))
        try context.save()

        XCTAssertThrowsError(try LibraryService.resetLocalData(context, sync, moveFile: { _ in
            throw CocoaError(.fileWriteNoPermission)
        }))

        XCTAssertTrue(FileManager.default.fileExists(atPath: registration.path))
        let saved = ModelContext(container)
        XCTAssertEqual(try saved.fetchCount(FetchDescriptor<PDFFile>()), 1)
        XCTAssertEqual(try saved.fetchCount(FetchDescriptor<PDFTag>()), 1)
        XCTAssertEqual(try saved.fetchCount(FetchDescriptor<AppearanceSettings>()), 1)
        XCTAssertEqual(try saved.fetchCount(FetchDescriptor<StorageSettings>()), 1)
        XCTAssertFalse(sync.librarySyncState.isSwitching)
    }

    private func assertEmpty(_ container: ModelContainer, file: StaticString = #filePath, line: UInt = #line) throws {
        let context = ModelContext(container)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PDFFile>()), 0, file: file, line: line)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PDFTag>()), 0, file: file, line: line)
    }

    private func makeContainer() throws -> ModelContainer {
        let container = try ModelContainer(for: AppearanceSettings.self, StorageSettings.self, PDFFile.self, PDFTag.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false
        return container
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
