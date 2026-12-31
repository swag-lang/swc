#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns a clip sampler of three or four numbers per key.
func keys(components: u32, times, values: [..] const f32)->AnimationSampler
{
    var result: #returntype
    result.components = components
    result.times.add(times)
    result.values.add(values)
    return result
}

// Returns a strip that two swinging joints bend, placed three times by a node under a moving and
// turning one, and once by a node of its own.
func herdScene()->Scene
{
    var result: #returntype
    result.nodes.add(Node{name: "Hip", translation: {0, 1, 0}})
    result.nodes.add(Node{name: "Knee", translation: {1, 0, 0}})
    result.nodes.add(Node{name: "Field", rotation: Quaternion.fromAxisAngle({0, 1, 0}, 0.5), scale: {2, 2, 2}})
    result.nodes.add(Node{name: "Herd", translation: {0, 0, 3}, mesh: 0, skin: 0})
    result.nodes.add(Node{name: "Stray", translation: {7, 7, 7}, mesh: 0, skin: 0})
    result.nodes[0].children.add(1)
    result.nodes[2].children.add(3)
    result.roots.add([0_u32, 2, 4])

    result.nodes[3].instances.add(Transform3{{1, 2, 3}, Quaternion.Identity, {1, 1, 1}})
    result.nodes[3].instances.add(Transform3{{-4, 0, 1}, Quaternion.fromAxisAngle({0, 0, 1}, 1), {0.5, 0.5, 0.5}})
    result.nodes[3].instances.add(Transform3{{0, 5, 0}, Quaternion.fromAxisAngle({1, 0, 0}, 2), {1, 3, 1}})

    var strip: Primitive
    strip.positions.add([Vector3{0, 1, 0}, Vector3{1, 1, 0}, Vector3{2, 2, 0}, Vector3{0, 2, 0}])
    strip.indices.add([0_u32, 1, 2, 0, 2, 3])
    var influences: SkinInfluences
    influences.joints.add([0_u16, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0])
    influences.weights.add([Vector4{1, 0, 0, 0}, Vector4{0.5, 0.5, 0, 0}, Vector4{0, 1, 0, 0}, Vector4{0.25, 0.75, 0, 0}])
    strip.influences.add(influences)
    var mesh: Mesh
    mesh.name = "Cow"
    mesh.primitives.add(strip)
    result.meshes.add(mesh)

    var skin: Skin
    skin.name = "Legs"
    skin.joints.add([0_u32, 1])
    skin.inverseBindMatrices.add(Matrix4x4.createTranslation({0, -1, 0}))
    skin.inverseBindMatrices.add(Matrix4x4.createTranslation({-1, -1, 0}))
    result.skins.add(skin)

    var clip: Animation
    clip.samplers.add(keys(4, [0, 1], [0, 0, 0, 1, 0, 0, 0.6, 0.8]))
    clip.samplers.add(keys(3, [0, 1], [0, 0, 0, 6, 0, 0]))
    clip.samplers.add(keys(4, [0, 1], [0, 0, 0, 1, 0, 0.6, 0, 0.8]))
    clip.channels.add(AnimationChannel{1, .Rotation, 0})
    clip.channels.add(AnimationChannel{2, .Translation, 1})
    clip.channels.add(AnimationChannel{2, .Rotation, 2})
    result.animations.add(clip)
    return result
}

// Returns where the first clip of `scene` puts the vertices of every placed mesh at `time`.
func posedVertices(scene: Scene, time: f32)->Array!{Vector3}
{
    var posed = scene
    for ref channel in scene.animations[0].channels
    {
        let node    = ref posed.nodes[channel.target]
        let sampler = ref scene.animations[0].samplers[channel.sampler]
        node.hasMatrix = false
        switch channel.path
        {
        case .Translation: node.translation = Usd.sampleVector(sampler, time)
        case .Rotation:    node.rotation = sampleRotation(sampler, time)
        case .Scale:       node.scale = Usd.sampleVector(sampler, time)
        default:           break
        }
    }

    var result: #returntype
    let worlds = posed.worldTransforms()
    for ref node, index in posed.nodes where node.mesh != NoMesh
    {
        let skin      = ref posed.skins[node.skin]
        let primitive = ref posed.meshes[node.mesh].primitives[0]
        for placement in node.placementCount()
        {
            let offset = node.instances.isEmpty() ? Matrix4x4.createIdentity() : node.instances[placement].toMatrix4x4()
            let place  = worlds[index].inverted().multiplied(offset).multiplied(worlds[index])
            for position, vertex in primitive.positions
            {
                let weight = primitive.influences[0].weights[vertex]
                let weights: [4] f32 = [weight.x, weight.y, weight.z, weight.w]
                var sum:     Vector3
                for amount, slot in weights
                {
                    let joint = primitive.influences[0].joints[vertex * 4 + slot]
                    let bound = skin.inverseBindMatrices[joint].transformPoint(position)
                    sum += place.transformPoint(worlds[skin.joints[joint]].transformPoint(bound)) * amount
                }

                result.add(sum)
            }
        }
    }

    return result
}

// Requires every vertex of `a` to be at the place of one of `b`.
func requireVerticesIn(a, b: Array!{Vector3})
{
    Swag.require(a.count == b.count)
    for expected in a
    {
        var isFound = false
        for actual in b
        {
            isFound = isFound or isNear(expected, actual, 2e-3)
        }

        Swag.require(isFound)
    }
}

// The instances of a skinned mesh share its deformation, in the space of a node that moves.
#test
{
    let scene = herdScene()
    for format in [Usd.FileFormat.Text, .Crate, .Package]
    {
        let read = roundTripUsd(scene, format)
        Swag.require(read.ignoredExtensions.isEmpty())

        // The three instances are still those of one node.
        var instancers = 0_u32
        var placers    = 0_u32
        for ref node in read.nodes where node.mesh != NoMesh
        {
            placers    += 1
            instancers += node.instances.count == 3 ? 1 : 0
        }

        Swag.require(instancers == 1 and placers == 2)
        for time in [0_f32, 0.25, 0.51, 1]
        {
            let given  = posedVertices(scene, time)
            let actual = posedVertices(read, time)
            requireVerticesIn(given, actual)
            requireVerticesIn(actual, given)
        }
    }
}

// A node that flattens its instances has no space to place them in.
#test
{
    var scene = herdScene()
    scene.nodes[3].scale = {1, 0, 1}
    var error: Swag.Error
    discard catch Usd.encode(scene, .Text) into error
    Swag.require(not error.isEmpty())
    Swag.require(Utf8.contains(Errors.message(error.value()), "node 3"))
}
