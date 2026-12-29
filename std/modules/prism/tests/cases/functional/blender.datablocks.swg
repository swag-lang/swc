#global private

using Core, Core.Math

// Reference values of one frame of `datablocks-*.blend`, read from Blender.
struct DatablockFrame
{
    time:       f32     // Seconds from the first frame at 24 frames per second.
    fov:        f32
    shift:      f32
    near:       f32
    far:        f32
    halfOrtho:  f32
    intensity:  f32
    color:      Vector3
    spotOuter:  f32
    spotInner:  f32
    areaSize:   f32
    base:       Vector4
    roughness:  f32
    emission:   f32
    metallic:   f32
}

const DatablockFrames: [4] DatablockFrame = [
    {0, 0.563197, 0, 0.1, 100, 2, 543.514, {1, 0, 0}, 0.349066, 0.314159, 1, {1, 0, 0, 1}, 0.2, 0, 0},
    {0.25, 0.464459, 0.078125, 0.1625, 162.5, 2.46875, 1392.755, {0.84375, 0.078125, 0.15625}, 0.403607, 0.338021,
     1.3125, {0.84375, 0.15625, 0, 0.882813}, 0.29375, 0.625, 0.15625},
    {0.5, 0.33435, 0.25, 0.3, 300, 3.5, 3261.085, {0.5, 0.25, 0.5}, 0.523599, 0.366519, 2, {0.5, 0.5, 0, 0.625}, 0.5,
     2, 0.5},
    {1, 0.237118, 0.5, 0.5, 500, 5, 5978.655, {0, 0.5, 1}, 0.698132, 0.349066, 3, {0, 1, 0, 0.25}, 0.8, 4, 1}]

func indexOfCamera(scene: *const Prism.Scene, name: string)->u32
{
    for ref camera, index in scene.cameras where camera.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false, name)
    return 0
}

func indexOfLight(scene: *const Prism.Scene, name: string)->u32
{
    for ref light, index in scene.lights where light.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false, name)
    return 0
}

func indexOfMaterial(scene: *const Prism.Scene, name: string)->u32
{
    for ref material, index in scene.materials where material.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false, name)
    return 0
}

func close(value, expected, tolerance: f32)
{
    Swag.require(Math.abs(value - expected) <= tolerance)
}

// Cameras, lights and node materials follow their data-block actions at sampled frames, in
// both the curve layout of Blender 4.2 and the layered one of 5.3.
#test
{
    for name in ["datablocks-4.2.blend", "datablocks-5.3.blend"]
    {
        var scene    = expect Prism.Scene.load(testFixturePath(name))
        let eye      = indexOfCamera(ref scene, "Lens")
        let plan     = indexOfCamera(ref scene, "Flat")
        let bulb     = indexOfLight(ref scene, "Bulb")
        let beam     = indexOfLight(ref scene, "Beam")
        let panel    = indexOfLight(ref scene, "Panel")
        let glow     = indexOfMaterial(ref scene, "Glow")
        let restFov  = scene.cameras[eye].verticalFov.radians
        let restWide = scene.lights[panel].width
        let restFlux = scene.lights[panel].intensity * restWide * restWide
        Swag.require(scene.materials[glow].alphaMode == .Blend)
        close(restFov, DatablockFrames[0].fov, 1e-5)

        let rig = Prism.AnimationRig.create(ref scene)
        for ref frame in DatablockFrames
        {
            var pose = Prism.AnimationInstance.create(ref rig)
            for clip in scene.animations.count
            {
                pose.players.add(Prism.AnimationPlayer{clip: cast(u32, clip), time: frame.time})
            }

            pose.evaluateNodes()
            let camera = pose.camera(eye)
            close(camera.verticalFov.radians, frame.fov, 2e-3)
            close(camera.xShift, frame.shift, 1e-3)
            close(camera.nearPlane, frame.near, 1e-3)
            close(camera.farPlane, frame.far, 0.5)
            let flat = pose.camera(plan)
            close(flat.xMagnify, frame.halfOrtho, 2e-3)
            close(flat.yMagnify, frame.halfOrtho * 9 / 16, 2e-3)
            let point = pose.light(bulb)
            close(point.intensity, frame.intensity, frame.intensity * 3e-3)
            Swag.require(point.color.isEqualEpsilon(frame.color, 3e-3))
            let spot = pose.light(beam)
            close(spot.outerConeAngle.radians, frame.spotOuter, 2e-3)
            close(spot.innerConeAngle.radians, frame.spotInner, 2e-3)
            let area = pose.light(panel)
            close(area.width, frame.areaSize, 2e-3)
            close(area.height, frame.areaSize, 2e-3)
            close(area.intensity * area.width * area.height, restFlux, restFlux * 2e-3)
            let material = unwrap pose.material(glow)
            Swag.require(material.baseColor.isEqualEpsilon(frame.base, 3e-3))
            close(material.roughness, frame.roughness, 3e-3)
            close(material.emissiveStrength, frame.emission, 1e-2)
            close(material.metallic, frame.metallic, 3e-3)
        }
    }
}

// An Emission shader draws its color both as the unlit base color and as the emission.
#test
{
    for name in ["datablocks-4.2.blend", "datablocks-5.3.blend"]
    {
        var scene = expect Prism.Scene.load(testFixturePath(name))
        let neon  = indexOfMaterial(ref scene, "Neon")
        let rig   = Prism.AnimationRig.create(ref scene)
        var pose  = Prism.AnimationInstance.create(ref rig)
        for clip in scene.animations.count
        {
            pose.players.add(Prism.AnimationPlayer{clip: cast(u32, clip), looping: false, time: 1})
        }

        pose.evaluateNodes()
        let material = unwrap pose.material(neon)
        Swag.require(material.baseColor.isEqualEpsilon({0, 0, 1, 1}, 3e-3))
        Swag.require(material.emissive.isEqualEpsilon({0, 0, 1}, 3e-3))
    }
}

// A keyed viewport visibility becomes a stepped channel. It hides the object but not its
// children, and an object hidden in the saved frame is imported hidden.
#test
{
    for name in ["datablocks-4.2.blend", "datablocks-5.3.blend"]
    {
        let scene = expect Prism.Scene.load(testFixturePath(name))
        var shown: [2] bool
        for clip in scene.animations
        {
            for channel in clip.channels where channel.path == .Visibility
            {
                let node    = ref scene.nodes[channel.target]
                let sampler = ref clip.samplers[channel.sampler]
                Swag.require(sampler.interpolation == .Step and sampler.components == 1)
                Swag.require(node.mesh != Prism.NoMesh and node.children.isEmpty())
                let which = node.name == "Shell" ? 0 : 1
                Swag.require(node.name == (which ? "Ghost" : "Shell"))
                shown[which] = true

                // Frame 13 flips the visibility and frame 25 restores it.
                var values: [3] f32
                for time, index in [0_f32, 0.5, 1]
                {
                    for key, position in sampler.times where key <= time + 1e-5
                    {
                        values[index] = sampler.values[position]
                    }
                }

                let initial = which ? 0_f32 : 1_f32
                Swag.require(values[0] == initial and values[1] == 1 - initial and values[2] == initial)
                Swag.require(node.visible == (which == 0))
            }
        }

        Swag.require(shown[0] and shown[1])
        for ref node in scene.nodes where node.name == "Core"
        {
            Swag.require(node.visible and node.mesh != Prism.NoMesh)
        }
    }
}

// Without nodes a material's viewport roughness drives its surface.
#test
{
    let scene = expect Prism.Scene.load(testFixturePath("datablocks-4.2.blend"))
    let plain = indexOfMaterial(ref scene, "Plain")
    var found = false
    for clip in scene.animations
    {
        for channel in clip.channels where channel.path == .Roughness and channel.target == plain
        {
            let sampler = ref clip.samplers[channel.sampler]
            close(sampler.values[0], 0.1, 1e-5)
            close(sampler.values.back(), 0.9, 1e-5)
            found = true
        }
    }

    Swag.require(found)
}
