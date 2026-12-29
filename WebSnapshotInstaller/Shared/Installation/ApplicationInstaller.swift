import Foundation

final class ApplicationInstaller {

    struct InstalledApplication {
        let url: URL

        let bundleIdentifier: String

        let version: String
    }

    // Application Name
    private static let applicationName = "WebSnapshot.app"

    // Application bundle identifier
    private static let bundleIdentifier = "flucium.WebSnapshot"
    
    // Home directory
    private let homeDirectory: () -> URL?

    private let fileAttributes: (String) throws -> [FileAttributeKey: Any]

    private let readInfoPlist: (URL) throws -> Data

    init( homeDirectory: @escaping () -> URL? = {
        
        FileManager.default.homeDirectory(forUser: NSUserName())
    
    }, fileAttributes: @escaping (String) throws -> [FileAttributeKey: Any] = {
        
        try FileManager.default.attributesOfItem(atPath: $0)
    
    }, readInfoPlist: @escaping (URL) throws -> Data = {
    
        try Data(contentsOf: $0)
    }
    ) {
        self.homeDirectory = homeDirectory

        self.fileAttributes = fileAttributes

        self.readInfoPlist = readInfoPlist
    }

    func installedApplication() throws -> InstalledApplication? {
        
        // System Applications
        let systemApplicationsURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        let systemApplicationURL = systemApplicationsURL.appendingPathComponent(Self.applicationName, isDirectory: true)

        if let application = try installedApplication(at: systemApplicationURL) {
            return application
        }

        guard let homeURL = homeDirectory() else {
            throw AppError(kind: .system, userMessage: "The user's home folder could not be found.")
        }

        // User Applications
        let userApplicationsURL = homeURL.appendingPathComponent("Applications", isDirectory: true)

        let userApplicationURL = userApplicationsURL.appendingPathComponent(Self.applicationName, isDirectory: true)

        return try installedApplication(at: userApplicationURL)
    }

    func installedApplication(at applicationURL: URL) throws -> InstalledApplication? {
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
            
            throw AppError(kind: .verificationFailed, userMessage: "The installed application has an unexpected bundle identifier.", diagnosticMessage: "Expected \(Self.bundleIdentifier), found \(bundleIdentifier) at \(applicationURL.path).")
            
        }
        
        // Return Installed Application
        return InstalledApplication(url: applicationURL, bundleIdentifier: bundleIdentifier, version: version)
    }
}
