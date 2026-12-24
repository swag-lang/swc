#global private

using Core, Core.Math

// Returns the positions and the normals that `node` of `scene` shows at `time` seconds.
func poseAt(scene: *const Scene, node: u32, time: f32)->Primitive
{
    var result:  Primitive   = scene.meshes[scene.nodes[node].mesh].primitives[0]
    var weights: Array!{f32} = scene.nodes[node].weights
    for channel in scene.animations[0].channels where channel.target == node and channel.path == .Weights
    {
        sampleValues(ref scene.animations[0].samplers[channel.sampler], time, weights.toSlice())
    }

    for weight, target in weights
    {
        for ref position, vertex in result.positions
        {
            deref position = deref position + result.targets[target].positions[vertex] * weight
            if not result.targets[target].normals.isEmpty()
            {
                result.normals[vertex] = result.normals[vertex] + result.targets[target].normals[vertex] * weight
            }
        }
    }

    return result
}

const Flap = """int[] faceVertexCounts = [4]
                int[] faceVertexIndices = [0, 1, 2, 3]
                point3f[] points.timeSamples = {
                    0: [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)],
                    12: [(0, 0, 0), (1, 0, 1), (1, 1, 1), (0, 1, 0)],
                    24: [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)],
                    48: [(0, 0, 2), (1, 0, 2), (1, 1, 2), (0, 1, 2)],
                }"""

// Each sample of the points is a target, reached at its time; between two the points move
// straight. A sample equal to the first one needs none.
#test
{
    for scheme in ["none", "catmullClark"]
    {
        let scene = expect sceneOfUsda(Format.toString("def Mesh \"Flap\" { %\nuniform token subdivisionScheme = \"%\" }", Flap, scheme))
        let node  = nodeNamed(ref scene, "Flap")
        Swag.require(scene.ignoredExtensions.isEmpty() and
                     scene.meshes[0].targetCount() == 2 and
                     scene.nodes[node].weights.count == 2)
        Swag.require(scene.animations.count == 1 and scene.animations[0].samplers[0].times.back() == 2)
        Swag.require(isNear(poseAt(ref scene, node, 0.5).bounds().max, {1, 1, 1}))
        Swag.require(isNear(poseAt(ref scene, node, 0.25).bounds().max, {1, 1, 0.5}))
        Swag.require(isNear(poseAt(ref scene, node, 1).bounds().max, {1, 1, 0}))
        Swag.require(isNear(poseAt(ref scene, node, 1.5).bounds().min, {0, 0, 1}))

        let raised = poseAt(ref scene, node, 0.5)
        Swag.require(isNear(raised.normals[0], Vector3{-1, 0, 1}.normalized()) and facesOutward(ref raised))
    }
}

// Instances of the mesh move together.
#test
{
    let scene = expect sceneOfUsda(Format.toString("""def PointInstancer "Set"
                                                      {
                                                          rel prototypes = </Set/Flap>
                                                          int[] protoIndices = [0, 0]
                                                          point3f[] positions = [(0, 0, 0), (5, 0, 0)]
                                                          def Mesh "Flap" { % }
                                                      }""", Flap))
    let node  = nodeNamed(ref scene, "Set")
    Swag.require(scene.nodes[node].instances.count == 2 and scene.animations[0].channels[0].target == node)
    Swag.require(isNear(poseAt(ref scene, node, 0.5).bounds().max, {1, 1, 1}))
}

// Points whose number or whose faces change are left as they start, and listed.
#test
{
    const Changes = """int[] faceVertexCounts = [3]
                       int[] faceVertexIndices = [0, 1, 2]
                       point3f[] points.timeSamples = { 0: [(0, 0, 0), (1, 0, 0), (1, 1, 0)], 5: [(0, 0, 0), (1, 0, 0), (1, 1, 0), (2, 2, 2)] }"""
    const Faces   = """int[] faceVertexCounts = [3]
                     int[] faceVertexIndices.timeSamples = { 0: [0, 1, 2], 5: [2, 1, 0] }
                     point3f[] points.timeSamples = { 0: [(0, 0, 0), (1, 0, 0), (1, 1, 0)], 5: [(0, 0, 0), (1, 0, 0), (1, 1, 5)] }"""
    for body in [Changes, Faces]
    {
        let scene = expect sceneOfUsda(Format.toString("def Mesh \"Body\" { % }", body))
        Swag.require(scene.meshes[0].targetCount() == 0 and scene.animations.isEmpty())
        Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "UsdGeomPointBased.points.timeSamples")
    }

    Swag.require(failureOfUsda("def Mesh \"Body\" { int[] faceVertexCounts = [3]\nint[] faceVertexIndices = [0, 1, 2]\npoint3f[] points.timeSamples = { 0: [(0, 0, 0), (1, 0, 0), (1, 1, 0)], 5: [(0, 0, 0), (1, 0, 0), (1, 1, inf)] } }").startsWith("USD prim /Body has a point 2 that is not finite"))
}

// Point clouds, curves and patches keep their triangles, built around the points of each sample.
#test
{
    const Moves  = """point3f[] points.timeSamples = {
                        0: [(0, 0, 0), (4, 0, 0), (0, 4, 0), (4, 4, 0)],
                        24: [(0, 0, 0), (4, 0, 0), (0, 4, 8), (4, 4, 8)],
                    }
                    """
    const Bodies = [["Points", "float[] widths = [0.002]"],
                    ["BasisCurves", "uniform token type = \"linear\"\nint[] curveVertexCounts = [2, 2]\nfloat[] widths = [0.002]"],
                    ["BasisCurves", "int[] curveVertexCounts = [4]\nfloat[] widths = [0.002]\nnormal3f[] normals = [(0, 0, 1)] (interpolation = \"constant\")"],
                    ["HermiteCurves", "int[] curveVertexCounts = [2, 2]\nfloat[] widths = [0.002]\nvector3f[] tangents = [(1, 0, 0), (1, 0, 0), (1, 0, 0), (1, 0, 0)]"],
                    ["NurbsPatch", "int uVertexCount = 2\nint vVertexCount = 2\nint uOrder = 2\nint vOrder = 2\ndouble[] uKnots = [0, 0, 1, 1]\ndouble[] vKnots = [0, 0, 1, 1]"]]
    for body in Bodies
    {
        let scene = expect sceneOfUsda(Format.toString("def % \"Body\" { % % }", body[0], Moves, body[1]))
        let node  = nodeNamed(ref scene, "Body")
        Swag.require(scene.ignoredExtensions.isEmpty() and scene.meshes[0].targetCount() == 1, body[0])
        for time in [0_f32, 0.5, 1]
        {
            let box = poseAt(ref scene, node, time).bounds()
            Swag.require(Math.abs(box.max.z - 8 * time) < 0.01 and
                         Math.abs(box.max.y - 4) < 0.01 and
                         Math.abs(box.min.z) < 0.01,
                         body[0])
        }

        let raised = poseAt(ref scene, node, 1)
        if body[0] == "NurbsPatch"
        {
            Swag.require(isNear(raised.normals[0], Vector3{0, -2, 1}.normalized()))
        }
    }
}

// Widths, tangents and normals that change move the surface of points that stay.
#test
{
    const Row = "point3f[] points = [(0, 0, 0), (4, 0, 0)]\n"
    let cloud = expect sceneOfUsda(Format.toString("def Points \"Body\" { % float[] widths.timeSamples = { 0: [0, 2], 24: [2, 2] } }", Row))
    let node  = nodeNamed(ref cloud, "Body")
    Swag.require(cloud.ignoredExtensions.isEmpty() and cloud.meshes[0].targetCount() == 1)
    for time in [0_f32, 0.5, 1]
    {
        let pose = poseAt(ref cloud, node, time)
        Swag.require(isNear(pose.positions[0], cloud.meshes[0].primitives[0].normals[0] * time))
        Swag.require(isNear(pose.positions[4], Vector3{4, 0, 0} + pose.normals[4]))
    }

    // A tube that starts without width keeps the ends it needs later.
    const Line = "uniform token type = \"linear\"\nint[] curveVertexCounts = [2]\n"
    let tube = expect sceneOfUsda(Format.toString("def BasisCurves \"Body\" { % % float[] primvars:widths.timeSamples = { 0: [0], 24: [2] } }", Line, Row))
    Swag.require(tube.ignoredExtensions.isEmpty() and tube.meshes[0].targetCount() == 1)
    for time in [0_f32, 0.5, 1]
    {
        let box = poseAt(ref tube, nodeNamed(ref tube, "Body"), time).bounds()
        Swag.require(Math.abs(box.size().x - 4) < 1e-4 and Math.abs(Math.max(box.max.y, box.max.z) - time) < 1e-4)
    }

    let ribbon = expect sceneOfUsda(Format.toString("""def BasisCurves "Body" { % %
                                                       float[] widths = [2] (interpolation = "constant")
                                                       normal3f[] normals.timeSamples = { 0: [(0, 0, 1), (0, 0, 1)], 24: [(0, 1, 0), (0, 1, 0)] } }""", Line, Row))
    Swag.require(ribbon.ignoredExtensions.isEmpty())
    let flat   = poseAt(ref ribbon, nodeNamed(ref ribbon, "Body"), 0).bounds()
    let turned = poseAt(ref ribbon, nodeNamed(ref ribbon, "Body"), 1).bounds()
    Swag.require(isNear(flat.max, {4, 1, 0}) and isNear(turned.max, {4, 0, 1}))

    // The curve leaves its ends at rest along the line, and rises between them as its tangents turn.
    let bent = expect sceneOfUsda(Format.toString("""def HermiteCurves "Body" { % int[] curveVertexCounts = [2]
                                                     float[] widths = [0.002] (interpolation = "constant")
                                                     vector3f[] tangents.timeSamples = { 0: [(4, 0, 0), (4, 0, 0)], 24: [(4, 0, 8), (4, 0, -8)] } }""", Row))
    Swag.require(bent.ignoredExtensions.isEmpty() and bent.meshes[0].targetCount() == 1)
    for time in [0_f32, 1]
    {
        let box = poseAt(ref bent, nodeNamed(ref bent, "Body"), time).bounds()
        Swag.require(Math.abs(box.max.z - 2 * time) < 0.01 and Math.abs(box.max.x - 4) < 0.01)
    }
}

// Points and widths sampled at different times are both exact at the samples of the other.
#test
{
    let scene = expect sceneOfUsda("""def Points "Body"
                                      {
                                          point3f[] points.timeSamples = { 0: [(0, 0, 0)], 24: [(0, 0, 4)] }
                                          float[] widths.timeSamples = { 0: [2], 12: [6], 24: [2] }
                                      }""")
    let node  = nodeNamed(ref scene, "Body")
    Swag.require(scene.ignoredExtensions.isEmpty() and scene.meshes[0].targetCount() == 2)
    for expected in [[0_f32, 0, 1], [0.25, 1, 2], [0.5, 2, 3], [0.75, 3, 2], [1, 4, 1]]
    {
        let pose = poseAt(ref scene, node, expected[0])
        Swag.require(isNear(pose.positions[0], Vector3{0, 0, expected[1]} + pose.normals[0] * expected[2]))
    }
}

// What stays as it starts is named, once it really changes.
#test
{
    const Square = "int[] faceVertexCounts = [4]\nint[] faceVertexIndices = [0, 1, 2, 3]\npoint3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]\nuniform token subdivisionScheme = \"none\"\n"
    const Cases  = [["def Sphere \"Body\" { double radius.timeSamples = { 0: 1, 24: % } }", "1", "2", "UsdGeomSphere.radius.timeSamples"],
                    ["def Cube \"Body\" { color3f[] primvars:displayColor.timeSamples = { 0: [(1, 0, 0)], 24: [(%, 0, 0)] } }", "1", "0", "primvars:displayColor.timeSamples"]]
    for item in Cases
    {
        let same = expect sceneOfUsda(Format.toString(item[0], item[1]))
        Swag.require(same.ignoredExtensions.isEmpty(), item[3])
        let changed = expect sceneOfUsda(Format.toString(item[0], item[2]))
        Swag.require(changed.ignoredExtensions.count == 1 and changed.ignoredExtensions[0] == item[3], item[3])
    }

    let lit = expect sceneOfUsda(Format.toString("def Mesh \"Body\" { % normal3f[] normals.timeSamples = { 0: [(0, 0, 1), (0, 0, 1), (0, 0, 1), (0, 0, 1)], 24: [(1, 0, 0), (1, 0, 0), (1, 0, 0), (1, 0, 0)] } }", Square))
    Swag.require(lit.ignoredExtensions.count == 1 and lit.ignoredExtensions[0] == "UsdGeomMesh.normals.timeSamples")
}
