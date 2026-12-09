import CoreGraphics
import Foundation
import SwiftData
import XCTest

@testable import WebSnapshot

@MainActor
final class LibrarySaveTests: XCTestCase {
    private let ownerID = UUID()
    @MainActor private lazy var sync = LibrarySyncService(fixedStorageOwnership: FixedStorageOwnership(readOwnerID: { [ownerID] in ownerID }))

    func testFixedStorageSavesAndRegistersWithoutOpeningPanelOrOverwriting() throws {
        let container = try makeContainer()
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try StorageSettingsService.saveFixedStorage(container.mainContext, directory, sync)
        let settings = try container.mainContext.fetch(FetchDescriptor<StorageSettings>())
        let document = try makePDF()

        let first = try XCTUnwrap(
            LibraryService.savePDF(
                document.data, URL.pdfFileName("Article", nil),
                container.mainContext, settings,
                sync,
                chooseDestination: { _ in
                    XCTFail("Fixed storage must not open a panel")
                    return nil
                }))
        let second = try XCTUnwrap(
            LibraryService.savePDF(
                document.data, URL.pdfFileName("Article", nil),
                container.mainContext, settings, sync))

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(
            first.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents,
            directory.resolvingSymlinksInPath().pathComponents)
        XCTAssertEqual(try Data(contentsOf: first), document.data)
        XCTAssertEqual(try Data(contentsOf: second), document.data)
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<PDFFile>()).count, 2)
    }

    func testAnotherMacCannotChooseAnAssignedFixedFolder() throws {
        let container = try makeContainer()
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try StorageSettingsService.saveFixedStorage(container.mainContext, directory, sync)
        let marker = directory.appendingPathComponent("sync_off.txt")
        let original = try Data(contentsOf: marker)

        let otherContainer = try makeContainer()
        let otherOwnerID = UUID()
        let otherSync = LibrarySyncService(fixedStorageOwnership: FixedStorageOwnership(readOwnerID: { otherOwnerID }))

        XCTAssertThrowsError(try StorageSettingsService.saveFixedStorage(otherContainer.mainContext, directory, otherSync))
        XCTAssertNil(try LibrarySyncService.settings(otherContainer.mainContext))
        XCTAssertEqual(try Data(contentsOf: marker), original)
        XCTAssertNoThrow(try StorageSettingsService.saveFixedStorage(container.mainContext, directory, sync))
    }

    func testFlexibilityUsesSelectedDestinationAndRegistersIt() throws {
        let container = try makeContainer()
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("Chosen name.pdf")
        let document = try makePDF()
        var panelWasOpened = false
        let result = try LibraryService.savePDF(
            document.data, URL.pdfFileName("Article", nil),
            container.mainContext, [], sync
        ) { fileName in
            panelWasOpened = true
            XCTAssertEqual(fileName, "Article.pdf")
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            return destination
        }
        XCTAssertTrue(panelWasOpened)
        XCTAssertEqual(result, destination)
        XCTAssertEqual(try Data(contentsOf: destination), document.data)
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<PDFFile>()).first?.url, destination)
    }

    func testFixedStorageRejectsSaveWhenItsFolderAndOwnerFileAreMissing() throws {
        let container = try makeContainer()
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = directory.appendingPathComponent("Storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try StorageSettingsService.saveFixedStorage(container.mainContext, storage, sync)
        let settings = try container.mainContext.fetch(FetchDescriptor<StorageSettings>())
        try FileManager.default.removeItem(at: storage)
        let document = try makePDF()

        XCTAssertThrowsError(
            try LibraryService.savePDF(
                document.data, URL.pdfFileName("Article", nil),
                container.mainContext, settings,
                sync,
                chooseDestination: { _ in
                    XCTFail("Fixed storage must not open a panel")
                    return nil
                }))

        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.path))
        XCTAssertTrue(try container.mainContext.fetch(FetchDescriptor<PDFFile>()).isEmpty)
    }

    func testFixedStorageRejectsSaveWhenItsParentAndOwnerFileAreMissing() throws {
        let container = try makeContainer()
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let parent = directory.appendingPathComponent("Parent", isDirectory: true)
        let storage = parent.appendingPathComponent("Storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try StorageSettingsService.saveFixedStorage(container.mainContext, storage, sync)
        let settings = try container.mainContext.fetch(FetchDescriptor<StorageSettings>())
        try FileManager.default.removeItem(at: parent)
        let document = try makePDF()

        XCTAssertThrowsError(
            try LibraryService.savePDF(
                document.data, URL.pdfFileName("Article", nil),
                container.mainContext, settings, sync))

        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.path))
        XCTAssertTrue(try container.mainContext.fetch(FetchDescriptor<PDFFile>()).isEmpty)
    }

    func testFixedStorageDoesNotOverwriteFileBlockingMissingFolder() throws {
        let container = try makeContainer()
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let parent = directory.appendingPathComponent("Parent", isDirectory: true)
        let storage = parent.appendingPathComponent("Storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try StorageSettingsService.saveFixedStorage(container.mainContext, storage, sync)
        let settings = try container.mainContext.fetch(FetchDescriptor<StorageSettings>())
        try FileManager.default.removeItem(at: parent)
        let data = Data("Existing file".utf8)
        try data.write(to: parent)

        XCTAssertThrowsError(
            try LibraryService.savePDF(
                makePDF().data, URL.pdfFileName("Article", nil),
                container.mainContext, settings, sync))

        XCTAssertEqual(try Data(contentsOf: parent), data)
        XCTAssertTrue(try container.mainContext.fetch(FetchDescriptor<PDFFile>()).isEmpty)
    }

    func testFixedStorageRejectsSaveAfterMovingFolderToICloudTrash() throws {
        let container = try makeContainer()
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mobileDocuments = directory.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
        let storage = mobileDocuments.appendingPathComponent("com~apple~CloudDocs/Storage", isDirectory: true)
        let trash = mobileDocuments.appendingPathComponent(".Trash/Storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: trash.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = Data("Existing PDF".utf8)
        try existing.write(to: storage.appendingPathComponent("Article.pdf"))
        try StorageSettingsService.saveFixedStorage(container.mainContext, storage, sync)
        let settings = try container.mainContext.fetch(FetchDescriptor<StorageSettings>())
        try FileManager.default.moveItem(at: storage, to: trash)
        let document = try makePDF()

        XCTAssertThrowsError(
            try LibraryService.savePDF(
                document.data, URL.pdfFileName("Article", nil),
                container.mainContext, settings, sync))

        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.path))
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<PDFFile>()), 0)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: trash.path)), ["Article.pdf", "sync_off.txt"])
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent("Article.pdf")), existing)
    }

    func testFixedStorageFollowsRenamedFolderOutsideTrash() throws {
        let container = try makeContainer()
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = directory.appendingPathComponent("Storage", isDirectory: true)
        let renamed = directory.appendingPathComponent("Renamed", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try StorageSettingsService.saveFixedStorage(container.mainContext, storage, sync)
        let settings = try container.mainContext.fetch(FetchDescriptor<StorageSettings>())
        try FileManager.default.moveItem(at: storage, to: renamed)
        let document = try makePDF()

        let destination = try XCTUnwrap(
            LibraryService.savePDF(
                document.data, URL.pdfFileName("Article", nil),
                container.mainContext, settings, sync))

        XCTAssertEqual(
            destination.deletingLastPathComponent().resolvingSymlinksInPath(), renamed.resolvingSymlinksInPath())
        XCTAssertEqual(try Data(contentsOf: destination), document.data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.path))
    }

    func testCancelledPanelDoesNotRegisterPDF() throws {
        let container = try makeContainer()
        let result = try LibraryService.savePDF(
            makePDF().data, URL.pdfFileName("Article", nil),
            container.mainContext, [],
            sync, chooseDestination: { _ in nil })
        XCTAssertNil(result)
        XCTAssertTrue(try container.mainContext.fetch(FetchDescriptor<PDFFile>()).isEmpty)
    }

    func testMissingFixedFolderDoesNotFallBackToManualSave() throws {
        let container = try makeContainer()
        XCTAssertThrowsError(
            try LibraryService.savePDF(
                makePDF().data, URL.pdfFileName("Article", nil),
                container.mainContext, [StorageSettings(.fixed)],
                sync,
                chooseDestination: { _ in
                    XCTFail("Must report the missing folder")
                    return nil
                }))
        XCTAssertTrue(try container.mainContext.fetch(FetchDescriptor<PDFFile>()).isEmpty)
    }

    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(
            for: StorageSettings.self, PDFFile.self, PDFTag.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makePDF() throws -> PDFFileDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return PDFFileDocument(data as Data)
    }
}
