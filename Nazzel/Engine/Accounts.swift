import Foundation
import WebKit

/// Sign-ins for sites that hide videos from visitors (Instagram, Facebook, ...).
///
/// You sign in inside the app's own browser; its cookies are written to
/// cookies.txt in the Netscape format yt-dlp reads. Nothing leaves the phone.
struct Site: Identifiable, Hashable {
    let id: String
    let name: String
    let loginURL: URL
    /// Cookie domains that belong to the site.
    let domains: [String]
    /// A cookie that only exists while signed in.
    let sessionCookie: String

    static let all: [Site] = [
        Site(id: "instagram", name: "Instagram", loginURL: URL(string: "https://www.instagram.com/accounts/login/")!,
             domains: ["instagram.com"], sessionCookie: "sessionid"),
        Site(id: "facebook", name: "Facebook", loginURL: URL(string: "https://m.facebook.com/login/")!,
             domains: ["facebook.com"], sessionCookie: "c_user"),
        Site(id: "tiktok", name: "TikTok", loginURL: URL(string: "https://www.tiktok.com/login")!,
             domains: ["tiktok.com"], sessionCookie: "sessionid"),
        Site(id: "x", name: "X (Twitter)", loginURL: URL(string: "https://x.com/i/flow/login")!,
             domains: ["x.com", "twitter.com"], sessionCookie: "auth_token"),
        Site(id: "youtube", name: "YouTube",
             loginURL: URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F")!,
             domains: ["youtube.com", "google.com"], sessionCookie: "LOGIN_INFO")
    ]
}

@MainActor
enum CookieJar {
    static var file: URL { AppPaths.shared.data.appendingPathComponent("cookies.txt") }
    static let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private static var store: WKHTTPCookieStore { WKWebsiteDataStore.default().httpCookieStore }

    static func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
    }

    private static func belongs(_ cookie: HTTPCookie, to site: Site) -> Bool {
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return site.domains.contains { domain == $0 || domain.hasSuffix("." + $0) }
    }

    static func isSignedIn(_ site: Site) async -> Bool {
        await allCookies().contains { belongs($0, to: site) && $0.name == site.sessionCookie }
    }

    static func signOut(_ site: Site) async {
        for cookie in await allCookies() where belongs(cookie, to: site) {
            await withCheckedContinuation { continuation in
                store.delete(cookie) { continuation.resume() }
            }
        }
        await export()
    }

    /// Writes every cookie of the in-app browser to cookies.txt for yt-dlp.
    static func export() async {
        var lines = ["# Netscape HTTP Cookie File", "# Written by Nazzel for yt-dlp", ""]
        for cookie in await allCookies() {
            let domain = cookie.domain
            let subdomains = domain.hasPrefix(".") ? "TRUE" : "FALSE"
            let expires = Int(cookie.expiresDate?.timeIntervalSince1970 ?? 0)
            let value = cookie.value.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            lines.append([domain, subdomains, cookie.path, cookie.isSecure ? "TRUE" : "FALSE", String(expires), cookie.name, value]
                .joined(separator: "\t"))
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}
