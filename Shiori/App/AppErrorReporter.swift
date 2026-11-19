import Foundation
import Observation
import os

struct AppFailure: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var retry: (@MainActor () -> Void)?
}

/// Central surface for failures that happen outside a screen's local error
/// state (persistence, cache writes, background refreshes). Screens can still
/// keep their own inline errors when the failure is part of their content.
@MainActor
@Observable
final class AppErrorReporter {
    static let shared = AppErrorReporter()

    private(set) var current: AppFailure?
    private let logger = Logger(subsystem: "app.shiori.narou", category: "errors")

    private init() {}

    func report(_ error: Error,
                context: String,
                retry: (@MainActor () -> Void)? = nil) {
        logger.error("\(context, privacy: .public): \(error.localizedDescription, privacy: .public)")
        current = AppFailure(
            title: context,
            message: error.localizedDescription,
            retry: retry
        )
    }

    func report(title: String,
                message: String,
                retry: (@MainActor () -> Void)? = nil) {
        logger.error("\(title, privacy: .public): \(message, privacy: .public)")
        current = AppFailure(title: title, message: message, retry: retry)
    }

    func dismiss() {
        current = nil
    }
}

extension Error {
    /// Cancellation is a normal lifecycle event (view/task teardown), not a
    /// user-visible network failure. URLSession often surfaces it as
    /// URLError.cancelled rather than CancellationError.
    var isAppCancellation: Bool {
        if self is CancellationError { return true }
        let ns = self as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }
}
