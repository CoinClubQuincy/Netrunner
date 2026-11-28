import Foundation

@main
enum StellaAPIFieldTests {
    static func check(_ good: Bool, _ label: String) {
        guard good else { FileHandle.standardError.write(Data(("FAIL " + label + "\n").utf8)); exit(1) }
    }
    static func rejects(_ label: String, _ run: () throws -> Void) {
        do { try run(); check(false, label) } catch { print("PASS " + label) }
    }
    static func main() throws {
        let template = #"{"title":"sample","count":2,"enabled":true,"fixed":{"category":"note"}}"#
        let keys = ["title","count","enabled"]
        let types = try StellaAPIFields.validate(keys, template: template, method: "POST")
        check(types == ["title":"string","count":"number","enabled":"boolean"], "types")
        let result = try StellaAPIFields.render(template: template, method: "POST", allowed: keys,
            arguments: #"{"title":"new note","count":3,"enabled":false}"#)
        let obj = try StellaAPIFields.object(result)
        check(obj["title"] as? String == "new note", "string")
        check((obj["fixed"] as? [String:String])?["category"] == "note", "fixed fields preserved")
        check(obj["enabled"] as? Bool == false, "boolean")
        check(obj["count"] as? Int == 3, "number")
        rejects("unexpected field") { _ = try StellaAPIFields.render(template: template, method: "POST", allowed: keys, arguments: #"{"title":"x","count":3,"enabled":true,"url":"bad"}"#) }
        rejects("missing field") { _ = try StellaAPIFields.render(template: template, method: "POST", allowed: keys, arguments: #"{"title":"x"}"#) }
        rejects("wrong type") { _ = try StellaAPIFields.render(template: template, method: "POST", allowed: keys, arguments: #"{"title":"x","count":true,"enabled":true}"#) }
        rejects("nested injection") { _ = try StellaAPIFields.render(template: template, method: "POST", allowed: keys, arguments: #"{"title":{"x":1},"count":3,"enabled":true}"#) }
        rejects("nested template field") { _ = try StellaAPIFields.validate(["fixed"], template: template, method: "POST") }
        rejects("get parameters") { _ = try StellaAPIFields.validate(keys, template: template, method: "GET") }
        rejects("duplicate keys") { _ = try StellaAPIFields.validate(["title","title"], template: template, method: "POST") }
        rejects("omitted arguments") { _ = try StellaAPIFields.render(template: template, method: "POST", allowed: keys, arguments: nil) }
        rejects("unconfigured parameters") { _ = try StellaAPIFields.render(template: template, method: "POST", allowed: [], arguments: "{}") }
        rejects("oversize string") { _ = try StellaAPIFields.render(template: template, method: "POST", allowed: ["title"], arguments: "{\"title\":\"" + String(repeating: "a", count: 501) + "\"}") }
        check(try! StellaAPIFields.render(template: template, method: "POST", allowed: [], arguments: nil) == template, "fixed operation unchanged")
        print("PASS Stella API parameter contract")
    }
}
