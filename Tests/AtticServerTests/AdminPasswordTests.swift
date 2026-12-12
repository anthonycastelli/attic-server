import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

/// Admins set a forgotten password, since there's no email reset.
struct AdminPasswordTests {
    @Test func anAdminSetsAMembersPasswordAndSignsThemOut() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let member = try await TestClient.member(app, username: "riley")
            let id = member.tokens.user.id

            let tooShort = try await owner.status(.POST, Endpoint.adminSetPassword(id), body: AdminSetPasswordRequest(password: "short"))
            #expect(tooShort == .badRequest)

            _ = try await owner.send(.POST, Endpoint.adminSetPassword(id),
                                     body: AdminSetPasswordRequest(password: "a brand new password"), as: UserDTO.self)
            // The old device is signed out and the old password no longer works.
            #expect(try await member.status(.GET, Endpoint.me) == .unauthorized)
            await #expect(throws: AtticError.self) {
                _ = try await TestClient.login(app, username: "riley", password: "another good password")
            }
            _ = try await TestClient.login(app, username: "riley", password: "a brand new password")
        }
    }

    @Test func devicesCanStaySignedIn() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let member = try await TestClient.member(app, username: "riley")
            _ = try await owner.send(.POST, Endpoint.adminSetPassword(member.tokens.user.id),
                                     body: AdminSetPasswordRequest(password: "a brand new password", signOutDevices: false), as: UserDTO.self)
            #expect(try await member.status(.GET, Endpoint.me) == .ok)
        }
    }

    @Test func settingAnInvitedPersonsPasswordActivatesThem() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let (user, _) = try await app.accounts.createUser(AdminCreateUserRequest(username: "sam", displayName: "Sam"))
            let updated: UserDTO = try await owner.send(.POST, Endpoint.adminSetPassword(user.requireID()),
                                                        body: AdminSetPasswordRequest(password: "a brand new password"))
            #expect(updated.status == .active)
            _ = try await TestClient.login(app, username: "sam", password: "a brand new password")
        }
    }

    @Test func onlyTheOwnerSetsAdminPasswords() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let admin = try await TestClient.member(app, username: "jordan")
            let other = try await TestClient.member(app, username: "casey")
            for id in [admin.tokens.user.id, other.tokens.user.id] {
                _ = try await owner.send(.PATCH, Endpoint.adminUser(id), body: AdminUpdateUserRequest(role: .admin), as: UserDTO.self)
            }
            // An admin can't set the owner's, another admin's, or (here) their own password.
            for target in [owner.tokens.user.id, other.tokens.user.id, admin.tokens.user.id] {
                let status = try await admin.status(.POST, Endpoint.adminSetPassword(target),
                                                    body: AdminSetPasswordRequest(password: "a brand new password"))
                #expect(status == .forbidden)
            }
            // A member can't use it at all.
            let member = try await TestClient.member(app, username: "riley")
            let status = try await member.status(.POST, Endpoint.adminSetPassword(other.tokens.user.id),
                                                 body: AdminSetPasswordRequest(password: "a brand new password"))
            #expect(status == .forbidden)
        }
    }
}
