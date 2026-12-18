#if DEBUG && targetEnvironment(simulator)
import Foundation

// DEBUG + simulator-only functional self-test of the native IML validator (NetRunnerIML),
// exercising each shared-model rule from the public spec against compact fixtures. Surfaced on the
// lock terminal as an "IML" line under -NRIMLSelfTest YES.
//
// NOTE: these are compact fixtures authored to exercise one rule each. Running the full public
// conformance vector suite (bundled as resources) — and the deferred E_DIGEST / binding checks —
// is a follow-up increment; this proves the structural validator itself works end to end in-sim.
enum NetRunnerIMLSelfTest {
    struct Outcome { let ok: Bool; let summary: String }
    struct Case { let name: String; let json: String; let expect: IMLCode? }   // nil == must be valid

    // A minimal valid iml/1 document used as the base for the negative cases.
    static let validDoc = """
    {"document":{"schema":"iml/1","id":"t.ok","version":"1.0.0","title":"T",
    "bindings":{"api":{"kind":"openapi","server":"https://x.example","spec":{"inline":{"openapi":"3.0.0","info":{"title":"x","version":"1.0.0"},"paths":{"/op":{"get":{"operationId":"op","parameters":[{"name":"amount","in":"query"}]}}}}}}},
    "root":"root","objects":{
    "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":["f"]},
    "f":{"type":"form","purpose":"f","accessibility":{"label":"F"},"children":["amt","go"]},
    "amt":{"type":"field","purpose":"a","accessibility":{"label":"A"},"field":{"name":"amt","inputType":"amount","decimals":18}},
    "go":{"type":"action","purpose":"g","accessibility":{"label":"G"},"action":{"binding":"api","operation":"op","effect":"read","inputs":{"amount":{"field":"amt"}}}}
    }}}
    """

    static let cases: [Case] = [
        Case(name: "valid", json: validDoc, expect: nil),

        // Execution key refused at any depth (inside an object, normal context).
        Case(name: "forbidden-key", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":[],"script":"alert(1)"}
        }}}
        """, expect: .E_FORBIDDEN_KEY),

        // An object literally named "script" is allowed (authored key inside objects).
        Case(name: "authored-script-ok", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":["script"]},
        "script":{"type":"text","purpose":"t","accessibility":{"label":"S"}}
        }}}
        """, expect: nil),

        // Link that is not https/ipfs.
        Case(name: "url-scheme", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T","homepage":"javascript:alert(1)",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":[]}
        }}}
        """, expect: .E_URL_SCHEME),

        // Containment loop.
        Case(name: "cycle", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":["a"]},
        "a":{"type":"group","purpose":"a","accessibility":{"label":"A"},"children":["b"]},
        "b":{"type":"group","purpose":"b","accessibility":{"label":"B"},"children":["a"]}
        }}}
        """, expect: .E_CYCLE),

        // Unreachable object.
        Case(name: "orphan", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":[]},
        "lost":{"type":"text","purpose":"t","accessibility":{"label":"L"}}
        }}}
        """, expect: .E_ORPHAN),

        // Child id that does not exist.
        Case(name: "unknown-child", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":["ghost"]}
        }}}
        """, expect: .E_UNKNOWN_CHILD),

        // Root names something that does not exist.
        Case(name: "root-missing", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"nope","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":[]}
        }}}
        """, expect: .E_ROOT),

        // amount field without decimals.
        Case(name: "amount-no-decimals", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":["amt"]},
        "amt":{"type":"field","purpose":"a","accessibility":{"label":"A"},"field":{"name":"amt","inputType":"amount"}}
        }}}
        """, expect: .E_OBJECT_SHAPE),

        // Two fields sharing a name.
        Case(name: "duplicate-field", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":["a","b"]},
        "a":{"type":"field","purpose":"a","accessibility":{"label":"A"},"field":{"name":"dup","inputType":"text"}},
        "b":{"type":"field","purpose":"b","accessibility":{"label":"B"},"field":{"name":"dup","inputType":"text"}}
        }}}
        """, expect: .E_DUPLICATE_FIELD),

        // Action binding that does not exist.
        Case(name: "unknown-binding", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":["go"]},
        "go":{"type":"action","purpose":"g","accessibility":{"label":"G"},"action":{"binding":"nope","operation":"op","effect":"read","inputs":{}}}
        }}}
        """, expect: .E_UNKNOWN_BINDING),

        // Action input references a field id that is not a field.
        Case(name: "unknown-field", json: """
        {"document":{"schema":"iml/1","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":["go"]},
        "go":{"type":"action","purpose":"g","accessibility":{"label":"G"},"action":{"binding":"api","operation":"op","effect":"read","inputs":{"x":{"field":"ghost"}}}}
        }}}
        """, expect: .E_UNKNOWN_FIELD),

        // Unknown schema kind.
        Case(name: "schema-kind", json: """
        {"document":{"schema":"bogus/9","id":"t.x","version":"1.0.0","title":"T",
        "bindings":{"api":{"kind":"openapi","server":"https://x","spec":{"inline":{}}}},
        "root":"root","objects":{
        "root":{"type":"workspace","purpose":"r","accessibility":{"label":"R"},"children":[]}
        }}}
        """, expect: .E_SCHEMA_KIND),
    ]

    static func run() -> Outcome {
        for c in cases {
            let result = NetRunnerIML.validate(Data(c.json.utf8))
            if let expected = c.expect {
                if result.isValid || !result.contains(expected) {
                    return Outcome(ok: false, summary: "FAIL \(c.name)")
                }
            } else if !result.isValid {
                return Outcome(ok: false, summary: "FAIL \(c.name):\(result.codes.map { $0.rawValue }.joined(separator: ","))")
            }
        }
        return Outcome(ok: true, summary: "IML PASS \(cases.count)")
    }
}
#endif
