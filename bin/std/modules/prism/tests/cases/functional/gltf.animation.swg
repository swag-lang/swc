#global private

using Core, Core.Math

// A local eight-joint scene imports its clip and samples the same translation at its keyframes.
#test
{
    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    Swag.require(scene.skins.count == 1 and scene.skins[0].joints.count == 8)
    Swag.require(scene.animations.count == 1 and scene.animations[0].name == "JointMove")
    Swag.require(scene.animations[0].channels.count == 1)
    Swag.require(scene.animations[0].channels[0].path == .Translation)
    Swag.require(scene.animations[0].samplers[0].interpolation == .Linear)
    Swag.require(Math.isEqualEpsilon(scene.animations[0].duration(), 1, Tolerance))

    let rig      = AnimationRig.create(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.players.add(AnimationPlayer{clip: 0, time: 0.5, looping: false})
    var world: RenderWorld
    instance.evaluate(ref world)
    requireVector(instance.nodePose(1).position, {0, 0.5, 0})
}

// A minimal document with one node, a one-triangle mesh, and the buffer of `cube.gltf`'s style:
// accessor 0 is three positions, accessor 1 two times, accessor 2 two translations.
const AnimatedTriangle = #raw """
{
  "asset": {"version": "2.0"},
  "buffers": [{"byteLength": 68, "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAAAAAAAgD8AAAAAAAAAAAAAAAAAAAAAAACAPwAAAAA="}],
  "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": 8}, {"buffer": 0, "byteOffset": 44, "byteLength": 24}],
  "accessors": [
    {"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
    {"bufferView": 1, "componentType": 5126, "count": 2, "type": "SCALAR"},
    {"bufferView": 2, "componentType": 5126, "count": 2, "type": "VEC3"}],
  "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
  "nodes": [{"mesh": 0}],
  "animations": [ANIMATION]
}
"""

// Returns `AnimatedTriangle` with `animation` as its only animation.
func withAnimation(animation: string)->String
{
    var result: String = AnimatedTriangle
    result.replace("ANIMATION", animation)
    return result
}

// Returns the failure of `AnimatedTriangle` with `animation` as its only animation.
func animationFailure(animation: string)->String => decodeFailure(withAnimation(animation))

// Malformed animations are refused with the reason.
#test
{
    let valid = withAnimation(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}""")
    let scene = expect Scene.decode(valid, "")
    Swag.require(scene.animations[0].samplers[0].values.count == 6)
    requireVector({scene.animations[0].samplers[0].values[3], scene.animations[0].samplers[0].values[4], scene.animations[0].samplers[0].values[5]}, {0, 1, 0})

    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 3, "target": {"node": 0, "path": "translation"}}]}""") ==
                 "glTF animation 0 channel 0 refers to missing sampler 3")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "color"}}]}""") ==
                 "glTF animation 0 channel 0 animates the unknown property \"color\"")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2, "interpolation": "CUBICSPLINE"}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}""") ==
                 "glTF animation 0 channel 0 has 2 output values for 2 keyframes")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "weights"}}]}""") ==
                 "glTF animation 0 channel 0 animates the morph weights of a node without morph targets")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2, "interpolation": "SMOOTH"}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}""") ==
                 "glTF animation 0 channel 0 has the unknown interpolation \"SMOOTH\"")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 2, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}""") ==
                 "glTF accessor 2 holds keyframe times that are not float scalars")

    // A channel without a node is ignored.
    let unbound = withAnimation(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"path": "translation"}}]}""")
    Swag.require((expect Scene.decode(unbound, "")).animations[0].channels.isEmpty())
}
