#global private

using Core, Core.Math

func primitiveOf(typeName, body: string)->Primitive
{
    let scene = expect sceneOfUsda(Format.toString("def % \"Body\" { % }", typeName, body))
    Swag.require(scene.ignoredExtensions.isEmpty() and
                 scene.meshes.count == 1 and
                 scene.meshes[0].primitives.count == 1)
    return scene.meshes[0].primitives[0]
}

func requireReason(typeName, body, reason: string, location = #callerlocation)
{
    var error: Swag.Error
    discard catch sceneOfUsda(Format.toString("def % \"Body\" { % }", typeName, body)) into error
    let message = Errors.message(error.value())
    Swag.require(error.value() is Errors.InvalidFormatError and Utf8.contains(message, reason), message, location)
}

// A quarter of a cylinder of radius 2 along Z.
const Arc = #stringof("""int uVertexCount = 3
                         int vVertexCount = 2
                         int uOrder = 3
                         int vOrder = 2
                         double[] uKnots = [0, 0, 0, 1, 1, 1]
                         double[] vKnots = [0, 0, 1, 1]
                         point3f[] points = [(2, 0, 0), (2, 2, 0), (0, 2, 0), (2, 0, 1), (2, 2, 1), (0, 2, 1)]
                         double[] pointWeights = [1, 0.70710678118654752, 1, 1, 0.70710678118654752, 1]
                         """)

// Returns the arc with `by` in the place of `what`.
func arcWith(what, by: string)->String
{
    var result = String.from(Arc)
    result.replace(what, by)
    return result
}

// A rational patch follows the exact surface, its primvars follow it, and its orientation turns it.
#test
{
    const Colors = """color3f[] primvars:displayColor = [(0, 0, 0), (0, 0, 0), (0, 0, 0), (1, 0, 0), (1, 0, 0), (1, 0, 0)] ( interpolation = "vertex" )
                      """
    for isLeftHanded in [false, true]
    {
        let primitive = primitiveOf("NurbsPatch", Format.toString("% % %", Arc, Colors, isLeftHanded ? "uniform token orientation = \"leftHanded\"" : ""))
        Swag.require(primitive.positions.count == 10 and
                     primitive.triangleCount() == 8 and
                     facesOutward(ref primitive))
        for position, index in primitive.positions
        {
            let radial = Vector3{position.x / 2, position.y / 2, 0}
            Swag.require(Math.abs(radial.length() - 1) < 1e-5)
            Swag.require(primitive.normals[index].isEqualEpsilon(isLeftHanded ? radial * -1 : radial, 1e-5))
            Swag.require(Math.abs(primitive.colors[index].x - position.z) < 1e-5)
        }
    }

    // The range cuts it, down to half its height here.
    let half = primitiveOf("NurbsPatch", Format.toString("% %", Arc, "double2 vRange = (0, 0.5)"))
    for position in half.positions
    {
        Swag.require(position.z <= 0.5)
    }

    // Trims are named.
    let trimmed = expect sceneOfUsda(Format.toString("def NurbsPatch \"Body\" { % int[] trimCurve:counts = [1] }", Arc))
    Swag.require(trimmed.triangleCount() == 8 and trimmed.ignoredExtensions[0] == "UsdGeomNurbsPatch.trimCurve")
}

// Patches whose numbers do not go together are refused.
#test
{
    requireReason("NurbsPatch", arcWith("int uOrder = 3", "int uOrder = 40"), "knots along u")
    requireReason("NurbsPatch", arcWith("[0, 0, 1, 1]", "[0, 1, 0, 1]"), "knots along v")
    requireReason("NurbsPatch", arcWith("int vVertexCount = 2", "int vVertexCount = 3"), "knots along v")
    requireReason("NurbsPatch", arcWith("(2, 0, 0), ", ""), "has 5 points for 3 by 2")
    requireReason("NurbsPatch", "point3f[] points = [(0, 0, 0)]", "no point count")
}

// Hermite curves go through their points along their tangents, with one width per point.
#test
{
    let curve = primitiveOf("HermiteCurves", """int[] curveVertexCounts = [1, 2]
                                                point3f[] points = [(9, 9, 9), (0, 0, 0), (4, 0, 0)]
                                                vector3f[] tangents = [(1, 0, 0), (0, 8, 0), (0, -8, 0)]
                                                float[] widths = [7, 0.2, 0.4]""")

    // Eight sides around each of nine samples, then the ends.
    var middle: Vector3
    for side in 8
    {
        middle += curve.positions[4 * 8 + side] * (1.0 / 8)
        Swag.require(Math.abs(curve.positions[side].length() - 0.1) < 1e-5)
        Swag.require(Math.abs(curve.positions[8 * 8 + side].distanceTo({4, 0, 0}) - 0.2) < 1e-5)
    }

    Swag.require(middle.isEqualEpsilon({2, 2, 0}, 1e-5))
    requireReason("HermiteCurves", """int[] curveVertexCounts = [2]
                                      point3f[] points = [(0, 0, 0), (4, 0, 0)]
                                      vector3f[] tangents = [(0, 8, 0)]""", "1 tangents for 2 points")
}

// A tetrahedral mesh shows the faces of one tetrahedron only, turned outward whatever the order of
// the points, or the ones it lists.
#test
{
    const Points = "point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)]\n"
    for tets in ["(0, 1, 2, 3), (4, 1, 2, 3)", "(1, 0, 2, 3), (1, 4, 2, 3)"]
    {
        for isLeftHanded in [false, true]
        {
            let orientation = isLeftHanded ? "uniform token orientation = \"leftHanded\"" : ""
            let solid       = primitiveOf("TetMesh", Format.toString("%int4[] tetVertexIndices = [%]\n%", Points, tets, orientation))
            Swag.require(solid.triangleCount() == 6)
            for triangle in 6
            {
                let a      = solid.positions[solid.indices[triangle * 3]]
                let b      = solid.positions[solid.indices[triangle * 3 + 1]]
                let c      = solid.positions[solid.indices[triangle * 3 + 2]]
                let center = Vector3{0.4, 0.4, 0.4}
                Swag.require((b - a).cross(c - a).dot(a - center) > 0)
            }
        }
    }

    let listed = primitiveOf("TetMesh", Format.toString("%int4[] tetVertexIndices = [(0, 1, 2, 3)]\nint3[] surfaceFaceVertexIndices = [(1, 2, 3)]", Points))
    Swag.require(listed.triangleCount() == 1)
    requireReason("TetMesh", Format.toString("%int4[] tetVertexIndices = [(0, 1, 2, 5)]", Points), "vertex index 5")
    requireReason("TetMesh", Format.toString("%int3[] surfaceFaceVertexIndices = [(0, 1, -1)]", Points), "beyond its 5 points")
}
