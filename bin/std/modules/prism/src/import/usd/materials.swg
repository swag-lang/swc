#global namespace Usd

using Core, Core.Math

// Reflectance at normal incidence of a dielectric of index 1.5, the unit of the specular color.
private const DielectricReflectance = 0.04_f32

// Creates the materials of a scene from the ones the prims of its stage are bound to.
//
// A material enters the scene the first time a prim uses it. A gprim says whether its back
// faces show, which belongs to the material of a scene, so one USD material can make two.
struct MaterialReader
{
    builder: *SceneBuilder
    images:  TextureImages
    bound:   Array!{BoundMaterial}
    indices: HashTable!{u64, u32}     // Index in `bound` by material prim and sidedness.
    tracks:  HashTable!{u32, Array!{AnimationChannel}}     // Channels of each animated material prim, for its scene materials.
}

// Turns the look of one material into slots and factors.
struct MaterialAssembly
{
    reader:        *MaterialReader
    graph:         ShaderGraph
    sources:       Array!{u32}     // Image source of each read of the graph, `NoImage` when it is unusable.
    material:      Material
    texCoordNames: Array!{String}
    range:         SurfaceRange          // What the animated inputs reach.
    pose:          maybe *const MaterialAssembly     // The material at rest, whose images this one reads at another time.
    placed:        Array!{TexelTerm}     // Channels of the textures of an animated material, in the order they are placed.
}

impl MaterialReader
{
    func create(builder: *SceneBuilder)->MaterialReader => {builder: builder, images: {builder: builder}}

    // Returns the material bound to the gprim or subset `prim`, created on its first use.
    mtd materialFor(prim: u32)->BoundMaterial fail
    {
        try checkImportCancellation("USD")
        let binding = MaterialBinding.create(.builder, prim)
        let source  = binding.find()
        if source == NoPrim
        {
            return {}
        }

        let isDoubleSided = .isDoubleSided(binding.ancestors.toSlice())
        let key = Math.make64(source, isDoubleSided ? 1 : 0)
        if let known = .indices.tryFind(key)
        {
            return .bound[known.value]
        }

        var result:   BoundMaterial
        var material: Material
        if let sibling = .indices.tryFind(Math.make64(source, isDoubleSided ? 0 : 1))
        {
            result   = .bound[sibling.value]
            material = .builder.scene.materials[result.material]
        }
        else
        {
            var assembly = MaterialAssembly{reader: me, graph: {builder: .builder, code: .builder.timeStart}}
            assembly.assemble(source)
            if assembly.range.isAnimated
            {
                .tracks.add(source, try assembly.animate(source))
            }

            result.texCoordNames     = #move assembly.texCoordNames
            result.readsDisplayColor = assembly.graph.readsDisplayColor
            material = #move assembly.material
        }

        material.doubleSided = isDoubleSided
        result.material      = cast(u32, .builder.scene.materials.count)
        .builder.scene.materials.add(#move material)
        if let tracks = .tracks.tryFind(source)
        {
            .builder.attach(result.material, tracks.value)
        }

        .indices.add(key, cast(u32, .bound.count))
        .bound.add(result)
        return result
    }

    // Reads `doubleSided` on the gprim: the prim itself, or the parent of a subset.
    private mtd const isDoubleSided(ancestors: [..] const u32)->bool
    {
        for ancestor in ancestors[0 until Math.min(ancestors.count, 2_u64)]
        {
            if let property = .builder.stage.prims[ancestor].property("doubleSided")
            {
                return property.value.number(0) != 0
            }
        }

        return false
    }
}

impl MaterialAssembly
{
    mtd assemble(prim: u32)
    {
        .material.name = .reader.builder.nameOf(prim)
        let surface = .readSurface(prim)
        .range = .rangeOf(prim, surface)

        // Find the files first: an input whose texture is unusable becomes a constant.
        for read in .graph.reads
        {
            .sources.add(.reader.images.open(read.path))
        }

        .placeSurface(surface)
    }

    // Turns `source` into the factors and the textures of the material.
    mtd placeSurface(source: Surface)
    {
        var surface = source
        let plain   = Surface{}
        surface.baseColor          = .usable(surface.baseColor, plain.baseColor)
        surface.opacity            = .usable(surface.opacity, plain.opacity)
        surface.metallic           = .usable(surface.metallic, plain.metallic)
        surface.roughness          = .usable(surface.roughness, plain.roughness)
        surface.emissive           = .usable(surface.emissive, plain.emissive)
        surface.normal             = .usable(surface.normal, plain.normal)
        surface.occlusion          = .usable(surface.occlusion, plain.occlusion)
        surface.reflectance        = .usable(surface.reflectance, plain.reflectance)
        surface.specular           = .usable(surface.specular, plain.specular)
        surface.specularColor      = .usable(surface.specularColor, plain.specularColor)
        surface.clearcoat          = .usable(surface.clearcoat, plain.clearcoat)
        surface.clearcoatRoughness = .usable(surface.clearcoatRoughness, plain.clearcoatRoughness)
        surface.clearcoatNormal    = .usable(surface.clearcoatNormal, plain.clearcoatNormal)
        surface.sheenColor         = .usable(surface.sheenColor, plain.sheenColor)
        surface.sheenRoughness     = .usable(surface.sheenRoughness, plain.sheenRoughness)
        surface.transmission       = .usable(surface.transmission, plain.transmission)

        .placeBaseColor(surface)
        .placeMetallicRoughness(surface)
        .placeOcclusion(surface.occlusion)
        .placeEmissive(surface)
        .placeSpecular(surface)
        .material.normalScale = .placeNormal(.Normal, surface.normal)
        .placeLayers(surface)
    }

    // Reads the first surface output whose shader is known: the universal one, then the ones of
    // render contexts such as MaterialX.
    mtd readSurface(prim: u32)->Surface
    {
        var outputs: Array!{String}
        outputs.add("outputs:surface")
        for ref property in .reader.builder.stage.prims[prim].properties
        {
            if property.name.startsWith("outputs:") and property.name.endsWith(":surface")
            {
                outputs.add(property.name)
            }
        }

        var unknown: String
        for output in outputs
        {
            let shader = .graph.outputShader(prim, output.toString())
            if shader == NoPrim
            {
                continue
            }

            let id   = shaderId(ref .reader.builder.stage.prims[shader])
            let name = surfaceIdentifier(id)
            if Surface.canRead(name)
            {
                return Surface.read(ref .graph, shader, name)
            }

            if unknown.isEmpty()
            {
                unknown = id.isEmpty() ? String.from("USD shader without an id") : id
            }
        }

        if not unknown.isEmpty()
        {
            .reader.builder.ignore(unknown)
        }

        .graph.readsDisplayColor = true
        return {}
    }

    // Returns `signal`, or the constant that stands in for its texture when that is unusable: the
    // fallback of the texture node, used without scale nor bias, else `standard`.
    mtd const usable(signal, standard: Signal)->Signal
    {
        if not signal.isTextured() or .sources[signal.read] != NoImage
        {
            return signal
        }

        let read = ref .graph.reads[signal.read]
        if not read.hasFallback
        {
            return standard
        }

        var result: Signal
        for channel, i in signal.channels
        {
            result.offset[i] = read.fallback[channel]
        }

        return result
    }

    // Describes component `index` of `signal` as a channel of a texture slot.
    mtd term(signal: Signal, index: u32, isColor: bool)->TexelTerm
    {
        // An animated factor that starts at zero still needs its texture.
        let isHidden = signal.scale[index] == 0 and not (.range.isAnimated and signal.offset[index] == 0)
        if not signal.isTextured() or isHidden
        {
            return {isUsed: true, scale: 0, offset: signal.offset[index]}
        }

        let read    = ref .graph.reads[signal.read]
        let source  = .sources[signal.read]
        let channel = signal.channels[index]
        let isSrgb  = channel < 3 and .reader.images.isSrgb(source, read.colorSpace, isColor)
        return {source, channel, isSrgb, true, signal.scale[index], signal.offset[index]}
    }

    // Makes `slot` read `terms`, at the coordinates of read `read`. Reports whether it could.
    mtd place(slot: TextureSlot, terms: [4] TexelTerm, read: u32, isColor: bool)->bool
    {
        if .range.isAnimated
        {
            .placed.add(terms)
        }

        let source = ref .graph.reads[read]
        var reference: TextureRef
        if .pose
        {
            reference = .pose.material.textures[cast(u32, slot)]
            if not reference.isPresent()
            {
                return false
            }
        }
        else
        {
            let image = .reader.images.imageFor(terms, isColor)
            if image == NoImage
            {
                return false
            }

            reference.texture = .reader.images.textureFor(image, source.wrapS, source.wrapT)
        }

        reference.transform = source.coordinates.toTextureTransform()
        reference.texCoord  = cast(u32, .texCoordNames.count)
        for name, index in .texCoordNames where deref name == source.coordinates.primvar
        {
            reference.texCoord = cast(u32, index)
            break
        }

        if reference.texCoord == .texCoordNames.count
        {
            .texCoordNames.add(source.coordinates.primvar)
        }

        .material.setTexture(slot, reference)
        return true
    }

    // Reports whether two reads fetch the same texel for every vertex.
    mtd const readAlike(first, second: u32)->bool
    {
        let a = ref .graph.reads[first]
        let b = ref .graph.reads[second]
        return a.wrapS == b.wrapS and
               a.wrapT == b.wrapT and
               a.coordinates.primvar == b.coordinates.primvar and
               a.coordinates.toTextureTransform() == b.coordinates.toTextureTransform()
    }

    // Places the scalar `signal` in one channel of `slot` and returns its factor.
    mtd placeScalar(slot: TextureSlot, channel: u32, signal: Signal)->f32
    {
        var terms: [4] TexelTerm
        terms[channel] = .term(signal, 0, false)
        let factor = splitFactor(ref terms[channel], 1, .range.isAnimated)
        if terms[channel].source != NoImage
        {
            discard .place(slot, terms, signal.read, false)
        }

        return factor
    }

    // Places the color `signal` in `slot`, with `alpha` in its fourth channel, and returns its
    // factors.
    mtd placeColor(slot: TextureSlot, signal: Signal, alpha: TexelTerm = {})->Vector3
    {
        var terms:   [4] TexelTerm
        var factors: [3] f32
        var isTextured = alpha.source != NoImage
        for i in 3_u32
        {
            terms[i]   = .term(signal, i, true)
            factors[i] = splitFactor(ref terms[i], Swag.F32.Max, .range.isAnimated)
            isTextured = isTextured or terms[i].source != NoImage
        }

        terms[3] = alpha
        if isTextured
        {
            discard .place(slot, terms, signal.read, true)
        }

        return {factors[0], factors[1], factors[2]}
    }

    // Places the base color and the opacity, which its alpha holds when one texture gives both.
    mtd placeBaseColor(surface: Surface)
    {
        let images     = ref .reader.images
        let base       = ref surface.baseColor
        let opacity    = ref surface.opacity
        var alpha      = .term(surface.opacity, 0, false)
        let isTextured = alpha.source != NoImage

        // Files often wire the alpha of an opaque image.
        var isOpaque = not isTextured and alpha.offset >= 1
        if isTextured and alpha.channel == 3 and alpha.scale + alpha.offset >= 1
        {
            isOpaque = images.isOpaque(alpha.source)
        }

        if isOpaque and not .range.clears
        {
            let color = .placeColor(.BaseColor, surface.baseColor)
            .material.baseColor = {color.x, color.y, color.z, 1}
            return
        }

        .material.alphaMode = .Blend
        if surface.opacityThreshold > 0
        {
            .material.alphaMode   = .Mask
            .material.alphaCutoff = surface.opacityThreshold
        }

        var factor   = splitFactor(ref alpha, 1, .range.isAnimated)
        let isShared = isTextured and
                       base.isTextured() and
                       alpha.channel == 3 and
                       .sources[base.read] == alpha.source and
                       .readAlike(base.read, opacity.read)
        if not isShared
        {
            // The alpha of the color image is not the opacity, so it must not show.
            let isHidden = base.isTextured() and not images.isOpaque(.sources[base.read])
            alpha = {isUsed: isHidden, scale: 0, offset: 1}
            if isTextured
            {
                factor = .placeScalar(.Opacity, 0, surface.opacity)
            }
        }

        let color = .placeColor(.BaseColor, surface.baseColor, alpha)
        .material.baseColor = {color.x, color.y, color.z, factor}
    }

    mtd placeMetallicRoughness(surface: Surface)
    {
        var terms: [4] TexelTerm
        terms[1]            = .term(surface.roughness, 0, false)
        terms[2]            = .term(surface.metallic, 0, false)
        .material.roughness = splitFactor(ref terms[1], 1, .range.isAnimated)
        .material.metallic  = splitFactor(ref terms[2], 1, .range.isAnimated)

        let hasRoughness = terms[1].source != NoImage
        let hasMetallic  = terms[2].source != NoImage
        if not hasRoughness and not hasMetallic
        {
            return
        }

        if hasRoughness and
           hasMetallic and
           not .readAlike(surface.roughness.read, surface.metallic.read)
        {
            .reader.builder.ignore("USD metallic texture placed unlike the roughness one")
        }

        let read = hasRoughness ? surface.roughness.read : surface.metallic.read
        discard .place(.MetallicRoughness, terms, read, false)
    }

    // A slot holds occlusion that a strength weakens: `1 + strength * (texel - 1)`.
    mtd placeOcclusion(signal: Signal)
    {
        var terms: [4] TexelTerm
        terms[0] = .term(signal, 0, false)
        if terms[0].source == NoImage
        {
            return
        }

        let scale = terms[0].scale
        if scale > 0 and scale <= 1 and Math.abs(terms[0].offset + scale - 1) < 1e-5
        {
            .material.occlusionStrength = scale
            terms[0].scale  = 1
            terms[0].offset = 0
        }

        discard .place(.Occlusion, terms, signal.read, false)
    }

    mtd placeEmissive(surface: Surface)
    {
        let color = .placeColor(.Emissive, surface.emissive)
        let peak  = Math.max(.range.emissivePeak, Math.max(color.x, Math.max(color.y, color.z)))
        .material.emissive         = color / peak
        .material.emissiveStrength = Math.max(surface.emissiveStrength, 0) * peak
    }

    mtd placeSpecular(surface: Surface)
    {
        if surface.isSpecularWorkflow
        {
            // The reflectance replaces the one of the index, which a specular color multiplies.
            .material.specular.color = .placeColor(.SpecularColor, surface.reflectance) / DielectricReflectance
            return
        }

        if surface.ior >= 1
        {
            .material.ior = surface.ior
        }

        .material.specular.factor = .placeScalar(.Specular, 3, surface.specular)
        .material.specular.color  = .placeColor(.SpecularColor, surface.specularColor)
    }

    // Places a tangent-space normal and returns the scale of its X and Y.
    mtd placeNormal(slot: TextureSlot, signal: Signal)->f32
    {
        if not signal.isTextured()
        {
            return 1
        }

        var terms: [4] TexelTerm
        var isBare = true
        for i in 3_u32
        {
            terms[i] = .term(signal, i, false)
            isBare   = isBare and terms[i].scale == 1 and terms[i].offset == 0
        }

        // Files that forget the scale and the bias of a normal map still mean one.
        if isBare
        {
            discard .place(slot, terms, signal.read, false)
            return 1
        }

        // A slot reads `2 * texel - 1`, so the image holds half the normal, plus a half. A scale
        // of X and Y around their middle is the one of the material.
        let normalScale = terms[0].scale / 2
        let isScaled    = normalScale > 0 and
                          terms[1].scale == terms[0].scale and
                          Math.abs(terms[0].offset + normalScale) < 1e-5 and
                          Math.abs(terms[1].offset + normalScale) < 1e-5
        for i in 3
        {
            if isScaled and i < 2
            {
                terms[i].scale  = 1
                terms[i].offset = 0
                continue
            }

            terms[i].scale  = terms[i].scale / 2
            terms[i].offset = (terms[i].offset + 1) / 2
        }

        discard .place(slot, terms, signal.read, false)
        return isScaled ? normalScale : 1
    }

    // Places the layers over the metallic-roughness core.
    mtd placeLayers(surface: Surface)
    {
        if .range.isCoated or surface.clearcoat.isTextured() or surface.clearcoat.offset[0] > 0
        {
            .material.clearcoat.factor      = .placeScalar(.Clearcoat, 0, surface.clearcoat)
            .material.clearcoat.roughness   = .placeScalar(.ClearcoatRoughness, 1, surface.clearcoatRoughness)
            .material.clearcoat.normalScale = .placeNormal(.ClearcoatNormal, surface.clearcoatNormal)
        }

        if .range.hasSheen or
           surface.sheenColor.isTextured() or
           surface.sheenColor.color() != Vector3.Zero
        {
            .material.sheen.color     = .placeColor(.SheenColor, surface.sheenColor)
            .material.sheen.roughness = .placeScalar(.SheenRoughness, 3, surface.sheenRoughness)
        }

        .material.transmission        = .placeScalar(.Transmission, 0, surface.transmission)
        .material.volume              = surface.volume
        .material.iridescence         = surface.iridescence
        .material.anisotropy.strength = Math.saturate(surface.anisotropy)
        .material.dispersion          = surface.dispersion
    }
}

// Takes out of `term` the factor a material multiplies the texel by, so that the image can often
// be used as it is. A black constant leaves the channel free, since the factor hides it, unless
// `isAnimated` lets the factor grow.
private func splitFactor(term: *TexelTerm, maximum: f32, isAnimated: bool)->f32
{
    if term.source == NoImage
    {
        let factor = Math.max(term.offset, 0)
        term.offset = 1
        term.isUsed = factor != 0 or isAnimated
        return factor
    }

    if term.offset != 0 or term.scale < 0 or term.scale > maximum
    {
        return 1
    }

    let factor = term.scale
    term.scale = 1
    return factor
}
