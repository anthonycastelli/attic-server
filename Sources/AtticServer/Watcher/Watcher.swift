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
                self.schedule(self.roots)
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
        self.flushTask?.cancel()
        self.flushTask = Task {
            try? await Task.sleep(for: self.debounce)
            guard !Task.isCancelled else { return }
            await self.flush()
        }
    }

    private func flush() async {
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
                self.schedule(Array(folders))
            }
        } catch {
            self.logger.error("Folder scan failed: \(error)")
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
            let thread = Thread { [weak self] in
                inotify.read { event in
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
