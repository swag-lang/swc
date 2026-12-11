#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Imports skins, morph targets and animations from the Khronos sample models in
// `fixtures/glb/khronos`, and refuses malformed animation data. Expected values are read from the
// JSON and binary chunks of each file by an independent script.

// Returns the index of the node named `name`.
func nodeNamed(scene: Scene, name: string)->u32
{
    for node, index in scene.nodes where node.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false)
    return 0
}

// Returns the index of the animation named `name`.
func animationNamed(scene: Scene, name: string)->u32
{
    for animation, index in scene.animations where animation.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false)
    return 0
}

// One clip per interpolation and path: the samplers keep their keyframes and interpolation.
#test
{
    let scene = expect Scene.load(testFixturePath("khronos/interpolation-test.glb"))
    Swag.require(scene.animations.count == 9)
    Swag.require(scene.skins.isEmpty())

    let step = ref scene.animations[animationNamed(scene, "Step Scale")]
    Swag.require(step.channels.count == 1 and step.samplers.count == 1)
    Swag.require(step.channels[0].path == .Scale)
    Swag.require(step.channels[0].node == nodeNamed(scene, "Cube"))
    Swag.require(step.samplers[0].interpolation == .Step)
    Swag.require(step.samplers[0].components == 3)
    Swag.require(step.samplers[0].times.count == 5 and step.samplers[0].values.count == 15)
    Swag.require(Math.isEqualEpsilon(step.duration(), 2, Tolerance))

    let cubic = ref scene.animations[animationNamed(scene, "CubicSpline Rotation")]
    Swag.require(cubic.channels[0].path == .Rotation)
    Swag.require(cubic.samplers[0].interpolation == .CubicSpline)
    Swag.require(cubic.samplers[0].components == 4)
    Swag.require(cubic.samplers[0].values.count == 5 * 3 * 4)

    let linear = ref scene.animations[animationNamed(scene, "Linear Translation")]
    Swag.require(linear.channels[0].path == .Translation)
    Swag.require(linear.samplers[0].interpolation == .Linear)
}

// Two morph targets with position, normal and tangent offsets, and an animation of their weights.
#test
{
    let scene = expect Scene.load(testFixturePath("khronos/animated-morph-cube.glb"))
    let mesh  = ref scene.meshes[0]
    Swag.require(mesh.targetCount() == 2)
    Swag.require(mesh.weights.count == 2 and mesh.weights[0] == 0 and mesh.weights[1] == 0)
    Swag.require(scene.morphWeights(0).count == 2)

    let target = ref mesh.primitives[0].targets[0]
    Swag.require(target.positions.count == 24 and target.normals.count == 24 and target.tangents.count == 24)
    requireVector(target.positions[2], {0, 0.01893253, 0})
    requireVector(target.positionBounds().max, {0, 0.01893253, 0})

    let animation = ref scene.animations[0]
    Swag.require(animation.name == "Square")
    Swag.require(animation.channels[0].path == .Weights)
    let sampler = ref animation.samplers[0]
    Swag.require(sampler.components == 2)
    Swag.require(sampler.values.count == sampler.times.count * 2)
    Swag.require(Math.isEqualEpsilon(sampler.values[2], 0.0012839989, Tolerance))
}

// A skin of nineteen joints with its inverse bind matrices, and the joints and weights of its mesh.
#test
{
    let scene = expect Scene.load(testFixturePath("khronos/rigged-figure.glb"))
    Swag.require(scene.skins.count == 1)
    let skin = ref scene.skins[0]
    Swag.require(skin.name == "Armature")
    Swag.require(skin.joints.count == 19 and skin.inverseBindMatrices.count == 19)
    Swag.require(skin.joints[0] == nodeNamed(scene, "torso_joint_1"))
    Swag.require(skin.joints[1] == nodeNamed(scene, "torso_joint_2"))
    Swag.require(skin.skeleton == nodeNamed(scene, "torso_joint_1"))

    // The file stores the second matrix by columns; read into rows, it maps row vectors.
    let matrix = skin.inverseBindMatrices[1]
    Swag.require(Math.isEqualEpsilon(matrix.m[1, 2], -0.9999054, Tolerance))
    Swag.require(Math.isEqualEpsilon(matrix.m[2, 1], 0.9999054, Tolerance))
    Swag.require(Math.isEqualEpsilon(matrix.m[3, 1], -0.8567404, Tolerance))

    let proxy = nodeNamed(scene, "Proxy")
    Swag.require(scene.nodes[proxy].skin == 0)
    let primitive = ref scene.meshes[scene.nodes[proxy].mesh].primitives[0]
    Swag.require(primitive.influences.count == 1)
    let set = ref primitive.influences[0]
    Swag.require(set.joints.count == primitive.positions.count * 4)
    Swag.require(set.joints[4] == 1 and set.joints[5] == 2 and set.joints[6] == 3 and set.joints[7] == 6)
    Swag.require(set.weights[1].isEqualEpsilon({0.0118375, 0.4738737, 0.0861560, 0.4281327}, Tolerance))
    Swag.require(scene.meshes[0].isSkinned())

    Swag.require(scene.animations.count == 1)
    Swag.require(scene.animations[0].channels.count == 57)
    Swag.require(Math.isEqualEpsilon(scene.animations[0].duration(), 1.25, Tolerance))
}

// Several named clips over one skeleton.
#test
{
    let scene = expect Scene.load(testFixturePath("khronos/fox.glb"))
    Swag.require(scene.animations.count == 3)
    Swag.require(Math.isEqualEpsilon(scene.animations[animationNamed(scene, "Survey")].duration(), 3.4166667, Tolerance))
    Swag.require(Math.isEqualEpsilon(scene.animations[animationNamed(scene, "Walk")].duration(), 0.7083333, Tolerance))
    Swag.require(Math.isEqualEpsilon(scene.animations[animationNamed(scene, "Run")].duration(), 1.1583333, Tolerance))
    Swag.require(scene.skins[0].joints.count == 24)
    for animation in scene.animations
    {
        Swag.require(animation.channels.count == 21)
    }
}

// A KHR_animation_pointer channel is dropped, and the extension listed as not read.
#test
{
    let scene = expect Scene.load(testFixturePath("khronos/light-visibility.glb"))
    Swag.require(scene.ignoredExtensions.contains("KHR_animation_pointer"))
    Swag.require(scene.animations.count == 1)
    Swag.require(scene.animations[0].name == "BlinkingBlueLight")
    Swag.require(scene.animations[0].channels.isEmpty())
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
