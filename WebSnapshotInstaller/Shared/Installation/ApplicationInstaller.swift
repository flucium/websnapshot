import AppKit
import Darwin
import Foundation

final class ApplicationInstaller {

    struct InstalledApplication {
        let url: URL

        let bundleIdentifier: String

        let version: String
    }

    enum InstallLocation: String, CaseIterable, Identifiable {
        case systemApplications = "/Applications"

        case userApplications = "~/Applications"

        var id: String {
            rawValue
        }
    }

    struct Placement {
        let application: InstalledApplication

        let backupURL: URL?
    }

    // Application Name
    private static let applicationName = "WebSnapshot.app"

    // Application bundle identifier
    private static let bundleIdentifier = "flucium.WebSnapshot"
    
    // Home directory
    private let homeDirectory: () -> URL?

    private let fileAttributes: (String) throws -> [FileAttributeKey: Any]

    private let readInfoPlist: (URL) throws -> Data

    private let isApplicationRunning: @MainActor (URL) -> Bool

    init( homeDirectory: @escaping () -> URL? = {
        
        FileManager.default.homeDirectory(forUser: NSUserName())
    
    }, fileAttributes: @escaping (String) throws -> [FileAttributeKey: Any] = {
        
        try FileManager.default.attributesOfItem(atPath: $0)
    
    }, readInfoPlist: @escaping (URL) throws -> Data = {
    
        try Data(contentsOf: $0)
    
    }, isApplicationRunning: @escaping @MainActor (URL) -> Bool = {
        
        applicationURL in
        
        NSRunningApplication.runningApplications(withBundleIdentifier: ApplicationInstaller.bundleIdentifier).contains {
            $0.bundleURL?.resolvingSymlinksInPath().path == applicationURL.resolvingSymlinksInPath().path
        }
    }
    ) {
        self.homeDirectory = homeDirectory

        self.fileAttributes = fileAttributes

        self.readInfoPlist = readInfoPlist

        self.isApplicationRunning = isApplicationRunning
    }

    func installedApplication() throws -> InstalledApplication? {
        
        for location in InstallLocation.allCases {
            
            let directoryURL = try installationDirectory(for: location)

            let applicationURL = directoryURL.appendingPathComponent(Self.applicationName, isDirectory: true)

            if let application = try installedApplication(at: applicationURL) {
                return application
            }
        }

        return nil
    }

    func installationDirectory(for location: InstallLocation) throws -> URL {
        
        switch location {
            
        case .systemApplications:
            return URL(fileURLWithPath: location.rawValue, isDirectory: true)
            
        case .userApplications:
            guard let homeURL = homeDirectory() else {
                throw AppError(kind: .system, userMessage: "The user's home folder could not be found.")
            }
            
            return homeURL.appendingPathComponent("Applications", isDirectory: true)
        }
    }

    func installedApplication(at applicationURL: URL, requireExecutable: Bool = false) throws -> InstalledApplication? {
        do {
            
            let attributes = try fileAttributes(applicationURL.path)

            guard let fileType = attributes[.type] as? FileAttributeType, fileType == .typeDirectory || fileType == .typeSymbolicLink else {
            
                throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot installation is invalid.", diagnosticMessage: applicationURL.path)
                
            }
            
        } catch {
            let appError = AppError(error)

            if appError.kind == .notFound {
                return nil
            }

            throw appError
        }

        let contentsURL = applicationURL.appendingPathComponent("Contents", isDirectory: true)

        let infoURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)

        let propertyList: Any

        do {
            let data = try readInfoPlist(infoURL)

            propertyList = try PropertyListSerialization.propertyList(from: data, format: nil)
            
        } catch {
            let appError = AppError(error)

            if appError.kind == .permissionDenied || appError.kind == .io {
                throw appError
            }

            throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot application information could not be read.", diagnosticMessage: infoURL.path + ": " + error.localizedDescription, underlyingError: error)
        }

        guard let info = propertyList as? [String: Any], let bundleIdentifier = info["CFBundleIdentifier"] as? String, !bundleIdentifier.isEmpty, let version = (info["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty else {
            
            throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot application information is incomplete.", diagnosticMessage: infoURL.path)
        }
        
        // bundle identifier
        guard bundleIdentifier == Self.bundleIdentifier else {
            
            throw AppError(kind: .verificationFailed, userMessage: "The WebSnapshot application has an unexpected bundle identifier.", diagnosticMessage: "Expected \(Self.bundleIdentifier), found \(bundleIdentifier) at \(applicationURL.path).")
            
        }
        
        // Return Installed Application
        if requireExecutable {
            try verifyExecutable(in: contentsURL, name: info["CFBundleExecutable"] as? String)
        }

        return InstalledApplication(url: applicationURL, bundleIdentifier: bundleIdentifier, version: version)
    }

    private func verifyExecutable(in contentsURL: URL, name: String?) throws {

        let directory = contentsURL.appendingPathComponent("MacOS", isDirectory: true)

        let executable = directory.appendingPathComponent("WebSnapshot", isDirectory: false)

        guard name == executable.lastPathComponent else {
            throw AppError(kind: .invalidPackage, userMessage: "The executable name in Info.plist is missing or does not match WebSnapshot.")
        }

        let directoryAttributes = try executableAttributes(at: directory)

        guard directoryAttributes[.type] as? FileAttributeType == .typeDirectory else {
            throw AppError(kind: .invalidPackage, userMessage: "Contents/MacOS must be a directory, not a symbolic link.", diagnosticMessage: directory.path)
        }

        let attributes = try executableAttributes(at: executable)

        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot executable must be a regular file.", diagnosticMessage: executable.path)
        }

        guard let size = attributes[.size] as? NSNumber, size.int64Value > 0 else {
            throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot executable is empty or its size is unavailable.", diagnosticMessage: executable.path)
        }

        guard let permissions = attributes[.posixPermissions] as? NSNumber else {
            throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot executable's permissions could not be read.", diagnosticMessage: executable.path)
        }

        guard permissions.intValue & 0o100 != 0 else {
            throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot executable is missing owner execute permission (mode \(String(permissions.intValue, radix: 8))).", diagnosticMessage: executable.path)
        }
    }

    private func executableAttributes(at url: URL) throws -> [FileAttributeKey: Any] {

        do {
            return try fileAttributes(url.path)
        } catch {
            let failure = AppError(error)

            if failure.kind == .notFound {
                throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot package is missing \(url.lastPathComponent).", underlyingError: error)
            }

            throw AppError(kind: failure.kind, userMessage: "The installer could not read the file attributes for \(url.lastPathComponent).", underlyingError: error)
        }
    }

    func extractApplication(from archiveURL: URL) async throws -> URL {
        
        // Archive
        guard archiveURL.isFileURL, archiveURL.lastPathComponent.hasSuffix(".tar.gz") else {
            throw AppError(kind: .invalidPackage, userMessage: "Select a local WebSnapshot .tar.gz package.")
        }

        // FileManager
        let fileManager = FileManager.default
        
        // Directory name
        let directoryName = "WebSnapshotInstaller-Extraction-\(UUID().uuidString)"

        // Extraction url
        let extractionURL = fileManager.temporaryDirectory.appendingPathComponent(directoryName, isDirectory: true)

        do {
            
            try Task.checkCancellation()

            let attributes = try fileManager.attributesOfItem(atPath: archiveURL.path)

            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                
                throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot release package is invalid.", diagnosticMessage: archiveURL.path)
                
            }
            
            // Create directory
            try fileManager.createDirectory(at: extractionURL, withIntermediateDirectories: false)

            // Extract Archive
            try await extractArchive(at: archiveURL, into: extractionURL)

            let entries = try fileManager.contentsOfDirectory( at: extractionURL, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles )

            guard entries.count == 1, let packageURL = entries.first, isExtractedDirectory(packageURL) else {
                
                throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot release package layout is invalid.", diagnosticMessage: extractionURL.path)
                
            }

            if packageURL.lastPathComponent == Self.applicationName {
                return packageURL
            }

            let applicationURL = packageURL.appendingPathComponent(Self.applicationName, isDirectory: true)

            guard isExtractedDirectory(applicationURL) else {
                
                throw AppError(kind: .invalidPackage, userMessage: "The package does not contain a WebSnapshot application folder.", diagnosticMessage: applicationURL.path)
                
            }

            return applicationURL
        } catch {
            throw AppError(error)
        }
    }

    func requestAccess(to directoryURL: URL, canCreateDirectories: Bool) async throws -> URL {
        
        try Task.checkCancellation()

        let panel = NSOpenPanel()

        panel.canChooseFiles = false

        panel.canChooseDirectories = true

        panel.allowsMultipleSelection = false

        panel.canCreateDirectories = canCreateDirectories

        panel.resolvesAliases = false

        panel.directoryURL = FileManager.default.fileExists(atPath: directoryURL.path) ? directoryURL : directoryURL.deletingLastPathComponent()

        panel.prompt = "Allow Access"

        panel.message = "Select \(directoryURL.path) to allow WebSnapshot Installer to write there."

        let response = await panel.begin()

        if response == .cancel {
            throw AppError(kind: .cancellation, userMessage: "Folder selection was canceled.")
        }

        guard response == .OK else {
            throw AppError(kind: .system, userMessage: "The folder picker closed with an unexpected response (\(response.rawValue)).")
        }

        guard let selectedURL = panel.url else {
            throw AppError(kind: .system, userMessage: "The folder picker did not return the selected folder.")
        }

        try Task.checkCancellation()

        guard selectedURL.standardizedFileURL.path == directoryURL.standardizedFileURL.path else {
            throw AppError(kind: .permissionDenied, userMessage: "Select the Applications folder shown in the confirmation.", diagnosticMessage: directoryURL.path)
        }

        return selectedURL
    }

    func verifiedApplication(at applicationURL: URL, version: String) throws -> InstalledApplication {
        
        let contentsURL = applicationURL.appendingPathComponent("Contents", isDirectory: true)

        let infoURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)

        guard applicationURL.lastPathComponent == Self.applicationName, isExtractedDirectory(applicationURL), isExtractedDirectory(contentsURL),
              let attributes = try? fileAttributes(infoURL.path), attributes[.type] as? FileAttributeType == .typeRegular,
              let application = try installedApplication(at: applicationURL, requireExecutable: true) else {
            
            throw AppError(kind: .invalidPackage, userMessage: "The WebSnapshot release does not contain a valid application bundle.", diagnosticMessage: applicationURL.path)
        }

        let packageVersion = try InstallationService.normalizedInstalledVersion(application.version)
        
        guard packageVersion == version else {
            throw AppError(kind: .verificationFailed, userMessage: "The application version does not match the selected release.", diagnosticMessage: "Expected \(version), found \(application.version) at \(applicationURL.path).")
        }

        return application
    }

    func placeApplication(_ package: InstalledApplication, in directoryURL: URL, replacing previous: InstalledApplication?) async throws -> Placement {
        
        try Task.checkCancellation()

        let applicationURL = try checkPlacement(in: directoryURL, replacing: previous, withVersion: package.version)

        let stagingURL = directoryURL.appendingPathComponent(".WebSnapshotInstaller-\(UUID().uuidString).app", isDirectory: true)

        let stageResult = renamex_np(package.url.path, stagingURL.path, UInt32(RENAME_EXCL))

        if stageResult != 0 {
            
            let stageError = errno

            guard stageError == EXDEV else {
                throw placementError(stageError, at: stagingURL, message: "WebSnapshot could not be moved to the staging location.")
            }

            do {
                try await Self.copyApplication(from: package.url, to: stagingURL)
            } catch {
                let failure = AppError(error)

                throw AppError(kind: failure.kind, userMessage: "WebSnapshot could not be copied to the staging location. \(failure.userMessage)", underlyingError: error)
            }

            try Task.checkCancellation()

            try checkPlacement(in: directoryURL, replacing: previous, withVersion: package.version)
        }

        let flags = previous == nil ? UInt32(RENAME_EXCL) : UInt32(RENAME_SWAP)

        if renamex_np(stagingURL.path, applicationURL.path, flags) != 0 {
            throw placementError(errno, at: applicationURL, message: "WebSnapshot could not be moved to its final location.")
        }

        let application = InstalledApplication(url: applicationURL, bundleIdentifier: package.bundleIdentifier, version: package.version)

        return Placement(application: application, backupURL: previous == nil ? nil : stagingURL)
    }



    private func placementError(_ code: Int32, at url: URL, message: String) -> AppError {
        
        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(code))

        switch code {
            
        case EACCES, EPERM:
            return AppError(kind: .permissionDenied, userMessage: "\(message) Write access was denied.", diagnosticMessage: url.path, underlyingError: error)

        case EROFS:
            return AppError(kind: .permissionDenied, userMessage: "\(message) The file system is read-only.", diagnosticMessage: url.path, underlyingError: error)
            
        case EEXIST, ENOTEMPTY:
            return AppError(kind: .io, userMessage: "\(message) The location is already in use.", diagnosticMessage: url.path, underlyingError: error)
            
        default:
            return AppError(kind: .io, userMessage: message, diagnosticMessage: url.path, underlyingError: error)
        }
    }

    private func isExtractedDirectory(_ url: URL) -> Bool {
        
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }

        return values.isDirectory == true && values.isSymbolicLink == false
    }

    // Extract Archive
    private func extractArchive(at archiveURL: URL, into directoryURL: URL) async throws {
        
        try Task.checkCancellation()

        let process = Process()

        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")

        process.arguments = [
            "-xzf", archiveURL.path,
            
            "--no-same-owner", "--no-same-permissions",
            
            "-C", directoryURL.path
        ]

        process.standardOutput = FileHandle.nullDevice
        
        process.standardError = FileHandle.nullDevice

        let status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
            
            process.terminationHandler = {
                process in
                
                continuation.resume(returning: process.terminationStatus)
            }

            do {
                try process.run()
                
            } catch {
                process.terminationHandler = nil
                
                continuation.resume(throwing: error)
            }
        }

        try Task.checkCancellation()

        guard status == 0 else {
            
            throw AppError(kind: .io, userMessage: "The WebSnapshot release package could not be extracted.", diagnosticMessage: "tar exited with status \(status). Extraction folder: \(directoryURL.path)" )
            
        }
    }
    
    @discardableResult
    func checkPlacement(in directoryURL: URL, replacing previous: InstalledApplication?, withVersion version: String) throws -> URL {
        
        guard isExtractedDirectory(directoryURL) else {
            throw AppError(kind: .permissionDenied, userMessage: "Choose an Applications folder that can be written to.", diagnosticMessage: directoryURL.path)
        }

        let applicationURL = directoryURL.appendingPathComponent(Self.applicationName, isDirectory: true)

        guard let previous else {
            
            if try installedApplication(at: applicationURL) != nil {
                throw AppError(kind: .io, userMessage: "WebSnapshot is already installed at the selected location.", diagnosticMessage: applicationURL.path)
            }

            return applicationURL
        }

        guard applicationURL.standardizedFileURL.path == previous.url.standardizedFileURL.path,
              isExtractedDirectory(applicationURL),
              let current = try installedApplication(at: applicationURL),
              current.bundleIdentifier == previous.bundleIdentifier,
              current.version == previous.version else {
            
            throw AppError(kind: .verificationFailed, userMessage: "The installed application changed. Reopen WebSnapshot Installer and check for updates again.", diagnosticMessage: applicationURL.path)
        }

        let currentVersion = try InstallationService.normalizedInstalledVersion(current.version)

        let packageVersion = try InstallationService.normalizedInstalledVersion(version)

        guard currentVersion.compare(packageVersion, options: .numeric) == .orderedAscending else {
            throw AppError(kind: .verificationFailed, userMessage: "The selected release is no longer newer than the installed application.", diagnosticMessage: applicationURL.path)
        }

        guard !isApplicationRunning(applicationURL) else {
            throw AppError(kind: .io, userMessage: "Quit WebSnapshot before updating it.", diagnosticMessage: applicationURL.path, isRetryable: true)
        }

        return applicationURL
    }
    
    @concurrent private static func copyApplication(from sourceURL: URL, to destinationURL: URL) async throws {
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
    }

}
