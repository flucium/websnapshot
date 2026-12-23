import Foundation
import Darwin

@MainActor
enum PDFFileStore {
    
   

    static func save(_ data: Data, _ fileName: String, in directory: URL, register: (URL) throws -> Void = { _ in }) throws -> URL {
        let accessing = directory.startAccessingSecurityScopedResource()
        
        defer {
            if accessing {
                directory.stopAccessingSecurityScopedResource()
            }
        }
        
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).partial")
        
        try data.write(to: staging, options: .atomic)
        
        var published = false
        
        defer {
            if !published {
                restore(nil, at: staging)
            }
        }
        
        var destination = directory.appendingPathComponent(fileName)
        
        var suffix = 2
        
        while true {
            
            if !FileIO.exists(destination), try publish(staging, to: destination) {
            
                published = true
                
                do {
                    try register(destination)
                } catch {
                    restore(nil, at: destination)
                    throw error
                }
                
                return destination
            }
            
            guard destination.pathExtension.lowercased() == "pdf" else {
                throw CocoaError(.fileWriteFileExists)
            }

            destination = directory.appendingPathComponent(URL.pdfFileName(fileName, nil, " \(suffix)"))
            
            suffix += 1
            
        }
    }

    static func write(_ data: Data, to destination: URL, allowsReplacingExisting: Bool = true, register: (URL) throws -> Void = { _ in } ) throws {
        
        let accessing = destination.startAccessingSecurityScopedResource()
        
        defer {
            if accessing {
                destination.stopAccessingSecurityScopedResource()
            }
        }
        
        let exists = FileIO.exists(destination)

        guard allowsReplacingExisting || !exists else {
            throw AppError.error("Choose a different name to save this PDF as a new version.")
        }

        let previousData = try exists ? Data(contentsOf: destination) : nil

        try data.write(to: destination, options: allowsReplacingExisting ? .atomic : .withoutOverwriting)
        
        do {
            try register(destination)
        } catch {
            restore(previousData, at: destination)
        
            throw error
        }
    }

    static func copy(_ source: URL, to directory: URL,register: (URL) throws -> Void) throws -> URL {
        let accessing = directory.startAccessingSecurityScopedResource()
        
        defer {
            if accessing {
                directory.stopAccessingSecurityScopedResource()
            }
        }
        
        let destination = try copy(source, to: directory)
        
        do {
            try register(destination)
        
            return destination
        } catch {
            restore(nil, at: destination)
            throw error
        }
    }

    static func export(_ source: URL, to destination: URL) throws {
        guard source.resolvingSymlinksInPath().standardizedFileURL != destination.resolvingSymlinksInPath().standardizedFileURL else {
        
            throw AppError.error("Choose a different location for the exported PDF.")
        }
        
        let accessingSource = source.startAccessingSecurityScopedResource()
        
        let accessingDestination = destination.startAccessingSecurityScopedResource()
        
        defer {
            if accessingSource {
                source.stopAccessingSecurityScopedResource()
            }
            
            if accessingDestination {
                destination.stopAccessingSecurityScopedResource()
            }
        }
        
        try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
    }
    
    
    static func restore(_ data: Data?, at destination: URL) {
        do {
            if let data {
                try data.write(to: destination, options: .atomic)
            } else {
                try FileManager.default.removeItem(at: destination)
            }
        } catch {
            AppLogger.record(AppError(error), "Restore PDF after failed registration", destination)
        }
    }
    
    nonisolated static func availableURL(_ directory: URL, _ fileName: String) -> URL {
        
        var candidate = directory.appendingPathComponent(fileName)
        
        var suffix = 2
        
        while FileIO.exists(candidate) {
            candidate = directory.appendingPathComponent(URL.pdfFileName(fileName, nil, " \(suffix)"))
            suffix += 1
        }
        
        return candidate
    }
    
    nonisolated static func copy(_ source: URL, to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let destination = availableURL(directory, source.lastPathComponent)

        try FileManager.default.copyItem(at: source, to: destination)

        return destination
    }


    nonisolated static func publish(_ staging: URL, to destination: URL) throws -> Bool {
        try staging.withUnsafeFileSystemRepresentation {
            source in
            
            try destination.withUnsafeFileSystemRepresentation {
                target in
                
                guard let source, let target else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                
                if renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 {
                    return true
                }
                
                let code = errno
                
                if code == EEXIST {
                    return false
                }
                
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
            }
        }
    }
    
}
