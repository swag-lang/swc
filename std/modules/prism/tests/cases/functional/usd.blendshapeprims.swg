#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A blend shape that moves each control point, and the animation that drives it from half to full.
const ShapeAttributes = """
    uniform token[] skel:blendShapes = ["bulge"]
    rel skel:blendShapeTargets = </Character/Bulge>
    """

private func shapedScene(body: string)->Scene
{
    return expect sceneOfUsda(Format.toString("""
        def SkelRoot "Character" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            rel skel:animationSource = </Character/Anim>
            def SkelAnimation "Anim"
            {
                uniform token[] blendShapes = ["bulge"]
                float[] blendShapeWeights.timeSamples = { 0: [0.5], 24: [1] }
            }
            def BlendShape "Bulge"
            {
                uniform vector3f[] offsets = [(0, 0, 1), (0, 0.5, 0), (0, 0, 2), (1, 0, 0)]
            }
            %
        }
        """, body), "metersPerUnit = 1\nstartTimeCode = 0\nendTimeCode = 24\ntimeCodesPerSecond = 24")
}

// Checks that the node `name` of the scene `body` with blend shapes holds at rest what `rest` holds,
// and at full weight what `moved`, the same gprim with its points offset, holds.
private func requireShaped(body, rest, moved: string)
{
    let scene = shapedScene(Format.toString(body, ShapeAttributes))
    Swag.require(scene.ignoredExtensions.isEmpty())
    let still = shapedScene(rest)
    let other = shapedScene(moved)

    let node      = nodeNamed(ref scene, "Shaped")
    let primitive = ref scene.meshes[scene.nodes[node].mesh].primitives[0]
    Swag.require(primitive.targets.count == 1)
    let target = ref primitive.targets[0]
    let low    = ref still.meshes[still.nodes[nodeNamed(ref still, "Shaped")].mesh].primitives[0]
    let high   = ref other.meshes[other.nodes[nodeNamed(ref other, "Shaped")].mesh].primitives[0]
    Swag.require(primitive.positions.count == low.positions.count and primitive.positions.count == high.positions.count)
    Swag.require(target.positions.count == primitive.positions.count)

    // The weights of the clip are those of the source: one half, then one.
    Swag.require(scene.nodes[node].weights.count == 1 and scene.nodes[node].weights[0] == 0.5)
    var found: bool
    for ref clip in scene.animations
    {
        for channel in clip.channels where channel.path == .Weights and channel.target == node
        {
            let sampler = ref clip.samplers[channel.sampler]
            Swag.require(sampler.values.count == 2 and sampler.values[0] == 0.5 and sampler.values[1] == 1)
            found = true
        }
    }

    Swag.require(found)
    for position, vertex in primitive.positions
    {
        Swag.require(isNear(position, low.positions[vertex]))
        Swag.require(isNear(position + target.positions[vertex], high.positions[vertex]))
        Swag.require(isNear(position + target.positions[vertex] * 0.5, (low.positions[vertex] + high.positions[vertex]) * 0.5, 1e-4))
    }
}

// Point clouds take the offsets of their blend shapes.
#test
{
    const Cloud = """
        def Points "Shaped" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            point3f[] points = %
            float[] widths = [0.1, 0.1, 0.1, 0.1]
            %
        }
        """
    requireShaped(Format.toString(Cloud, "[(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0)]", "%"),
                  Format.toString(Cloud, "[(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0)]", ""),
                  Format.toString(Cloud, "[(0, 0, 1), (1, 0.5, 0), (2, 0, 2), (4, 0, 0)]", ""))
}

// Curves are rebuilt around their moved points.
#test
{
    const Strand = """
        def BasisCurves "Shaped" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            uniform token type = "linear"
            int[] curveVertexCounts = [4]
            point3f[] points = %
            float[] widths = [0.02]
            %
        }
        """
    requireShaped(Format.toString(Strand, "[(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0)]", "%"),
                  Format.toString(Strand, "[(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0)]", ""),
                  Format.toString(Strand, "[(0, 0, 1), (1, 0.5, 0), (2, 0, 2), (4, 0, 0)]", ""))
}

// Patches are placed again on their moved control points.
#test
{
    const Patch = """
        def NurbsPatch "Shaped" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            int uVertexCount = 2
            int vVertexCount = 2
            int uOrder = 2
            int vOrder = 2
            double[] uKnots = [0, 0, 1, 1]
            double[] vKnots = [0, 0, 1, 1]
            point3f[] points = %
            %
        }
        """
    requireShaped(Format.toString(Patch, "[(0, 0, 0), (1, 0, 0), (0, 1, 0), (1, 1, 0)]", "%"),
                  Format.toString(Patch, "[(0, 0, 0), (1, 0, 0), (0, 1, 0), (1, 1, 0)]", ""),
                  Format.toString(Patch, "[(0, 0, 1), (1, 0.5, 0), (0, 1, 2), (2, 1, 0)]", ""))
}

// A solid has no point to move, and animated points give way to the blend shapes: both are listed.
#test
{
    let solid = shapedScene(Format.toString("""
        def Cube "Box" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            %
        }
        """, ShapeAttributes))
    var listed = Format.toString("%", solid.ignoredExtensions)
    Swag.require(listed == "[UsdSkel blend shapes of UsdGeomCube]", listed.toString())

    let cloud = shapedScene(Format.toString("""
        def Points "Cloud" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            point3f[] points.timeSamples = { 0: [(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0)], 24: [(0, 1, 0), (1, 1, 0), (2, 1, 0), (3, 1, 0)] }
            float[] widths = [0.1, 0.1, 0.1, 0.1]
            %
        }
        """, ShapeAttributes))
    listed = Format.toString("%", cloud.ignoredExtensions)
    Swag.require(listed == "[UsdGeomPointBased.points.timeSamples]", listed.toString())
}
