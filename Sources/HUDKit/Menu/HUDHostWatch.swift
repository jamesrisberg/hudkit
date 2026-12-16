import AppKit

/// Re-checks `host.json` for a sibling that follows MacHUD (`HUDStatusItemPolicy`,
/// `HUDCommandHotKeys`): on every change of the file, and, while `dependsOnHost` (the sibling
/// has handed something to MacHUD), whenever an app terminates and every `pollInterval`
/// seconds, so a crashed MacHUD that left its file behind is noticed.
@MainActor
final class HUDHostWatch {
    let url: URL
    let pollInterval: TimeInterval
    private let check: @MainActor () -> Void
    private var watch: HUDFileWatch?
    private var poll: Timer?
    private var terminationObserver: NSObjectProtocol?

    init(url: URL, pollInterval: TimeInterval, check: @escaping @MainActor () -> Void) {
        self.url = url
        self.pollInterval = pollInterval
        self.check = check
    }

    /// Whether the sibling currently relies on the host: turns the poll and the termination
    /// check on or off.
    var dependsOnHost = false {
        didSet {
            if !dependsOnHost {
                poll?.invalidate()
                poll = nil
            } else if poll == nil {
                poll = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.check() }
                }
                poll?.tolerance = 1
            }
        }
    }

    var isPolling: Bool { poll != nil }

    /// Starts watching the file and app terminations; a second call does nothing.
    func start() {
        guard watch == nil else { return }
        watch = HUDFileWatch(url: url, queue: .main, debounce: 0.1) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dependsOnHost else { return }
                self.check()
            }
        }
    }

    func stop() {
        watch?.cancel()
        watch = nil
        dependsOnHost = false
        if let terminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver) }
        terminationObserver = nil
    }
}
