#global private

using Core, Core.Math

// Adds to `clip` a channel that drives property `path` of object `target` with keyframes one
// second apart, `components` numbers of `values` each.
func addKeys(clip: *Animation, target: u32, path: AnimationPath, values: [..] const f32, interpolation = Interpolation.Linear, slot = TextureSlot.BaseColor)
{
    var sampler = AnimationSampler{components: path.components(), interpolation: interpolation}
    for key in values.count / sampler.components
    {
        sampler.times.add(cast(f32, key))
    }

    sampler.values.add(values)
    clip.channels.add({target, path, cast(u32, clip.samplers.count), slot})
    clip.samplers.add(#move sampler)
}

// A triangle under a carrier node, and a light under the same carrier.
func carriedScene()->Scene
{
    var result:   #returntype
    var triangle: Primitive
    triangle.positions.add([Vector3{0, 0, 0}, Vector3{1, 0, 0}, Vector3{0, 1, 0}])
    triangle.indices.add([0, 1, 2])
    triangle.material = 0
    var mesh: Mesh
    mesh.primitives.add(#move triangle)
    result.meshes.add(#move mesh)
    result.materials.add(Material{name: "Paint", metallic: 0.25})
    result.lights.add(Light{name: "Lamp", kind: .Spot, intensity: 2, range: 8})

    var carrier = Node{name: "Carrier"}
    carrier.children.add([1, 2])
    result.nodes.add(#move carrier)
    result.nodes.add(Node{name: "Triangle", mesh: 0})
    result.nodes.add(Node{name: "Light", light: 0})
    result.roots.add(0)
    return result
}

// Every property names one kind of object and a fixed number of values.
#test
{
    Swag.require(AnimationPath.Weights.target() == .Node and AnimationPath.Visibility.target() == .Node)
    Swag.require(AnimationPath.BaseColor.target() == .Material and AnimationPath.TextureScale.target() == .Material)
    Swag.require(AnimationPath.LightColor.target() == .Light and AnimationPath.AngularDiameter.target() == .Light)
    Swag.require(AnimationPath.VerticalFov.target() == .Camera and AnimationPath.YMagnify.target() == .Camera)
    Swag.require(AnimationPath.BaseColor.components() == 4 and AnimationPath.TextureOffset.components() == 2)
    Swag.require(AnimationPath.Visibility.components() == 1 and AnimationPath.Weights.components() == 0)
}

// Each material, light and camera property lands in the field it names, and only there.
#test
{
    var scene = carriedScene()
    scene.cameras.add(Camera{name: "Eye"})
    var clip:   Animation
    var number: f32
    for path in AnimationPath where path >= .BaseColor
    {
        var values: Array!{f32}
        for _ in path.components()
        {
            number += 0.01
            values.add(number)
        }

        addKeys(ref clip, 0, path, values.toSlice(), slot: .Emissive)
    }

    scene.animations.add(#move clip)
    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.players.add(AnimationPlayer{clip: 0})
    pose.evaluateNodes()

    let material = unwrap pose.material(0)
    requireNear(material.baseColor.x, 0.01)
    requireNear(material.baseColor.w, 0.04)
    requireNear(material.metallic, 0.05)
    requireNear(material.roughness, 0.06)
    requireNear(material.normalScale, 0.07)
    requireNear(material.occlusionStrength, 0.08)
    requireNear(material.emissive.z, 0.11)
    requireNear(material.emissiveStrength, 0.12)
    requireNear(material.alphaCutoff, 0.13)
    requireNear(material.ior, 0.14)
    requireNear(material.specular.factor, 0.15)
    requireNear(material.specular.color.x, 0.16)
    requireNear(material.clearcoat.factor, 0.19)
    requireNear(material.clearcoat.roughness, 0.20)
    requireNear(material.clearcoat.normalScale, 0.21)
    requireNear(material.sheen.color.x, 0.22)
    requireNear(material.sheen.roughness, 0.25)
    requireNear(material.transmission, 0.26)
    requireNear(material.volume.thickness, 0.27)
    requireNear(material.volume.attenuationDistance, 0.28)
    requireNear(material.volume.attenuationColor.x, 0.29)
    requireNear(material.iridescence.factor, 0.32)
    requireNear(material.iridescence.ior, 0.33)
    requireNear(material.iridescence.thicknessMinimum, 0.34)
    requireNear(material.iridescence.thicknessMaximum, 0.35)
    requireNear(material.anisotropy.strength, 0.36)
    requireNear(material.anisotropy.rotation.radians, 0.37)
    requireNear(material.dispersion, 0.38)
    requireNear(material.diffuseTransmission.factor, 0.39)
    requireNear(material.diffuseTransmission.color.x, 0.40)
    let transform = material.texture(.Emissive).transform
    requireNear(transform.offset.x, 0.43)
    requireNear(transform.rotation.radians, 0.45)
    requireNear(transform.scale.y, 0.47)
    Swag.require(material.texture(.BaseColor).transform.isIdentity())

    let light = pose.light(0)
    requireNear(light.color.x, 0.48)
    requireNear(light.intensity, 0.51)
    requireNear(light.range, 0.52)
    requireNear(light.innerConeAngle.radians, 0.53)
    requireNear(light.outerConeAngle.radians, 0.54)
    requireNear(light.radius, 0.55)
    requireNear(light.length, 0.56)
    requireNear(light.width, 0.57)
    requireNear(light.height, 0.58)
    requireNear(light.angularDiameter.radians, 0.59)

    let camera = pose.camera(0)
    requireNear(camera.verticalFov.radians, 0.60)
    requireNear(camera.aspect, 0.61)
    requireNear(camera.nearPlane, 0.62)
    requireNear(camera.farPlane, 0.63)
    requireNear(camera.xMagnify, 0.64)
    requireNear(camera.yMagnify, 0.65)
}

// Clips blend a property by weight and complete it with its value in the scene. An infinite
// distance at rest leaves the values of a clip that covers it alone finite.
#test
{
    var scene = carriedScene()
    var fade, still: Animation
    addKeys(ref fade, 0, .Metallic, [1, 0])
    addKeys(ref fade, 0, .AttenuationDistance, [2, 4])
    addKeys(ref still, 0, .Metallic, [0.5])
    scene.animations.add(#move fade)
    scene.animations.add(#move still)
    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.evaluateNodes()
    requireNear((unwrap pose.material(0)).metallic, 0.25)

    pose.players.add(AnimationPlayer{clip: 0, time: 0.5})
    pose.evaluateNodes()
    requireNear((unwrap pose.material(0)).metallic, 0.5)
    requireNear((unwrap pose.material(0)).volume.attenuationDistance, 3)

    pose.players[0].weight = 0.5
    pose.players[0].time   = 0
    pose.evaluateNodes()
    requireNear((unwrap pose.material(0)).metallic, 0.625)

    pose.players[0].weight = 1
    pose.players.add(AnimationPlayer{clip: 1})
    pose.evaluateNodes()
    requireNear((unwrap pose.material(0)).metallic, 0.75)

    pose.players.clear()
    pose.evaluateNodes()
    requireNear((unwrap pose.material(0)).metallic, 0.25)
}

// A spline that passes its keyframes stays within what shading reads.
#test
{
    var scene = carriedScene()
    var clip: Animation
    addKeys(ref clip, 0, .Metallic, [0, 0, 0])
    clip.samplers[0].interpolation = .CubicSpline
    clip.samplers[0].times.clear()
    clip.samplers[0].times.add([0, 1])
    clip.samplers[0].values.clear()
    clip.samplers[0].values.add([0, 0, -8, -8, 0, 0])
    scene.animations.add(#move clip)
    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.players.add(AnimationPlayer{clip: 0, time: 0.25})
    pose.evaluateNodes()
    Swag.require((unwrap pose.material(0)).metallic == 0)
}

// A visibility jumps at its keyframes, and the clip with the most weight decides it.
#test
{
    var scene = carriedScene()
    var blink, solid: Animation
    addKeys(ref blink, 0, .Visibility, [1, 0, 1])
    addKeys(ref solid, 0, .Visibility, [1])
    scene.animations.add(#move blink)
    scene.animations.add(#move solid)
    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.players.add(AnimationPlayer{clip: 0, time: 0.99})
    pose.evaluateNodes()
    Swag.require(pose.nodeShown(0) and pose.nodeShown(1))
    pose.players[0].time = 1.99
    pose.evaluateNodes()
    Swag.require(not pose.nodeShown(0) and not pose.nodeShown(1) and not pose.nodeShown(2))

    // The rest pose completes a light weight; another clip outweighs it.
    pose.players[0].weight = 0.25
    pose.evaluateNodes()
    Swag.require(pose.nodeShown(1))
    pose.players[0].weight = 0.75
    pose.evaluateNodes()
    Swag.require(not pose.nodeShown(1))
    pose.players.add(AnimationPlayer{clip: 1})
    pose.evaluateNodes()
    Swag.require(pose.nodeShown(1))
}

// A node hidden at rest appears with its mesh and its light where it stands, then goes, in the
// world it was extracted into and in one it was attached to.
#test
{
    var scene = carriedScene()
    scene.nodes[0].visible = false
    var clip: Animation
    addKeys(ref clip, 0, .Visibility, [0, 1, 0], .Step)
    addKeys(ref clip, 0, .Translation, [0, 0, 0, 4, 0, 0, 8, 0, 0], .Step)
    scene.animations.add(#move clip)
    let rig = AnimationRig.create(ref scene)

    for bound in [false, true]
    {
        var world: RenderWorld
        world.extract(ref scene)
        Swag.require(world.instanceCount() == 0 and world.lightCount() == 0 and world.bounds().isEmpty())
        var pose = AnimationInstance.create(ref rig)
        if bound
        {
            pose.bind(ref world)
        }
        else
        {
            pose.attach(ref world)
        }

        pose.players.add(AnimationPlayer{clip: 0})
        pose.evaluate(ref world)
        Swag.require(world.instanceCount() == 0 and world.lightCount() == 0)

        pose.players[0].time = 1.5
        let placed = world.placementRevision
        pose.evaluate(ref world)
        Swag.require(world.instanceCount() == 1 and world.lightCount() == 1 and world.placementRevision != placed)
        requireNear(world.bounds().min.x, 4)
        requireNear(world.bounds().max.x, 5)
        Swag.require(world.instanceOf(1).isValid() == bound and world.lightOf(2).isValid() == bound)
        if bound
        {
            requireNear(world.lightPosition(world.lightOf(2)).x, 4)
        }

        pose.players[0].time = 2
        pose.evaluate(ref world)
        Swag.require(world.instanceCount() == 0 and world.lightCount() == 0 and world.bounds().isEmpty())
        Swag.require(not world.instanceOf(1).isValid() and not world.lightOf(2).isValid())

        // Leaving while hidden, or shown, leaves nothing behind.
        pose.players[0].time = 1
        pose.evaluate(ref world)
        pose.detach(ref world)
        Swag.require(world.instanceCount() == 0 and world.lightCount() == 0)
    }
}

// The jobs of an animator show and hide instances of one rig without losing any.
#test
{
    var scene = carriedScene()
    var clip: Animation
    addKeys(ref clip, 1, .Visibility, [1, 0], .Step)
    scene.animations.add(#move clip)
    let rig = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    world.remove(world.instanceOf(1))

    const Copies = 200
    var poses: Array!{*AnimationInstance}
    defer
    {
        for pose in poses
        {
            Memory.delete(pose)
        }
    }

    for index in Copies
    {
        let pose = Memory.new!{AnimationInstance}()
        deref pose = AnimationInstance.create(ref rig)
        pose.players.add(AnimationPlayer{clip: 0, time: index % 2 ? 1 : 0, looping: false})
        pose.attach(ref world)
        poses.add(pose)
    }

    Swag.require(world.instanceCount() == Copies / 2)
    var animator: Animator
    expect animator.evaluate(poses.toSlice(), ref world)
    Swag.require(world.instanceCount() == Copies / 2)
    for pose in poses
    {
        pose.players[0].time = 0
    }

    expect animator.evaluate(poses.toSlice(), ref world)
    Swag.require(world.instanceCount() == Copies)
    expect animator.evaluate(poses.toSlice(), ref world, 1)
    Swag.require(world.instanceCount() == 0)
}

// An animated light changes its parameters where its node places it.
#test
{
    var scene = carriedScene()
    var clip: Animation
    addKeys(ref clip, 0, .LightIntensity, [2, 6])
    addKeys(ref clip, 0, .LightColor, [1, 1, 1, 0, 1, 0])
    addKeys(ref clip, 0, .LightRange, [8, 4])
    addKeys(ref clip, 0, .OuterConeAngle, [0.5, 1])
    scene.animations.add(#move clip)
    let rig = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    pose.players.add(AnimationPlayer{clip: 0, time: 0.5})
    let revision = world.lightingRevision
    pose.evaluate(ref world)
    let record = world.lights.records[world.lightOf(2).slot]
    requireVector(record.radiance, {2, 4, 2})
    requireNear(record.range, 6)
    requireNear(record.spotOffset / record.spotScale, -Math.cos(0.75_f32))
    Swag.require(world.lightingRevision != revision)
}

// A pose gives the world the materials it animates, once per change, and their authored values
// again once nothing plays.
#test
{
    var scene = carriedScene()
    var clip: Animation
    addKeys(ref clip, 0, .BaseColor, [1, 1, 1, 1, 0, 0, 0, 0])
    scene.animations.add(#move clip)
    let rig = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.materials.isEmpty() and world.materialRevision == 0)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    pose.players.add(AnimationPlayer{clip: 0, time: 0.5})
    pose.evaluate(ref world)
    Swag.require(world.materials.count == 1 and world.materials[0].index == 0)
    requireNear(world.materials[0].value.baseColor.w, 0.5)

    let revision = world.materialRevision
    pose.evaluate(ref world)
    Swag.require(world.materialRevision == revision)
    pose.players.clear()
    pose.evaluate(ref world)
    Swag.require(world.materialRevision != revision and world.materials[0].value.baseColor.w == 1)
}

#test
{
    var scene: Scene
    scene.materials.add({materialShaderParameters: {1, 2, 3, 4}, extraShaderParameters: {5, 6, 7, 8}})
    var clip: Animation
    for lane in [0_u8, 2_u8, 5_u8]
    {
        var sampler = AnimationSampler{components: 1}
        sampler.times.add([0_f32, 1_f32])
        sampler.values.add([0_f32, lane ? -2_f32 : 4_f32])
        clip.channels.add({target: 0, path: .MaterialShaderParameter, sampler: cast(u32, clip.samplers.count), parameterIndex: lane})
        clip.samplers.add(#move sampler)
    }
    scene.animations.add(#move clip)

    let rig = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    var world: RenderWorld
    world.extract(ref scene)
    pose.bind(ref world)
    pose.evaluate(ref world)
    pose.players.add({clip: 0, time: 0.5, looping: false})
    pose.evaluate(ref world)
    let animated = unwrap pose.material(0)
    Swag.require(animated.materialShaderParameters == Vector4{2, 2, -1, 4})
    Swag.require(animated.extraShaderParameters == Vector4{5, -1, 7, 8})
    let placed = unwrap world.material(0, 0)
    Swag.require(placed.materialShaderParameters == Vector4{2, 2, -1, 4})
    Swag.require(placed.extraShaderParameters == Vector4{5, -1, 7, 8})
    pose.players.clear()
    pose.evaluate(ref world)
    Swag.require(animated.materialShaderParameters == Vector4{1, 2, 3, 4})
    Swag.require(animated.extraShaderParameters == Vector4{5, 6, 7, 8})
    let restored = unwrap world.material(0, 0)
    Swag.require(restored.materialShaderParameters == Vector4{1, 2, 3, 4})
    Swag.require(restored.extraShaderParameters == Vector4{5, 6, 7, 8})
}

// A cached property pose still publishes its own material after another copy changes it.
#test
{
    var scene = carriedScene()
    var clip: Animation
    addKeys(ref clip, 0, .Metallic, [0, 1])
    addKeys(ref clip, 0, .LightIntensity, [2, 6])
    scene.animations.add(#move clip)
    let rig = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var first = AnimationInstance.create(ref rig)
    first.bind(ref world)
    first.players.add(AnimationPlayer{clip: 0, time: 0.25, paused: true})
    var second = AnimationInstance.create(ref rig)
    second.players.add(AnimationPlayer{clip: 0, time: 0.75, paused: true})
    second.attach(ref world)

    for _ in 3
    {
        first.evaluate(ref world)
        requireNear((unwrap world.material(0)).metallic, 0.25)
        requireNear(first.light(0).intensity, 3)
        second.evaluate(ref world)
        requireNear((unwrap world.material(0)).metallic, 0.75)
        requireNear(second.light(0).intensity, 5)
    }
}
