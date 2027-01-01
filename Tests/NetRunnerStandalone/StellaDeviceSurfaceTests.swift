import Foundation

@main
struct StellaDeviceSurfaceTests {
    static func main() {
        precondition(StellaDeviceSurface.order == [.pad, .car, .watch, .buds, .mac], "device order")
        let fact = "Review is waiting."
        for surface in StellaDeviceSurface.order {
            let view = StellaDeviceSurface.project(fact: fact, onto: surface)
            precondition(view.fact == fact, "each surface keeps the same fact")
            precondition(view.faceTime == false, "FaceTime stays off until the platform allows it")
        }
        precondition(StellaDeviceSurface.project(fact: fact, onto: .watch).layout == "glance", "watch uses a glance")
        precondition(StellaDeviceSurface.project(fact: fact, onto: .buds).layout == "spoken", "buds use speech")
        print("StellaDeviceSurfaceTests passed")
    }
}
