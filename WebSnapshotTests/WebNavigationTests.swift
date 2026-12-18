import Foundation
import WebKit
import XCTest
@testable import WebSnapshot

@MainActor
final class WebNavigationTests: XCTestCase {
    func testProvisionalNetworkFailureIsPresentedAsRetryableNetworkError() async {
        let events = AsyncThrowingStream<WebPage.NavigationEvent, Error> { continuation in
            continuation.yield(.startedProvisionalNavigation)
            continuation.finish(throwing: WebPage.NavigationError.failedProvisionalNavigation(
                URLError(.notConnectedToInternet)
            ))
        }
        do {
            try await WebService.waitForNavigation(events)
            XCTFail("A failed load must not be returned as a success")
        } catch {
            XCTAssertEqual((error as? AppError)?.kind, .network)
            XCTAssertEqual((error as? AppError)?.isRetryable, true)
        }
    }

    func testFinishedNavigationSucceeds() async throws {
        let events = AsyncThrowingStream<WebPage.NavigationEvent, Error> { continuation in
            continuation.yield(.startedProvisionalNavigation)
            continuation.yield(.committed)
            continuation.yield(.finished)
            continuation.finish()
        }
        try await WebService.waitForNavigation(events)
    }

    func testCancelledNavigationDoesNotProduceAnAlert() async {
        let events = AsyncThrowingStream<WebPage.NavigationEvent, Error> { continuation in
            continuation.finish(throwing: WebPage.NavigationError.failedProvisionalNavigation(
                URLError(.cancelled)
            ))
        }
        do {
            try await WebService.waitForNavigation(events)
            XCTFail("Cancellation must propagate")
        } catch {
            XCTAssertNil(AppError.presentable(error))
        }
    }

    func testUnfinishedNavigationTimesOutAndCancelsItsReader() async {
        let cancelled = expectation(description: "The navigation reader is cancelled")
        let events = AsyncThrowingStream<WebPage.NavigationEvent, Error> { continuation in
            continuation.yield(.startedProvisionalNavigation)
            continuation.onTermination = { _ in
                cancelled.fulfill()
            }
        }

        do {
            try await WebService.waitForNavigation(events, timeout: .milliseconds(20))
            XCTFail("A navigation that never finishes must time out")
        } catch {
            XCTAssertEqual((error as? AppError)?.kind, .timeout)
        }

        await fulfillment(of: [cancelled], timeout: 1)
    }

    func testCancellingAnUnfinishedNavigationDoesNotWaitForItsDeadline() async {
        let events = AsyncThrowingStream<WebPage.NavigationEvent, Error> { _ in }
        let task = Task {
            try await WebService.waitForNavigation(events)
        }

        await Task.yield()
        task.cancel()

        do {
            try await task.value
            XCTFail("Cancellation must stop waiting for navigation")
        } catch {
            XCTAssertNil(AppError.presentable(error))
        }
    }

    func testClearAndNewLoadsInvalidatePreviousRequests() {
        let state = FetchViewState()
        let first = state.beginLoad()
        let second = state.beginLoad()
        XCTAssertFalse(state.isCurrentLoad(first))
        state.finishLoad(first)
        XCTAssertTrue(state.isCurrentLoad(second))
        state.clear()
        XCTAssertFalse(state.isCurrentLoad(second))
    }

    func testSaveRequiresALoadedPageMatchingTheAddressField() async throws {
        let state = FetchViewState()
        state.searchText = "https://example.invalid/article"
        XCTAssertFalse(state.canSave)
        XCTAssertNil(state.beginSave())

        try await loadArticle(state)
        XCTAssertTrue(state.canSave)

        let address = state.searchText
        state.searchText = "https://example.invalid/another-article"
        XCTAssertFalse(state.canSave)
        XCTAssertNil(state.beginSave())

        state.searchText = address
        state.failedOperation = .load
        XCTAssertFalse(state.canSave)
        XCTAssertNil(state.beginSave())

        state.failedOperation = .save
        let request = try XCTUnwrap(state.beginSave())
        XCTAssertFalse(state.canSave)
        state.finishSave(request)
        XCTAssertTrue(state.canSave)
    }

    func testSavedPDFConfirmationIsClearedByNewRequestsAndClear() async throws {
        let state = FetchViewState()
        try await loadArticle(state)
        let destination = URL(fileURLWithPath: "/tmp/Article.pdf")
        state.savedPDFURL = destination

        let load = state.beginLoad()
        XCTAssertNil(state.savedPDFURL)
        XCTAssertTrue(state.isLoading)
        XCTAssertNil(state.beginSave())
        state.finishLoad(load)

        let save = try XCTUnwrap(state.beginSave())
        state.savedPDFURL = destination
        state.finishSave(save)
        XCTAssertEqual(state.savedPDFURL, destination)

        let nextSave = try XCTUnwrap(state.beginSave())
        XCTAssertNil(state.savedPDFURL)
        state.savedPDFURL = destination
        state.finishSave(nextSave)
        state.clear()
        XCTAssertNil(state.savedPDFURL)
        XCTAssertFalse(state.canSave)
        XCTAssertTrue(state.searchText.isEmpty)
    }

    func testNewLoadAndClearCancelPendingSavesWithoutAffectingLaterSaves() async throws {
        let state = FetchViewState()
        try await loadArticle(state)
        let first = try XCTUnwrap(state.beginSave())
        XCTAssertNil(state.beginSave(), "Repeated Save clicks must not start concurrent exports")
        let load = state.beginLoad()
        XCTAssertFalse(state.isCurrentSave(first))
        XCTAssertFalse(state.isSaving)
        XCTAssertNil(state.beginSave())
        state.finishLoad(load)

        let second = try XCTUnwrap(state.beginSave())
        state.finishSave(first)
        XCTAssertTrue(state.isCurrentSave(second))
        XCTAssertTrue(state.isSaving)
        state.clear()
        XCTAssertFalse(state.isCurrentSave(second))
        XCTAssertFalse(state.isSaving)
    }

    func testCancellingASaveWaitsForCleanupAndRejectsLateProgress() async throws {
        let state = FetchViewState()
        try await loadArticle(state)
        let first = try XCTUnwrap(state.beginSave())
        state.updateExportState(WebPDFExportState(height: 1200), first)

        let task = Task {
            defer { state.finishSave(first) }
            try? await Task.sleep(for: .seconds(30))
            state.updateExportState(WebPDFExportState(height: 9000), first)
        }
        state.saveTask = task
        state.cancelSave()

        XCTAssertTrue(state.isSaving)
        XCTAssertTrue(state.isCancellingSave)
        XCTAssertNil(state.beginSave())
        XCTAssertEqual(state.exportState?.height, 1200)

        await task.value

        XCTAssertFalse(state.isSaving)
        XCTAssertFalse(state.isCancellingSave)
        XCTAssertNil(state.exportState)

        let second = try XCTUnwrap(state.beginSave())
        state.updateExportState(WebPDFExportState(height: 9000), first)
        XCTAssertEqual(state.exportState?.height, 0)
        state.updateExportState(WebPDFExportState(height: 2000), second)
        XCTAssertEqual(state.exportState?.height, 2000)
        state.finishSave(second)
    }

    private func loadArticle(_ state: FetchViewState) async throws {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = .nonPersistent()
        let page = WebPage(configuration: configuration)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/article"))
        try await WebService.waitForNavigation(page.load(
            html: "<html><body>Article</body></html>",
            baseURL: url
        ))
        state.webPage = page
        state.searchText = try XCTUnwrap(page.url).absoluteString
    }
}
