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

// What the inputs of a preview surface, and the nodes of its textures, take from a material.
namespace SurfaceInputs
{
    func reflectionScale(material: Material)->Vector4 => {1, material.roughness, material.metallic, 1}
    func coatScale(material: Material)->Vector4 => {material.clearcoat.factor, 1, 1, 1}
    func coatRoughnessScale(material: Material)->Vector4 => {1, material.clearcoat.roughness, 1, 1}
    func glow(material: Material)->Vector3 => material.emissive * material.emissiveStrength

    func occlusionScale(material: Material)->Vector4
    {
        let strength = material.occlusionStrength
        return {strength, strength, strength, 1}
    }

    func occlusionBias(material: Material)->Vector4
    {
        let rest = 1 - material.occlusionStrength
        return {rest, rest, rest, 0}
    }

    func normalScale(material: Material)->Vector4 => {2 * material.normalScale, 2 * material.normalScale, 2, 1}
    func normalBias(material: Material)->Vector4 => {-material.normalScale, -material.normalScale, -1, 0}

    func emissiveScale(material: Material)->Vector4
    {
        let color = glow(material)
        return {color.x, color.y, color.z, 1}
    }

    // Returns how much the surface covers the background: an opaque one hides what it does not
    // transmit, and metals transmit nothing.
    func opacity(material: Material)->f32
    {
        return material.alphaMode == .Opaque ? 1 - material.transmission * (1 - material.metallic) : material.baseColor.w
    }

    // Returns the translation of the transform of texture coordinates for flipped ones.
    //
    // The transform maps coordinates whose V points down. Between two flips of V, it keeps its
    // scale, turns the other way round, and moves the origin from the top to the bottom.
    func translation(transform: TextureTransform)->Vector2
    {
        let scale = transform.scale
        return {transform.offset.x + transform.rotation.sin() * scale.y,
                1 - transform.offset.y - transform.rotation.cos() * scale.y}
    }
}

// An attribute of the network of a material that a clip animates.
private struct AnimatedInput
{
    prim:     u32
    name:     string
    typeName: string
    slot:     TextureSlot     // Texture the prim reads or places.
    evaluate: func(*const Material, TextureSlot)->Value
}

private func number(value: f32)->Value    => scalarValue!{f32}(.Float, value)
private func pair(value: Vector2)->Value  => scalarValue!{Vector2}(.Vec2f, value)
private func color(value: Vector3)->Value => scalarValue!{Vector3}(.Vec3f, value)
private func quad(value: Vector4)->Value  => scalarValue!{Vector4}(.Vec4f, value)

private func diffuseColor(material: *const Material, _: TextureSlot)->Value
{
    return color({material.baseColor.x, material.baseColor.y, material.baseColor.z})
}

impl SceneWriter
{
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

    // Adds the time samples of the material being written to the shaders under its prim `parent`.
    mtd animateMaterial(parent: u32, source: Material)
    {
        if .materialChannels.isEmpty()
        {
            return
        }

        let inputs = .animatedInputs(parent, source)
        for input in inputs
        {
            // A texture node without a factor has no attribute for it yet.
            let prim = ref .layer.prims[input.prim]
            if prim.property(input.name) == null
            {
                prim.author(input.name, input.typeName, input.evaluate(ref source, input.slot))
            }
        }

        // A product of two properties, or a turn around a corner, bends between their keyframes.
        let glows  = .animates(.Emissive) and .animates(.EmissiveStrength)
        let clears = .animates(.Transmission) and .animates(.Metallic)
        var turns  = false
        for channel in .materialChannels
        {
            turns = turns or channel.path == .TextureRotation
        }

        var material = source
        for time in .timesOf(.materialChannels, glows or clears or turns)
        {
            for channel in .materialChannels
            {
                .pose(channel, time, materialNumbers(ref material, channel.path, channel.slot))
            }

            for input in inputs
            {
                for ref property in .layer.prims[input.prim].properties where property.name == input.name
                {
                    property.samples.times.add(.clip.timeCode(time))
                    property.samples.values.add(input.evaluate(ref material, input.slot))
                    break
                }
            }
        }

        for input in inputs
        {
            settleSamples(ref .layer.prims[input.prim])
        }
    }

    // Lists the attributes that hold the numbers of `source` in the network written under `parent`.
    private mtd const animatedInputs(parent: u32, source: Material)->Array!{AnimatedInput}
    {
        var result: #returntype

        // Inputs of the surface. A connected one leaves its factor to the texture node.
        func add(layer: *const Layer, result: *Array!{AnimatedInput}, prim: u32, name, typeName: string, evaluate: func(*const Material, TextureSlot)->Value)
        {
            let property = layer.prims[prim].property(name)
            if property != null and not property.targets.isExplicit
            {
                result.add(AnimatedInput{prim, name, typeName, .BaseColor, evaluate})
            }
        }

        let layer   = ref .layer
        let surface = .childNamed(parent, "Surface")
        add(layer, ref result, surface, "inputs:opacity", "float", func(material, _) => number(SurfaceInputs.opacity(material)))

        // A threshold of zero would blend a surface that is cut.
        add(layer, ref result, surface, "inputs:opacityThreshold", "float", func(material, _) => number(Math.max(material.alphaCutoff, 1e-4)))
        if source.unlit
        {
            add(layer, ref result, surface, "inputs:emissiveColor", "color3f", ref diffuseColor)
        }
        else
        {
            add(layer, ref result, surface, "inputs:diffuseColor", "color3f", ref diffuseColor)
            add(layer, ref result, surface, "inputs:metallic", "float", func(material, _) => number(material.metallic))
            add(layer, ref result, surface, "inputs:roughness", "float", func(material, _) => number(material.roughness))
            add(layer, ref result, surface, "inputs:emissiveColor", "color3f", func(material, _) => color(SurfaceInputs.glow(material)))
            add(layer, ref result, surface, "inputs:ior", "float", func(material, _) => number(material.ior))
            add(layer, ref result, surface, "inputs:clearcoat", "float", func(material, _) => number(material.clearcoat.factor))
            add(layer, ref result, surface, "inputs:clearcoatRoughness", "float", func(material, _) => number(material.clearcoat.roughness))
        }

        // Factors and transforms of the textures.
        for slot in TextureSlot
        {
            var kind = slot
            let name = Reflection.enumName(TextureSlot, ref kind, fullyQualified: false)
            let prim = .childNamed(parent, name)
            if prim == NoPrim
            {
                continue
            }

            const Scale = "inputs:scale"
            const Bias  = "inputs:bias"
            switch slot
            {
            case .BaseColor:
                result.add(AnimatedInput{prim, Scale, "float4", slot, func(material, _) => quad(material.baseColor)})

            case .MetallicRoughness:
                result.add(AnimatedInput{prim, Scale, "float4", slot, func(material, _) => quad(SurfaceInputs.reflectionScale(material))})

            case .Occlusion:
                result.add(AnimatedInput{prim, Scale, "float4", slot, func(material, _) => quad(SurfaceInputs.occlusionScale(material))})
                result.add(AnimatedInput{prim, Bias, "float4", slot, func(material, _) => quad(SurfaceInputs.occlusionBias(material))})

            case .Normal:
                result.add(AnimatedInput{prim, Scale, "float4", slot, func(material, _) => quad(SurfaceInputs.normalScale(material))})
                result.add(AnimatedInput{prim, Bias, "float4", slot, func(material, _) => quad(SurfaceInputs.normalBias(material))})

            case .Emissive:
                result.add(AnimatedInput{prim, Scale, "float4", slot, func(material, _) => quad(SurfaceInputs.emissiveScale(material))})

            case .Clearcoat:
                result.add(AnimatedInput{prim, Scale, "float4", slot, func(material, _) => quad(SurfaceInputs.coatScale(material))})

            case .ClearcoatRoughness:
                result.add(AnimatedInput{prim, Scale, "float4", slot, func(material, _) => quad(SurfaceInputs.coatRoughnessScale(material))})

            default:
                break
            }

            let place = .childNamed(parent, Format.toString("%Transform", name))
            if place != NoPrim
            {
                result.add(AnimatedInput{place, "inputs:rotation", "float", slot, func(material, slot) => number(material.texture(slot).transform.rotation.toDegrees())})
                result.add(AnimatedInput{place, Scale, "float2", slot, func(material, slot) => pair(material.texture(slot).transform.scale)})
                result.add(AnimatedInput{place, "inputs:translation", "float2", slot, func(material, slot) => pair(SurfaceInputs.translation(material.texture(slot).transform))})
            }
        }

        return result
    }

    private mtd const childNamed(parent: u32, name: string)->u32
    {
        for child in .layer.prims[parent].children where .layer.prims[child].name == name
        {
            return child
        }

        return NoPrim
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
            if canHold(scene.materials[channel.target], channel.path, channel.slot)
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

// Reports whether a preview surface follows `path` of `material`, or `material` does not read it.
private func canHold(material: Material, path: AnimationPath, slot: TextureSlot)->bool
{
    if path.isTextureTransform()
    {
        switch slot
        {
        case .BaseColor: return true
        case .MetallicRoughness, .Normal, .Occlusion, .Emissive, .Clearcoat, .ClearcoatRoughness: return true
        default:         return material.unlit or not material.texture(slot).isPresent()
        }
    }

    switch path
    {
    case .BaseColor, .Metallic, .Roughness, .NormalScale,
         .OcclusionStrength, .Emissive, .EmissiveStrength:
        return true

    case .AlphaCutoff, .Ior, .Clearcoat, .ClearcoatRoughness: return true
    case .Transmission:         return material.unlit or (material.alphaMode == .Opaque and not material.texture(.Transmission).isPresent())
    case .ClearcoatNormalScale: return material.unlit or not material.texture(.ClearcoatNormal).isPresent()
    default: return material.unlit
    }
}
