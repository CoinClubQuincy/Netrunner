import Foundation

// App-only live wiring for DeviceACP: resolves the live gateway root for a paired Mac via LAN
// discovery (BindingStore + LANConnectionManager). Kept out of the standalone-test set so the pure
// ACP core/client stay dependency-light.

extension DeviceACP {
    static func live() -> DeviceACP {
        DeviceACP(rootFor: { macID in
            guard let binding = BindingStore().binding(macID: macID) else { return nil }
            return await LANConnectionManager().liveRoot(for: binding)
        })
    }
}
