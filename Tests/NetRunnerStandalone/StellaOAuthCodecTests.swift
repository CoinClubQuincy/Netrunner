import Foundation
@main
enum StellaOAuthCodecTests {
    static func check(_ condition: Bool, _ label: String) {
        guard condition else { print("FAIL: " + label); exit(1) }
        print("PASS: " + label)
    }
    static func rejects(_ label: String, _ work: () throws -> Void) {
        do { try work(); check(false, label) } catch { check(true, label) }
    }
    static func main() throws {
        let id = UUID()
        let config = StellaOAuthConfig(profileID: id, resource: "https://mcp.example.test/mcp",
            issuer: "https://auth.example.test", authorization: "https://auth.example.test/authorize",
            token: "https://auth.example.test/token", clientID: "native-app", scope: "read")
        try StellaOAuthCodec.validate(config)
        let url = try StellaOAuthCodec.authorizationURL(config, state: "test-state", challenge: "challenge")
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        check(q.contains(URLQueryItem(name: "code_challenge_method", value: "S256")), "PKCE method")
        check(q.contains(URLQueryItem(name: "resource", value: config.resource)), "resource binding")
        check(q.contains(URLQueryItem(name: "redirect_uri", value: StellaOAuthCodec.redirect)), "redirect binding")
        let plus = try StellaOAuthCodec.authorizationURL(config, state: "test+state", challenge: "challenge")
        check(plus.absoluteString.contains("state=test%2Bstate"), "literal plus encoded")
        let redirect = StellaOAuthCodec.redirect
        let valid = URL(string: redirect + "?code=abc&state=test-state")!
        check(try StellaOAuthCodec.callbackCode(valid, state: "test-state", issuer: config.issuer) == "abc", "exact callback")
        rejects("wrong state") { _ = try StellaOAuthCodec.callbackCode(valid, state: "different", issuer: config.issuer) }
        rejects("duplicate state") { _ = try StellaOAuthCodec.callbackCode(URL(string: redirect + "?code=x&state=test-state&state=bad")!, state: "test-state", issuer: config.issuer) }
        rejects("wrong callback path") { _ = try StellaOAuthCodec.callbackCode(URL(string: StellaOAuthCodec.callbackScheme + ":/other?code=x&state=test-state")!, state: "test-state", issuer: config.issuer) }
        rejects("wrong issuer") { _ = try StellaOAuthCodec.callbackCode(URL(string: redirect + "?code=x&state=test-state&iss=https://bad.test")!, state: "test-state", issuer: config.issuer) }
        rejects("non-HTTPS") { _ = try StellaOAuthCodec.https("http://auth.example.test") }
        rejects("credentials in URL") { _ = try StellaOAuthCodec.https("https://user:pass@auth.example.test") }
        let wrong = StellaOAuthConfig(profileID: id, resource: config.resource, issuer: config.issuer,
            authorization: config.authorization, token: "https://other.test/token", clientID: config.clientID, scope: "")
        rejects("foreign token origin") { try StellaOAuthCodec.validate(wrong) }
        check(String(decoding: StellaOAuthCodec.form([("code", "a+b &é")]), as: UTF8.self) == "code=a%2Bb+%26%C3%A9", "form encoding")
        let data = Data(#"{"token_type":"Bearer","access_token":"sample","expires_in":60,"refresh_token":"new"}"#.utf8)
        let now = Date(timeIntervalSince1970: 100)
        let token = try StellaOAuthCodec.token(data, previousRefresh: "old", now: now)
        check(token.refresh == "new" && token.expires.timeIntervalSince1970 == 160, "rotated refresh and expiry")
        let next = try StellaOAuthCodec.token(Data(#"{"token_type":"bearer","access_token":"next","expires_in":30}"#.utf8), previousRefresh: "new", now: now)
        check(next.refresh == "new", "retained refresh when omitted")
        rejects("boolean expiry") { _ = try StellaOAuthCodec.token(Data(#"{"token_type":"Bearer","access_token":"x","expires_in":true}"#.utf8)) }
        rejects("unsupported token type") { _ = try StellaOAuthCodec.token(Data(#"{"token_type":"DPoP","access_token":"x","expires_in":60}"#.utf8)) }
        rejects("injected header") { _ = try StellaOAuthCodec.token(Data(#"{"token_type":"Bearer","access_token":"x\nbad","expires_in":60}"#.utf8)) }
        rejects("invalid expiration") { _ = try StellaOAuthCodec.token(Data(#"{"token_type":"Bearer","access_token":"x","expires_in":0}"#.utf8)) }
        rejects("duplicate code") { _ = try StellaOAuthCodec.callbackCode(URL(string: redirect + "?code=x&code=y&state=test-state")!, state: "test-state", issuer: config.issuer) }
        print("PASS: Stella OAuth codec")
    }
}
