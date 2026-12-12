@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting

@Suite struct MarkdownTests {
    @Test func rendersTheCommonPieces() {
        let html = MarkdownHTML.render("""
        # Lake House

        Bring **sunscreen**, *hats* and `bug spray`.

        - [x] Book the cabin
        - [ ] Pack kayaks

        | Day | Plan |
        |:----|-----:|
        | Fri | Drive |

        > Back by Sunday.

        ```swift
        let trip = "fun"
        ```

        [Map](https://maps.example.com/lake)
        """)
        #expect(html.contains("<h1>Lake House</h1>"))
        #expect(html.contains("<strong>sunscreen</strong>"))
        #expect(html.contains("<em>hats</em>"))
        #expect(html.contains("<code>bug spray</code>"))
        #expect(html.contains("<ul class=\"md-tasks\">"))
        #expect(html.contains("<input type=\"checkbox\" checked disabled> Book the cabin"))
        #expect(html.contains("<th style=\"text-align:left\">Day</th>"))
        #expect(html.contains("<td style=\"text-align:right\">Drive</td>"))
        #expect(html.contains("<blockquote>"))
        #expect(html.contains("<span class=\"md-lang\">swift</span><code>let trip = &quot;fun&quot;\n</code>"))
        #expect(html.contains("<a href=\"https://maps.example.com/lake\" target=\"_blank\" rel=\"noopener noreferrer nofollow\">Map</a>"))
    }

    @Test func nothingInTheFileCanRunOrLoad() {
        let html = MarkdownHTML.render("""
        <script>alert(1)</script>

        Hello <img src=x onerror=alert(2)> there

        [click](javascript:alert(3)) [data](data:text/html,hi) [local](/admin)

        ![tracker](https://evil.example.com/pixel.gif)

        [x](https://ok.example.com/"onmouseover="alert(4))
        """)
        #expect(!html.contains("<script"))
        #expect(!html.contains("<img"))
        #expect(html.contains("&lt;script&gt;"))
        #expect(!html.contains("javascript:"))
        #expect(!html.contains("href=\"data:"))
        #expect(!html.contains("href=\"/admin\""))
        #expect(!html.contains("evil.example.com"))
        #expect(html.contains("<span class=\"md-image\""))
        #expect(!html.contains("\"onmouseover"))
    }

    @Test func theFilePageShowsMarkdownRendered() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let notes = try await client.upload(Data("# Packing\n\n- Sunscreen <b>\n".utf8), name: "Trip.md")
            let web = WebTests()
            let cookie = try await web.signIn(app)
            try await app.testing().test(.GET, "item/\(notes.id.uuidString)", headers: web.cookieHeaders(cookie)) { res in
                let body = res.body.string
                #expect(body.contains("stage-markdown"))
                #expect(body.contains("<h1>Packing</h1>"))
                #expect(body.contains("<li>Sunscreen <code>&lt;b&gt;</code></li>"))
                #expect(body.contains("<pre class=\"md-source\"># Packing"))
            }
        }
    }
}
