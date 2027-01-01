import Foundation

// Other Apple devices see the same facts. The layout can change.
// FaceTime stays off unless a later capability says the platform allows it.

enum AppleSurface: String, Equatable, Sendable, CaseIterable {
    case pad
    case car
    case watch
    case buds
    case mac
}

struct SurfaceProjection: Equatable, Sendable {
    var surface: AppleSurface
    var fact: String
    var layout: String
    var faceTime: Bool
}

enum StellaDeviceSurface {
    static let order: [AppleSurface] = [.pad, .car, .watch, .buds, .mac]

    static func project(fact: String, onto surface: AppleSurface) -> SurfaceProjection {
        let layout: String
        switch surface {
        case .pad: layout = "wide"
        case .car: layout = "short"
        case .watch: layout = "glance"
        case .buds: layout = "spoken"
        case .mac: layout = "window"
        }
        return SurfaceProjection(surface: surface, fact: fact, layout: layout, faceTime: false)
    }
}
