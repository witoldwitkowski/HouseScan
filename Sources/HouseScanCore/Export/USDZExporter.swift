import Foundation

/// Writes the corrected model as USDZ, for Quick Look and Reality Composer.
///
/// The geometry is built from the canonical model rather than re-exported from RoomPlan, so
/// what opens in Quick Look is the corrected house, not the raw scan. RoomPlan's own
/// `CapturedRoom.export(to:)` is still available in the app for the untouched capture.
///
/// The file is written as USDA text inside a USDZ container. USDA is readable, so a wrong
/// number can be found by eye, and it avoids depending on a binary writer whose output could
/// not be checked in a unit test.
public struct USDZExporter: Sendable {
    public var builder: MeshBuilder
    /// Metres per USD unit. USD convention is metres, which is what the model stores.
    public var metresPerUnit: Double

    public init(builder: MeshBuilder = MeshBuilder(), metresPerUnit: Double = 1.0) {
        self.builder = builder
        self.metresPerUnit = metresPerUnit
    }

    /// Builds the whole project: one Xform per level, with the named groups inside it.
    public func usda(for project: Project, includeFurniture: Bool) -> String {
        var builder = self.builder
        builder.includeFurniture = includeFurniture

        var out = """
        #usda 1.0
        (
            defaultPrim = "\(MeshBuilder.slug(project.name))"
            metersPerUnit = \(format(metresPerUnit))
            upAxis = "Y"
            doc = "\(AppInfo.name): \(escape(project.name)), corrected model"
        )

        def Xform "\(MeshBuilder.slug(project.name))" (
            kind = "component"
        )
        {

        """

        for level in project.levels {
            let levelName = MeshBuilder.slug(level.name)
            out += "    def Xform \"\(levelName)\"\n    {\n"
            out += "        custom string info:elevation = \"\(format(level.elevation)) m\"\n"
            for group in builder.groups(for: level) {
                out += "        def Scope \"\(MeshBuilder.slug(group.name))\"\n        {\n"
                for mesh in group.meshes where !mesh.isEmpty {
                    out += prim(mesh, indent: "            ")
                }
                out += "        }\n"
            }
            out += "    }\n"
        }

        out += "}\n"
        return out
    }

    func prim(_ mesh: Mesh, indent: String) -> String {
        let points = mesh.positions
            .map { "(\(format($0.x)), \(format($0.y)), \(format($0.z)))" }
            .joined(separator: ", ")
        let counts = mesh.faces.map { String($0.count) }.joined(separator: ", ")
        let indices = mesh.faces.flatMap { $0 }.map(String.init).joined(separator: ", ")
        let extent = Self.extent(of: mesh.positions)

        return """
        \(indent)def Mesh "\(mesh.name)"
        \(indent){
        \(indent)    uniform bool doubleSided = 1
        \(indent)    float3[] extent = [\(extent)]
        \(indent)    int[] faceVertexCounts = [\(counts)]
        \(indent)    int[] faceVertexIndices = [\(indices)]
        \(indent)    point3f[] points = [\(points)]
        \(indent)    uniform token subdivisionScheme = "none"
        \(indent)}

        """
    }

    static func extent(of points: [Point3]) -> String {
        guard let first = points.first else { return "(0, 0, 0), (0, 0, 0)" }
        var lo = first, hi = first
        for p in points {
            lo = Point3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z))
            hi = Point3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z))
        }
        func f(_ v: Double) -> String { String(format: "%.4f", v) }
        return "(\(f(lo.x)), \(f(lo.y)), \(f(lo.z))), (\(f(hi.x)), \(f(hi.y)), \(f(hi.z)))"
    }

    func format(_ v: Double) -> String {
        // Four decimals is a tenth of a millimetre: well past what the model can claim.
        var s = String(format: "%.4f", v)
        if s == "-0.0000" { s = "0.0000" }
        return s
    }

    func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// The finished `.usdz`.
    public func usdz(for project: Project, includeFurniture: Bool = true) -> Data {
        let text = usda(for: project, includeFurniture: includeFurniture)
        // USDZ requires the first entry to be the USD file, uncompressed and 64-byte aligned.
        return ZipWriter.usdz.archive([
            ZipWriter.Entry(path: "\(MeshBuilder.slug(project.name)).usda", text: text)
        ])
    }
}
