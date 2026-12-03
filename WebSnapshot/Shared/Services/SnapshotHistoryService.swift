import Foundation
import SwiftData

@MainActor
enum SnapshotHistoryService {
    enum GroupID: Hashable {
        case source(URL)
        
        case file(PersistentIdentifier)

        init(_ pdfFile: PDFFile) {
            self = pdfFile.sourceURL.map(Self.source) ?? .file(pdfFile.persistentModelID)
        }
    }

    struct Version {
        let pdfFile: PDFFile
        
        let number: Int
        
        let isLatest: Bool

        var label: String {
            String(localized: "Version \(number)")
        }
    }

    static func groups(_ pdfFiles: [PDFFile]) -> [[PDFFile]] {
        var includedGroups: Set<GroupID> = []
        
        let filesByGroup = Dictionary(grouping: pdfFiles, by: GroupID.init)
        
        return pdfFiles.compactMap {
            pdfFile in
            
            let id = GroupID(pdfFile)

            guard includedGroups.insert(id).inserted else {
                return nil
            }

            return filesByGroup[id]?.sorted(by: newestFirst)
        }
    }

    static func displayFileName(_ versions: [PDFFile], _ fileURL: (PDFFile) -> URL) -> String? {
        
        guard let latestVersion = versions.first else {
            return nil
        }

        if let displayFileName = latestVersion.displayFileName {
            return displayFileName
        }

        let latestURL = fileURL(latestVersion)
        
        let fileName = latestURL.lastPathComponent
        
        let baseName = latestURL.deletingPathExtension().lastPathComponent

        guard latestVersion.sourceURL != nil, let separator = baseName.lastIndex(of: " "), let number = Int(baseName[baseName.index(after: separator)...]), number >= 2 else {
            
            return fileName
        }

        let directory = latestURL.standardizedFileURL.deletingLastPathComponent()

        for version in versions.dropFirst() {
            let previousURL = fileURL(version).standardizedFileURL
            
            let previousFileName = previousURL.lastPathComponent

            if previousURL.deletingLastPathComponent() == directory, URL.pdfFileName(previousFileName, nil, " \(number)") == fileName {
                
                return previousFileName
            }
        }

        return fileName
    }

    static func versions(_ pdfFile: PDFFile, _ pdfFiles: [PDFFile]) -> [Version] {
        
        guard let sourceURL = pdfFile.sourceURL else {
            return [Version(pdfFile: pdfFile, number: 1, isLatest: true)]
        }

        let otherPDFs = pdfFiles.filter {
            $0.sourceURL == sourceURL && $0.persistentModelID != pdfFile.persistentModelID
        }

        let matchingPDFs = ([pdfFile] + otherPDFs).sorted(by: newestFirst)

        return matchingPDFs.enumerated().map {
            index, pdfFile in
            
            Version(pdfFile: pdfFile, number: matchingPDFs.count - index, isLatest: index == 0)
        }
    }

    private static func newestFirst(_ first: PDFFile, _ second: PDFFile) -> Bool {
        let firstDate = first.addedAt ?? .distantPast
        
        let secondDate = second.addedAt ?? .distantPast

        if firstDate == secondDate {
            return first.url.absoluteString < second.url.absoluteString
        }

        return firstDate > secondDate
    }
}
