import Foundation
import Combine

final class HomeViewState: ObservableObject {

    enum Phase {
        case checking

        case ready(HomeViewService.Destination)

        case failed(AppError)
    }

    private let service: HomeViewService
    
    @Published private(set) var phase: Phase = .checking

    init(service: HomeViewService? = nil) {
        self.service = service ?? HomeViewService()
    }

    func checkInstallationIfNeeded() {
        guard case .checking = phase else {
            return
        }

        do {
            phase = .ready(try service.destination())
        } catch {
            phase = .failed(AppError(error))
        }
    }

    func retry() {
        phase = .checking

        checkInstallationIfNeeded()
    }
}
