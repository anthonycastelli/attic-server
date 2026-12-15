import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

struct WebTests {
    /// Signs in as the React app does and returns the session cookie.
    func signIn(_ app: Application, password: String = "correct horse battery") async throws -> String {
        let result = try await WebSession.signIn(app, password: password)
        #expect(result.status == .ok)
        #expect(result.next == "/browse")
        return result.session?.string ?? ""
    }

    func cookieHeaders(_ cookie: String, web: Bool = false) -> HTTPHeaders {
        var headers = HTTPHeaders()
        headers.add(name: .cookie, value: "\(AuthenticateMiddleware.sessionCookie)=\(cookie)")
        if web { headers.add(name: "X-Attic-Web", value: "1") }
        return headers
    }

    @Test func signingInShowsTheFileBrowser() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            _ = try await client.folder("Documents")
            let cookie = try await self.signIn(app)
            #expect(!cookie.isEmpty)
            let page = try await FilesWebTests.json(app, "web/browse", cookie: cookie)
            #expect(page.status == .ok)
            #expect(page.object["title"] as? String == "My Attic")
            let folder = try #require(page.object["folder"] as? [String: Any])
            #expect((folder["items"] as? [[String: Any]])?.contains { $0["name"] as? String == "Documents" } == true)
            // The page itself is the web app's.
            try await app.testing().test(.GET, "browse", headers: self.cookieHeaders(cookie)) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("<div id=\"root\">"))
            }
            // Signed out, its data isn't there.
            #expect(try await FilesWebTests.json(app, "web/browse", cookie: nil).status == .unauthorized)
        }
    }

    @Test func aWrongPasswordSaysWhy() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let result = try await WebSession.signIn(app, password: "nope nope nope")
            #expect(result.status == .unauthorized)
            #expect(result.answer.contains("wrong"))
            #expect(result.session == nil)
        }
    }

    @Test func theSessionSaysWhoIsSignedIn() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            try await app.testing().test(.GET, "api/v1/web/session") { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("\"user\":null") || !res.body.string.contains("\"user\""))
                #expect(res.headers.first(name: .cacheControl) == "no-store")
            }
            let cookie = try await self.signIn(app)
            try await app.testing().test(.GET, "api/v1/web/session", headers: self.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("\"username\":\"anthony\""))
                #expect(res.body.string.contains("\"version\":\"\(app.attic.version)\""))
            }
            // Signing out ends the session and clears the cookie.
            try await app.testing().test(.POST, "api/v1/web/logout", headers: self.cookieHeaders(cookie, web: true)) { res in
                #expect(res.status == .noContent)
                #expect(res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]?.string == "")
            }
            try await app.testing().test(.GET, "api/v1/me", headers: self.cookieHeaders(cookie)) { res in
                #expect(res.status == .unauthorized)
            }
        }
    }

    @Test func pageAddressesServeTheWebApp() async throws {
        try await withTestApp { app in
            for path in ["", "login", "login/code", "login/passkey", "somewhere/new"] {
                try await app.testing().test(.GET, path) { res in
                    #expect(res.status == .ok, "\(path)")
                    #expect(res.headers.contentType == .html, "\(path)")
                    #expect(res.body.string.contains("<div id=\"root\">"), "\(path)")
                }
            }
            // The API and missing files are real 404s.
            for path in ["api/v1/nothing", "assets/missing.js", "nothing.png"] {
                try await app.testing().test(.GET, path) { res in #expect(res.status == .notFound, "\(path)") }
            }
        }
    }

    @Test func theSignInPageOnlyRedirectsWithinAttic() {
        #expect(WebController.safeNext("https://evil.example") == "/browse")
        #expect(WebController.safeNext("//evil.example") == "/browse")
        #expect(WebController.safeNext("/browse/abc") == "/browse/abc")
    }

    @Test func cookieSignedChangesNeedTheWebHeader() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let cookie = try await self.signIn(app)
            let body = CreateFolderRequest(parentID: client.root, name: "Forged")
            try await app.testing().test(.POST, Endpoint.items, headers: self.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(body)
            }, afterResponse: { res in
                #expect(res.status == .unauthorized)
            })
            try await app.testing().test(.POST, Endpoint.items, headers: self.cookieHeaders(cookie, web: true), beforeRequest: { req in
                try req.content.encode(body)
            }, afterResponse: { res in
                #expect(res.status == .created)
            })
        }
    }

    @Test func aPublicLinkShowsTheFileToAnyone() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let folder = try await client.folder("Lake House 2026")
            let photo = try await client.upload(Data("jpeg".utf8), name: "Lake sunset.jpg", in: folder.id)
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(folder.id), body: ShareTests.publicLink, expect: .created)

            // The page is the app; what it shows comes from the API, to anyone.
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("<div id=\"root\">"))
            }
            let page = try await WebJSON.link(app, link.token)
            #expect(page.status == .ok)
            #expect(page["kind"] as? String == "folder")
            #expect(page.body.contains("Lake sunset.jpg"))
            #expect(page.headers.first(name: "Referrer-Policy") == "no-referrer")
            let photoPage = try await WebJSON.link(app, link.token, item: photo.id)
            #expect(photoPage["kind"] as? String == "file")
            #expect((photoPage["crumbs"] as? [[String: Any]])?.first?["href"] as? String == "/files/\(link.token)")
            try await app.testing().test(.GET, "files/\(link.token)/download/\(photo.id.uuidString)") { res in
                #expect(res.status == .ok)
                #expect(res.body.string == "jpeg")
                #expect(res.headers.first(name: .contentDisposition)?.hasPrefix("attachment") == true)
            }
            // Something outside the link stays private.
            let other = try await client.upload(Data("secret".utf8), name: "diary.txt")
            try await app.testing().test(.GET, "files/\(link.token)/download/\(other.id.uuidString)") { res in
                #expect(res.status == .notFound)
            }
            let outside = try await WebJSON.link(app, link.token, item: other.id)
            #expect(outside.status == .notFound)
            #expect(outside.code == "notInLink")
            #expect(!outside.body.contains("diary"))
            #expect(try await client.status(.DELETE, Endpoint.link(link.id)) == .noContent)
            let revoked = try await WebJSON.link(app, link.token)
            #expect(revoked.status == .gone)
            #expect(revoked.code == "revoked")
            try await app.testing().test(.GET, "files/\(link.token)/download/\(photo.id.uuidString)") { res in
                #expect(res.status == .gone)
            }
        }
    }

    @Test func aPrivateLinkAsksForItsPassword() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("plans".utf8), name: "plans.pdf")
            let request = CreateShareLinkRequest(kind: .private, password: "boathouse", expiresInDays: nil, requireSignIn: false, allowDownload: true)
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: request, expect: .created)

            try await app.testing().test(.GET, "files/\(link.token)/download") { res in
                #expect(res.status == .seeOther)
                #expect(res.headers.first(name: .location) == "/files/\(link.token)")
            }
            // The page says nothing about the file until the password is in.
            let locked = try await WebJSON.link(app, link.token)
            #expect(locked.status == .unauthorized)
            #expect(locked.code == "needsPassword")
            #expect(!locked.body.contains("plans"))

            let unlock = "api/v1/web/links/\(link.token)/unlock"
            #expect(try await WebJSON.send(app, .POST, unlock, body: ["password": "boathouse"], webHeader: false).status == .forbidden)
            let wrong = try await WebJSON.send(app, .POST, unlock, body: ["password": "wrong one"])
            #expect(wrong.status == .unauthorized)
            #expect(wrong.code == "wrongPassword")
            var proof = ""
            try await app.testing().test(.POST, unlock, headers: ["X-Attic-Web": "1"], beforeRequest: { req in
                try req.content.encode(["password": "boathouse"], as: .json)
            }, afterResponse: { res in
                #expect(res.status == .noContent)
                let cookie = res.headers.setCookie?[SharePageController.cookieName(link.token)]
                #expect(cookie?.isHTTPOnly == true)
                #expect(cookie?.path == "/")
                proof = cookie?.string ?? ""
            })
            var headers = HTTPHeaders()
            headers.add(name: .cookie, value: "\(SharePageController.cookieName(link.token))=\(proof)")
            let unlocked = try await WebJSON.link(app, link.token, headers: headers)
            #expect(unlocked.status == .ok)
            #expect(unlocked["name"] as? String == "plans.pdf")
            try await app.testing().test(.GET, "files/\(link.token)/download", headers: headers) { res in
                #expect(res.status == .ok)
                #expect(res.body.string == "plans")
            }
        }
    }

    @Test func theAdminConsoleListsPeople() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "riley")
            let cookie = try await self.signIn(app)
            // Test requests come from no address at all, so they don't count as home.
            try await app.testing().test(.GET, "server", headers: self.cookieHeaders(cookie)) { res in
                #expect(res.status == .notFound)
            }
            try await app.settings.update { $0.remoteAdminAllowed = true }
            try await app.testing().test(.GET, "server", headers: self.cookieHeaders(cookie)) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("riley"))
            }
            for page in ["server/storage", "server/links", "server/health"] {
                try await app.testing().test(.GET, page, headers: self.cookieHeaders(cookie)) { res in
                    #expect(res.status == .ok, "\(page)")
                }
            }
        }
    }

    @Test func signInSettingsShowGoogleAndAppleOnTheSignInPage() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let cookie = try await self.signIn(app)
            try await app.testing().test(.GET, "login") { res in
                #expect(!res.body.string.contains("Sign in with Google"))
            }
            let before = try await WebJSON.get(app, "api/v1/web/account", headers: self.cookieHeaders(cookie))
            #expect(before.status == .ok)
            #expect(before["canConnectGoogle"] as? Bool == false)
            #expect(before["canConnectApple"] as? Bool == false)
            #expect(before["setUpHint"] as? Bool == true)
            try await app.settings.update {
                $0.remoteAdminAllowed = true
                $0.remoteURL = "https://files.example.com"
            }
            try await app.testing().test(.GET, "server/sign-in", headers: self.cookieHeaders(cookie)) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("https://files.example.com/auth/google/callback"))
            }
            var headers = self.cookieHeaders(cookie)
            headers.add(name: "Sec-Fetch-Site", value: "same-origin")
            try await app.testing().test(.POST, "server/sign-in", headers: headers, beforeRequest: { req in
                try req.content.encode([
                    "appleInApps": "on", "appleServicesID": "com.example.attic.web",
                    "googleClientID": "client.apps.googleusercontent.com", "googleClientSecret": "shh",
                ], as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.status == .seeOther)
            })
            let saved = try await app.settings.current().signIn
            #expect(saved?.googleClientID == "client.apps.googleusercontent.com")
            #expect(try saved?.sealedGoogleClientSecret.map { try app.identity.open($0) } == "shh")
            try await app.testing().test(.GET, "login") { res in
                #expect(res.body.string.contains("Sign in with Google"))
                #expect(res.body.string.contains("Sign in with Apple"))
            }
            let after = try await WebJSON.get(app, "api/v1/web/account", headers: self.cookieHeaders(cookie))
            #expect(after["canConnectGoogle"] as? Bool == true)
            #expect(after["canConnectApple"] as? Bool == true)
        }
    }

    @Test func theAdminConsoleSetsAPassword() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let member = try await TestClient.member(app, username: "riley")
            let cookie = try await self.signIn(app)
            try await app.settings.update { $0.remoteAdminAllowed = true }
            let page = "server/users/\(member.tokens.user.id)/password"
            try await app.testing().test(.GET, page, headers: self.cookieHeaders(cookie)) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("Sign out their device"))
            }
            var headers = self.cookieHeaders(cookie)
            headers.add(name: "Sec-Fetch-Site", value: "same-origin")
            try await app.testing().test(.POST, page, headers: headers, beforeRequest: { req in
                try req.content.encode(["password": "a brand new password", "confirm": "something else"], as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.status == .badRequest)
                #expect(res.body.string.contains("don&#39;t match") || res.body.string.contains("don't match"))
            })
            try await app.testing().test(.POST, page, headers: headers, beforeRequest: { req in
                try req.content.encode(["password": "a brand new password", "confirm": "a brand new password", "signOutDevices": "on"],
                                       as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.status == .seeOther)
            })
            _ = try await TestClient.login(app, username: "riley", password: "a brand new password")
            try await app.testing().test(.GET, "server/people/\(member.tokens.user.id)?saved=password", headers: self.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("password is set"))
                #expect(res.body.string.contains("Set Password"))
            }
        }
    }

    @Test func staticFilesAreRevalidated() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "js/main.js") { res in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == "no-cache")
            }
        }
    }

    @Test func privateAddressesCountAsHome() {
        for ip in ["192.168.1.40", "10.0.0.2", "172.20.1.1", "100.101.102.103", "127.0.0.1", "fd12::1"] {
            #expect(Web.isPrivateAddress(ip), "\(ip)")
        }
        for ip in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "2606:4700::1"] {
            #expect(!Web.isPrivateAddress(ip), "\(ip)")
        }
    }
}
