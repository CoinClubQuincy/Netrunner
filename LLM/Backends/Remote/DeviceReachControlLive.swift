import Foundation

// App-only live wiring for DeviceReachControl: resolves the live gateway root for a paired Mac via
// LAN discovery (BindingStore + LANConnectionManager). Kept out of the standalone-test set so the
// pure codec (ReachControlInput) stays dependency-light.

extension DeviceReachControl {
    static func live() -> DeviceReachControl {
        DeviceReachControl(rootFor: { macID in
            guard let binding = BindingStore().binding(macID: macID) else { return nil }
            return await LANConnectionManager().liveRoot(for: binding)
        })
    }
}
