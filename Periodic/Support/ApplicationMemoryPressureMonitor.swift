import Dispatch

final class ApplicationMemoryPressureMonitor {
    private let source: DispatchSourceMemoryPressure

    init(onPressure: @escaping @MainActor @Sendable () -> Void) {
        source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler {
            MainActor.assumeIsolated { onPressure() }
        }
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
