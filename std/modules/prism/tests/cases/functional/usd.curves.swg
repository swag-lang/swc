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

// Returns the centers of the rings of `primitive`, a tube of `sides` sides without its ends.
func centersOf(primitive: *const Primitive, count: u64, sides: u64 = 8)->Array!{Vector3}
{
    var result: #returntype
    for ring in count
    {
        var center: Vector3
        for side in sides
        {
            center += primitive.positions[ring * sides + side]
        }

        result.add(center * (1 / cast(f32, sides)))
    }

    return result
}

// A line is a closed tube of its width. Its corners are cut halfway, and keep the width of both sides.
#test
{
    let line = primitiveOf("BasisCurves", """
        uniform token type = "linear"
        int[] curveVertexCounts = [3]
        point3f[] points = [(0, 0, 0), (2, 0, 0), (2, 2, 0)]
        float[] widths = [0.5] ( interpolation = "constant" )
        """)
    Swag.require(line.positions.count == 3 * 8 + 2 * 8 and
                 line.triangleCount() == 2 * 16 + 2 * 6 and
                 facesOutward(ref line))
    for vertex in 8
    {
        let start  = line.positions[vertex]
        let corner = line.positions[8 + vertex]
        Swag.require(Math.abs(start.x) < 1e-5 and Math.abs(start.length() - 0.25) < 1e-5)
        Swag.require(Math.abs(corner.x - 2 + corner.y) < 1e-5 and isNear({0, corner.y, corner.z}, start))
    }
}

// Each basis goes through the places its definition gives, whatever joins the ends.
#test
{
    func centers(basis, wrap: string, samples: u64)->Array!{Vector3}
    {
        let primitive = primitiveOf("BasisCurves",
                                    Format.toString("""
                                        uniform token basis = "%"
                                                       uniform token wrap = "%"
                                                       int[] curveVertexCounts = [%]
                                                       point3f[] points = [(0, 0, 0), (6, 0, 0), (6, 6, 0), (0, 6, 0)%]
                                                       float[] widths = [0.1]
                                        """,
                                                    basis,
                                                    wrap,
                                                    samples == 16 ? 6 : 4,
                                                    samples == 16 ? ", (-3, 6, 0), (-3, 0, 0)" : ""))
        Swag.require(facesOutward(ref primitive))
        return centersOf(ref primitive, samples)
    }

    let bezier = centers("bezier", "nonperiodic", 9)
    Swag.require(isNear(bezier[0], {}, 1e-4) and
                 isNear(bezier[4], {4.5, 3, 0}, 1e-4) and
                 isNear(bezier[8], {0, 6, 0}, 1e-4))

    let spline = centers("bspline", "nonperiodic", 9)
    Swag.require(isNear(spline[0], {5, 1, 0}, 1e-4) and isNear(spline[8], {5, 5, 0}, 1e-4))

    let through = centers("catmullRom", "nonperiodic", 9)
    Swag.require(isNear(through[0], {6, 0, 0}, 1e-4) and
                 isNear(through[4], {6.75, 3, 0}, 1e-4) and
                 isNear(through[8], {6, 6, 0}, 1e-4))

    // A pinned curve reaches its ends, a periodic one has no end.
    for basis in ["bspline", "catmullRom"]
    {
        let pinned = centers(basis, "pinned", 25)
        Swag.require(isNear(pinned[0], {}, 1e-4) and isNear(pinned[24], {0, 6, 0}, 1e-4))
    }

    let loop = centers("bspline", "periodic", 32)
    Swag.require(isNear(loop[0], {5, 1, 0}, 1e-4) and
                 isNear(loop[8], {5, 5, 0}, 1e-4) and
                 isNear(loop[16], {1, 5, 0}, 1e-4) and
                 isNear(loop[24], {1, 1, 0}, 1e-4))

    let petals = centers("bezier", "periodic", 16)
    Swag.require(isNear(petals[0], {}, 1e-4) and isNear(petals[8], {0, 6, 0}, 1e-4))
}

// Values are given per prim, per curve, per end of a segment or per point.
#test
{
    func redOf(interpolation, values: string)->Array!{f32}
    {
        let primitive = primitiveOf("BasisCurves", Format.toString("""
            uniform token basis = "bezier"
            int[] curveVertexCounts = [7, 4]
            point3f[] points = [(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0), (4, 0, 0), (5, 0, 0), (6, 0, 0), (0, 5, 0), (1, 5, 0), (2, 5, 0), (3, 5, 0)]
            float[] widths = [%] ( interpolation = "%" )
            """, values, interpolation))
        var result: #returntype
        for ring in 17 + 9
        {
            // The two ends of the first curve come before the second one.
            let first = ring * 8 + (ring < 17 ? 0 : 16)
            result.add((primitive.positions[first] - primitive.positions[first + 4]).length())
        }

        return result
    }

    func isWide(widths: Array!{f32}, expected: [..] const f32)->bool
    {
        for ring, index in [0, 4, 8, 16, 17, 25]
        {
            if Math.abs(widths[ring] - expected[index]) > 1e-4
            {
                return false
            }
        }

        return true
    }

    Swag.require(isWide(redOf("constant", "0.5"), [0.5, 0.5, 0.5, 0.5, 0.5, 0.5]))
    Swag.require(isWide(redOf("uniform", "0.5, 0.25"), [0.5, 0.5, 0.5, 0.5, 0.25, 0.25]))
    Swag.require(isWide(redOf("varying", "0.1, 0.2, 0.3, 0.4, 0.5"), [0.1, 0.15, 0.2, 0.3, 0.4, 0.5]))
    Swag.require(isWide(redOf("vertex", "0, 0.8, 0.8, 0, 0, 0, 0.2, 0.4, 0.4, 0.4, 0.4"), [0, 0.6, 0, 0.2, 0.4, 0.4]))
}

// Curves with normals are flat bands that face them, seen from both sides.
#test
{
    let ribbon = primitiveOf("BasisCurves", """
        uniform token type = "linear"
        int[] curveVertexCounts = [2]
        point3f[] points = [(0, 0, 0), (2, 0, 0)]
        normal3f[] normals = [(0, 0, 1), (0, 0, 1)]
        float[] widths = [1, 1]
        color3f[] primvars:displayColor = [(1, 0, 0), (0, 0, 1)] ( interpolation = "vertex" )
        """)
    Swag.require(ribbon.triangleCount() == 4 and facesOutward(ref ribbon))
    Swag.require(isNear(ribbon.bounds().min, {0, -0.5, 0}) and isNear(ribbon.bounds().max, {2, 0.5, 0}))
    for normal, vertex in ribbon.normals
    {
        Swag.require(isNear(normal, {0, 0, vertex < 4 ? 1 : -1}))
        Swag.require(ribbon.colors[vertex].x == (ribbon.positions[vertex].x == 0 ? 1 : 0))
    }
}

// A quarter of a circle is exact as a rational quadratic.
#test
{
    let arc = primitiveOf("NurbsCurves", """
        int[] curveVertexCounts = [3]
        int[] order = [3]
        double[] knots = [0, 0, 0, 1, 1, 1]
        double[] pointWeights = [1, 0.70710678, 1]
        point3f[] points = [(1, 0, 0), (1, 1, 0), (0, 1, 0)]
        float[] widths = [0.1, 0.1] ( interpolation = "varying" )
        """)
    for center in centersOf(ref arc, 9)
    {
        Swag.require(Math.abs(center.length() - 1) < 1e-4)
    }
}

// A NURBS curve is drawn whole, and a range that trims it is listed.
#test
{
    func ignoredWith(ranges: string)->u64
    {
        let scene = expect sceneOfUsda(Format.toString("def NurbsCurves \"Line\" { int[] curveVertexCounts = [2]\nint[] order = [2]\ndouble[] knots = [0, 0, 1, 1]\npoint3f[] points = [(0, 0, 0), (1, 0, 0)]\ndouble2[] ranges = [%] }", ranges))
        Swag.require(scene.meshes.count == 1)
        return scene.ignoredExtensions.count
    }

    Swag.require(ignoredWith("(0, 1)") == 0)
    Swag.require(ignoredWith("(0.25, 1)") == 1)
}

// Hair keeps to its budget: thinner tubes, then fewer and wider ones, which is listed.
#test
{
    var counts, points: String
    for hair in 3000
    {
        counts += "4, "
        points += Format.toString("(%, 0, 0), (%, 1, 0), (%, 2, 0), (%, 3, 0), ", hair, hair, hair, hair)
    }

    let body  = Format.toString("def BasisCurves \"Hair\" { int[] curveVertexCounts = [%]\npoint3f[] points = [%]\nfloat[] widths = [0.01] }", counts, points)
    let whole = expect sceneOfUsda(body)
    Swag.require(whole.ignoredExtensions.isEmpty() and whole.triangleCount() == 3000 * (8 * 16 + 12))

    let sparse = expect sceneOfUsda(body, options: {maxIndices: 36000})
    Swag.require(sparse.triangleCount() == 1000 * 6 and sparse.ignoredExtensions.count == 1)
    Swag.require(Math.abs((sparse.meshes[0].primitives[0].positions[0]).z) <= 0.0151)
}

// Curves without enough points draw nothing, points in one place are harmless, and numbers that do
// not hold are refused.
#test
{
    let still = primitiveOf("BasisCurves", """
        int[] curveVertexCounts = [0, 3, 4, 1]
        point3f[] points = [(0, 0, 0), (0, 0, 0), (0, 0, 0), (1, 1, 1), (1, 1, 1), (1, 1, 1), (1, 1, 1), (0, 0, 0)]
        float[] widths = [1]
        """)
    for position in still.positions
    {
        Swag.require(position.isFinite())
    }

    let short = expect sceneOfUsda("def BasisCurves \"Body\" { int[] curveVertexCounts = [3]\npoint3f[] points = [(0, 0, 0), (1, 0, 0), (2, 0, 0)] }")
    Swag.require(short.meshes.isEmpty())

    Swag.require(failureOfUsda("def BasisCurves \"Bad\" { int[] curveVertexCounts = [4]\npoint3f[] points = [(0, 0, 0)] }").startsWith("USD curves /Bad have a curve 0 of 4 points beyond their 1 points"))
    Swag.require(failureOfUsda("def BasisCurves \"Bad\" { int[] curveVertexCounts = [-1]\npoint3f[] points = [(0, 0, 0)] }").startsWith("USD curves /Bad have a curve 0 of -1 points"))
    const Nurbs = "def NurbsCurves \"Bad\" { int[] curveVertexCounts = [2]\npoint3f[] points = [(0, 0, 0), (1, 0, 0)]\n"
    Swag.require(failureOfUsda(Format.toString("%int[] order = [99]\ndouble[] knots = [0, 1] }", Nurbs)).startsWith("USD curves /Bad have a curve 0 of order 99"))
    Swag.require(failureOfUsda(Format.toString("%int[] order = [2]\ndouble[] knots = [0, 1] }", Nurbs)).startsWith("USD curves /Bad have 2 knots where they need 4"))
}

// Fibers follow the curve axis, even without texture coordinates, and their tangents move with it.
#test
{
    let scene     = expect sceneOfUsda("""
        def BasisCurves "Strands" (prepend apiSchemas = ["MaterialBindingAPI"])
        {
            uniform token type = "linear"
            int[] curveVertexCounts = [2]
            point3f[] points.timeSamples = {
                0: [(0, 0, 0), (1, 0, 0)],
                1: [(0, 0, 0), (0, 1, 0)]
            }
            float[] widths = [0.02]
            rel material:binding = </Hair>
        }
        def Material "Hair"
        {
            custom float prism:fiberCuticleTilt = 3
            custom bool prism:fiberUsesReflectance = true
            token outputs:surface.connect = </Hair/P.outputs:surface>
            def Shader "P"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor = (0.32, 0.16, 0.08)
            }
        }
        """)
    let primitive = ref scene.meshes[0].primitives[0]
    let material  = ref scene.materials[primitive.material]
    Swag.require(material.fiber.enabled and Math.abs(material.fiber.cuticleTilt.toDegrees() - 3) < 1e-5)
    Swag.require(material.fiber.usesReflectance)
    let bytes                    = expect Usd.encode(scene, .Crate)
    var importer: Usd.Importer
    let reader:   ISceneImporter = ref importer
    let restored                 = expect reader.load(bytes.toSlice(), null, {})
    let restoredMaterial         = restored.meshes[0].primitives[0].material
    Swag.require(restored.materials[restoredMaterial].fiber.usesReflectance)
    Swag.require(primitive.tangents.count == primitive.positions.count)
    for ref tangent in primitive.tangents
    {
        Swag.require(deref tangent == Vector4{1, 0, 0, 1})
    }

    Swag.require(not primitive.targets.isEmpty())
    let moved = ref primitive.targets[primitive.targets.count - 1]
    Swag.require(moved.tangents.count == primitive.tangents.count)
    Swag.require(moved.tangents[0].isEqualEpsilon({-1, 1, 0}, 1e-5))
}

// Static fiber splines spend rings on curvature, while a straight span needs only its two ends.
#test
{
    func groom(points: string)->Primitive
    {
        let scene = expect sceneOfUsda(Format.toString("""
            def BasisCurves "Strand" (prepend apiSchemas = ["MaterialBindingAPI"])
            {
                uniform token basis = "bspline"
                int[] curveVertexCounts = [4]
                point3f[] points = [%]
                float[] widths = [0.02]
                rel material:binding = </Hair>
            }
            def Material "Hair"
            {
                custom float prism:fiberCuticleTilt = 3
                token outputs:surface.connect = </Hair/P.outputs:surface>
                def Shader "P"
                {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor = (0.32, 0.16, 0.08)
                }
            }
            """, points))
        return scene.meshes[0].primitives[0]
    }

    let straight = groom("(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0)")
    let curved   = groom("(0, 0, 0), (1, 0, 0), (1, 1, 0), (2, 1, 0)")
    Swag.require(straight.triangleCount() == 16 + 12)
    Swag.require(curved.triangleCount() == 8 * 16 + 12)
    let centers = centersOf(ref straight, 2)
    Swag.require(isNear(centers[0], {1, 0, 0}, 1e-5) and isNear(centers[1], {2, 0, 0}, 1e-5))
}
