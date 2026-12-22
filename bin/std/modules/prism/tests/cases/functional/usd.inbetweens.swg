#global private

using Core, Core.Math

const Stepped = """
    def Mesh "Face"
    {
        uniform token subdivisionScheme = "none"
        int[] faceVertexCounts = [3]
        int[] faceVertexIndices = [0, 1, 2]
        point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
        uniform token[] skel:blendShapes = ["plain", "bent", "lost"]
        rel skel:blendShapeTargets = [</Face/Plain>, </Face/Bent>, </Face/Lost>]
        rel skel:animationSource = </Move>
        def BlendShape "Plain"
        {
            uniform vector3f[] offsets = [(0, 1, 0), (0, 1, 0), (0, 1, 0)]
        }
        def BlendShape "Bent"
        {
            uniform vector3f[] offsets = [(0, 0, 1)]
            uniform int[] pointIndices = [2]
            uniform vector3f[] inbetweens:late = [(0, 0, 100)] (
                weight = 0.75
            )
            uniform vector3f[] inbetweens:early = [(0, 0, 10)] (
                weight = 0.25
            )
            uniform vector3f[] inbetweens:early:normalOffsets = [(1, 0, 0)]
            uniform vector3f[] inbetweens:none = [(0, 0, 7)]
            uniform vector3f[] inbetweens:full = [(0, 0, 7)] (
                weight = 1
            )
        }
    }
    def SkelAnimation "Move"
    {
        uniform token[] blendShapes = ["bent", "plain"]
        float[] blendShapeWeights.timeSamples = {
            0: [-1, 0],
            3: [2, 6],
        }
    }
    """

// Inbetweens are morph targets of their own, whose weights follow the path that OpenUSD does,
// beyond its ends too.
#test
{
    let scene = expect sceneOfUsda(Stepped, "metersPerUnit = 1\ntimeCodesPerSecond = 1\nendTimeCode = 3")
    Swag.require(scene.ignoredExtensions.isEmpty() and scene.meshes[0].targetCount() == 5)
    let targets = ref scene.meshes[0].primitives[0].targets
    Swag.require(targets[2].positions[2] == Vector3{0, 0, 10} and targets[2].normals[2] == Vector3{1, 0, 0})
    Swag.require(targets[2].positions[0].isZero() and targets[3].positions[2] == Vector3{0, 0, 100})
    Swag.require(targets[4].positions.isEmpty())

    // The weight of the shape goes from -1 to 2, so it is the time less one.
    let sampler = ref scene.animations[0].samplers[0]
    Swag.require(sampler.times.count == 4 and sampler.components == 5)
    let cases: [9] { weight: f32, height: f32 } = [
        {-1, -40}, {-0.25, -10}, {0.1, 4}, {0.25, 10}, {0.5, 55}, {0.75, 100}, {0.9, 40.6}, {1.5, -197}, {2, -395}]
    for case_ in cases
    {
        var weights: [5] f32
        sampleValues(sampler, case_.weight + 1, weights)
        var height: f32
        for weight, index in weights where not targets[index].positions.isEmpty()
        {
            height += targets[index].positions[2].z * weight
        }

        Swag.require(Math.abs(height - case_.height) < 1e-3 and Math.abs(weights[0] - 2 * (case_.weight + 1)) < 1e-5)
    }

    // The node holds the first frame.
    Swag.require(scene.nodes[nodeNamed(ref scene, "Face")].weights.toSlice() == [0_f32, 0, -4, 0, 0])
}

// Targets and keyframes made for inbetweens count in the limits, and damage is contained.
#test
{
    Swag.require(Utf8.contains(failureOfUsda(Stepped, {maxVertices: 14}), "blend shapes"))
    Swag.require(Utf8.contains(failureOfUsda(Stepped, {maxVertices: 16}), "blend shape weights"))
    forEachDamaged(Stepped, 200, func(text: string)
    {
        discard failureOfUsda(text)
    })
}
