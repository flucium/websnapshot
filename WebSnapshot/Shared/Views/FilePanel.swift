import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
func directoryPanel(_ directoryURL: URL?, _ title: String = "Choose Storage Folder", _ prompt: String = "Choose")
    -> URL?{

    let panel = NSOpenPanel()

    panel.canChooseDirectories = true

    panel.canChooseFiles = false

    panel.allowsMultipleSelection = false

    panel.canCreateDirectories = true

    panel.title = title

    panel.prompt = prompt

    panel.directoryURL = directoryURL

    guard panel.runModal() == .OK else {
        return nil
    }

    return panel.url
}

@MainActor
func importPDFsPanel() -> [URL]? {
    
    let panel = NSOpenPanel()
    
    if let encryptedPDF = UTType(filenameExtension: "wspdf") {
        panel.allowedContentTypes = [.pdf, encryptedPDF]
    } else {
        panel.allowedContentTypes = [.pdf]
    }
    
    // File
    panel.canChooseFiles = true
    
    // Directory
    panel.canChooseDirectories = true
    
    // Multiple
    panel.allowsMultipleSelection = true
    
    panel.title = "Import PDFs"
    
    panel.prompt = "Import"
    
    panel.message = "Select PDFs or folders. PDFs in subfolders will also be imported. To recover encrypted PDFs, select the .wspdf files directly."

    return panel.runModal() == .OK ? panel.urls : nil
}

@MainActor
func exportPDFPanel(_ fileName: String) -> URL? {
    let panel = NSSavePanel()

    panel.allowedContentTypes = [.pdf]
    panel.canCreateDirectories = true
    panel.title = "Export PDF"
    panel.prompt = "Export"
    panel.nameFieldStringValue = fileName

    if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
        panel.directoryURL = documents
    }

    return panel.runModal() == .OK ? panel.url : nil
}

@MainActor
func savePanel(_ fileName: String) -> URL? {
    let panel = NSSavePanel()
    
    panel.allowedContentTypes = [.pdf]
    
    panel.canCreateDirectories = true
    
    panel.title = "Save"
    
    panel.nameFieldStringValue = fileName
    
    panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    
    while !Task.isCancelled, panel.runModal() == .OK, let destination = panel.url {
        
        guard FileIO.exists(destination) else {
            return destination
        }

        let directory = destination.deletingLastPathComponent()

        panel.directoryURL = directory
        
        panel.nameFieldStringValue = PDFFileStore.availableURL(directory, destination.lastPathComponent).lastPathComponent
        
        panel.message = "A file already uses that name. Choose a name for the new version."
    }

    return nil
}
