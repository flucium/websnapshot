import Foundation
import SwiftData

@Model
final class PDFFile {
        
    var libraryID: UUID? = nil

    var encryptedContentID: UUID? = nil

    var url: URL

    var sourceURL: URL? = nil
    
    var bookmarkData: Data?
    
    var addedAt: Date? = nil
    
    var syncBaselineTags: Data? = nil

    var displayFileName: String? = nil
    
    var searchableText: String? = nil
    
    var contentFingerprint: String? = nil
    
    var syncRelativePath: String? = nil

    var syncContentHash: String? = nil
    
    var syncBaselineContentHash: String? = nil
    
    var isFavorite: Bool? = nil
    
    var tags: [PDFTag] = []

    
    
    init(_ url: URL,_ bookmarkData:Data? = nil, _ addedAt: Date? = nil, _ sourceURL: URL? = nil) {
    
        self.url = url

        self.sourceURL = sourceURL
        
        self.bookmarkData = bookmarkData
        
        self.addedAt = addedAt
    }
}

extension PDFFile {

    var isEncrypted: Bool {
        encryptedContentID != nil || url.pathExtension.lowercased() == "wspdf"
    }
    
    var availability: FileIO.Availability {
        
        if syncRelativePath != nil {
        
            let file = resolvedURL
            
            let accessing = file.startAccessingSecurityScopedResource()
            
            defer {
            
                if accessing {
                    file.stopAccessingSecurityScopedResource()
                }
                
            }
            
            let values = try? file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            
            if values?.ubiquitousItemDownloadingStatus == .notDownloaded {
            
                return .unavailable
                
            }
            
            return FileIO.availability(file) == .available ? .available : .unavailable
        }
        
        do {
            return FileIO.availability( try resolveURL() )
        } catch {
            
            if let bookmarkData, URL.bookmarkTargetIsMissing(bookmarkData, error) {
                return FileIO.availability(url)
            }
            
            return .unavailable
        }
    }

    var resolvedURL: URL {
        
        do {
        
            return try resolveURL()
            
        } catch {
            
            AppLogger.record(AppError(error), "Resolve security-scoped bookmark", url)
            
            return url
        }
    }
    
    func resolveURL() throws -> URL {
        
        guard let bookmarkData else {
            
            return url
            
        }
        
        return try resolveBookmarkedURL(bookmarkData)
    }

}


func resolveBookmarkedURL(_ data: Data) throws -> URL {
    var isStale = false
    
    let resolvedURL = try URL.resolveSecurityScopedBookmarkData(data,&isStale)
    
    if isStale {
        AppLogger.recordDiagnostic("The security-scoped bookmark is stale.","Resolve security-scoped bookmark",resolvedURL)
    }

    return resolvedURL
}
