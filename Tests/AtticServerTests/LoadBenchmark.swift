import AtticAPI
@testable import AtticServer
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Testing
import VaporTesting

/// Several people syncing at once against an on-disk index, over real connections. Not a
/// pass/fail test: run with `ATTIC_BENCH=1 swift test --filter LoadBenchmark` to time it.
struct LoadBenchmark {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATTIC_BENCH"] != nil))
    func severalPeopleSyncingAtOnce() async throws {
        try await withTestApp(databaseOnDisk: true) { app in
            var clients = [try await TestClient.owner(app)]
            for index in 1..<6 {
                clients.append(try await TestClient.member(app, username: "user\(index)"))
            }
            var files: [[UUID]] = []
            for client in clients {
                var ids: [UUID] = []
                for index in 0..<40 {
                    ids.append(try await client.upload(Data("file \(index)".utf8), name: "file-\(index).txt").id)
                }
                files.append(ids)
            }
            let users = clients
            let fileIDs = files
            let port = Int.random(in: 20000..<40000)
            try await app.server.start(address: .hostname("127.0.0.1", port: port))
            let base = URL(string: "http://127.0.0.1:\(port)")!
            let start = Date()
            let timings = await withTaskGroup(of: [Double].self) { group in
                for (user, client) in users.enumerated() {
                    for _ in 0..<4 {
                        group.addTask {
                            var timings: [Double] = []
                            for round in 0..<25 {
                                let file = fileIDs[user][round % fileIDs[user].count]
                                for path in [
                                    Endpoint.children(client.root), Endpoint.item(file), Endpoint.content(file),
                                    Endpoint.notifications, Endpoint.changes + "?since=0",
                                ] {
                                    let began = Date()
                                    _ = try? await ConcurrencyTests.send("GET", path, body: nil, json: false, client: client, base: base)
                                    timings.append(Date().timeIntervalSince(began) * 1000)
                                }
                            }
                            return timings
                        }
                    }
                }
                var all: [Double] = []
                for await timings in group { all += timings }
                return all
            }
            let wall = Date().timeIntervalSince(start)
            await app.server.shutdown()
            let sorted = timings.sorted()
            func pct(_ p: Double) -> String { String(format: "%.1f", sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]) }
            print("LOAD: \(timings.count) requests in \(String(format: "%.2f", wall)) s, \(Int(Double(timings.count) / wall)) req/s, p50 \(pct(0.5)) ms, p95 \(pct(0.95)) ms, p99 \(pct(0.99)) ms")
        }
    }
}
