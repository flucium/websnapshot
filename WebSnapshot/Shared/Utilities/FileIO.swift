import Foundation
import Darwin

final class FileIO{
    nonisolated enum Availability: Equatable {
        case available
        case missing
        case unavailable
    }

    static func availability(_ url: URL) -> Availability {
        let isAccessing = url.startAccessingSecurityScopedResource()
        
        defer {
            if isAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if isInTrash(url) {
            return .missing
        }

        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            
            return .available
        } catch {
            guard isMissingFileError(error) else {
                return .unavailable
            }

            guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path), names.contains(url.lastPathComponent) == false, names.contains(placeholderURL(url).lastPathComponent) == false else {
                
                return .unavailable
                
            }
            
            return .missing
        }
    }

    static func isInTrash(_ url: URL) -> Bool {

        let components = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents

        if let index = components.lastIndex(of: "Mobile Documents"), components.dropFirst(index + 1).first == ".Trash" {
            return true
        }
        
        var relationship = FileManager.URLRelationship.other
        
        do {
            try FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: [], toItemAt: url)
            
            return relationship == .contains || relationship == .same
        } catch {
            return false
        }
    }

    
    static func delete(_ url: URL) throws{
        
        let isAccessing = url.startAccessingSecurityScopedResource()
        
        defer {
            if isAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        
        do{
            try FileManager.default.removeItem(at: url)
        } catch {
            throw AppError(error)
        }
    }
    
    static func moveToTrash(_ url:URL) throws{
        _ = try trashItem(url)
    }

    static func trashItem(_ url: URL) throws -> URL? {
        
        let isAccessing = url.startAccessingSecurityScopedResource()
        
        defer{
            if isAccessing{
                url.stopAccessingSecurityScopedResource()
            }
        }
        
        do{
            var trashedURL: NSURL?
            
            try FileManager.default.trashItem(at: url, resultingItemURL: &trashedURL)

            return trashedURL as URL?
        } catch{
            throw AppError(error)
        }
    }

    static func restoreFromTrash(_ url: URL, to destination: URL) throws {

        let accessingSource = url.startAccessingSecurityScopedResource()

        let accessingDestination = destination.startAccessingSecurityScopedResource()

        defer {
            if accessingDestination {
                destination.stopAccessingSecurityScopedResource()
            }

            if accessingSource {
                url.stopAccessingSecurityScopedResource()
            }
        }

        try FileManager.default.moveItem(at: url, to: destination)
    }
    
    nonisolated static func isMissingFileError(_ error: Error) -> Bool {
        let error = error as NSError
        
        return (error.domain == NSCocoaErrorDomain && (error.code == CocoaError.fileReadNoSuchFile.rawValue || error.code == CocoaError.fileNoSuchFile.rawValue)) || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
    }
    
    nonisolated static func exists(_ url:URL) -> Bool{
        
        let isAccessing = url.startAccessingSecurityScopedResource()
        
        defer {
            if isAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        
        return FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: placeholderURL(url).path)
    }

    
    private nonisolated static func placeholderURL(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }
}
