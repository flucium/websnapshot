import Foundation
import WebKit

@MainActor
struct SafariRequestState {
    var appError: AppError?
    
    var webPage: WebPage?

    var savedURL: URL?

    var pending: [SafariCaptureRequest] = []

    var current: SafariCaptureRequest?
    
    var exportState: WebPDFExportState?
    
    var status = "Ready to reload a URL from Safari without its sign-in or form entries."

    var isCancelling = false
}
