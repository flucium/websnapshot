import Foundation
import CryptoKit

nonisolated struct SyncFileStore: Sendable {
    var root: URL

    private static let versionLock = NSLock()

    struct PendingDeletion: Codable, Equatable {
        
        let moveToTrash: Bool

        let path: String
        
        let identity: String?

        let contentHash: String?

        static func decode(_ data: Data) throws -> [PendingDeletion] {
            let decoder = JSONDecoder()

            if let paths = try? decoder.decode([String].self, from: data) {
                
                return paths.map {
                    PendingDeletion(moveToTrash: true, path: $0, identity: nil, contentHash: nil)
                }
                
            }

            return try decoder.decode([PendingDeletion].self, from: data)
        }
    }

    struct PreservedFile: LocalizedError {
        let path: String

        var errorDescription: String? {
            "The original PDF could not be verified. Nothing at “\(path)” was removed. Check the file in iCloud Drive."
        }
    }

    static var defaultCloudDriveURL: URL {
        let home = FileManager.default.homeDirectory(forUser: NSUserName()) ?? FileManager.default.homeDirectoryForCurrentUser
        
        return home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    func containsDirectory(_ directory: URL) throws -> Bool {
        
        let accessingRoot = root.startAccessingSecurityScopedResource()
        
        let accessingDirectory = directory.startAccessingSecurityScopedResource()

        defer {
            if accessingDirectory {
                directory.stopAccessingSecurityScopedResource()
            }

            if accessingRoot {
                root.stopAccessingSecurityScopedResource()
            }
        }

        var relationship = FileManager.URLRelationship.other

        try FileManager.default.getRelationship(&relationship, ofDirectoryAt: root.resolvingSymlinksInPath(), toItemAt: directory.resolvingSymlinksInPath())

        return relationship == .same || relationship == .contains
    }

    func fileURL(_ relativePath: String) throws -> URL {

        guard relativePath.lowercased().hasSuffix(".pdf") else {
            throw SyncStoreError.unsafePath
        }

        return try containedURL(relativePath)
    }

    func containedURL(_ relativePath: String) throws -> URL {
        
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        
        
        guard !relativePath.hasPrefix("/"), !components.isEmpty, components.allSatisfy({
            
            !$0.isEmpty && $0 != "." && $0 != ".."
            
        }) else {
        
            throw SyncStoreError.unsafePath
        
        }
        
        let file = root.appendingPathComponent(relativePath).standardizedFileURL
        
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        
        var checked = root.resolvingSymlinksInPath().standardizedFileURL
        
        for component in components {
        
            let next = checked.appendingPathComponent( String(component) )
            
            if let target = try? FileManager.default.destinationOfSymbolicLink( atPath: next.path) {
                
                checked = (target.hasPrefix("/") ? URL( fileURLWithPath: target) : next.deletingLastPathComponent().appendingPathComponent(target)).resolvingSymlinksInPath()
                
            } else {
                checked = next.resolvingSymlinksInPath()
            }
            
            guard checked.standardizedFileURL.path.hasPrefix(base) else {
            
                throw SyncStoreError.unsafePath
                
            }
            
        }
        
        return file
        
    }


    func relativePath(_ url: URL) throws -> String {
        let base = root.standardizedFileURL.path + "/"

        guard url.standardizedFileURL.path.hasPrefix(base) else {
            throw SyncStoreError.unsafePath
        }

        let path = String(url.standardizedFileURL.path.dropFirst(base.count))

        _ = try fileURL(path)

        return path
    }

    func currentLocation(_ syncPDFLocation: SyncPDFLocation, preferredURL: URL? = nil, cache: inout SyncIndexStore.Cache) throws -> SyncPDFLocation? {
        let expected = try fileURL(syncPDFLocation.relativePath)

        var source = expected

        if let preferredURL, (try? relativePath(preferredURL)) != nil, Self.isLocallyAvailable(preferredURL) {
            source = preferredURL
        } else if !Self.isLocallyAvailable(expected) {
            return nil
        }

        var current = syncPDFLocation

        current.relativePath = try relativePath(source)
        current.contentHash = try cache.contentHash(source)

        return current
    }

    func versionedURL(_ id: UUID, _ source: URL, _ hash: String) throws -> URL {
        try Self.withVersionLock {
            let path = Self.relativePath(id, hash, source.lastPathComponent)

            var destination = try fileURL(path)

            var suffix = 2

            while try Self.isPresent(destination) {
                if try Self.contentHash(destination) == hash {
                    return destination
                }

                destination = try fileURL(Self.relativePath(id, hash, URL.pdfFileName(source.lastPathComponent, nil, " \(suffix)")))
                suffix += 1
            }

            try Self.copy(source, to: destination, expectedHash: hash)

            return destination
        }
    }


    func deletionURLs(_ relativePath: String) throws -> [URL] {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)

        guard components.count == 2, components[0] == "PDFs",
              let id = UUID(uuidString: String(components[1])), relativePath == Self.versionDirectory(id) else {
            return [try fileURL(relativePath)]
        }

        let directory = try containedURL(relativePath)
        let parent = directory.deletingLastPathComponent()

        guard try !Self.isPresent(parent) || parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            return []
        }

        var paths: Set<String> = []

        for version in try Self.versionDirectoryContents(directory) {
            let hash = version.lastPathComponent

            guard hash.count == 64, hash.allSatisfy({ "0123456789abcdef".contains($0) }) else {
                continue
            }

            for file in try Self.versionDirectoryContents(version) {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])

                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    continue
                }

                let name = file.lastPathComponent
                let pdfName = name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(".icloud".count)) : name

                if pdfName.lowercased().hasSuffix(".pdf") {
                    paths.insert("\(relativePath)/\(hash)/\(pdfName)")
                }
            }
        }

        return try paths.sorted().map { try fileURL($0) }
    }
    
    
    func pendingDeletion(_ url: URL, _ hash: String?, _ moveToTrash: Bool) throws -> PendingDeletion? {
        
        let path = try relativePath(url)

        guard try Self.isPresent(url) else {
            return nil
        }

        let identity = try fileIdentity(url, path)

        let contentHash = try hash ?? Self.contentHash(url)

        return PendingDeletion(moveToTrash: moveToTrash, path: path, identity: identity, contentHash: contentHash)
    }

    @MainActor
    func delete(_ deletion: PendingDeletion, _ removeFile: ((URL) throws -> Void)?) throws {
        
        let url = try containedURL(deletion.path)

        guard try Self.isPresent(url) else {
            return
        }

        guard let identity = deletion.identity, let hash = deletion.contentHash, url.pathExtension.lowercased() == "pdf" else {
            throw PreservedFile(path: deletion.path)
        }

        try Self.coordinatedWrite(url) {
            file in

            guard
                file.standardizedFileURL == url.standardizedFileURL,
                try fileIdentity(file, deletion.path) == identity,
                try Self.hashContents(file) == hash,
                try fileIdentity(file, deletion.path) == identity else {
                
                throw PreservedFile(path: deletion.path)
                
            }

            if let removeFile {
                
                try removeFile(file)
                
            } else if deletion.moveToTrash {
                
                try FileIO.moveToTrash(file)
                
            } else {
                
                try FileIO.delete(file)
            }
        }
    }

 

    func write(_ data: Data, _ fileName: String, _ id: UUID) throws -> (url: URL, hash: String) {
        let accessing = root.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                root.stopAccessingSecurityScopedResource()
            }
        }

        let hash = SHA256.hash(data: data).map {
            String(format: "%02x", $0)
        }.joined()

        let destination = try fileURL(Self.relativePath(id, hash, fileName))

        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        try Self.coordinatedWrite(destination) {
            try data.write(to: $0, options: .atomic)
        }

        return (destination, hash)
    }

    func write(_ data: Data, _ fileName: String, _ id: UUID, register: (URL, String) throws -> Void) throws -> URL {
        
        let accessing = root.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                root.stopAccessingSecurityScopedResource()
            }
        }

        let (destination, hash) = try write(data, fileName, id)

        do {
            try register(destination, hash)
        } catch {
            try? Self.remove(destination)
            
            throw error
        }

        return destination
    }

    
    static func cloudDrive(_ selection: URL) throws -> URL {
        
        let selected = selection.resolvingSymlinksInPath().standardizedFileURL
        
        guard Array(selected.pathComponents.suffix(2)) == ["Mobile Documents", "com~apple~CloudDocs"] else {
            throw SyncStoreError.wrongDrive
        }

        return selection
    }

    static func cloudFolder(_ selection: URL) throws -> URL {
        
        let selected = selection.resolvingSymlinksInPath().standardizedFileURL
        
        let components = selected.pathComponents
        
        let driveSuffix = ["Mobile Documents", "com~apple~CloudDocs"]
        
        if Array(components.suffix(2)) == driveSuffix {
            
            let folder = selected.appendingPathComponent("websnapshot", isDirectory: true)
            
            guard folder.resolvingSymlinksInPath().deletingLastPathComponent() == selected else {
                throw SyncStoreError.wrongFolder
            }
            
            return folder
        }
        
        if selected.lastPathComponent == "websnapshot",
        
            Array(selected.deletingLastPathComponent().pathComponents.suffix(2)) == driveSuffix {
            
            return selected
        }
        
        throw SyncStoreError.wrongFolder
    }

    static func prepareCloudFolder(_ selection: URL) throws -> URL {
        
        let folder = try cloudFolder(selection)
        
        if selection.standardizedFileURL.lastPathComponent != "websnapshot" {
            
            let siblings = try coordinatedRead(selection) {
                try FileManager.default.contentsOfDirectory( at: $0, includingPropertiesForKeys: [.isDirectoryKey] )
            }
            
            if !siblings.contains(where: {
                
                $0.lastPathComponent == "websnapshot"
                
            }), let existing = siblings.first(where: {
                
                $0.lastPathComponent.caseInsensitiveCompare("websnapshot") == .orderedSame
                
            }) {
                
                var error: NSError?
                
                var moveError: Error?
                
                NSFileCoordinator().coordinate(writingItemAt: existing, options: .forMoving, error: &error) {
                    
                    source in
                    
                    do {
                        
                        try FileManager.default.moveItem(at: source, to: folder)
                        
                    }catch {
                        
                        moveError = error
                    
                    }
                
                }
                
                if let error {
                    
                    throw error
                
                }
                
                if let moveError {
                    
                    throw moveError
                
                }
            }
            
        }
        
        try FileManager.default.createDirectory( at: folder, withIntermediateDirectories: true)
        
        return folder
    }
    
    
    static func versionDirectory(_ id: UUID) -> String {
        "PDFs/\(id.uuidString)"
    }

    static func relativePath(_ id: UUID, _ hash: String, _ fileName: String) -> String {
        "\(versionDirectory(id))/\(hash)/\(URL(fileURLWithPath: fileName).lastPathComponent)"
    }
    
    static func withVersionLock<T>(_ operation: () throws -> T) rethrows -> T {
        versionLock.lock()

        defer {
            versionLock.unlock()
        }

        return try operation()
    }
    
    static func remove(_ url: URL) throws {
        try coordinatedWrite(url) {
            if FileManager.default.fileExists(atPath: $0.path) {
                try FileManager.default.removeItem(at: $0)
            } else if try isPresent($0) {
                throw SyncStoreError.unavailableFile
            }
        }
    }

    static func download(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        _ = try coordinatedRead(url) {
            try FileHandle(forReadingFrom: $0).close()
        }
    }

    static func copy(_ source: URL, to destination: URL, expectedHash: String) throws {
        
        if source.standardizedFileURL == destination.standardizedFileURL {
            return
        }
        
        if FileManager.default.fileExists( atPath: destination.path) {
            
            guard try contentHash(destination) == expectedHash else {
                throw SyncStoreError.invalidIndex
            }
            
            return
        }
        
        let accessing = source.startAccessingSecurityScopedResource()
        
        defer {
            
            if accessing {
                
                source.stopAccessingSecurityScopedResource()
            
            }
        
        }
        
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        
        try coordinatedRead(source) {
            
            sourceURL in
            
            try coordinatedWrite(destination) {
                
                target in
                
                let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial")
                
                defer {
                    try? FileManager.default.removeItem( at: temporary )
                }
                
                try FileManager.default.copyItem(at: sourceURL, to: temporary)
                
                guard try contentHash(temporary) == expectedHash else {
                    throw SyncStoreError.invalidIndex
                }
                
                try FileManager.default.moveItem(at: temporary, to: target)
            }
        }
    }

    static func contentHash(_ url: URL) throws -> String {
        
        let accessing = url.startAccessingSecurityScopedResource()
        
        defer {
            
            if accessing {
                
                url.stopAccessingSecurityScopedResource()
            
            }
        
        }
        
        return try coordinatedRead(url, hashContents)
    }

    static func isPresent(_ url: URL) throws -> Bool {
        
        
        do {
            
            _ = try url.resourceValues( forKeys: [.isDirectoryKey] );
            
            return true
        
        } catch where FileIO.isMissingFileError(error) {
            
            guard ["json", "pdf"].contains(url.pathExtension.lowercased()) else {
                return false
            }
            
            let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
            
            do {
                
                _ = try placeholder.resourceValues(forKeys: [.isDirectoryKey]);
                
                return true
            
            } catch where FileIO.isMissingFileError(error) {
                return false
            }
            
        }
        
    }

    static func coordinatedRead<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        
        var coordinationError: NSError?
        
        var result: Result<T, Error>?
        
        NSFileCoordinator().coordinate( readingItemAt: url, options: [], error: &coordinationError) {
            
            coordinatedURL in
            
            result = Result {
                try body(coordinatedURL)
            }
            
        }
        
        if let coordinationError {
            throw coordinationError
        }
        
        guard let result else {
            throw SyncStoreError.unavailableFile
        }
        
        return try result.get()
        
    }

    static func coordinatedWrite<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        
        var coordinationError: NSError?
        
        var result: Result<T, Error>?
        
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) {
            coordinatedURL in
            
            result = Result {
                try body(coordinatedURL)
            }
        }
        
        if let coordinationError {
            throw coordinationError
        }
        
        guard let result else {
            throw SyncStoreError.unavailableFile
        }
        
        return try result.get()
    }
    
    private func fileIdentity(_ url: URL, _ path: String) throws -> String {
        
        let expected = root.resolvingSymlinksInPath().appendingPathComponent(path).standardizedFileURL

        guard url.resolvingSymlinksInPath().standardizedFileURL == expected else {
            throw PreservedFile(path: path)
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)

        guard
            attributes[.type] as? FileAttributeType == .typeRegular,
            let device = attributes[.systemNumber] as? NSNumber,
            let inode = attributes[.systemFileNumber] as? NSNumber,
            let created = attributes[.creationDate] as? Date else {
            
            throw PreservedFile(path: path)
        }

        return "\(device):\(inode):\(created.timeIntervalSinceReferenceDate)"
    }
    
    private static func hashContents(_ url: URL) throws -> String {
        
        let handle = try FileHandle(forReadingFrom: url)

        defer {
            try? handle.close()
        }

        var hash = SHA256()

        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hash.update(data: data)
        }

        return hash.finalize().map {
            String(format: "%02x", $0)
        }.joined()
    }
    
    private static func versionDirectoryContents(_ directory: URL) throws -> [URL] {
        do {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])

            guard values.isDirectory == true, values.isSymbolicLink != true else {
                return []
            }

            return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            guard FileIO.isMissingFileError(error) else {
                throw error
            }

            return []
        }
    }

    private static func isLocallyAvailable(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey]),
              values.isRegularFile == true, values.ubiquitousItemDownloadingStatus != .notDownloaded else {
            return false
        }

        return FileManager.default.fileExists(atPath: url.path)
    }

    
}
