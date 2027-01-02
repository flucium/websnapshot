import CoreGraphics
import Foundation
import SwiftData
import WebSnapshotCrypto
import XCTest
@testable import WebSnapshot

private enum ExpectedFailure: Error {
    case fileDeletion
}

final class LibraryViewServiceTests: XCTestCase {
    @MainActor private lazy var sync = LibrarySyncService()

    @MainActor
    func testHistorySelectionClearsFiltersOnlyForAnExcludedVersion() {
        let state = LibraryViewState()
        let latest = PDFFile(URL(fileURLWithPath: "/tmp/Latest.pdf"))
        let previous = PDFFile(URL(fileURLWithPath: "/tmp/Previous.pdf"))
        state.showFavoritesOnly = true
        state.searchText = "Latest"

        state.selectSnapshotVersion(latest, matchesFilters: true)
        XCTAssertTrue(state.showFavoritesOnly)
        XCTAssertEqual(state.searchText, "Latest")

        state.selectSnapshotVersion(previous, matchesFilters: false)
        XCTAssertFalse(state.showFavoritesOnly)
        XCTAssertTrue(state.searchText.isEmpty)
        XCTAssertEqual(state.selectedPDFRowID, previous.persistentModelID)
        XCTAssertEqual(state.selectedSnapshotVersionID, previous.persistentModelID)
    }

    @MainActor
    func testRecoveryAuthenticatesAndRegistersTheExistingEncryptedFileOnce() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.apply(.create, newPassword: "password")
        let pdf = try makePDFData()
        let id = UUID()
        let encrypted = try await library.sync.crypto.encrypt(pdf, id, library.settings, library.sync) { _ in
            throw CancellationError()
        }
        let url = library.directory.appendingPathComponent(PDFCryptor.encryptedFileName(for: id))
        try encrypted.data.write(to: url, options: .withoutOverwriting)

        let restored = try await LibraryService.importPDFInBackground(url, library.directory, library.context, library.sync)
        XCTAssertEqual(restored, url)
        let record = try XCTUnwrap(library.context.fetch(FetchDescriptor<PDFFile>()).first)
        XCTAssertEqual(record.libraryID, id)
        XCTAssertEqual(record.encryptedContentID, encrypted.contentID)
        XCTAssertNil(record.searchableText)

        do {
            _ = try await LibraryService.importPDFInBackground(url, library.directory, library.context, library.sync)
            XCTFail("The file must not be registered twice")
        } catch {
            XCTAssertEqual(try library.context.fetchCount(FetchDescriptor<PDFFile>()), 1)
        }

        XCTAssertEqual(try Data(contentsOf: url), encrypted.data)
    }

    @MainActor
    func testRecoveryRejectsDamagedBackupBeforeCopying() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.apply(.create, newPassword: "password")
        let id = UUID()
        let encrypted = try await library.sync.crypto.encrypt(makePDFData(), id, library.settings, library.sync) { _ in
            throw CancellationError()
        }
        let name = PDFCryptor.encryptedFileName(for: id)
        let backup = library.root.appendingPathComponent(name)
        try encrypted.data.dropLast().write(to: backup, options: .withoutOverwriting)

        do {
            _ = try await LibraryService.importPDFInBackground(backup, library.directory, library.context, library.sync)
            XCTFail("An incomplete backup must not be registered")
        } catch {
            XCTAssertEqual(try library.context.fetchCount(FetchDescriptor<PDFFile>()), 0)
            XCTAssertFalse(FileIO.exists(library.directory.appendingPathComponent(name)))
        }
    }

    @MainActor
    func testOversizedPDFIsRejectedBeforeReadingContents() throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        let url = library.root.appendingPathComponent("Large.pdf")
        try Data().write(to: url, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(WSPDFService.maximumPDFSize) + 1)
        try handle.close()

        XCTAssertThrowsError(try LibraryService.readForEncryption(url)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadTooLarge)
        }
    }

    @MainActor
    func testEncryptedImportsAuthenticateOncePerBatchAndKeepTheFolderLocked() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.register()

        let data = try makePDFData()
        let urls = try ["First.pdf", "Second.pdf", "Third.pdf"].map { name in
            let url = library.root.appendingPathComponent(name)
            try data.write(to: url, options: .withoutOverwriting)
            return url
        }

        let state = LibraryViewState()
        let sync = library.sync

        func importBatch(_ sources: [URL]) async throws {
            try sync.beginPDFImport()
            defer { sync.endPDFImport() }

            await LibraryViewService.importSelectedPDFs(state, library.context, sources, library.directory, sync)
            XCTAssertFalse(sync.crypto.isUnlocked)
        }

        try await importBatch(Array(urls.prefix(2)))
        XCTAssertEqual(library.authentication.unlockCount, 1)
        XCTAssertEqual(try library.context.fetchCount(FetchDescriptor<PDFFile>()), 2)

        library.authentication.beforeUnlock = { throw CancellationError() }
        try await importBatch([urls[2]])
        XCTAssertEqual(library.authentication.unlockCount, 2)
        XCTAssertFalse(sync.isImportingPDFs)
        XCTAssertEqual(try library.context.fetchCount(FetchDescriptor<PDFFile>()), 2)

        library.authentication.beforeUnlock = nil
        try await importBatch([urls[2]])
        XCTAssertEqual(library.authentication.unlockCount, 3)
        let imported = try library.context.fetch(FetchDescriptor<PDFFile>())
        XCTAssertEqual(imported.count, 3)
        XCTAssertTrue(imported.allSatisfy { $0.isEncrypted })

        try await library.apply(.disable)
        let file = try XCTUnwrap(imported.first)
        let result = try await sync.crypto.decrypt(file, library.settings, sync) { _ in
            XCTFail("Unexpected password request")
            throw CancellationError()
        }
        XCTAssertEqual(result.data, data)
        XCTAssertEqual(library.authentication.unlockCount, 4)
        XCTAssertFalse(sync.crypto.isUnlocked)
    }

    @MainActor
    func testBatchImportReusesPasswordSessionAfterCancellingTouchID() async throws {
        let library = try BiometricTestLibrary()
        defer { try? FileIO.moveToTrash(library.root) }
        try await library.register()
        library.authentication.beforeUnlock = { throw CryptoError.biometricAuthenticationCancelledByUser }
        let sync = library.sync
        let crypto = sync.crypto
        let data = try makePDFData()
        var prompts = 0

        try sync.beginPDFImport()
        defer { sync.endPDFImport() }

        let accessID = crypto.accessID

        for _ in 1...2 {
            _ = try await crypto.encrypt(data, UUID(), library.settings, sync, importAccessID: accessID) { retry in
                XCTAssertFalse(retry)
                prompts += 1
                return "password"
            }
        }

        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(library.authentication.unlockCount, 1)
        XCTAssertFalse(crypto.isUnlocked)
    }

    @MainActor
    func testBatchImportCopiesAllPDFsWithUniqueNamesAndSelectsLastImport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let importDirectory = directory.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: importDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let pdfData = try makePDFData()
        let existingURL = importDirectory.appendingPathComponent("Report.pdf")
        try pdfData.write(to: existingURL)
        let sources = try ["First", "Second"].map { name in
            let sourceDirectory = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
            let source = sourceDirectory.appendingPathComponent("Report.pdf")
            try pdfData.write(to: source)
            return source
        }
        let container = try ModelContainer(
            for: PDFFile.self, PDFTag.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let state = LibraryViewState()
        state.searchText = "Hidden"
        state.selectedTag = .untagged
        state.appError = .error("Previous error")

        LibraryViewService.importPDFs(state, context, sources, importDirectory, sync)

        let importedPDFs = try context.fetch(FetchDescriptor<PDFFile>())
        XCTAssertEqual(Set(importedPDFs.map { $0.url.lastPathComponent }), ["Report 2.pdf", "Report 3.pdf"])
        XCTAssertEqual(importedPDFs.count, 2)
        for url in sources + importedPDFs.map(\.url) + [existingURL] {
            XCTAssertEqual(try Data(contentsOf: url), pdfData)
        }
        let selectedPDF = try XCTUnwrap(importedPDFs.first { $0.persistentModelID == state.selectedPDFRowID })
        XCTAssertEqual(selectedPDF.url.lastPathComponent, "Report 3.pdf")
        XCTAssertEqual(state.searchText, "")
        XCTAssertEqual(state.selectedTag, .all)
        XCTAssertNil(state.appError)
    }

    @MainActor
    func testBatchImportContinuesAfterFailuresAndReportsFailedFileNames() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let importDirectory = directory.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: importDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let pdfData = try makePDFData()
        let sources = try ["First.pdf", "Invalid.pdf", "Second.pdf", "AlsoInvalid.pdf"].map { name in
            let source = directory.appendingPathComponent(name)
            try (name.contains("Invalid") ? Data("not a PDF".utf8) : pdfData).write(to: source)
            return source
        }
        let container = try ModelContainer(
            for: PDFFile.self, PDFTag.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let state = LibraryViewState()

        LibraryViewService.importPDFs(state, context, sources, importDirectory, sync)

        let importedPDFs = try context.fetch(FetchDescriptor<PDFFile>())
        XCTAssertEqual(Set(importedPDFs.map { $0.url.lastPathComponent }), ["First.pdf", "Second.pdf"])
        XCTAssertEqual(importedPDFs.count, 2)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: importDirectory.path)), ["First.pdf", "Second.pdf"])
        let selectedPDF = try XCTUnwrap(importedPDFs.first { $0.persistentModelID == state.selectedPDFRowID })
        XCTAssertEqual(selectedPDF.url.lastPathComponent, "Second.pdf")
        let error = try XCTUnwrap(state.appError)
        XCTAssertTrue(error.userMessage.contains("2 of 4 PDFs were imported."))
        XCTAssertTrue(error.userMessage.contains("Invalid.pdf:"))
        XCTAssertTrue(error.userMessage.contains("AlsoInvalid.pdf:"))
    }

    @MainActor
    func testBatchImportFailurePreservesSelectionAndFilters() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let importDirectory = directory.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: importDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sources = try ["Invalid.pdf", "AlsoInvalid.pdf"].map { name in
            let source = directory.appendingPathComponent(name)
            try Data("not a PDF".utf8).write(to: source)
            return source
        }
        let container = try ModelContainer(
            for: PDFFile.self, PDFTag.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let existingPDF = PDFFile(directory.appendingPathComponent("Existing.pdf"))
        context.insert(existingPDF)
        try context.save()
        let state = LibraryViewState()
        state.selectedPDFRowID = existingPDF.persistentModelID
        state.searchText = "Existing"
        state.selectedTag = .untagged

        LibraryViewService.importPDFs(state, context, sources, importDirectory, sync)

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PDFFile>()), 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: importDirectory.path).isEmpty)
        XCTAssertEqual(state.selectedPDFRowID, existingPDF.persistentModelID)
        XCTAssertEqual(state.searchText, "Existing")
        XCTAssertEqual(state.selectedTag, .untagged)
        XCTAssertTrue(try XCTUnwrap(state.appError).userMessage.contains("0 of 2 PDFs were imported."))
    }

    @MainActor
    func testImportCopiesPDFAndUsesUniqueNamesWithoutChangingSource() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let importDirectory = directory.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: importDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("Report.pdf")
        let pdfData = try makePDFData()
        try pdfData.write(to: source)
        let container = try ModelContainer(
            for: PDFFile.self,
            PDFTag.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext

        let first = try LibraryService.importPDF(source, importDirectory, context, sync)
        let second = try LibraryService.importPDF(source, importDirectory, context, sync)

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.lastPathComponent, "Report.pdf")
        XCTAssertEqual(second.lastPathComponent, "Report 2.pdf")
        XCTAssertEqual(try Data(contentsOf: source), pdfData)
        XCTAssertEqual(try Data(contentsOf: first), pdfData)
        XCTAssertEqual(try Data(contentsOf: second), pdfData)
        let importedPDFs = try context.fetch(FetchDescriptor<PDFFile>())
        XCTAssertEqual(importedPDFs.count, 2)
        XCTAssertTrue(importedPDFs.allSatisfy { $0.addedAt != nil })
    }

    @MainActor
    func testImportRegistersPDFAlreadyInFixedStorageWithoutCopying() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("Report.pdf")
        let pdfData = try makePDFData()
        try pdfData.write(to: source)
        let container = try ModelContainer(
            for: PDFFile.self,
            PDFTag.self,
            StorageSettings.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        try StorageSettingsService.saveFixedStorage(context, directory, sync)
        let settings = try context.fetch(FetchDescriptor<StorageSettings>())
        let importDirectory = try XCTUnwrap(StorageSettingsService.fixedStorageURL(settings, sync))

        let first = try LibraryService.importPDF(source, importDirectory, context, sync)
        let pdfFile = try XCTUnwrap(context.fetch(FetchDescriptor<PDFFile>()).first)
        let entryID = pdfFile.persistentModelID
        let addedAt = try XCTUnwrap(pdfFile.addedAt)
        try LibraryService.replaceTags(["Keep"], pdfFile, context, sync)
        let second = try LibraryService.importPDF(source, importDirectory, context, sync)

        XCTAssertEqual(first, source)
        XCTAssertEqual(second, source)
        XCTAssertEqual(try Data(contentsOf: source), pdfData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Report.pdf"])
        let importedPDFs = try context.fetch(FetchDescriptor<PDFFile>())
        XCTAssertEqual(importedPDFs.count, 1)
        XCTAssertEqual(importedPDFs.first?.persistentModelID, entryID)
        XCTAssertEqual(importedPDFs.first?.addedAt, addedAt)
        XCTAssertEqual(importedPDFs.first?.tags.map(\.name), ["Keep"])
    }

    @MainActor
    func testImportThroughDirectorySymlinkReusesPDFWithoutCopying() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = directory.appendingPathComponent("Storage", isDirectory: true)
        let alias = directory.appendingPathComponent("Alias", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: storage)

        let source = storage.appendingPathComponent("Report.pdf")
        let aliasedSource = alias.appendingPathComponent("Report.pdf")
        let pdfData = try makePDFData()
        try pdfData.write(to: source)
        let container = try ModelContainer(
            for: PDFFile.self,
            PDFTag.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext

        let first = try LibraryService.importPDF(source, alias, context, sync)
        let second = try LibraryService.importPDF(aliasedSource, storage, context, sync)

        XCTAssertEqual(first, source)
        XCTAssertEqual(second, aliasedSource)
        XCTAssertEqual(try Data(contentsOf: source), pdfData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.path), ["Report.pdf"])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PDFFile>()), 1)
    }

    @MainActor
    func testImportRejectsInvalidPDFWithoutRegisteringIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("Invalid.pdf")
        try Data("not a PDF".utf8).write(to: source)
        let container = try ModelContainer(
            for: PDFFile.self,
            PDFTag.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )

        XCTAssertThrowsError(try LibraryService.importPDF(source, directory, container.mainContext, sync))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Invalid 2.pdf").path))
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<PDFFile>()), 0)
    }

    @MainActor
    func testExportReplacesChosenCopyAndPreservesSource() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("Source.pdf")
        let destination = directory.appendingPathComponent("Export.pdf")
        let pdfData = try makePDFData()
        try pdfData.write(to: source)
        try Data("old copy".utf8).write(to: destination)

        try LibraryService.exportPDF(source, destination)

        XCTAssertEqual(try Data(contentsOf: source), pdfData)
        XCTAssertEqual(try Data(contentsOf: destination), pdfData)
        XCTAssertThrowsError(try LibraryService.exportPDF(source, source))
        XCTAssertEqual(try Data(contentsOf: source), pdfData)
    }

    @MainActor
    func testFileDeletionFailureKeepsLibraryEntry() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: PDFFile.self,
            PDFTag.self,
            configurations: configuration
        )
        let context = container.mainContext
        let url = URL(fileURLWithPath: "/tmp/example.pdf")

        context.insert(PDFFile(url))
        try context.save()

        XCTAssertThrowsError(
            try LibraryService.delete(
                context,
                url,
                url,
                sync, { _ in
                    throw ExpectedFailure.fileDeletion
                }
            )
        )

        let entries = try context.fetch(FetchDescriptor<PDFFile>())
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.url, url)
    }

    @MainActor
    func testShowSavedPDFClearsFiltersAndInvalidatesPendingOpen() {
        let state = LibraryViewState()
        let previous = PDFFile(URL(fileURLWithPath: "/tmp/Previous.pdf"))
        let destination = URL(fileURLWithPath: "/tmp/Article 2.pdf")
        state.searchText = "Previous"
        state.selectedSearchMode = .title
        state.selectedTag = .tag("research")
        state.showFavoritesOnly = true
        state.selectSnapshotVersion(previous)
        state.selectedPDFFile = previous
        let pending = state.beginOpeningPDF()
        state.downloadingPDFs.insert(previous.persistentModelID)

        state.showSavedPDF(destination)
        state.completeOpeningPDF(previous, for: pending)

        XCTAssertEqual(state.pendingSavedPDFURL, destination)
        XCTAssertNil(state.selectedPDFFile)
        XCTAssertNil(state.selectedPDFRowID)
        XCTAssertNil(state.selectedSnapshotVersionID)
        XCTAssertTrue(state.downloadingPDFs.isEmpty)
        XCTAssertTrue(state.searchText.isEmpty)
        XCTAssertEqual(state.selectedSearchMode, .all)
        XCTAssertEqual(state.selectedTag, .all)
        XCTAssertFalse(state.showFavoritesOnly)
    }

    @MainActor
    func testResetFiltersPreservesSelectedVersion() {
        let state = LibraryViewState()
        let selected = PDFFile(URL(fileURLWithPath: "/tmp/Article.pdf"))
        state.selectSnapshotVersion(selected)
        state.searchText = "article"
        state.selectedSearchMode = .tag
        state.selectedTag = .untagged
        state.showFavoritesOnly = true

        state.resetFilters()

        XCTAssertTrue(state.searchText.isEmpty)
        XCTAssertEqual(state.selectedSearchMode, .all)
        XCTAssertEqual(state.selectedTag, .all)
        XCTAssertFalse(state.showFavoritesOnly)
        XCTAssertEqual(state.selectedPDFRowID, selected.persistentModelID)
        XCTAssertEqual(state.selectedSnapshotVersionID, selected.persistentModelID)
    }

    @MainActor
    func testSearchModesMatchTitleAndTags() {
        let pdfFile = PDFFile(URL(fileURLWithPath: "/tmp/Quarterly Report.pdf"))
        pdfFile.tags = [
            PDFTag("Research", normalizedName: "research")
        ]

        XCTAssertTrue(
            LibrarySearch.matches(
                pdfFile,
                "quarterly",
                .title
            )
        )
        XCTAssertFalse(
            LibrarySearch.matches(
                pdfFile,
                "research",
                .title
            )
        )
        XCTAssertTrue(
            LibrarySearch.matches(
                pdfFile,
                "RESEARCH",
                .tag
            )
        )
        XCTAssertFalse(
            LibrarySearch.matches(
                pdfFile,
                "quarterly",
                .tag
            )
        )
        XCTAssertTrue(
            LibrarySearch.matches(
                pdfFile,
                "research",
                .all
            )
        )
        XCTAssertTrue(
            LibrarySearch.matches(
                pdfFile,
                "  ",
                .tag
            )
        )
    }

    @MainActor
    func testMissingPDFRemovesItsUnusedTags() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: PDFFile.self,
            PDFTag.self,
            configurations: configuration
        )
        let context = container.mainContext
        let pdfFile = PDFFile(
            URL(fileURLWithPath: "/tmp/websnapshot-missing-tagged-file.pdf")
        )

        context.insert(pdfFile)
        try context.save()
        try LibraryService.replaceTags(["Missing"], pdfFile, context, sync)

        try LibraryService.deleteMissingFiles(context, [pdfFile], sync)

        XCTAssertTrue(try context.fetch(FetchDescriptor<PDFFile>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PDFTag>()).isEmpty)
    }

    private func makePDFData() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
