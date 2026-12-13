import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

struct LinkPreferenceTests {
    static func days(_ link: ShareLinkDTO) -> Double? {
        link.expiresAt.map { $0.timeIntervalSinceNow / 86400 }
    }

    @Test func newPublicLinksUseThePersonsChoice() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            // Before choosing, the server's default applies.
            let start: LinkPreferencesDTO = try await client.send(.GET, Endpoint.myLinkPreferences)
            #expect(start.publicLinkExpiryDays == 30)
            #expect(start.maxLinkExpiryDays == 365)

            let saved: LinkPreferencesDTO = try await client.send(
                .PUT, Endpoint.myLinkPreferences, body: UpdateLinkPreferencesRequest(publicLinkExpiryDays: 90),
            )
            #expect(saved.publicLinkExpiryDays == 90)
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            #expect(try (89.9...90.1).contains(#require(Self.days(link))))

            // Private links keep their own 7-day default.
            let secret = CreateShareLinkRequest(kind: .private, password: "lake-house")
            let other = try await client.upload(Data("y".utf8), name: "b.txt")
            let privateLink: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(other.id), body: secret, expect: .created)
            #expect(try (6.9...7.1).contains(#require(Self.days(privateLink))))
        }
    }

    @Test func neverExpiresWhenTheServerAllowsIt() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let _: LinkPreferencesDTO = try await client.send(
                .PUT, Endpoint.myLinkPreferences, body: UpdateLinkPreferencesRequest(publicLinkExpiryDays: 0),
            )
            // Capped to the admin's limit while there is one.
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            let capped: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            #expect(try (364.9...365.1).contains(#require(Self.days(capped))))

            try await app.settings.update { $0.maxLinkExpiryDays = 0 }
            let prefs: LinkPreferencesDTO = try await client.send(.GET, Endpoint.myLinkPreferences)
            #expect(prefs.publicLinkExpiryDays == 0)
            let other = try await client.upload(Data("y".utf8), name: "b.txt")
            let forever: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(other.id), body: ShareTests.publicLink, expect: .created)
            #expect(forever.expiresAt == nil)
        }
    }

    @Test func onlyTheOfferedChoicesAreAccepted() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let error = try await client.error(.PUT, Endpoint.myLinkPreferences, body: UpdateLinkPreferencesRequest(publicLinkExpiryDays: 45))
            #expect(error.error == .badRequest)
        }
    }
}
