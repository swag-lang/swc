#global namespace Usd

using Core, Core.Math

// Numbers in all the baked keyframes of a scene.
private const MinBakedValues = 64 * 1024 * 1024_u64
private func maxBakedValues()->u64 => hostLimit(MinBakedValues, 4)

// A span between two samples is halved where the converted value bends, down to pieces that last
// one frame at 30 per second, and at most this many times.
private const MinPieceSeconds = 1.0 / 30
private const MaxHalvings     = 8_u32

// Share of a value that a straight line between two keyframes may miss.
private const BendTolerance = 2e-3_f32

// The channels of lights, cameras and materials, whose attributes convert together to the values
// of the scene.
struct PropertyAnimation
{
    clip: Animation
    private values: u64     // Numbers in the samplers of `clip`, held under `maxBakedValues()`.
    private known:  HashTable!{u32, KnownTracks}     // Channels of the lights and cameras read so far, by prim.
}

// The channels of a light or camera prim, which its next instance of the same size shares.
private struct KnownTracks
{
    scales:   [3] f64     // Scales of its axes in the world.
    channels: Array!{AnimationChannel}
}

// One property of a scene object, and the first of its numbers among the ones baked together.
struct BakedProperty
{
    path:      AnimationPath
    slot:      TextureSlot
    first:     u32
    isLeftOut: bool     // Whether the scene does not take it.
}

// Samples the properties that the attributes `inputs` of one object give together.
struct PropertyBaker
{
    builder:         *SceneBuilder
    inputs:          Array!{*const Property}
    properties:      Array!{BakedProperty}
    components:      u32      // Numbers of all the properties.
    isBent:          bool     // Whether a property is not in proportion to its attributes.
    private sampler: AnimationSampler     // Every property at every keyframe.
}

private const LightPaths: [..] const AnimationPath = [
    .LightColor, .LightIntensity, .InnerConeAngle, .OuterConeAngle, .LightRadius,
    .LightLength, .LightWidth, .LightHeight, .AngularDiameter]

private const CameraPaths: [..] const AnimationPath = [.VerticalFov, .CameraAspect, .NearPlane, .FarPlane, .XMagnify, .YMagnify, .XShift, .YShift]

// Evaluates the baked properties at a time code, appending their numbers.
alias Evaluate = func||(f64, *Array!{f32})

impl PropertyBaker
{
    mtd add(path: AnimationPath, slot: TextureSlot = .BaseColor)
        where ends .properties
    {
        .properties.add({path: path, slot: slot, first: .components})
        .components += path.components()
    }

    // Samples the properties wherever an input has a sample, and in between where they bend.
    //
    // Values that hold in USD hold in the scene: with a step when every input holds, else with a
    // keyframe just before the jump.
    mtd sample(evaluate: Evaluate) fail
        where ends .sampler.times
        where ends .sampler.values
    {
        var blends, jumps: bool
        var codes:         Array!{f64}
        for input in .inputs
        {
            let count = input.sampleCount()
            codes.add(input.samples.times[0 until count])
            for index in count - 1
            {
                let isHeld = input.holds(index)
                blends = blends or not isHeld
                jumps  = jumps or isHeld
            }
        }

        codes.sort()
        .sampler.interpolation = blends ? .Linear : .Step

        var start:    f64
        var previous: Array!{f32}
        for code, index in codes where Math.isFinite(code) and (previous.isEmpty() or code > start)
        {
            if index % 1024 == 1023
            {
                try checkImportCancellation("USD")
            }

            var values: Array!{f32}
            evaluate(code, ref values)
            if blends and not previous.isEmpty()
            {
                let before = jumps ? .codeBefore(start, code) : code
                var limit: Array!{f32}
                if before < code
                {
                    evaluate(before, ref limit)
                }

                if limit.isEmpty() or .isClose(limit, values)
                {
                    try .refine(start, previous, code, values, evaluate)
                }
                else
                {
                    try .refine(start, previous, before, limit, evaluate)
                    try .addKey(before, limit)
                }
            }

            try .addKey(code, values)
            previous = #move values
            start    = code
        }
    }

    // Returns a time code just before `code`, or `code` when single precision has none after `start`.
    private mtd const codeBefore(start, code: f64)->f64
    {
        let scale  = .builder.timeScale
        let gap    = Math.max(0.01, Math.abs(cast(f64, .builder.seconds(code))) * 2.5e-7 / scale)
        let before = Math.max(code - gap, (start + code) * 0.5)
        return .builder.seconds(start) < .builder.seconds(before) and .builder.seconds(before) < .builder.seconds(code) ? before : code
    }

    // Adds keyframes between two others until straight lines follow the properties.
    private mtd refine(start: f64, first: Array!{f32}, stop: f64, last: Array!{f32}, evaluate: Evaluate, depth = 0_u32) fail
    {
        if not .isBent or
           depth == MaxHalvings or
           (stop - start) * .builder.timeScale < 2 * MinPieceSeconds
        {
            return
        }

        let middle = (start + stop) * 0.5
        var values: Array!{f32}
        evaluate(middle, ref values)

        var straight: Array!{f32}
        straight.reserve(values.count)
        for value, index in first
        {
            straight.add((value + last[index]) * 0.5)
        }

        // A flat span can still hold a bump.
        if .isClose(straight, values)
        {
            return
        }

        try .refine(start, first, middle, values, evaluate, depth + 1)
        try .addKey(middle, values)
        try .refine(middle, values, stop, last, evaluate, depth + 1)
    }

    // Reports whether two sets of numbers look the same, property by property.
    private mtd const isClose(first, second: Array!{f32})->bool
    {
        for property in .properties
        {
            var gap, size: f32
            for index in property.first until property.first + property.path.components()
            {
                gap  = Math.max(gap, Math.abs(first[index] - second[index]))
                size = Math.max(size, Math.max(Math.abs(first[index]), Math.abs(second[index])))
            }

            if gap > size * BendTolerance
            {
                return false
            }
        }

        return true
    }

    private mtd addKey(code: f64, values: Array!{f32}) fail
    {
        // Two time codes can round to the same second.
        let seconds = .builder.seconds(code)
        if not Math.isFinite(seconds) or (not .sampler.times.isEmpty() and seconds <= .sampler.times.back())
        {
            return
        }

        // Only light that a volume does not absorb goes an infinite distance.
        for property in .properties where property.path != .AttenuationDistance
        {
            for index in property.first until property.first + property.path.components()
            {
                if not Math.isFinite(values[index])
                {
                    return
                }
            }
        }

        if .builder.animation.values + .sampler.values.count + values.count > maxBakedValues()
        {
            fail limitError("USD animations exceed the limit of % baked values", maxBakedValues())
        }

        .sampler.times.add(seconds)
        .sampler.values.add(values.toSlice())
    }

    // Stores the properties that leave the numbers `rest` they have in the scene, and returns their
    // channels, for the object 0.
    mtd publish(rest: Array!{f32})->Array!{AnimationChannel}
    {
        let animation = ref .builder.animation
        let baked     = .sampler.values.toSlice()
        var result: #returntype
        for property in .properties where not property.isLeftOut
        {
            let count = property.path.components()
            var varies:   bool
            var isFinite: bool = true
            for key in .sampler.times.count
            {
                let at = key * .components + property.first
                isFinite = isFinite and Math.isFinite(baked[at])
                varies   = varies or not Slice.equals(baked[at until at + count], rest[property.first until property.first + count])
            }

            if not varies
            {
                continue
            }

            if not isFinite
            {
                .builder.ignore("USD attenuation distance that becomes infinite")
                continue
            }

            var sampler = AnimationSampler{times: .sampler.times, components: count, interpolation: .sampler.interpolation}
            sampler.values.reserve(.sampler.times.count * count)
            for key in .sampler.times.count
            {
                let at = key * .components + property.first
                sampler.values.add(baked[at until at + count])
            }

            animation.values += sampler.values.count
            result.add({0, property.path, cast(u32, animation.clip.samplers.count), property.slot})
            animation.clip.samplers.add(#move sampler)
        }

        return result
    }
}

impl SceneBuilder
{
    // Adds the channels of the light just read from `prim`, whose node has the transform `world`.
    mtd animateLight(prim: u32, world: Affine) fail
    {
        let element = ref .stage.prims[prim]
        var baker   = PropertyBaker{builder: me}
        for ref property in element.properties where property.sampleCount() > 1
        {
            let name = property.name.toString()
            switch Utf8.startsWith(name, "inputs:") ? name[7 to] : name
            {
            case "color", "intensity", "enableColorTemperature",
                 "normalize", "treatAsPoint", "treatAsLine":
                .addInput(ref baker, property, isBent: false)

            case "exposure", "colorTemperature", "angle", "radius", "width",
                 "height", "length", "shaping:cone:angle", "shaping:cone:softness":
                .addInput(ref baker, property, isBent: true)
            }
        }

        let target = cast(u32, .scene.lights.count) - 1
        if baker.inputs.isEmpty() or .shareTracks(prim, target, world)
        {
            return
        }

        // The kind of a scene light is fixed, so a cone must show from the start.
        let traits = LightTraits.read(element, .timeStart)
        for input in baker.inputs where not traits.isSpot and input.name.endsWith("shaping:cone:angle")
        {
            for index in input.sampleCount() where isNarrowed(element, input.samples.times[index])
            {
                .ignore("UsdLuxShapingAPI.shaping:cone:angle.timeSamples")
                break
            }
        }

        for path in LightPaths
        {
            baker.add(path)
        }

        let units = .metersPerUnit
        let place = ref world
        let look  = ref traits

        func evaluate(light: Light, values: *Array!{f32})
        {
            var copy = light
            for path in LightPaths
            {
                values.add(lightNumbers(ref copy, path)[0 until path.components()])
            }
        }

        try baker.sample(func|element, units, place, look|(code, values)
        {
            evaluate(lightAt(element, units, place, code, look), values)
        })

        var rest: Array!{f32}
        evaluate(.scene.lights[target], ref rest)
        .addTracks(prim, target, world, baker.publish(rest))
    }

    // Adds the channels of the camera just read from `prim`, whose node has the transform `world`.
    mtd animateCamera(prim: u32, world: Affine) fail
    {
        let element = ref .stage.prims[prim]
        var baker   = PropertyBaker{builder: me}
        for ref property in element.properties where property.sampleCount() > 1
        {
            switch property.name.toString()
            {
            case "clippingRange":
                .addInput(ref baker, property, isBent: false)

            case "focalLength", "horizontalAperture", "verticalAperture",
                 "horizontalApertureOffset", "verticalApertureOffset":
                .addInput(ref baker, property, isBent: true)

            case "projection":
                if property.varies()
                {
                    .ignore("UsdGeomCamera.projection.timeSamples")
                }
            }
        }

        let target = cast(u32, .scene.cameras.count) - 1
        if baker.inputs.isEmpty() or .shareTracks(prim, target, world)
        {
            return
        }

        for path in CameraPaths
        {
            baker.add(path)
        }

        let kind  = .scene.cameras[target].kind
        let place = ref world

        func evaluate(camera: Camera, values: *Array!{f32})
        {
            var copy = camera
            for path in CameraPaths
            {
                values.add(cameraNumbers(ref copy, path)[0 until path.components()])
            }
        }

        try baker.sample(func|element, place, kind|(code, values)
        {
            evaluate(cameraAt(element, place, code, kind), values)
        })

        var rest: Array!{f32}
        evaluate(.scene.cameras[target], ref rest)
        .addTracks(prim, target, world, baker.publish(rest))
    }

    // Makes `property` an input of `baker`, unless its samples repeat one value.
    private mtd addInput(baker: *PropertyBaker, property: *const Property, isBent: bool)
    {
        if property.varies()
        {
            baker.inputs.add(property)
            baker.isBent = baker.isBent or isBent
        }
    }

    // Drives object `target` with the keyframes of a former instance of `prim`, when there is one
    // whose axes had the same scales.
    private mtd shareTracks(prim, target: u32, world: Affine)->bool
    {
        let known = .animation.known.tryFind(prim)
        if known == null
        {
            return false
        }

        for scale, axis in known.value.scales
        {
            if Math.abs(world.axisScale(axis) - scale) > scale * 1e-6
            {
                return false
            }
        }

        .attach(target, known.value.channels)
        return true
    }

    private mtd addTracks(prim, target: u32, world: Affine, channels: #move Array!{AnimationChannel})
    {
        .attach(target, channels)
        if not .animation.known.contains(prim)
        {
            .animation.known.add(prim, {[world.axisScale(0), world.axisScale(1), world.axisScale(2)], #move channels})
        }
    }

    // Adds `channels` to the clip for object `target`.
    mtd attach(target: u32, channels: Array!{AnimationChannel})
        where ends .animation.clip.channels
    {
        for channel in channels
        {
            .animation.clip.channels.add({target, channel.path, channel.sampler, channel.slot})
        }
    }

    // Adds the channels gathered so far to the one clip of the scene, which the nodes share.
    mtd publishAnimation()
        where ends .scene.animations
    {
        let source = ref .animation.clip
        if source.channels.isEmpty()
        {
            return
        }

        if .scene.animations.isEmpty()
        {
            .scene.animations.add(#move deref source)
            return
        }

        let clip  = ref .scene.animations[0]
        let first = cast(u32, clip.samplers.count)
        for channel in source.channels
        {
            clip.channels.add({channel.target, channel.path, first + channel.sampler, channel.slot})
        }

        for ref sampler in source.samplers
        {
            clip.samplers.add(#move deref sampler)
        }
    }
}
