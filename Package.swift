// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .swiftLanguageMode(.v6),
]

let package = Package(
    name: "AtticServer",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "attic", targets: ["attic"]),
    ],
    dependencies: [
        // The API contract shared with the apps, checked out beside this repo.
        .package(path: "../AtticAPI"),
        .package(url: "https://github.com/vapor/vapor.git", from: "4.115.0"),
        .package(url: "https://github.com/vapor/fluent.git", from: "4.12.0"),
        .package(url: "https://github.com/vapor/fluent-sqlite-driver.git", from: "4.8.0"),
        .package(url: "https://github.com/vapor/jwt.git", from: "5.0.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
        .package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.7.0"),
        // Passkeys. Pinned: later betas need Swift 6.3 tools, newer than the Docker build's.
        .package(url: "https://github.com/swift-server/webauthn-swift.git", exact: "1.0.0-beta.2"),
        // Vapor's own; named so the Bonjour responder can open multicast sockets.
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
        // Vapor's own HTTP client; named for Docker's Unix socket, which updates go through.
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.21.0"),
    ],
    targets: [
        .target(name: "CAtticSystem"),
        .target(
            name: "AtticServer",
            dependencies: [
                "CAtticSystem",
                .product(name: "AtticAPI", package: "AtticAPI"),
                .product(name: "Vapor", package: "vapor"),
                .product(name: "Fluent", package: "fluent"),
                .product(name: "FluentSQLiteDriver", package: "fluent-sqlite-driver"),
                .product(name: "JWT", package: "jwt"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "WebAuthn", package: "webauthn-swift"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
            ],
            swiftSettings: settings,
        ),
        .executableTarget(
            name: "attic",
            dependencies: ["AtticServer"],
            swiftSettings: settings,
        ),
        .testTarget(
            name: "AtticServerTests",
            dependencies: [
                "AtticServer",
                .product(name: "VaporTesting", package: "vapor"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ],
            swiftSettings: settings,
        ),
    ],
)
