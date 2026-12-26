import Foundation
import Combine
import WebSnapshotCrypto

@MainActor
final class SettingsEncryptionViewState:ObservableObject{
    @Published var fileState: CryptoConfigurationFileState?
    
    @Published var action: LibraryCryptoService.Action?
    
    @Published var biometricAction: LibraryCryptoService.Action?
    
    @Published var confirmRemoval = false
    
    @Published var biometricFailure: String?
    
    @Published var failure: String?
}
