import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

struct AuthTests {
    @Test func ownerSignsInAndSeesTheirRoot() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let me: UserDTO = try await client.send(.GET, Endpoint.me)
            #expect(me.role == .owner)
            #expect(me.rootItemID != nil)
            #expect(try await client.children().isEmpty)
        }
    }

    @Test func wrongPasswordIsRefusedAndRepeatedFailuresLockOut() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            for _ in 0..<10 {
                await #expect(throws: AtticError.self) {
                    _ = try await TestClient.login(app, username: "anthony", password: "wrong password!")
                }
            }
            let error = await #expect(throws: AtticError.self) {
                _ = try await TestClient.login(app, username: "anthony", password: "correct horse battery")
            }
            #expect(error?.code == .rateLimited)
        }
    }

    @Test func requestsWithoutATokenAreRefused() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, Endpoint.me) { res in
                #expect(res.status == .unauthorized)
                let body = try res.content.decode(APIErrorBody.self)
                #expect(body.error == .notAuthenticated)
            }
        }
    }

    @Test func refreshRotatesTheTokenAndRevokingADeviceSignsItOut() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let refreshed = try await app.accounts.refresh(client.tokens.refreshToken)
            // Using the new token retires the one before it.
            let next = try await app.accounts.refresh(refreshed.refreshToken)
            await #expect(throws: AtticError.self) {
                _ = try await app.accounts.refresh(client.tokens.refreshToken)
            }
            let current = TestClient(app: app, tokens: next)
            let status = try await current.status(.DELETE, Endpoint.myDevice(next.deviceID))
            #expect(status == .noContent)
            #expect(try await current.status(.GET, Endpoint.me) == .unauthorized)
        }
    }

    @Test func aRefreshWhoseReplyWasLostCanBeRetried() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            // The server rotates, but the reply never reaches the device.
            let lost = try await app.accounts.refresh(client.tokens.refreshToken)
            // The device tries again with the token it still holds, and stays signed in.
            let retried = try await app.accounts.refresh(client.tokens.refreshToken)
            #expect(retried.refreshToken != lost.refreshToken)
            await #expect(throws: AtticError.self) {
                _ = try await app.accounts.refresh(lost.refreshToken)
            }
            let next = try await app.accounts.refresh(retried.refreshToken)
            #expect(try await TestClient(app: app, tokens: next).status(.GET, Endpoint.me) == .ok)
        }
    }

    @Test func invitedMemberRedeemsTheirCodeOnce() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let created: AdminCreatedUser = try await owner.send(
                .POST,
                Endpoint.adminUsers,
                body: AdminCreateUserRequest(username: "Mia", displayName: "Mia", quotaBytes: 1000),
                expect: .created,
            )
            #expect(created.user.username == "mia")
            #expect(created.user.status == .invited)
            #expect(InviteLink(url: created.inviteURL)?.code == created.inviteCode)

            let redeem = RedeemInviteRequest(
                code: created.inviteCode.lowercased().replacingOccurrences(of: "-", with: ""),
                password: "mias long password",
                deviceName: "Mia's iPhone",
                platform: .iOS,
            )
            let tokens = try await app.accounts.redeemInvite(redeem, ip: "test")
            #expect(tokens.user.status == .active)
            await #expect(throws: AtticError.self) { _ = try await app.accounts.redeemInvite(redeem, ip: "test") }
        }
    }

    @Test func disablingAUserSignsOutTheirDevices() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let _: UserDTO = try await owner.send(
                .PATCH,
                Endpoint.adminUser(mia.tokens.user.id),
                body: AdminUpdateUserRequest(status: .disabled),
            )
            #expect(try await mia.status(.GET, Endpoint.me) == .unauthorized)
            #expect(try await mia.status(.GET, Endpoint.adminUsers) == .unauthorized)
        }
    }

    @Test func membersCantUseTheAdminAPI() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            #expect(try await mia.status(.GET, Endpoint.adminUsers) == .forbidden)
        }
    }

    @Test func totpCodesMatchTheRFCVector() {
        // RFC 6238 appendix B, SHA-1, 8 digits truncated to the last 6.
        let key = Data("12345678901234567890".utf8)
        #expect(TOTP.code(key: key, counter: 59 / 30) == "287082")
        let secret = Base32.encode(key)
        #expect(Base32.decode(secret) == key)
        #expect(TOTP.verify(TOTP.code(secret: secret)!, secret: secret))
    }
}
