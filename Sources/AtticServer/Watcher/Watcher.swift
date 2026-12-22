import AtticAPI
import Foundation
import Logging
import Vapor

/// Keeps the index in step with the disk: a full reconciliation at start-up and every
/// 6 hours, and on Linux, folder scans driven by inotify, debounced for 2 seconds and
/// merged per folder.
actor Watcher {
    let reconciler: Reconciler
    let roots: [String]
    let logger: Logger
    let debounce: Duration
    private var dirty: Set<String> = []
    private var needsFullScan = false
    private var flushTask: Task<Void, Never>?
    /// When the oldest change still waiting for a scan came in.
    private var waitingSince: ContinuousClock.Instant?
    /// A folder that never goes quiet is still scanned this often.
    private let longestWait: Duration = .seconds(15)
    private var periodicTask: Task<Void, Never>?
    private(set) var lastFullScan: Date?
    private(set) var watchLimitReached = false

    init(reconciler: Reconciler, roots: [String], logger: Logger, debounce: Duration = .seconds(2)) {
        self.reconciler = reconciler
        self.roots = roots
        self.logger = logger
        self.debounce = debounce
    }

    func start(onFullScan: @escaping @Sendable (Date) async -> Void) {
        self.periodicTask = Task {
            while !Task.isCancelled {
                await self.runFullScan(onFullScan)
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
        #if os(Linux)
            self.startInotify()
        #endif
    }

    func stop() {
        self.periodicTask?.cancel()
        self.flushTask?.cancel()
    }

    private func runFullScan(_ onFullScan: @Sendable (Date) async -> Void) async {
        do {
            let summary = try await self.reconciler.fullScan()
            self.lastFullScan = Date()
            self.logger.info("Reconciled \(summary.foldersScanned) folders: \(summary.created) new, \(summary.updated) changed, \(summary.deleted) deleted")
            await onFullScan(Date())
            if summary.unsettled > 0 {
                // Files still being written get another look soon.
                self.schedule(Array(summary.unsettledFolders))
            }
        } catch {
            self.logger.error("Reconciliation failed: \(error)")
        }
    }

    func folderChanged(_ folder: String) {
        self.schedule([folder])
    }

    func overflowed() {
        self.logger.warning("The inotify queue overflowed; rescanning everything")
        self.needsFullScan = true
        self.schedule([])
    }

    private func schedule(_ folders: [String]) {
        self.dirty.formUnion(folders)
        let now = ContinuousClock.now
        let since = self.waitingSince ?? now
        self.waitingSince = since
        if self.flushTask != nil, now - since > self.longestWait { return }
        self.flushTask?.cancel()
        self.flushTask = Task {
            try? await Task.sleep(for: self.debounce)
            guard !Task.isCancelled else { return }
            await self.flush()
        }
    }

    private func flush() async {
        // Changes from here on wait for the next scan, and don't cancel this one.
        self.flushTask = nil
        self.waitingSince = nil
        let folders = self.dirty
        let full = self.needsFullScan
        self.dirty = []
        self.needsFullScan = false
        do {
            let summary: Reconciler.Summary
            if full {
                summary = try await self.reconciler.fullScan()
            } else {
                summary = try await self.reconciler.scan(folders: Array(folders), recursive: false)
            }
            if summary.unsettled > 0 {
                self.schedule(Array(summary.unsettledFolders))
            }
        } catch {
            self.logger.error("Folder scan failed: \(error)")
            // Try again with the next change, or the next full scan.
            self.dirty.formUnion(folders)
            if full { self.needsFullScan = true }
        }
    }

    #if os(Linux)
        private func startInotify() {
            let inotify: Inotify
            do {
                inotify = try Inotify()
            } catch {
                self.logger.error("inotify is unavailable (\(error)); relying on periodic scans")
                return
            }
            for root in self.roots {
                inotify.watchTree(root)
            }
            if inotify.watchLimitReached {
                self.watchLimitReached = true
                self.logger.error("The inotify watch limit was reached; raise fs.inotify.max_user_watches on the host")
            }
            let roots = self.roots
            let thread = Thread { [weak self] in
                inotify.read { event in
                    // Folders made while events were being dropped aren't watched yet.
                    if case .overflow = event {
                        for root in roots { inotify.watchTree(root) }
                    }
                    guard let self else { return }
                    Task {
                        switch event {
                        case let .changed(folder): await self.folderChanged(folder)
                        case .overflow: await self.overflowed()
                        }
                    }
                }
            }
            thread.name = "attic-inotify"
            thread.start()
        }
    #endif
}

extension Application {
    private struct WatcherKey: StorageKey {
        typealias Value = Watcher
    }

    var reconciler: Reconciler { Reconciler(store: self.store, logger: self.logger) }

    var watcher: Watcher? {
        get { self.storage[WatcherKey.self] }
        set { self.storage[WatcherKey.self] = newValue }
    }
}

/// Starts the watcher and the scheduled jobs once the server is up.
struct BackgroundLifecycle: LifecycleHandler {
    func didBootAsync(_ app: Application) async throws {
        guard !app.attic.isTesting else { return }
        if app.attic.watcherEnabled {
            let watcher = Watcher(
                reconciler: app.reconciler,
                roots: [app.attic.usersPath, app.attic.sharedPath],
                logger: app.logger,
            )
            app.watcher = watcher
            await watcher.start { date in
                try? await app.setMarker(Markers.lastReconcile, AtticJSON.format(date))
            }
        }
        app.jobs.start()
        await app.contentIndexer.start()
    }

    func shutdownAsync(_ app: Application) async {
        await app.watcher?.stop()
        app.jobs.stop()
        await app.contentIndexer.stop()
    }
}
