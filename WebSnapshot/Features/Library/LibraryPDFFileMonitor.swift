import Foundation
import Darwin
import Combine
import SwiftData

@MainActor
final class LibraryPDFFileMonitor: ObservableObject {
    
    struct Change {
        let fileID: PersistentIdentifier
        
        let url: URL
        
        let wasDeleted: Bool
        
        var wasModified = false
    }

    private var pdfFileMonitors: [PersistentIdentifier: PDFFileMonitor] = [:]
  
    func sync(_ pdfFiles: [PDFFile],_ onMissing: @escaping (Change) -> Void) {
        
        let fileIDs = Set(pdfFiles.map(\.persistentModelID))

        for key in Array(pdfFileMonitors.keys) where fileIDs.contains(key) == false {
            pdfFileMonitors[key]?.stop()
            
            pdfFileMonitors[key] = nil
        }

        for pdfFile in pdfFiles {
            let key = pdfFile.persistentModelID

            guard pdfFile.availability == .available, let url = try? pdfFile.resolveURL() else {
                continue
            }

            if let pdfFileMonitor = pdfFileMonitors[key], pdfFileMonitor.url == url {
                
                _ = pdfFileMonitor.start()
                
                continue
            }

            pdfFileMonitors[key]?.stop()
            
            let pdfFileMonitor = PDFFileMonitor(url) {
                
                missingURL, wasDeleted, wasModified in
                
                Task {
                    @MainActor in
                    onMissing(Change(fileID: key, url: missingURL, wasDeleted: wasDeleted, wasModified: wasModified))
                }
                
            }

            pdfFileMonitors[key] = pdfFileMonitor
            
            if pdfFileMonitor.start() == false && FileManager.default.fileExists(atPath: url.path) {
                AppLogger.recordDiagnostic("The file monitor could not be started.","Monitor PDF",url)
            }
            
        }
    }

    func stop() {
        for pdfFileMonitor in pdfFileMonitors.values {
            pdfFileMonitor.stop()
        }

        pdfFileMonitors.removeAll()
    }
    
    func isMonitoring(_ id: PersistentIdentifier) -> Bool {
        pdfFileMonitors[id]?.isMonitoring == true
    }

}

private final class PDFFileMonitor {
    
    private var source: DispatchSourceFileSystemObject?

    private var fileDescriptor: CInt = -1

    private var isAccessingSecurityScopedResource = false

    private let onMissing: (URL, Bool, Bool) -> Void
    
    let url: URL

    var isMonitoring: Bool {
        source != nil
    }
    
    init(_ url: URL, _ onMissing: @escaping (URL, Bool, Bool) -> Void) {
        self.url = url
        
        self.onMissing = onMissing
    }

    deinit {
        stop()
    }

    func start() -> Bool {
        
        guard source == nil else {
            return true
        }

        isAccessingSecurityScopedResource = url.startAccessingSecurityScopedResource()

        guard FileManager.default.fileExists(atPath: url.path) else {
            
            stopAccessingSecurityScopedResource()
            
            onMissing(url, false, false)
            
            return false
        }

        fileDescriptor = open(url.path, O_EVTONLY)

        guard fileDescriptor >= 0 else {
            
            stopAccessingSecurityScopedResource()

            if FileManager.default.fileExists(atPath: url.path) == false {
                onMissing(url, false, false)
            }

            return false
        }

        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fileDescriptor, eventMask: [.delete, .rename, .revoke, .write, .extend], queue: .main )

        source.setEventHandler {
            [weak self, weak source] in
            
            let wasDeleted = source?.data.contains(.delete) == true
            
            Task {
                @MainActor in
                
                self?.handleFileEvent(wasDeleted)
            }
        }
        
        let descriptor = fileDescriptor
        
        source.setCancelHandler {
            close(descriptor)
        }

        self.source = source
        
        source.resume()

        return true
    }

    func stop() {
        source?.cancel()
        source = nil

        fileDescriptor = -1

        stopAccessingSecurityScopedResource()
    }

    private func handleFileEvent(_ wasDeleted: Bool) {
        
        guard FileManager.default.fileExists( atPath: url.path) == false else {
            stop()
            
            _ = start()
            
            onMissing(url, false, true)
            
            return
        }

        onMissing(url, wasDeleted, false)
        
        stop()
    }

    private func stopAccessingSecurityScopedResource() {
        
        guard isAccessingSecurityScopedResource else {
            return
        }

        url.stopAccessingSecurityScopedResource()
        
        isAccessingSecurityScopedResource = false
    }
}
