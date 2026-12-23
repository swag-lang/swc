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
