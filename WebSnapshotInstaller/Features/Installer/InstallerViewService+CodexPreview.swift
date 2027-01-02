// [Codex] DEBUG
#if DEBUG
import Foundation
#endif

// [Codex] DEBUG
#if DEBUG
extension InstallerViewService {

    static func preview() -> InstallerViewService {
        
        InstallerViewService(previewRelease: {
            type in
            
            let version = type == .stable ? "2.2.1" : "2.3.0"

            let name = "websnapshot-\(version)-aarch64-macos.tar.gz"

            let url = URL(fileURLWithPath: "/InstallerPreview/\(name)", isDirectory: false)

            return GitHubReleaseClient.Release(tagName: "v\(version)", version: version, asset: .init(name: name, downloadURL: url))
        })
    }
}
#endif
