import SwiftUI
import SceneKit
import HouseScanCore
#if canImport(RoomPlan)
import ARKit

/// The camera with every part of the room that has no photograph marked on it.
///
/// Marks disappear as they are photographed, which says where to point better than any
/// sentence could.
struct PhotoRoundView: UIViewRepresentable {
    let controller: ScanController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = controller.arSession
        view.delegate = context.coordinator
        view.scene.rootNode.addChildNode(context.coordinator.room)
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {
        context.coordinator.show(controller.coverage?.patches ?? [])
    }

    static func dismantleUIView(_ view: ARSCNView, coordinator: Coordinator) {
        coordinator.stop()
        // The session outlives this view and must not be paused along with it.
        view.session = ARSession()
    }

    @MainActor
    final class Coordinator: NSObject, ARSCNViewDelegate {
        let room = SCNNode()
        private let controller: ScanController
        private var marks: [Int: SCNNode] = [:]
        private var following: Task<Void, Never>?

        init(controller: ScanController) {
            self.controller = controller
            super.init()
            // Where the room is depends on an anchor, which ARKit goes on correcting.
            following = Task { [weak self] in
                while !Task.isCancelled {
                    self?.follow()
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }

        func stop() { following?.cancel() }

        private func follow() {
            guard let move = controller.roomFromWorld?.rigidInverse else {
                room.isHidden = true
                return
            }
            room.isHidden = false
            room.simdTransform = simd_float4x4(
                SIMD4(SIMD3<Float>(move.xAxis), 0), SIMD4(SIMD3<Float>(move.yAxis), 0),
                SIMD4(SIMD3<Float>(move.zAxis), 0), SIMD4(SIMD3<Float>(move.translation), 1))
        }

        func show(_ patches: [PhotoCoverage.Patch]) {
            for patch in patches {
                if patch.isSeen {
                    guard let mark = marks.removeValue(forKey: patch.id) else { continue }
                    mark.runAction(.sequence([.fadeOut(duration: 0.4), .removeFromParentNode()]))
                } else if marks[patch.id] == nil {
                    let mark = Self.mark(patch.corners)
                    marks[patch.id] = mark
                    room.addChildNode(mark)
                }
            }
        }

        private static func mark(_ corners: [Point3]) -> SCNNode {
            let geometry = SCNGeometry(
                sources: [SCNGeometrySource(vertices: corners.map { SCNVector3($0.x, $0.y, $0.z) })],
                elements: [SCNGeometryElement(
                    indices: [0, 1, 2, 0, 2, 3] as [UInt16], primitiveType: .triangles)])
            let material = SCNMaterial()
            material.diffuse.contents = UIColor(Theme.needsWork)
            material.lightingModel = .constant
            material.isDoubleSided = true
            material.writesToDepthBuffer = false
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.opacity = 0.45
            return node
        }
    }
}

private extension SIMD3 where Scalar == Float {
    init(_ p: Point3) { self.init(Float(p.x), Float(p.y), Float(p.z)) }
}
#endif
