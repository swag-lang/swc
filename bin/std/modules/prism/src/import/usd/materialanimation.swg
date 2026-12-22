#global namespace Usd

using Core, Core.Math

// Turn of the coordinates of a texture, in radians, that is only a rounding error.
private const TurnTolerance = 1e-4_f32

// Properties of a material that its shader inputs can animate, besides texture transforms.
private const MaterialPaths: [..] const AnimationPath = [
    .BaseColor, .Metallic, .Roughness, .NormalScale, .OcclusionStrength, .Emissive, .EmissiveStrength,
    .AlphaCutoff, .Ior, .Specular, .SpecularColor, .Clearcoat, .ClearcoatRoughness, .ClearcoatNormalScale,
    .SheenColor, .SheenRoughness, .Transmission, .Thickness, .AttenuationDistance, .AttenuationColor,
    .Iridescence, .IridescenceIor, .IridescenceThicknessMinimum, .IridescenceThicknessMaximum,
    .AnisotropyStrength, .Dispersion]

// What the inputs of an animated material reach. The parts of a scene material are fixed, so one
// that shows at any time is there from the start.
struct SurfaceRange
{
    isAnimated:   bool
    clears:       bool     // Whether the surface is transparent at some time.
    isCoated:     bool     // Whether it has a clear coat at some time.
    hasSheen:     bool
    emissivePeak: f32 = 1     // Largest component of the emission, which the strength takes at every time.
}

impl MaterialAssembly
{
    // Reads the animated inputs of material `prim` at each of their samples, once `surface`, the
    // one at rest, has met them.
    mtd rangeOf(prim: u32, surface: Surface)->SurfaceRange
    {
        var result: #returntype
        let codes = .sampleCodes()
        if codes.isEmpty()
        {
            return result
        }

        result.isAnimated = true
        var other = MaterialAssembly{reader: .reader, graph: {builder: .reader.builder, sampled: .graph.sampled}}
        for code in codes
        {
            let reached = other.readAt(prim, code)
            result.clears   = result.clears or (not reached.opacity.isTextured() and reached.opacity.offset[0] < 1)
            result.isCoated = result.isCoated or (not reached.clearcoat.isTextured() and reached.clearcoat.offset[0] > 0)
            result.hasSheen = result.hasSheen or (not reached.sheenColor.isTextured() and reached.sheenColor.color() != Vector3.Zero)

            let emission = reached.emissive.isTextured() ? reached.emissive.scale : reached.emissive.offset
            for index in 3 where Math.isFinite(emission[index])
            {
                result.emissivePeak = Math.max(result.emissivePeak, emission[index])
            }

            // A scene has occlusion in a texture only.
            if not reached.occlusion.isTextured() and reached.occlusion.offset[0] != surface.occlusion.offset[0]
            {
                .reader.builder.ignore("UsdPreviewSurface.occlusion.timeSamples")
            }
        }

        return result
    }

    // Returns the time codes, increasing, where an animated input has a sample.
    mtd const sampleCodes()->Array!{f64}
    {
        var samples: Array!{f64}
        for input in .graph.sampled where input.varies
        {
            samples.add(input.property.samples.times[0 until input.property.sampleCount()])
        }

        samples.sort()
        var result: #returntype
        for code in samples where Math.isFinite(code) and (result.isEmpty() or code > result.back())
        {
            result.add(code)
        }

        return result
    }

    // Reads the surface of material `prim` as it is at `code`.
    mtd readAt(prim: u32, code: f64)->Surface
    {
        .graph.code  = code
        .graph.steps = 0
        .graph.reads.clear()
        return .readSurface(prim)
    }

    // Bakes the animated properties of material `prim`, which this assembly holds at rest, and
    // returns their channels, for the object 0.
    //
    // An image does not change in time: an input that would alter its texels is left out.
    mtd animate(prim: u32)->Array!{AnimationChannel} fail
    {
        let builder = .reader.builder
        var baker   = PropertyBaker{builder: builder, isBent: true}
        for input in .graph.sampled where input.varies
        {
            baker.inputs.add(input.property)
        }

        for path in MaterialPaths
        {
            baker.add(path)
        }

        for slot in TextureSlot where .material.texture(slot).isPresent()
        {
            baker.add(.TextureOffset, slot)
            baker.add(.TextureScale, slot)
        }

        // One assembly serves every time, without its images.
        struct Poses
        {
            rest:       *const MaterialAssembly
            other:      MaterialAssembly
            prim:       u32
            properties: Array!{BakedProperty}
            turned:     [TextureSlotCount] bool     // Slots whose coordinates turn.
            isRemasked: bool     // Whether the threshold starts or stops cutting the surface.
            isRepaint:  bool     // Whether the texels change.
        }

        // The images are the ones found at rest.
        let graph = ShaderGraph{builder: builder, sampled: .graph.sampled}
        var poses = Poses{rest: me, other: {reader: .reader, graph: graph}, prim: prim, properties: baker.properties}
        poses.other.sources = .sources
        poses.other.range   = .range
        poses.other.pose    = me

        func evaluate(properties: Array!{BakedProperty}, material: *Material, values: *Array!{f32})
        {
            for property in properties
            {
                values.add(materialNumbers(material, property.path, property.slot)[0 until property.path.components()])
            }
        }

        let work = ref poses
        try baker.sample(func|work|(code, values)
        {
            let rest    = work.rest
            let other   = ref work.other
            let surface = other.readAt(work.prim, code)
            other.placed.clear()
            other.texCoordNames = rest.texCoordNames
            if other.graph.reads.count == rest.graph.reads.count
            {
                other.material = {}
                other.placeSurface(surface)
            }
            else
            {
                other.material = rest.material
            }

            work.isRepaint  = work.isRepaint or not areAlike(other.placed, rest.placed)
            work.isRemasked = work.isRemasked or other.material.alphaMode != rest.material.alphaMode
            for ref reference, slot in other.material.textures
            {
                let turn = reference.transform.rotation.radians - rest.material.textures[slot].transform.rotation.radians
                work.turned[slot] = work.turned[slot] or Math.abs(turn) > TurnTolerance
            }

            evaluate(work.properties, ref other.material, values)
        })

        if poses.isRepaint
        {
            builder.ignore("USD animated input baked into a texture")
        }

        if poses.isRemasked
        {
            builder.ignore("UsdPreviewSurface.opacityThreshold.timeSamples")
        }

        // An offset only makes sense with the rotation it goes with.
        for ref property in baker.properties where property.path.isTextureTransform() and poses.turned[cast(u32, property.slot)]
        {
            property.isLeftOut = true
            builder.ignore("UsdTransform2d.rotation.timeSamples")
        }

        var rest: Array!{f32}
        evaluate(baker.properties, ref .material, ref rest)
        return baker.publish(rest)
    }
}

// Reports whether two lists of texture channels read the same texels.
private func areAlike(first, second: Array!{TexelTerm})->bool
{
    if first.count != second.count
    {
        return false
    }

    for a, index in first
    {
        let b = ref second[index]
        if a.isUsed != b.isUsed or
           a.source != b.source or
           a.channel != b.channel or
           Math.abs(a.scale - b.scale) > 1e-5 or
           Math.abs(a.offset - b.offset) > 1e-5
        {
            return false
        }
    }

    return true
}
