import Foundation
import WebSnapshotCrypto

nonisolated enum CryptoConfigurationFileState: Equatable, Sendable {
    case absent
    case available(CryptoConfiguration)
}
