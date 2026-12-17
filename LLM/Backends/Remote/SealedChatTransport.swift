import Foundation

// MARK: - Device-side sealed chat transport (pillar 5 · step 3 helper)
//
// Runs one /v1/chat/completions request over the HPKE-sealed GatewayClient channel and parses its
// framed reply into the SAME token stream the plain path yields (via NetRunnerStreamUpdate), so a
// call site can switch transport without changing how tokens are consumed or validated.
//
// `onToken` is invoked for each non-empty token as it arrives and may throw to abort the stream
// (the caller uses this to re-run its per-token boundary/revocation checks). GatewayClient.stream
// is fail-closed: it strips and verifies the sealed ResponseHead, yields only body frames on a 200
// inner status, throws .rejected otherwise, and throws .truncated if the final frame never arrived.
//
// Additive: NOT yet wired into RemoteInferenceService.runGeneration (that call-site migration,
// with its admission/revocation/StellaAppLock guards, is the next increment). Compile-verified;
// physical device <-> Mac streaming remains outstanding for acceptance per the spec.
enum SealedChatTransport {
    /// Stream a sealed chat completion. `body` is the same OpenAI-compatible JSON the plain path
    /// builds; `provider` selects the SSE dialect for NetRunnerStreamUpdate parsing. Throws if the
    /// sealed channel is unavailable, the reply is rejected/truncated, or `onToken` throws.
    static func stream(root: URL, credentials: GatewayCredentials,
                       provider: NetRunnerSetupProvider, body: Data,
                       onToken: (String) throws -> Void) async throws {
        let client = GatewayClient(root: root, credentials: credentials)
        var finished = false
        var chunkCount = 0
        for try await frame in client.stream("POST", "/v1/chat/completions", body: body) {
            let text = String(decoding: frame, as: UTF8.self)
            for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
                let update = try NetRunnerStreamUpdate.parse(String(raw), provider: provider)
                if let content = update.text, !content.isEmpty {
                    chunkCount += 1
                    try onToken(content)
                }
                if update.finished { finished = true; break }
            }
            if finished { break }
        }
        try NetRunnerStreamUpdate.validateCompletion(finished: finished, chunkCount: chunkCount)
    }
}
