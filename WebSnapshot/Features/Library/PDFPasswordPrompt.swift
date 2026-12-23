import AppKit

@MainActor
enum PDFPasswordPrompt {
    case save
    case open
    case encrypt
    case decrypt

    private var action: String {
        switch self {
        
        case .save: "Save"
        
        case .open: "Open"
        
        case .encrypt: "Encrypt"
        
        case .decrypt: "Decrypt"
            
        }
    }

    func request(_ fileName: String, retry: Bool) throws -> String {
        try Task.checkCancellation()

        let alert = NSAlert()

        alert.messageText = self == .save || self == .open ? "\(action) Encrypted PDF" : "\(action) PDF"

        let message = "Enter your password to \(action.lowercased()) “\(fileName)”. The folder will stay locked."

        alert.informativeText = retry ? "The password could not be verified. Try again.\n\n\(message)" : message

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))

        field.placeholderString = "Password"

        alert.accessoryView = field

        alert.addButton(withTitle: action)
        
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"

        alert.window.initialFirstResponder = field

        defer {
            field.stringValue = ""
        }

        guard alert.runModal() == .alertFirstButtonReturn else {
            throw CancellationError()
        }

        return field.stringValue
    }
}
