import Foundation

struct BiometricConfigurationState: Equatable {
    
    enum Registration: Equatable {
        case disabled
        case enabled
        case requiresRegistration
        case invalid
    }

    enum Availability: Equatable {
        case available
        case unavailable
        case notEnrolled
        case lockedOut
    }

    var registration: Registration = .disabled

    var availability: Availability = .unavailable

    var canUnlock: Bool {
        
        registration == .enabled && availability == .available
        
    }

    var message: String {
        switch availability {
        
        case .unavailable:
            return "Touch ID is unavailable on this Mac. You can use your password."
        
        case .notEnrolled:
            return "No fingerprints are registered for Touch ID on this Mac."
        
        case .lockedOut:
            return "Touch ID is temporarily locked. Use your password or try again later."
        
        case .available:
        
            switch registration {
            
            case .disabled:
                return "Use Touch ID to unlock encrypted PDFs on this Mac."
            
            case .enabled:
                return "Touch ID is set up for this folder on this Mac."
            
            case .requiresRegistration:
                return "Set up Touch ID again with your current encryption password."
            
            case .invalid:
                return "The Touch ID registration could not be read. Set it up again or use your password."
            
            }
        
        }
    }
}
