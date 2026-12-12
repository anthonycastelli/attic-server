import Foundation
import Vapor

/// Counts failures per key (an IP, a username, a share link) and locks the key out once it
/// has failed too often within the window.
actor RateLimiter {
    private var failures: [String: [Date]] = [:]
    let limit: Int
    let window: TimeInterval

    init(limit: Int, window: TimeInterval) {
        self.limit = limit
        self.window = window
    }

    func isLocked(_ key: String, now: Date = Date()) -> Bool {
        self.prune(key, now: now)
        return (self.failures[key]?.count ?? 0) >= self.limit
    }

    func recordFailure(_ key: String, now: Date = Date()) {
        self.prune(key, now: now)
        self.failures[key, default: []].append(now)
    }

    func reset(_ key: String) {
        self.failures[key] = nil
    }

    private func prune(_ key: String, now: Date) {
        guard let dates = self.failures[key] else { return }
        let kept = dates.filter { now.timeIntervalSince($0) < self.window }
        self.failures[key] = kept.isEmpty ? nil : kept
    }

    /// Throws 429 if the key is locked out.
    func check(_ key: String) throws {
        if self.isLocked(key) {
            throw AtticError(.rateLimited, "Too many attempts. Try again in a few minutes.")
        }
    }
}

extension Application {
    private struct SignInLimiterKey: StorageKey {
        typealias Value = RateLimiter
    }

    /// 10 failed sign-ins per username or IP in 15 minutes.
    var signInLimiter: RateLimiter {
        if let limiter = self.storage[SignInLimiterKey.self] { return limiter }
        let limiter = RateLimiter(limit: 10, window: 15 * 60)
        self.storage[SignInLimiterKey.self] = limiter
        return limiter
    }

    private struct LinkLimiterKey: StorageKey {
        typealias Value = RateLimiter
    }

    /// 5 wrong passwords per share link and IP in 15 minutes.
    var linkPasswordLimiter: RateLimiter {
        if let limiter = self.storage[LinkLimiterKey.self] { return limiter }
        let limiter = RateLimiter(limit: 5, window: 15 * 60)
        self.storage[LinkLimiterKey.self] = limiter
        return limiter
    }
}

extension Request {
    /// The client's address, trusting the forwarding header only from the local proxy.
    var clientIP: String {
        let peer = self.remoteAddress?.ipAddress ?? "unknown"
        if peer == "127.0.0.1" || peer == "::1" {
            if let forwarded = self.headers.first(name: "CF-Connecting-IP")
                ?? self.headers.first(name: "X-Forwarded-For")?.split(separator: ",").first.map(String.init)
            {
                return forwarded.trimmingCharacters(in: .whitespaces)
            }
        }
        return peer
    }
}
