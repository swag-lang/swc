#global namespace Usd

using Core, Core.Math

// The channels of the exported clip that drive lights, cameras and materials.
struct ObjectTracks
{
    clip: maybe *const Animation
    private channels: HashTable!{u64, Array!{u32}}     // Indices in the channels of the clip, by `keyOf`.
}

impl ObjectTracks
{
    func create(clip: maybe *const Animation)->ObjectTracks
    {
        var result: #returntype
        result.clip = clip
        if clip == null
        {
            return result
        }

        for ref channel, index in clip.channels where channel.path.target() != .Node
        {
            let key = keyOf(channel.path.target(), channel.target)
            if not result.channels.contains(key)
            {
                result.channels.add(key, {})
            }

            result.channels[key].add(cast(u32, index))
        }

        return result
    }

    private func keyOf(target: AnimationTarget, index: u32)->u64 => Math.make64(cast(u32, target), index)

    // Returns the channels that drive object `index` of a kind.
    mtd const channelsOf(target: AnimationTarget, index: u32)->Array!{*const AnimationChannel}
    {
        var result: #returntype
        if let known = .channels.tryFind(keyOf(target, index))
        {
            for channel in known.value
            {
                result.add(ref .clip!.channels[channel])
            }
        }

        return result
    }

    mtd const drives(target: AnimationTarget, index: u32, path: AnimationPath)->bool
    {
        for channel in .channelsOf(target, index) where channel.path == path
        {
            return true
        }

        return false
    }

    // Reports whether the base color of material `index` leaves white during the clip.
    mtd const tints(index: u32)->bool
    {
        for channel in .channelsOf(.Material, index) where channel.path == .BaseColor
        {
            let sampler = ref .clip!.samplers[channel.sampler]
            var color: [4] f32
            for time in sampler.times
            {
                sampleValues(sampler, time, color)
                if color[0] != 1 or color[1] != 1 or color[2] != 1
                {
                    return true
                }
            }
        }

        return false
    }
}

impl SceneWriter
{
    // Reports whether the clip drives the material being written.
    mtd const isAnimated()->bool => not .materialChannels.isEmpty()

    // Reports whether the clip drives `path` of the material being written.
    mtd const animates(path: AnimationPath)->bool
    {
        for channel in .materialChannels where channel.path == path
        {
            return true
        }

        return false
    }

    // Reports whether the clip moves the coordinates of the texture in `slot`.
    mtd const animatesCoordinates(slot: TextureSlot)->bool
    {
        for channel in .materialChannels where channel.path.isTextureTransform() and channel.slot == slot
        {
            return true
        }

        return false
    }

    // Adds the time samples of light `index` to its prim, whose attributes `authorLight` wrote.
    mtd animateLight(prim, index: u32, scales: [3] f32)
    {
        let channels = .objects.channelsOf(.Light, index)
        if channels.isEmpty()
        {
            return
        }

        // A softness is a ratio of angles, and a tube shares its light between its side and its caps.
        var light     = .scene.lights[index]
        var isResized = false
        var isBent    = false
        for channel in channels
        {
            isResized = isResized or channel.path == .LightRadius
            isBent    = isBent or
                        channel.path == .OuterConeAngle or
                        (light.kind == .Tube and (channel.path == .LightRadius or channel.path == .LightLength))
        }

        for time in .timesOf(channels, isBent)
        {
            for channel in channels
            {
                .pose(channel, time, lightNumbers(ref light, channel.path))
            }

            var posed: Prim
            authorLight(ref posed, light, scales, isResized)
            .addSamples(prim, posed, time)
        }

        settleSamples(ref .layer.prims[prim])
    }

    // Adds the time samples of camera `index` to its prim, whose attributes `authorCamera` wrote.
    mtd animateCamera(prim, index: u32, scales: [3] f32)
    {
        let channels = .objects.channelsOf(.Camera, index)
        if channels.isEmpty()
        {
            return
        }

        // A focal length is not in proportion to the angle it sees.
        var camera = .scene.cameras[index]
        var isBent = false
        for channel in channels
        {
            isBent = isBent or channel.path == .VerticalFov
        }

        for time in .timesOf(channels, isBent)
        {
            for channel in channels
            {
                .pose(channel, time, cameraNumbers(ref camera, channel.path))
            }

            var posed: Prim
            authorCamera(ref posed, camera, scales)
            .addSamples(prim, posed, time)
        }

        settleSamples(ref .layer.prims[prim])
    }

    // Adds the time samples of the material being written to its prim and its shaders, the last
    // prims of the layer.
    //
    // At each time, the networks are written again for the material as it is then, and leave their
    // numbers. So the two surfaces of a material always say the same.
    mtd animateMaterial(prim: u32, source: Material, look: MaterialLook) fail
    {
        if not .isAnimated()
        {
            return
        }

        // A product of two properties, or a turn around a corner, bends between their keyframes.
        let glows  = .animates(.Emissive) and .animates(.EmissiveStrength)
        let clears = .animates(.Transmission) and .animates(.Metallic)
        var isBent = glows or clears or (look.isLayered and .bendsOpenPbr(source))
        for channel in .materialChannels
        {
            isBent = isBent or channel.path == .TextureRotation
        }

        let end      = cast(u32, .layer.prims.count)
        let parent   = .layer.prims[prim].parent
        let name     = .layer.prims[prim].name
        var material = source
        for time in .timesOf(.materialChannels, isBent)
        {
            try checkExportCancellation()
            for channel in .materialChannels
            {
                .pose(channel, time, materialNumbers(ref material, channel.path, channel.slot, channel.parameterIndex))
            }

            let posed = .layer.addPrim(parent, name, "Material")
            try .writeNetworks(posed, material, look)
            Swag.assert(.layer.prims.count - posed == end - prim)
            for index in end - prim
            {
                .takeSamples(prim + index, posed + index, time)
            }

            .layer.prims.resize(end)
            .layer.prims[parent].children.removeBack()
        }

        for index in prim until end
        {
            settleSamples(ref .layer.prims[index])
        }
    }

    // Adds the numbers of prim `posed` as samples of the same attributes of `prim`.
    private mtd takeSamples(prim, posed: u32, time: f32)
    {
        let code       = .clip.timeCode(time)
        let properties = ref .layer.prims[prim].properties
        for ref property, index in .layer.prims[posed].properties
        {
            switch property.value.type
            {
            case .Float, .Vec2f, .Vec3f, .Vec4f:
                Swag.assert(properties[index].name == property.name)
                properties[index].samples.times.add(code)
                properties[index].samples.values.add(#move property.value)

            default:
                break
            }
        }
    }

    // Returns the seconds, increasing, where the attributes that `channels` drive need a sample.
    private mtd const timesOf(channels: Array!{*const AnimationChannel}, isBent: bool)->Array!{f32}
    {
        var result: #returntype
        for channel in channels
        {
            .clip.addTimes(ref result, ref .clip.clip!.samplers[channel.sampler], isBent)
        }

        ClipTracks.order(ref result)
        return result
    }

    // Writes the value of `channel` at `time` to `numbers`, as an instance playing the clip does.
    private mtd const pose(channel: *const AnimationChannel, time: f32, numbers: [*] f32)
    {
        let values = numbers[0 until channel.path.components()]
        sampleValues(ref .clip.clip!.samplers[channel.sampler], time, values)
        for ref value in values
        {
            deref value = clampNumber(channel.path, deref value)
        }
    }

    // Adds the attributes of `posed` as samples of the same ones of `prim`.
    private mtd addSamples(prim: u32, posed: Prim, time: f32)
    {
        let properties = ref .layer.prims[prim].properties
        Swag.assert(properties.count == posed.properties.count)
        for ref property, index in posed.properties
        {
            properties[index].samples.times.add(.clip.timeCode(time))
            properties[index].samples.values.add(property.value)
        }
    }
}

// Keeps the samples of the attributes that change. A constant one needs a sample only when the
// clip holds it away from its value at rest.
private func settleSamples(prim: *Prim)
{
    for ref property in prim.properties where property.sampleCount() and not property.varies()
    {
        let isRest = Slice.equals(property.samples.values[0].bytes.toSlice(), property.value.bytes.toSlice())
        let kept   = isRest ? 0_u64 : 1
        property.samples.times.resize(kept)
        property.samples.values.resize(kept)
    }
}

// Fails when clip `index` animates what the attributes of USD cannot hold, on an object that the
// file shows. A property that does nothing on its object loses nothing.
func checkLosses(scene: Scene, index: u32, tree: NodeTree) fail
{
    let clip = ref scene.animations[index]
    for ref channel, channelIndex in clip.channels
    {
        let target = channel.path.target()
        var object: string
        switch target
        {
        case .Light:
            if channel.path != .LightRange or
               scene.lights[channel.target].kind == .Directional or
               not isPlaced(scene, tree, channel.target)
            {
                continue
            }

            object = "light"

        case .Material:

            // Only an OpenPBR surface multiplies two textures, and an unlit material has none.
            let material = ref scene.materials[channel.target]
            if not channel.path.isTextureTransform() or
               channel.slot != .Opacity or
               not material.unlit or
               not multipliesOpacity(scene, deref material)
            {
                continue
            }

            object = "material"

        default:
            continue
        }

        if isMoving(ref clip.samplers[channel.sampler])
        {
            var path = channel.path
            fail unsupportedError("USD cannot store animation %: channel % animates % of % %, which has no USD attribute; export another clip or none",
                                  index,
                                  channelIndex,
                                  Reflection.enumName(AnimationPath, ref path, fullyQualified: false),
                                  object,
                                  channel.target)
        }
    }
}

private func isPlaced(scene: Scene, tree: NodeTree, light: u32)->bool
{
    for node in tree.order where scene.nodes[node].light == light
    {
        return true
    }

    return false
}

private func isMoving(sampler: *const AnimationSampler)->bool
{
    let stride = sampler.values.count / sampler.times.count
    for value, index in sampler.values where value != sampler.values[index % stride]
    {
        return true
    }

    return false
}
