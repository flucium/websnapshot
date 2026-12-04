import Foundation
import SQLite3
import SwiftUI

@main
struct WebSnapshotDataInspectorApp: App {
    var body: some Scene {
        WindowGroup {
            HomeView()
        }
    }
}

struct LibrarySnapshot: Sendable {
    
    enum Source: Equatable, Sendable {
        case webSnapshot
        
        case backup(URL)

        var url: URL {
            switch self {
            case .webSnapshot:
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                    "Library/Containers/flucium.WebSnapshot/Data/Library/Application Support/default.store"
                )
            case .backup(let url):
                url
            }
        }
    }

    let source: Source
    
    let records: [PDFSnapshotRecord]

    static func read(from source: Source) throws -> LibrarySnapshot {
        
        let url = source.url
        
        let isAccessing = url.startAccessingSecurityScopedResource()
        
        defer {
            if isAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let database: SnapshotDatabase
        
        switch source {
        
        case .webSnapshot:
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        
                guard values.isRegularFile == true else {
                    throw SnapshotReadError.invalidStore
                }
                
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                
                throw SnapshotReadError.webSnapshotStoreMissing
                
            }
            
            database = try SnapshotDatabase(url: url, immutable: false)
        
        case .backup:
            database = try SnapshotDatabase(url: snapshotStoreURL(url), immutable: true)
        
        }
        
        let records = try database.pdfRecords()
        
        return LibrarySnapshot(source: source, records: records)
    }

    private static func snapshotStoreURL(_ url: URL) throws -> URL {
        
        let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
        
        let components = resolvedURL.pathComponents.map { $0.lowercased() }
        
        let isWebSnapshotContainer = zip(components, components.dropFirst()).contains {
            parent, child in
            
            parent == "containers" && child == "flucium.websnapshot"
        }
        
        guard !isWebSnapshotContainer, !components.contains(".trash"), !components.contains(".trashes") else {
            throw SnapshotReadError.requiresCopy
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: resolvedURL.path)
        
        guard (attributes[.type] as? FileAttributeType) == .typeRegular else {
            throw SnapshotReadError.invalidStore
        }
        
        if let linkCount = attributes[.referenceCount] as? NSNumber, linkCount.intValue > 1 {
            throw SnapshotReadError.requiresCopy
        }

        let sqliteHeader = Data("SQLite format 3\0".utf8)
        
        let file = try FileHandle(forReadingFrom: resolvedURL)
        
        defer {
            try? file.close()
        }
        
        guard try file.read(upToCount: sqliteHeader.count) == sqliteHeader else {
            throw SnapshotReadError.invalidStore
        }

        // An immutable connection reads the backup file alone. Reject data
        // that still depends on a separate WAL instead of showing stale rows.
        let walURL = resolvedURL.deletingLastPathComponent()
            .appendingPathComponent(resolvedURL.lastPathComponent + "-wal")
        
        do {
            let wal = try walURL.resourceValues(forKeys: [.fileSizeKey])
        
            if let size = wal.fileSize, size > 0 {
                throw SnapshotReadError.externalJournal
            }
            
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // A standalone SQLite backup needs no WAL file.
        }
        
        return resolvedURL
    }
}

struct PDFSnapshotRecord: Identifiable, Sendable {
    let id: Int64
    
    let fileName: String
    
    let sourceURL: String?
    
    let addedAt: Date?
    
    let tags: [String]
}

private final class SnapshotDatabase {
    
    private let connection: OpaquePointer

    init(url: URL, immutable: Bool) throws {
        
        guard var location = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SnapshotReadError.invalidStore
        }
        
        if immutable {
            location.queryItems = [URLQueryItem(name: "immutable", value: "1")]
        }
        
        guard let address = location.string else {
            throw SnapshotReadError.invalidStore
        }

        var database: OpaquePointer?
        
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        
        guard sqlite3_open_v2(address, &database, flags, nil) == SQLITE_OK, let database else {
            
            let error = Self.failure(database)
            
            sqlite3_close(database)
            
            throw error
        }
        
        connection = database
        
        sqlite3_busy_timeout(connection, 1500)
    }

    deinit {
        sqlite3_close(connection)
    }

    func pdfRecords() throws -> [PDFSnapshotRecord] {
        
        // Read the model metadata, PDFs and tags in a single transaction.
        guard sqlite3_exec(connection, "BEGIN", nil, nil, nil) == SQLITE_OK else {
            throw Self.failure(connection)
        }
        
        defer {
            sqlite3_exec(connection, "ROLLBACK", nil, nil, nil)
        }

        let modelIDs = try query("""
            SELECT Z_NAME, Z_ENT FROM Z_PRIMARYKEY
            WHERE Z_NAME IN ('PDFFile', 'PDFTag')
            """) {
            row in
            
            (name: Self.text(row, 0), id: sqlite3_column_int64(row, 1))
        }
        
        guard let pdfID = modelIDs.first(where: {
            
            $0.name == "PDFFile"
            
        })?.id, let tagID = modelIDs.first(where: {
            
            $0.name == "PDFTag"
            
        })?.id, pdfID > 0, tagID > 0 else {
            
            throw SnapshotReadError.unsupportedSchema
            
        }

        let columns = Set(try query("PRAGMA table_info(ZPDFFILE)") {
            Self.text($0, 1)
        }.compactMap {
            $0
        })
        
        guard columns.contains("Z_PK"), columns.contains("ZURL") else {
            throw SnapshotReadError.unsupportedSchema
        }
        
        let fileName = columns.contains("ZDISPLAYFILENAME") ? "ZDISPLAYFILENAME" : "NULL"
        
        let sourceURL = columns.contains("ZSOURCEURL") ? "ZSOURCEURL" : "NULL"
        
        let addedAt = columns.contains("ZADDEDAT") ? "ZADDEDAT" : "NULL"

        // Core Data numbers the join table using the model's entity IDs.
        let tags = try query("""
            SELECT links.Z_\(pdfID)PDFFILES, tags.ZNAME
            FROM Z_\(pdfID)TAGS AS links
            JOIN ZPDFTAG AS tags ON tags.Z_PK = links.Z_\(tagID)TAGS
            """) {
            row in
            
            (pdf: sqlite3_column_int64(row, 0), name: Self.text(row, 1))
        }
        
        let tagsByPDF = Dictionary(grouping: tags, by: \.pdf).mapValues {
            entries in
            
            entries.compactMap(\.name).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            
        }

        return try query("""
            SELECT Z_PK, \(fileName), ZURL, \(sourceURL), \(addedAt) AS added_at
            FROM ZPDFFILE ORDER BY added_at DESC, Z_PK DESC
            """) {
            row in
            
            let id = sqlite3_column_int64(row, 0)
            
            let storedURL = Self.text(row, 2).flatMap {
                URL(string: $0)
            }
            
            let date = sqlite3_column_type(row, 4) == SQLITE_NULL ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 4))
            
            return PDFSnapshotRecord(id: id,fileName: Self.text(row, 1) ?? storedURL?.lastPathComponent ?? "Untitled PDF",sourceURL: Self.text(row, 3),addedAt: date,tags: tagsByPDF[id] ?? [])
            
        }
    }

    private func query<Row>(_ sql: String, decode: (OpaquePointer) -> Row) throws -> [Row] {
        var prepared: OpaquePointer?
        
        let status = sqlite3_prepare_v2(connection, sql, -1, &prepared, nil)
        
        guard status == SQLITE_OK, let prepared else {
            throw Self.failure(connection)
        }
        
        defer {
            sqlite3_finalize(prepared)
        }

        var rows: [Row] = []
        
        var step = sqlite3_step(prepared)
        
        while step == SQLITE_ROW {
        
            rows.append(decode(prepared))
            
            step = sqlite3_step(prepared)
        }
        
        guard step == SQLITE_DONE else {
            throw Self.failure(connection)
        }
        
        return rows
    }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(row, column).map {
            String(cString: $0)
        }
    }

    private static func failure(_ database: OpaquePointer?) -> SnapshotReadError {
        let message = database.map {
            String(cString: sqlite3_errmsg($0))
        } ?? "Unable to open the database."
        
        return .sqlite(message)
    }
}

private enum SnapshotReadError: LocalizedError {
    case webSnapshotStoreMissing
    
    case requiresCopy
    
    case invalidStore
    
    case externalJournal
    
    case unsupportedSchema
    
    case sqlite(String)

    var errorDescription: String? {
        switch self {
            
        case .webSnapshotStoreMissing:
            "Open WebSnapshot once to create its library, then try again."
        case .requiresCopy:
            "Choose a separate backup of the WebSnapshot store."
        
        case .invalidStore:
            "The selected file is not a SQLite store."
        
        case .externalJournal:
            "Choose a standalone SQLite backup that includes all committed changes in the store file."
        
        case .unsupportedSchema:
            "The selected backup does not have the WebSnapshot PDF and tag schema."
        
        case .sqlite(let message):
            message
        
        }
    }
}
