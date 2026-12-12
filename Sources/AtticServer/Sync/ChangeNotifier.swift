import Foundation
import Vapor

/// Wakes `GET /changes/wait` long-polls as soon as the change log moves past their anchor.
actor ChangeNotifier {
    private var latest: Int64 = 0
    private var waiters: [UUID: (anchor: Int64, continuation: CheckedContinuation<Int64, Never>)] = [:]

    func publish(_ seq: Int64) {
        guard seq > self.latest else { return }
        self.latest = seq
        for (id, waiter) in self.waiters where waiter.anchor < seq {
            waiter.continuation.resume(returning: seq)
            self.waiters[id] = nil
        }
    }

    /// Returns the new latest seq once it passes `anchor`, or the current one after `timeout`.
    func wait(after anchor: Int64, current: Int64, timeout: Duration) async -> Int64 {
        self.latest = max(self.latest, current)
        if self.latest > anchor { return self.latest }
        let id = UUID()
        let timer = Task {
            try? await Task.sleep(for: timeout)
            self.expire(id)
        }
        let result = await withCheckedContinuation { continuation in
            self.waiters[id] = (anchor, continuation)
        }
        timer.cancel()
        return result
    }

    private func expire(_ id: UUID) {
        guard let waiter = self.waiters.removeValue(forKey: id) else { return }
        waiter.continuation.resume(returning: self.latest)
    }
}

extension Application {
    private struct NotifierKey: StorageKey {
        typealias Value = ChangeNotifier
    }

    var changeNotifier: ChangeNotifier {
        if let notifier = self.storage[NotifierKey.self] { return notifier }
        let notifier = ChangeNotifier()
        self.storage[NotifierKey.self] = notifier
        return notifier
    }
}
