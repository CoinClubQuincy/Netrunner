# NetRunner mobile integration: Arc gateway v1

NetRunner retains its native PhoneClaw-derived tools and on-device inference. Arc remains a separate service with its own registry, authentication, policies and ledger. No Arc implementation, private hostnames, credentials or code are embedded here.

This milestone adds an optional read-only system-status skill, an HTTPS adapter, Keychain storage, and a separate Arc configuration section inside the existing remote connection screen. It does not change inference providers. Arc must be configured independently with a TLS endpoint reachable over the authorized LAN or tailnet. No HTTP, redirects, default endpoint, cloud fallback, or generic command endpoint. Disable the Arc switch for no remote Arc requests; use airplane mode for complete device network isolation. This switch does not disable other upstream network features.

Protocol: GET /v1/status, Authorization: Bearer <gateway credential>, JSON envelope schema netrunner.arc/v1, ok true, capability system.status, result object with ok true. No request body. The mobile credential is distinct from the server-side Arc session.

Setup: build and sign in Xcode; open Mac Remote settings, configure the Arc HTTPS origin and gateway credential, save, then explicitly enable. Ask "Check Arc status." The response is a raw structured observation in this proof of concept. A trusted TLS proxy and Arc-side adapter must exist first. The mobile app is not yet independently audited or built on a physical phone.

Acceptance: build and test the skill registration and routing, TLS failures, wrong tokens, redirects, disabled state, expired server sessions, disconnected LAN and tailnet access, and verify the underlying Arc ledger. No real host credentials should be committed. More tools require reviewed capability contracts, not arbitrary model-generated shell commands.
