import Foundation
import SwiftData
import WebKit

@MainActor
final class FetchViewService {
    
    static func loadWebPage(_ fetchViewState: FetchViewState) {
    
        guard !fetchViewState.isSaving else {
            return
        }

        let input = fetchViewState.searchText
        
        let requestID = fetchViewState.beginLoad()
        
        fetchViewState.appError = nil
        
        fetchViewState.failedOperation = nil

        fetchViewState.loadTask = Task {
            do {
                
                let page = try await fetch(input) {
                    page in
                    
                    guard fetchViewState.isCurrentLoad(requestID) else {
                        return
                    }
                    
                    fetchViewState.webPage = page
                }
        
                try Task.checkCancellation()
                
                guard fetchViewState.isCurrentLoad(requestID) else {
                    return
                }
                
                if fetchViewState.searchText == input, let url = page.url, url.isSupportedWebURL {
                    fetchViewState.searchText = url.absoluteString
                }

                fetchViewState.appError = nil
                
                fetchViewState.failedOperation = nil
                
                fetchViewState.finishLoad(requestID)
            } catch {
                
                guard fetchViewState.isCurrentLoad(requestID) else {
                    return
                }
                
                handle(error, .load, fetchViewState, URL.supportedWebURL(input))
                
                fetchViewState.finishLoad(requestID)
            }
        }
    }

    static func saveWebPage(_ fetchViewState: FetchViewState,_ modelContext: ModelContext, _ librarySyncService: LibrarySyncService) {
        
        guard let requestID = fetchViewState.beginSave() else {
            return
        }
        
        let page = fetchViewState.webPage
        
        let url = page.url

        fetchViewState.saveTask = Task {
            defer {
                fetchViewState.finishSave(requestID)
            }
            
            do {
                let document = try await WebPDFService.export(page) {
                    progress in

                    guard !Task.isCancelled, fetchViewState.webPage === page else {
                        return
                    }

                    fetchViewState.updateExportState(progress, requestID)
                }

                try Task.checkCancellation()
                
                guard fetchViewState.isCurrentSave(requestID), fetchViewState.webPage === page else {
                    return
                }
                
                let sourceURL = page.url

                let storageSettings = try modelContext.fetch(FetchDescriptor<StorageSettings>())

                // saved url
                guard let savedURL = try await LibraryService.saveSnapshot(document.data, URL.pdfFileName(page.title, sourceURL), modelContext, storageSettings, librarySyncService, sourceURL: sourceURL, chooseDestination: {
                    
                    name in
                    
                    let destination = savePanel(name)

                    return Task.isCancelled ? nil : destination
                }) else {
                    return
                }

                fetchViewState.appError = nil
                
                fetchViewState.failedOperation = nil

                fetchViewState.savedPDFURL = savedURL
                
            } catch {
                guard fetchViewState.isCurrentSave(requestID) else {
                    return
                }
                
                handle(error, .save,  fetchViewState, url)
            }
        }
    }

    static func retryFailedOperation( _ fetchViewState: FetchViewState, _ modelContext: ModelContext, _ librarySyncService: LibrarySyncService ) {
        
        switch fetchViewState.failedOperation {
            
        case .load:
            loadWebPage(fetchViewState)
            
        case .save:
            saveWebPage(fetchViewState, modelContext, librarySyncService)
            
        case nil:
            break
        }
        
    }

    static func fetch(_ input: String, _ onStart: (WebPage) -> Void = { _ in }) async throws -> WebPage {
        
        guard let url = URL.supportedWebURL(input) else {
            throw AppError.invalidURL("Enter a valid HTTP or HTTPS address.")
        }

        do {
            return try await WebService.fetch(url, onStart)
            
        } catch let error as CancellationError {
            throw error
            
        } catch let error as AppError {
            throw error
            
        } catch {
        
            throw AppError.invalidLoad("The webpage could not be loaded.", error.localizedDescription, error)
        }
        
    }

    private static func handle(_ error: Error,_ fetchViewStateOperation: FetchViewState.Operation,_ fetchViewState: FetchViewState,_ targetURL: URL? = nil) {
        
        guard let appError = AppError.presentable(error) else {
            return
        }

        AppLogger.record(appError, fetchViewStateOperation == .load ? "Load webpage" : "Save webpage as PDF", targetURL ?? (fetchViewStateOperation == .load ? URL.supportedWebURL(fetchViewState.searchText) : fetchViewState.webPage.url) )
        
        fetchViewState.failedOperation = fetchViewStateOperation
        
        fetchViewState.appError = appError
    }
}
