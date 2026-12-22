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
            deref position         = deref position + result.targets[target].positions[vertex] * weight
            result.normals[vertex] = result.normals[vertex] + result.targets[target].normals[vertex] * weight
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
