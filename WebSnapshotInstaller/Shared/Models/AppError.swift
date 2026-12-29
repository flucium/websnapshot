import Foundation

nonisolated struct AppError: LocalizedError, Equatable, Identifiable, Sendable {
    
    enum Kind: String, Equatable, Sendable {
        case generic
        
        case system
        
        case network
        
        case timeout
        
        case io
        
        case permissionDenied
        
        case notFound
        
        case releaseUnavailable
        
        case invalidPackage
        
        case verificationFailed
        
        case cancellation
    }

    let id = UUID()
    
    let kind: Kind
    
    let userMessage: String
    
    let diagnosticMessage: String
    
    let underlyingError: (any Error)?
    
    let isRetryable: Bool

    var errorDescription: String? {
        userMessage
    }

    var isCancellation: Bool {
        kind == .cancellation
    }

    var recoverySuggestion: String? {
        
        switch kind {
            
        case .network, .timeout:
            isRetryable ? "Check your internet connection and try again." : nil
            
        case .io:
            "Check the file location and available disk space."
            
        case .permissionDenied:
            "Check your permissions for the file or folder."
            
        case .invalidPackage, .verificationFailed:
            "Use a package from the official WebSnapshot release."
            
        case .generic, .system, .notFound, .releaseUnavailable, .cancellation:
            nil
            
        }
        
    }

    init(kind: Kind, userMessage: String, diagnosticMessage: String? = nil, underlyingError: (any Error)? = nil, isRetryable: Bool = false
    ) {
        self.kind = kind
        
        self.userMessage = userMessage
        
        self.diagnosticMessage = diagnosticMessage ?? underlyingError?.localizedDescription ?? userMessage
        
        self.underlyingError = underlyingError
        
        self.isRetryable = isRetryable
    }

    init(_ error: any Error) {
        if let appError = error as? AppError {
        
            self = appError
            
            return
        }

        let nsError = error as NSError
        
        if error is CancellationError || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) || (nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.Code.userCancelled.rawValue) {
            
            self.init(kind: .cancellation, userMessage: "The operation was cancelled.", underlyingError: error)
            
            return
        }

        switch (nsError.domain, nsError.code) {
            
        case (NSURLErrorDomain, NSURLErrorTimedOut):
            self.init(kind: .timeout, userMessage: "The request timed out.", underlyingError: error, isRetryable: true )
            
        case (NSURLErrorDomain, let code):
            
            let retryableCodes = [
            
                NSURLErrorNotConnectedToInternet,
                
                NSURLErrorNetworkConnectionLost,
                
                NSURLErrorCannotFindHost,
                
                NSURLErrorCannotConnectToHost
            ]
            
            self.init(kind: .network, userMessage: "The request to GitHub could not be completed.", underlyingError: error, isRetryable: retryableCodes.contains(code) )
            
        case (NSCocoaErrorDomain, CocoaError.Code.fileNoSuchFile.rawValue), (NSCocoaErrorDomain, CocoaError.Code.fileReadNoSuchFile.rawValue):
            
            self.init(kind: .notFound, userMessage: "The requested file could not be found.", underlyingError: error)
            
        case (NSCocoaErrorDomain, CocoaError.Code.fileReadNoPermission.rawValue), (NSCocoaErrorDomain, CocoaError.Code.fileWriteNoPermission.rawValue):
            
            self.init(kind: .permissionDenied, userMessage: "WebSnapshot Installer does not have permission to access the file.", underlyingError: error )
            
        case (NSCocoaErrorDomain, _) where (error as? CocoaError)?.isFileError == true:
            self.init(kind: .io, userMessage: "The file operation could not be completed.", underlyingError: error)
            
        default:
            self.init(kind: .generic, userMessage: "The operation could not be completed.", underlyingError: error)
            
        }
        
    }

    static func presentable(_ error: any Error) -> AppError? {
        let appError = AppError(error)
        
        return appError.isCancellation ? nil : appError
    }

    static func == (lhs: AppError, rhs: AppError) -> Bool {
        
        lhs.id == rhs.id
        
    }
}
