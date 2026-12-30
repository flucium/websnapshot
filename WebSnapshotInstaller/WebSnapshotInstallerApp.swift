import Foundation
import SwiftUI

@main
struct WebSnapshotInstallerApp: App {
    
    var body: some Scene {
        WindowGroup {
// [Codex] DEBUG
#if DEBUG
            let homeService = homeViewServiceForUITest()

            HomeView(
                service: homeService,
                
                installerService: homeService == nil ? nil : .preview(),
                
                updaterService: homeService == nil ? nil : .preview()
            )
// Else
#else
            HomeView()
#endif
        }
    }

// [Codex] DEBUG
#if DEBUG
    private func homeViewServiceForUITest() -> HomeViewService? {
        
        let scenario = ProcessInfo.processInfo.environment["WEBSNAPSHOT_INSTALLER_UI_TEST_SCENARIO"]

        let installer: ApplicationInstaller

        switch scenario {
            
        case "notInstalled":
            
            installer = ApplicationInstaller(
                homeDirectory: {
                    URL(fileURLWithPath: "/WebSnapshotInstallerUITestsHome", isDirectory: true)
                },
            
                fileAttributes: {
                    _ in
                    
                    throw CocoaError(.fileReadNoSuchFile)
                }
            )

        case "installed":
            installer = ApplicationInstaller(
                fileAttributes: {
                    _ in [ .type: FileAttributeType.typeDirectory ]
                },
                
                readInfoPlist: {
                    _ in
                    
                    // version 2.2.1
                    let properties = ["CFBundleIdentifier": "flucium.WebSnapshot", "CFBundleShortVersionString": "2.2.1" ]
                    
                    return try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0)
                }
            )

        case "checkFailed":
            installer = ApplicationInstaller(fileAttributes: {
                _ in
                
                throw CocoaError(.fileReadNoPermission)
            })

        default:
            return nil
        }

        let installationService = InstallationService(applicationInstaller: installer)

        return HomeViewService(installationService: installationService)
    }
#endif
}
