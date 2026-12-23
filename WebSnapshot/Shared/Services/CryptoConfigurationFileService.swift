import Foundation
import WebSnapshotCrypto

nonisolated enum CryptoConfigurationFileError: LocalizedError {
    case invalidLocation
    
    case missing
    
    case conflict
    
    case changed
    
    case invalidFile
    
    case notDownloaded
    
    case unsupported
    
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .invalidLocation:
            "Choose a local Fixed folder outside cloud storage."
        case .missing:
            "CryptoConfiguration.json is missing. Restore the original file from your backup."
        case .conflict:
            "Resolve the conflicting copies of CryptoConfiguration.json before continuing."
        case .changed:
            "The encryption settings have changed. Check the Fixed folder and unlock it again."
        case .invalidFile:
            "The encryption settings could not be read. Check Crypto/CryptoConfiguration.json."
        case .notDownloaded:
            "The original encryption settings are not available locally. Restore them before continuing."
        case .unsupported:
            "This version of WebSnapshot cannot read the encryption settings in this folder."
        case .verificationFailed:
            "The saved encryption settings could not be verified. Check the configuration before continuing."
        }
    }
}

nonisolated struct CryptoConfigurationFileService: Sendable {
    
    private static let directoryName = "Crypto"

    private static let maximumByteCount = 16 * 1024

    let root: URL

    var directoryURL: URL {
        root.appendingPathComponent(Self.directoryName, isDirectory: true)
    }

    var fileURL: URL {
        directoryURL.appendingPathComponent(CryptoConfiguration.fileName)
    }

    func inspect() throws -> CryptoConfigurationFileState {
        try withAccess {
            guard try directoryExists() else {
                return .absent
            }

            return try SyncFileStore.coordinatedRead(directoryURL) {
                directory in

                try validateDirectory(directory)

                guard let configuration = try readConfiguration() else {
                    return .absent
                }

                return .available(configuration)
            }
        }
    }

    func load() throws -> CryptoConfiguration {
        
        guard case let .available(configuration) = try inspect() else {
            throw CryptoConfigurationFileError.missing
        }

        return configuration
    }

    func create(_ configuration: CryptoConfiguration) throws {
        
        guard configuration.revision == 1 else {
            throw CryptoError.invalidConfigurationRevision
        }

        let data = try CryptoConfigurationService.encode(configuration)

        try withAccess {
            
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path)

            guard !names.contains(where: {
                let name = $0.lowercased()

                return name.hasSuffix(".wspdf") || name.hasSuffix(".wspdf.icloud")
            }) else {
                throw CryptoConfigurationFileError.missing
            }

            if try !directoryExists() {
                try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: false)
            }

            try SyncFileStore.coordinatedWrite(directoryURL) {
                directory in

                try validateDirectory(directory)

                guard try readConfiguration() == nil else {
                    throw CryptoConfigurationFileError.changed
                }

                let staging = directory.appendingPathComponent(".\(UUID().uuidString).partial")

                try data.write(to: staging, options: .withoutOverwriting)

                do {
                    guard try PDFFileStore.publish(staging, to: fileURL) else {
                        throw CryptoConfigurationFileError.changed
                    }
                } catch {
                    try? FileManager.default.trashItem(at: staging, resultingItemURL: nil)
                    throw error
                }

                try verify(configuration)
            }
        }
    }

    func update(_ configuration: CryptoConfiguration, expected: CryptoConfiguration) throws {
        guard configuration.cryptoLibraryID == expected.cryptoLibraryID, configuration.keyEncryption.keyID == expected.keyEncryption.keyID, expected.revision < UInt64.max, configuration.revision == expected.revision + 1 else {
            
            throw CryptoConfigurationFileError.changed
        }

        let data = try CryptoConfigurationService.encode(configuration)

        try withAccess {
            guard try directoryExists() else {
                throw CryptoConfigurationFileError.missing
            }

            try SyncFileStore.coordinatedWrite(directoryURL) {
                directory in

                try validateDirectory(directory)

                guard try readConfiguration() == expected else {
                    throw CryptoConfigurationFileError.changed
                }

                try data.write(to: fileURL, options: .atomic)

                try verify(configuration)
            }
        }
    }

    private func withAccess<Value>(_ operation: () throws -> Value) throws -> Value {
        let accessing = root.startAccessingSecurityScopedResource()

        defer {
            if accessing {
                root.stopAccessingSecurityScopedResource()
            }
        }

        let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .volumeIsLocalKey, .isUbiquitousItemKey])

        guard root.isFileURL, values.isDirectory == true, values.isSymbolicLink != true, values.volumeIsLocal == true, values.isUbiquitousItem != true, !LibraryService.isCloudStoragePath(root.resolvingSymlinksInPath()) else {
            
            throw CryptoConfigurationFileError.invalidLocation
        }

        return try operation()
    }

    private func directoryExists() throws -> Bool {
        do {
            try validateDirectory(directoryURL)
            
            return true
        } catch where FileIO.isMissingFileError(error) {
            
            if FileIO.exists(directoryURL) {
                throw CryptoConfigurationFileError.notDownloaded
            }

            return false
        }
    }

    private func validateDirectory(_ directory: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)

        guard directory.standardizedFileURL == directoryURL.standardizedFileURL, attributes[.type] as? FileAttributeType == .typeDirectory else {
            
            throw CryptoConfigurationFileError.invalidLocation
        }
    }

    private func readConfiguration() throws -> CryptoConfiguration? {
        let attributes: [FileAttributeKey: Any]

        do {
            attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        } catch where FileIO.isMissingFileError(error) {
        
            if FileIO.exists(fileURL) {
                throw CryptoConfigurationFileError.notDownloaded
            }

            return nil
        }

        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue > 0, size.intValue <= Self.maximumByteCount else {
            
            throw CryptoConfigurationFileError.invalidFile
        }

        guard NSFileVersion.unresolvedConflictVersionsOfItem(at: fileURL)?.isEmpty != false else {
            throw CryptoConfigurationFileError.conflict
        }

        let data = try Data(contentsOf: fileURL)

        do {
            
            return try CryptoConfigurationService.decode(data)
        } catch CryptoError.unsupportedConfigurationVersion {
            
            throw CryptoConfigurationFileError.unsupported
        } catch {
        
            throw CryptoConfigurationFileError.invalidFile
        }
    }

    private func verify(_ configuration: CryptoConfiguration) throws {
        
        guard try readConfiguration() == configuration else {
            throw CryptoConfigurationFileError.verificationFailed
        }
        
    }
}
