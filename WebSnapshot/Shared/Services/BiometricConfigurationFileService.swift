import Foundation
import WebSnapshotCrypto

@MainActor
struct BiometricConfigurationFileService {
    
    let directory: URL
    
    static let local = BiometricConfigurationFileService( directory: FixedStorageOwnerFile.local.directory.appendingPathComponent("Biometrics", isDirectory: true) )

    func load(_ libraryID: UUID) throws -> BiometricConfiguration? {
        
        guard try directoryExists() else {
            return nil
        }

        let url = fileURL(libraryID)

        guard let size = try fileSize(url) else {
            return nil
        }

        let biometric = try read(url, size: size)

        guard biometric.cryptoLibraryID == libraryID else {
            throw CryptoError.biometricConfigurationMismatch
        }

        return biometric
    }

    func save(_ biometric: BiometricConfiguration, for configuration: CryptoConfiguration) throws {
        
        try BiometricConfigurationService.validate(biometric, for: configuration)

        let data = try BiometricConfigurationService.encode(biometric)

        if try !directoryExists() {
            
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            guard try directoryExists() else {
                throw CryptoError.invalidBiometricConfiguration
            }
            
        }

        let url = fileURL(configuration.cryptoLibraryID)

        let staging = directory.appendingPathComponent(".\(UUID().uuidString).partial")

        try data.write(to: staging, options: .withoutOverwriting)

        do {
            
            guard let size = try fileSize(staging), try read(staging, size: size) == biometric else {
                throw CryptoError.invalidBiometricConfiguration
            }

            var values = URLResourceValues()
            
            values.isExcludedFromBackup = true
            
            var stagedURL = staging
            
            try stagedURL.setResourceValues(values)

            var previous: URL?

            if try fileSize(url) != nil {
                previous = try FileIO.trashItem(url)
            }

            do {
                
                try FileManager.default.moveItem(at: staging, to: url)
                
            } catch {
                if let previous {
                    try FileIO.restoreFromTrash(previous, to: url)
                }

                throw error
            }
        } catch {
            try? FileIO.moveToTrash(staging)
            
            throw error
        }
    }

    func remove(_ libraryID: UUID) throws {
        
        guard try directoryExists() else {
            return
        }

        let url = fileURL(libraryID)

        if try fileSize(url) != nil {
            try FileIO.moveToTrash(url)
        }
    }

    func reset() throws {
        
        guard try directoryExists() else {
            return
        }

        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)

        for name in names where name.hasSuffix(".json") {
            
            guard let id = UUID(uuidString: String(name.dropLast(5))), fileURL(id).lastPathComponent == name else {
                continue
            }

            try remove(id)
        }
    }

    private func fileURL(_ libraryID: UUID) -> URL {
        directory.appendingPathComponent(libraryID.uuidString + ".json")
    }

    private func directoryExists() throws -> Bool {
     
        guard directory.isFileURL, !LibraryService.isCloudStoragePath(directory), !LibraryService.isCloudStoragePath(directory.resolvingSymlinksInPath()) else {
            
            throw CryptoError.invalidBiometricConfiguration
        }

        for url in [directory.deletingLastPathComponent(), directory] {
            do {
            
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .volumeIsLocalKey])

                guard values.isDirectory == true, values.isSymbolicLink != true, values.isUbiquitousItem != true, values.volumeIsLocal == true else {
                    
                    throw CryptoError.invalidBiometricConfiguration
                }
                
            } catch where FileIO.isMissingFileError(error) {
                return false
            }
        }

        return true
    }

    private func fileSize(_ url: URL) throws -> Int? {
        do {
            
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .fileSizeKey])

            guard values.isRegularFile == true, values.isSymbolicLink != true, values.isUbiquitousItem != true, let size = values.fileSize else {
                
                throw CryptoError.invalidBiometricConfiguration
            }

            return size
        } catch where FileIO.isMissingFileError(error) {
            return nil
        }
    }

    private func read(_ url: URL, size: Int) throws -> BiometricConfiguration {
        
        guard size > 0, size <= 16 * 1024 else {
            throw CryptoError.invalidBiometricConfiguration
        }

        return try BiometricConfigurationService.decode(Data(contentsOf: url))
    }
}
