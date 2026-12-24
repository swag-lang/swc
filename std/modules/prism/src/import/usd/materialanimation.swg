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
    .AnisotropyStrength, .AnisotropyRotation, .Dispersion, .DiffuseTransmission, .DiffuseTransmissionColor]

// What the inputs of an animated material reach. The parts of a scene material are fixed, so one
// that shows at any time is there from the start.
struct SurfaceRange
{
    isAnimated:   bool
    clears:       bool     // Whether the surface is transparent at some time.
    isCoated:     bool     // Whether it has a clear coat at some time.
    hasSheen:     bool
    hasFilm:      bool        // Whether it is iridescent at some time.
    isScattering: bool        // Whether it transmits diffuse light at some time.
    emissivePeak: f32 = 1     // Largest component of the emission, which the strength takes at every time.
}

impl MaterialAssembly
{
    // Reads the animated inputs at each of their samples, once `surface`, the one at rest, has met
    // them.
    mtd rangeOf(surface: Surface)->SurfaceRange
        where ends any SceneBuilder.scene.ignoredExtensions
    {
        var result: #returntype
        let codes = .graph.sampleCodes()
        if codes.isEmpty()
        {
            return result
        }

        result.isAnimated = true
        var other = .twin()
        for code in codes
        {
            let reached = other.readAt(code)
            result.clears   = result.clears or (not reached.opacity.isTextured() and reached.opacity.offset[0] < 1)
            result.isCoated = result.isCoated or (not reached.clearcoat.isTextured() and reached.clearcoat.offset[0] > 0)
            result.hasSheen = result.hasSheen or (not reached.sheenColor.isTextured() and reached.sheenColor.color() != Vector3.Zero)

            result.hasFilm      = result.hasFilm or (not reached.iridescence.isTextured() and reached.iridescence.offset[0] > 0)
            result.isScattering = result.isScattering or (not reached.diffuseTransmission.isTextured() and reached.diffuseTransmission.offset[0] > 0)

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

    // Returns an assembly that reads the same shaders at other times.
    mtd const twin()->MaterialAssembly
    {
        var result: #returntype = {reader: .reader, graph: {builder: .reader.builder, sampled: .graph.sampled}}
        result.shader  = .shader
        result.preview = .preview
        return result
    }

    // Bakes the animated properties of the material, which this assembly holds at rest, and returns
    // their channels, for the object 0.
    //
    // An image does not change in time: an input that would alter its texels is left out.
    mtd animate()->Array!{AnimationChannel} fail
        where ends any SceneBuilder.scene.ignoredExtensions
    {
        if not .range.isAnimated
        {
            return {}
        }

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
            properties: Array!{BakedProperty}
            turned:     [TextureSlotCount] bool     // Slots whose coordinates turn.
            isRemasked: bool     // Whether the threshold starts or stops cutting the surface.
            isRepaint:  bool     // Whether the texels change.
        }

        // The images are the ones found at rest.
        var poses = Poses{rest: me, other: .twin(), properties: baker.properties}
        poses.other.sources = .sources
        poses.other.range   = .range
        poses.other.pose    = me
        poses.other.spaces  = .spaces
        poses.other.tiles   = .tiles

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
            let surface = other.readAt(code)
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
                let start = rest.material.textures[slot].transform
                let turn  = reference.transform.rotation.radians - start.rotation.radians
                let skew  = reference.transform.skew - start.skew
                work.turned[slot] = work.turned[slot] or
                                    Math.abs(turn) > TurnTolerance or
                                    Math.abs(skew) > TurnTolerance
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
