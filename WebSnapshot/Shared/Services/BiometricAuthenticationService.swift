import CryptoKit
import Foundation
import WebSnapshotCrypto

@MainActor
struct BiometricAuthenticationService {
    let checkAvailability: @MainActor () throws -> Void

    let create: @MainActor (CryptoConfiguration, String, String) async throws -> BiometricConfiguration

    let unlock: @MainActor (CryptoSession, BiometricConfiguration, String) async throws -> Void

    static let live = BiometricAuthenticationService(
        checkAvailability: {
            try BiometricConfigurationService.checkAvailability()
        },
        create: {
            configuration, password, reason in
            
            try await BiometricConfigurationService.create(configuration, password: password, reason: reason)
        },
        unlock: {
            session, biometric, reason in
            
            try await session.unlock(biometricConfiguration: biometric, reason: reason)
        }
    )

    var availability: BiometricConfigurationState.Availability {
        do {
            try checkAvailability()
            
            return .available
        } catch CryptoError.biometryLockout {
            
            return .lockedOut
        } catch CryptoError.biometryNotEnrolled {
            
            return .notEnrolled
        } catch {
            
            return .unavailable
        }
    }

    static func failure(_ error: Error) -> AppError {
        switch error {
        
        case CryptoKitError.authenticationFailure:
            return .error("Check your current password and encryption settings.")
        
        case CryptoError.biometryLockout:
            return .error("Touch ID is temporarily locked. Use your password or try again later.")
        
        case CryptoError.biometryNotEnrolled:
            return .error("No fingerprints are registered for Touch ID on this Mac.")
        
        case CryptoError.biometryUnavailable, CryptoError.secureEnclaveUnavailable:
            return .error("Touch ID is unavailable on this Mac. Use your password.")
        
        case CryptoError.biometricAuthenticationFailed:
            return .error("Touch ID could not verify your fingerprint. Try again or use your password.")
        
        case CryptoError.biometricKeyUnavailable, CryptoError.biometricConfigurationMismatch,
             CryptoError.invalidBiometricConfiguration, CryptoError.unsupportedBiometricConfigurationVersion:
            return .error("Set up Touch ID again with your current encryption password.")
        
        default:
            return .error("Touch ID could not be used. Check the encryption settings and use your password.")
        }
    }
}
