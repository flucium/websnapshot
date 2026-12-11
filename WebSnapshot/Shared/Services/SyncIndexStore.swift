import Foundation
import OSLog

nonisolated enum SyncStoreError: Error, LocalizedError {
    
    var errorDescription: String? {
        switch self {
        
        case .unsupportedSchema: "This library was created by a newer version of WebSnapshot. Update the app before syncing."
        
        case .invalidIndex: "The sync index could not be read. The existing library has been preserved."
        
        case .unsafePath: "The sync index contains a file path outside the library folder."
        
        case .unavailableFile: "A PDF is not available locally. Download it from iCloud Drive and try again."
        
        case .wrongFolder: "Choose iCloud Drive itself or its websnapshot folder."
        
        case .wrongDrive: "Choose iCloud Drive itself. WebSnapshot creates its websnapshot folder automatically."
        
        }
    }
    
    case unsupportedSchema, invalidIndex, unsafePath, unavailableFile, wrongFolder, wrongDrive

    
}

nonisolated struct SyncIndexStore: Sendable {
    
    private static let signposter = OSSignposter(subsystem: Bundle.main.bundleIdentifier ?? "WebSnapshot", category: "Sync")
    
    var root: URL

    struct Cache: Sendable {
        fileprivate var root: URL?

        fileprivate var metadata: [URL: SyncIndex] = [:]

        fileprivate var fingerprints: [URL: String] = [:]

        fileprivate var synxIndex = SyncIndex()

        fileprivate var contents: [URL: (fingerprint: String, hash: String)] = [:]

        mutating func contentHash(_ url: URL) throws -> String {
            
            let fingerprint = try Self.fingerprint(url)

            if let cached = contents[url], cached.fingerprint == fingerprint {
                return cached.hash
            }

            let hash = try SyncFileStore.contentHash(url)

            if try Self.fingerprint(url) == fingerprint {
                contents[url] = (fingerprint, hash)
            }

            return hash
        }

        fileprivate static func fingerprint(_ url: URL) throws -> String {
            
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)

            guard let date = attributes[.modificationDate] as? Date, let size = attributes[.size] as? NSNumber, let inode = attributes[.systemFileNumber] as? NSNumber else {
                
                throw SyncStoreError.unavailableFile
            }

            return "\(date.timeIntervalSince1970):\(size):\(inode)"
        }
    }

    func load() throws -> SyncIndex {
        var cache = Cache()

        return try load(&cache)
    }

    func load(_ cache: inout Cache) throws -> SyncIndex {
        
        let interval = Self.signposter.beginInterval("Load sync index")
        
        var changeFileCount = 0
        
        defer {
            Self.signposter.endInterval("Load sync index", interval, "Change files: \(changeFileCount)")
        }
        
        if cache.root != root.standardizedFileURL {
            cache = Cache(root: root.standardizedFileURL)
        }

        var sources: [URL] = []

        let files = SyncFileStore(root: root)

        let indexURL = try files.containedURL("index.json")
        
        if try SyncFileStore.isPresent(indexURL) {
            sources.append(indexURL)

            sources.append(contentsOf: (NSFileVersion.unresolvedConflictVersionsOfItem(at: indexURL) ?? []).map(\.url))
        }
        
        let changes = try files.containedURL("changes")
        
        
        if try SyncFileStore.isPresent(changes) {
            
            let urls = try SyncFileStore.coordinatedRead(changes) {
            
                directory in
                
                try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            
            }
            
            
            let changeURLs = try urls.compactMap(Self.metadataURL).map {
                try files.containedURL("changes/\($0.lastPathComponent)")
            }
            
            changeFileCount = changeURLs.count
            
            sources.append(contentsOf: changeURLs)
        }

        let sourceURLs = Set(sources)

        var changed = Set(cache.metadata.keys) != sourceURLs

        var metadata = cache.metadata.filter {
            sourceURLs.contains($0.key)
        }

        var fingerprints = cache.fingerprints.filter {
            sourceURLs.contains($0.key)
        }

        for url in sourceURLs.sorted(by: {
            $0.path < $1.path
        }) {
            
            let fingerprint = try? Cache.fingerprint(url)

            if let fingerprint, fingerprints[url] == fingerprint, metadata[url] != nil {
                continue
            }

            metadata[url] = try SyncIndex.decode(read(url))

            let currentFingerprint = try? Cache.fingerprint(url)

            fingerprints[url] = currentFingerprint == fingerprint ? currentFingerprint : nil

            changed = true
        }

        let synxIndex = changed ? SyncIndex(files: metadata.values.flatMap(\.files)).merging(SyncIndex()) : cache.synxIndex
        
        for record in synxIndex.files {
        
            if let path = record.location?.relativePath {
                _ = try SyncFileStore(root: root).fileURL(path)
            }
        
        }

        cache.metadata = metadata

        cache.fingerprints = fingerprints

        cache.synxIndex = synxIndex
        
        return synxIndex
    }

    func publish(_ syncIndex: SyncIndex) throws {
        
        guard !syncIndex.files.isEmpty else {
            return
        }
        
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        
        let files = SyncFileStore(root: root)

        let directory = try files.containedURL("changes")
        
        try FileManager.default.createDirectory( at: directory, withIntermediateDirectories: true)
        
        
        let stamps = syncIndex.files.flatMap(\.stamps)
        
        
        guard let stamp = stamps.max() else {
            throw SyncStoreError.invalidIndex
        }
        
        
        let url = try files.containedURL("changes/\(stamp.deviceID.uuidString)-\(stamp.operationID.uuidString).json")
        
        
        let data = try syncIndex.encoded()
        
        try SyncFileStore.coordinatedWrite(url) {
            
            destination in
            
            if FileManager.default.fileExists( atPath: destination.path) {
                
                guard try Data( contentsOf: destination) == data else {
                    
                    throw SyncStoreError.invalidIndex
                
                }
                
                
            } else {
                
                try data.write(to: destination, options: .atomic)
                
            }
            
        }
        
    }

    func writeSnapshot(_ synxIndex: SyncIndex) throws {
        
        let url = try SyncFileStore(root: root).containedURL("index.json")
        
        let data = try synxIndex.encoded()
        
        if try SyncFileStore.isPresent(url), try read(url) == data {
            return
        }
        
        try SyncFileStore.coordinatedWrite(url) {
            try data.write( to: $0, options: .atomic)
        }
    }

    func writeSnapshot(_ syncIndex: SyncIndex, _ cache: inout Cache) throws {
        let url = try SyncFileStore(root: root).containedURL("index.json")

        if cache.root != root.standardizedFileURL {
            cache = Cache(root: root.standardizedFileURL)
        }

        if cache.root == root.standardizedFileURL, cache.metadata[url] == syncIndex, let fingerprint = try? Cache.fingerprint(url), cache.fingerprints[url] == fingerprint {
            return
        }

        try writeSnapshot(syncIndex)

        cache.metadata[url] = syncIndex

        cache.fingerprints[url] = nil

        cache.synxIndex = SyncIndex(files: cache.metadata.values.flatMap(\.files)).merging(SyncIndex())
    }

    private static func metadataURL(_ url: URL) -> URL? {
        
        if url.pathExtension == "json" {
            return url
        }
        
        let name = url.lastPathComponent
        
        guard name.hasPrefix("."), name.hasSuffix(".json.icloud") else {
            return nil
        }
        
        return url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count)))
    }

    private func read(_ url: URL) throws -> Data {
        
        try SyncFileStore.coordinatedRead(url) {
            try Data( contentsOf: $0)
        }
    
    }
    
}
