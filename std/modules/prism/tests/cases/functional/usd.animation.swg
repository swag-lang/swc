#global private

using Core, Core.Math

func samplerOf(scene: *const Scene, node: u32, path: AnimationPath)->maybe *const AnimationSampler
{
    for channel in scene.animations[0].channels where channel.target == node and channel.path == path
    {
        return ref scene.animations[0].samplers[channel.sampler]
    }

    return null
}

// Each operation keeps its own samples, in seconds from the start of the stage.
#test
{
    let scene = expect sceneOfUsda("""def Xform "Mover"
                                      {
                                          double3 xformOp:translate.timeSamples = { 10: (0, 0, 0), 20: (1, 2, 3) }
                                          float xformOp:rotateZ.timeSamples = { 10: 0, 30: 360 }
                                          float3 xformOp:scale.timeSamples = { 10: (2, 2, 2), 20: (2, 2, 2) }
                                          uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:rotateZ", "xformOp:scale"]
                                      }

                                      def Xform "Still"
                                      {
                                          double3 xformOp:translate.timeSamples = { 10: (4, 5, 6) }
                                          uniform token[] xformOpOrder = ["xformOp:translate"]
                                      }""", "metersPerUnit = 1\nstartTimeCode = 10\ntimeCodesPerSecond = 10")
    let node  = nodeNamed(ref scene, "Mover")
    let move  = unwrap samplerOf(ref scene, node, .Translation)
    Swag.require(scene.animations.count == 1 and scene.animations[0].channels.count == 2)
    Swag.require(move.times.count == 2 and move.times[0] == 0 and move.times[1] == 1 and move.values[5] == 3)
    Swag.require(samplerOf(ref scene, node, .Scale) == null and scene.nodes[node].scale == Vector3{2, 2, 2})
    Swag.require(isNear(scene.nodes[nodeNamed(ref scene, "Still")].translation, {4, 5, 6}))

    // A whole turn needs keyframes in between, each on the side of the previous one.
    let turn = unwrap samplerOf(ref scene, node, .Rotation)
    Swag.require(turn.times.count == 5 and turn.times.back() == 2)
    for key in 1 until turn.times.count
    {
        let from   = Quaternion{turn.values[key * 4 - 4], turn.values[key * 4 - 3], turn.values[key * 4 - 2], turn.values[key * 4 - 1]}
        let target = Quaternion{turn.values[key * 4], turn.values[key * 4 + 1], turn.values[key * 4 + 2], turn.values[key * 4 + 3]}
        Swag.require(Math.abs(from.dot(target) - Math.sqrt(0.5_f32)) < 1e-4)
    }
}

// A stack with a pivot is evaluated whole: the node follows the arc its turn makes.
#test
{
    let scene = expect sceneOfUsda("""def Xform "Door"
                                      {
                                          double3 xformOp:translate:pivot = (1, 0, 0)
                                          float3 xformOp:rotateXYZ.timeSamples = { 0: (0, 0, 0), 24: (0, 0, 90) }
                                          uniform token[] xformOpOrder = ["xformOp:translate:pivot", "xformOp:rotateXYZ", "!invert!xformOp:translate:pivot"]
                                      }""")
    let move  = unwrap samplerOf(ref scene, 0, .Translation)
    let turn  = unwrap samplerOf(ref scene, 0, .Rotation)
    Swag.require(move.times.count == 19 and turn.times.count == 19 and turn.times.back() == 1)
    Swag.require(samplerOf(ref scene, 0, .Scale) == null)
    for key in move.times.count
    {
        // The origin stays at one unit from the hinge.
        let origin = Vector3{move.values[key * 3], move.values[key * 3 + 1], move.values[key * 3 + 2]}
        Swag.require(Math.abs(origin.distanceTo({1, 0, 0}) - 1) < 1e-5)
    }
}

// Samples that no clip can hold are bounded: a wild angle, blocked values, and times that a second
// in single precision cannot tell apart.
#test
{
    let scene = expect sceneOfUsda("""def Xform "Wild"
                                      {
                                          float xformOp:rotateX.timeSamples = { 0: 0, 1: 1e30, 2: None }
                                          double3 xformOp:translate.timeSamples = { 16000000: (0, 0, 0), 16000000.001: (1, 0, 0) }
                                          uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:rotateX"]
                                      }""")
    for sampler in scene.animations[0].samplers
    {
        Swag.require(sampler.times.count <= 65540 and sampler.values.count == sampler.times.count * sampler.components)
        for key in 1 until sampler.times.count
        {
            Swag.require(sampler.times[key] > sampler.times[key - 1])
        }
    }
}
