#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A skeleton whose second joint, at (0, 1, 0), slides two units along X between the first and the
// second second, and the prims bound to it in `body`.
func bound(body: string)->Scene
{
    let scene = expect sceneOfUsda(Format.toString("""
        def SkelRoot "Character"
        {
            def Skeleton "Skel" (prepend apiSchemas = ["SkelBindingAPI"])
            {
                uniform token[] joints = ["a", "a/b"]
                uniform matrix4d[] bindTransforms = [((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1)), ((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,1,0,1))]
                uniform matrix4d[] restTransforms = [((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1)), ((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,1,0,1))]
                rel skel:animationSource = </Character/Anim>
            }
            def SkelAnimation "Anim"
            {
                uniform token[] joints = ["a/b"]
                float3[] translations.timeSamples = { 0: [(0, 1, 0)], 24: [(2, 1, 0)] }
                quatf[] rotations = [(1, 0, 0, 0)]
                half3[] scales = [(1, 1, 1)]
            }
            %
        }
        """, body), "metersPerUnit = 1\nstartTimeCode = 0\nendTimeCode = 24\ntimeCodesPerSecond = 24")
    return scene
}

// Checks every vertex of the skinned node `name` at both poses: `base` gives where it is at the first
// one from where it was built, and `slide` how much of the movement of the second joint it takes.
func requireFollows(scene: *Scene, name: string, shift: Vector3, slide: func(u64, Vector3)->f32)
{
    let node = nodeNamed(scene, name)
    Swag.require(scene.nodes[node].skin != NoSkin)
    let primitive = ref scene.meshes[scene.nodes[node].mesh].primitives[0]
    Swag.require(not primitive.influences.isEmpty() and not primitive.positions.isEmpty())
    for position, vertex in primitive.positions
    {
        Swag.require(isNear(deformed(scene, node, vertex), position + shift, 1e-4))
    }

    poseScene(scene, 1)
    for position, vertex in primitive.positions
    {
        let moved = Vector3{2 * slide(vertex, position), 0, 0}
        Swag.require(isNear(deformed(scene, node, vertex), position + shift + moved, 1e-4))
    }

    poseScene(scene, 0)
}

// Moves the joints of `scene` to `time` seconds.
func poseScene(scene: *Scene, time: f32)
{
    for ref clip in scene.animations
    {
        for channel in clip.channels where channel.path == .Translation
        {
            let sampler = ref clip.samplers[channel.sampler]
            let last    = (sampler.times.count - 1) * 3
            var value: [3] f32
            for i in 3_u32
            {
                value[i] = Math.lerp(sampler.values[i], sampler.values[last + i], time)
            }

            scene.nodes[channel.target].translation = {value[0], value[1], value[2]}
        }
    }
}

// Point clouds follow their skeleton, each tetrahedron with its point.
#test
{
    var scene = bound("""
        def Points "Cloud" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            point3f[] points = [(0, 0, 0), (0, 1, 0), (0, 0.5, 0)]
            float[] widths = [0.1, 0.1, 0.1]
            rel skel:skeleton = </Character/Skel>
            int[] primvars:skel:jointIndices = [0, 1, 1, 0, 0, 1] (elementSize = 2
                interpolation = "vertex")
            float[] primvars:skel:jointWeights = [1, 0, 1, 0, 0.75, 0.25] (elementSize = 2
                interpolation = "vertex")
        }
        """)
    Swag.require(scene.ignoredExtensions.isEmpty())
    requireFollows(ref scene, "Cloud", {}, func(vertex, _)
    {
        let shares: [3] f32 = [0, 1, 0.25]
        return shares[vertex / 4]
    })
}

// Curves follow their skeleton: a sample mixes the joints of the points it mixes, with the negative
// weights of Catmull-Rom, and Hermite curves skin their points and keep their tangents.
#test
{
    var scene = bound("""
        def BasisCurves "Line" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            uniform token type = "linear"
            int[] curveVertexCounts = [2]
            point3f[] points = [(0, 0, 0), (0, 1, 0)]
            float[] widths = [0.02]
            rel skel:skeleton = </Character/Skel>
            int[] primvars:skel:jointIndices = [0, 1] (interpolation = "vertex")
            float[] primvars:skel:jointWeights = [1, 1] (interpolation = "vertex")
        }
        def BasisCurves "Spline" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            uniform token basis = "catmullRom"
            int[] curveVertexCounts = [4]
            point3f[] points = [(0, 0, 0), (0, 1, 0), (0, 2, 0), (0, 3, 0)]
            float[] widths = [0.02]
            rel skel:skeleton = </Character/Skel>
            int[] primvars:skel:jointIndices = [1, 0, 1, 0] (interpolation = "vertex")
            float[] primvars:skel:jointWeights = [1, 1, 1, 1] (interpolation = "vertex")
        }
        def NurbsCurves "Nurbs" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            int[] curveVertexCounts = [2]
            int[] order = [2]
            double[] knots = [0, 0, 1, 1]
            point3f[] points = [(0, 0, 0), (0, 1, 0)]
            float[] widths = [0.02]
            rel skel:skeleton = </Character/Skel>
            int[] primvars:skel:jointIndices = [0, 1] (interpolation = "vertex")
            float[] primvars:skel:jointWeights = [1, 1] (interpolation = "vertex")
        }
        def HermiteCurves "Hermite" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            int[] curveVertexCounts = [2]
            point3f[] points = [(0, 0, 0), (0, 1, 0)]
            vector3f[] tangents = [(0, 1, 0), (0, 1, 0)]
            float[] widths = [0.02]
            rel skel:skeleton = </Character/Skel>
            int[] primvars:skel:jointIndices = [0, 1] (interpolation = "vertex")
            float[] primvars:skel:jointWeights = [1, 1] (interpolation = "vertex")
        }
        """)
    Swag.require(scene.ignoredExtensions.isEmpty())
    requireFollows(ref scene, "Line", {}, func(_, position) => position.y)
    requireFollows(ref scene, "Nurbs", {}, func(_, position) => position.y)
    requireFollows(ref scene, "Spline", {}, func(_, position)
    {
        let t = position.y - 1
        return t * t * (3 - 2 * t)
    })
    requireFollows(ref scene, "Hermite", {}, func(_, position) => position.y * position.y * (3 - 2 * position.y))
}

// Patches follow their skeleton, and the geometry bind transform places them.
#test
{
    var scene = bound("""
        def NurbsPatch "Patch" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            int uVertexCount = 2
            int vVertexCount = 2
            int uOrder = 2
            int vOrder = 2
            double[] uKnots = [0, 0, 1, 1]
            double[] vKnots = [0, 0, 1, 1]
            point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0), (1, 1, 0)]
            rel skel:skeleton = </Character/Skel>
            matrix4d primvars:skel:geomBindTransform = ((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,3,1))
            int[] primvars:skel:jointIndices = [0, 0, 1, 1] (interpolation = "vertex")
            float[] primvars:skel:jointWeights = [1, 1, 1, 1] (interpolation = "vertex")
        }
        """)
    Swag.require(scene.ignoredExtensions.isEmpty())
    requireFollows(ref scene, "Patch", {0, 0, 3}, func(_, position) => position.y)
}

// A solid has no point, so it follows the joints that hold it whole; influences of its own for each
// vertex have nothing to index, and are listed.
#test
{
    var scene = bound("""
        def Cube "Box" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            double size = 0.5
            rel skel:skeleton = </Character/Skel>
            matrix4d primvars:skel:geomBindTransform = ((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,3,1))
            int[] primvars:skel:jointIndices = [1] (interpolation = "constant")
            float[] primvars:skel:jointWeights = [1] (interpolation = "constant")
        }
        def Sphere "Ball" (prepend apiSchemas = ["SkelBindingAPI"])
        {
            rel skel:skeleton = </Character/Skel>
            int[] primvars:skel:jointIndices = [0, 1] (interpolation = "vertex")
            float[] primvars:skel:jointWeights = [1, 1] (interpolation = "vertex")
        }
        """)
    let listed = Format.toString("%", scene.ignoredExtensions)
    Swag.require(listed == "[UsdSkel skinning of UsdGeomSphere]", listed.toString())
    Swag.require(scene.nodes[nodeNamed(ref scene, "Ball")].skin == NoSkin)
    requireFollows(ref scene, "Box", {0, 0, 3}, func(_, _) => 1)
}

// A straight fiber spline that a skeleton can bend keeps the rings of a curved one.
#test
{
    let scene = bound("""
        def BasisCurves "Strand" (prepend apiSchemas = ["MaterialBindingAPI", "SkelBindingAPI"])
        {
            uniform token basis = "bspline"
            int[] curveVertexCounts = [4]
            point3f[] points = [(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0)]
            float[] widths = [0.02]
            rel material:binding = </Character/Hair>
            rel skel:skeleton = </Character/Skel>
            int[] primvars:skel:jointIndices = [0, 0, 1, 1] (interpolation = "vertex")
            float[] primvars:skel:jointWeights = [1, 1, 1, 1] (interpolation = "vertex")
        }
        def Material "Hair"
        {
            custom float prism:fiberCuticleTilt = 3
            token outputs:surface.connect = </Character/Hair/P.outputs:surface>
            def Shader "P"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor = (0.32, 0.16, 0.08)
            }
        }
        """)
    let node = nodeNamed(ref scene, "Strand")
    Swag.require(scene.meshes[scene.nodes[node].mesh].primitives[0].triangleCount() == 8 * 16 + 12)
}
