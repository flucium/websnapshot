import CryptoKit
import Foundation

final class Hash{
    nonisolated static func sha256(data:Data) -> String{
        let hash = SHA256.hash(data: data).map{
            String(format: "%02x", $0)
        }.joined()
        
        return hash
    }
}
