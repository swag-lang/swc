#global namespace Usd

using Core, Core.Math

// Output of a material for every renderer that has none of its own.
private const UniversalOutput = "outputs:surface"

// Creates the materials of a scene from the ones the prims of its stage are bound to.
//
// A material enters the scene the first time a prim uses it. A gprim says whether its back
// faces show, which belongs to the material of a scene, so one USD material can make two.
struct MaterialReader
{
    builder: *SceneBuilder
    images:  TextureImages
    bound:   Array!{BoundMaterial}
    indices: HashTable!{u64, u32}               // Index in `bound` by material prim and sidedness.
    tiled:   HashTable!{u32, TiledMaterial}     // Materials of the scene that have a variety per tile.
    adapted: HashTable!{String, u32}            // Copies of materials that read other texture coordinate sets.
    tracks:  HashTable!{u32, Array!{AnimationChannel}}     // Channels of the animated materials of the scene, which their copies share.
}

// Turns the look of one material into slots and factors.
struct MaterialAssembly
{
    reader:        *MaterialReader
    graph:         ShaderGraph
    sources:       Array!{u32}     // Image source of each read of the graph, `NoImage` when it is unusable.
    material:      Material
    texCoordNames: Array!{String}
    spaces:        Array!{TileSpace}      // Where the tiled textures are read, empty without any.
    tiles:         TileKey                // Tile assembled for each of `spaces`.
    tangentSet:    u32 = Swag.U32.Max     // See [[TiledMaterial.tangentSet]].
    shader:        u32 = NoPrim           // Surface shader the material is read from.
    preview:       u32 = NoPrim           // Preview surface that completes the shader of a render context.
    range:         SurfaceRange           // What the animated inputs reach.
    pose:          maybe *const MaterialAssembly     // The material at rest, whose images this one reads at another time.
    placed:        Array!{TexelTerm}      // Channels of the textures of an animated material, in the order they are placed.
}

impl MaterialReader
{
    func create(builder: *SceneBuilder)->MaterialReader => {builder: builder, images: {builder: builder}}

    // Returns the material bound to the gprim or subset `prim` and those of its variants, created
    // on their first use.
    mtd materialFor(prim: u32)->BoundMaterial fail
    {
        try checkImportCancellation("USD")
        var binding = MaterialBinding.create(.builder, prim)
        var result  = try .readBound(binding)
        for variant in cast(u32, .builder.variants.count) where binding.isChangedBy(variant)
        {
            binding.variant = variant
            let other = try .readBound(binding)
            if other.material == result.material
            {
                continue
            }

            // The vertices have one color for every look.
            if other.readsDisplayColor != result.readsDisplayColor and
               inheritedProperty(.builder.stage, binding.ancestors.toSlice(), "primvars:displayColor")
            {
                .builder.ignore("USD material variants that differ by displayColor")
            }

            result.variants.add(VariantMaterial{variant, .withTexCoords(other, ref result.texCoordNames)})
        }

        return result
    }

    // Returns the material of `bound`, or a copy that finds its texture coordinates in `names`,
    // which gets the ones it lacks.
    private mtd withTexCoords(bound: BoundMaterial, names: *Array!{String})->u32
    {
        var indices: Array!{u32}
        var isSame = true
        for ref name, position in bound.texCoordNames
        {
            var index = 0_u64
            while index < names.count and names[index] != deref name
            {
                index += 1
            }

            if index == names.count
            {
                names.add(deref name)
            }

            indices.add(cast(u32, index))
            isSame = isSame and index == position
        }

        if isSame
        {
            return bound.material
        }

        var key = Format.toString("%", bound.material)
        for index in indices
        {
            key += Format.toString(":%", index)
        }

        if let known = .adapted.tryFind(key)
        {
            return known.value
        }

        var material = .builder.scene.materials[bound.material]
        for ref reference in material.textures where reference.isPresent()
        {
            reference.texCoord = indices[reference.texCoord]
        }

        let result = cast(u32, .builder.scene.materials.count)
        .builder.scene.materials.add(#move material)
        .adapted.add(key, result)
        if let known = .tracks.tryFind(bound.material)
        {
            var channels = known.value
            .addTracks(result, #move channels)
        }

        if let known = .tiled.tryFind(bound.material)
        {
            var tiled = TiledMaterial{source: known.value.source, spaces: known.value.spaces, texCoordNames: deref names}
            for ref space in tiled.spaces
            {
                space.texCoord = indices[space.texCoord]
            }

            if known.value.tangentSet != Swag.U32.Max
            {
                tiled.tangentSet = indices[known.value.tangentSet]
            }

            .tiled.add(result, #move tiled)
        }

        return result
    }

    // Drives material `target` of the scene with `channels`.
    private mtd addTracks(target: u32, channels: #move Array!{AnimationChannel})
    {
        if not channels.isEmpty()
        {
            .builder.attach(target, channels)
            .tracks.add(target, #move channels)
        }
    }

    private mtd readBound(binding: MaterialBinding)->BoundMaterial fail
    {
        let source = binding.find()
        if source == NoPrim
        {
            let path = binding.boundPath()
            if path.count
            {
                .builder.ignore(Format.toString("USD material '%' that the stage does not define", path))
            }

            return {}
        }

        let isDoubleSided = binding.isDoubleSided()
        let key = Math.make64(source, isDoubleSided ? 1 : 0)
        if let known = .indices.tryFind(key)
        {
            return .bound[known.value]
        }

        var result:   BoundMaterial
        var material: Material
        var tiled:    TiledMaterial
        var tracks:   Array!{AnimationChannel}
        if let sibling = .indices.tryFind(Math.make64(source, isDoubleSided ? 0 : 1))
        {
            result   = .bound[sibling.value]
            material = .builder.scene.materials[result.material]
            if let known = .tiled.tryFind(result.material)
            {
                tiled = known.value
                tiled.isPlaced = false
                tiled.materials.clear()
            }

            if let known = .tracks.tryFind(result.material)
            {
                tracks = known.value
            }
        }
        else
        {
            var assembly = MaterialAssembly{reader: me, graph: {builder: .builder, code: .builder.timeStart}}
            assembly.assemble(source)

            // The channels of a tiled material come with its tiles.
            if assembly.spaces.isEmpty()
            {
                tracks = try assembly.animate()
            }

            tiled                    = {source: source, spaces: assembly.spaces, texCoordNames: assembly.texCoordNames, tangentSet: assembly.tangentSet}
            result.texCoordNames     = #move assembly.texCoordNames
            result.readsDisplayColor = assembly.graph.readsDisplayColor
            material                 = #move assembly.material
        }

        let tilt = .builder.stage.prims[source].numberAt(FiberCuticleAttribute, .builder.timeStart, -1)
        if tilt >= 0
        {
            let usesReflectance = .builder.stage.prims[source].numberAt(FiberReflectanceAttribute, .builder.timeStart, 0) != 0
            material.fiber = {enabled: true, cuticleTilt: Angle.fromDegrees(cast(f32, tilt)), usesReflectance: usesReflectance}
        }

        let authored = ref .builder.stage.prims[source]
        let at       = .builder.timeStart
        let radius   = cast(f32, authored.numberAt(IrisCorneaRadiusAttribute, at, 0))
        if radius > 0
        {
            material.iris = {radius,
                             cast(f32, authored.numberAt(IrisCorneaCenterAttribute, at, 0)),
                             cast(f32, authored.numberAt(IrisApertureAttribute, at, 0)),
                             cast(f32, authored.numberAt(IrisCausticAttribute, at, material.iris.caustic))}
        }

        material.doubleSided = isDoubleSided
        result.material      = cast(u32, .builder.scene.materials.count)
        .builder.scene.materials.add(#move material)
        .addTracks(result.material, #move tracks)
        .indices.add(key, cast(u32, .bound.count))
        .bound.add(result)
        if not tiled.spaces.isEmpty()
        {
            .tiled.add(result.material, #move tiled)
        }

        return result
    }
}

impl MaterialAssembly
{
    mtd assemble(prim: u32)
    {
        .material.name = .reader.builder.nameOf(prim)
        let surface = .readSurface(prim)
        .range = .rangeOf(surface)

        // Find the files first: an input whose texture is unusable becomes a constant.
        .findTiles(surface)
        for read in .graph.reads
        {
            .sources.add(.open(read))
        }

        .placeSurface(surface)
    }

    // Turns `source` into the factors and the textures of the material.
    mtd placeSurface(source: Surface)
        where ends any SceneBuilder.scene.ignoredExtensions
    {
        var surface = source
        let plain   = Surface{}
        surface.baseColor                = .usable(surface.baseColor, plain.baseColor)
        surface.opacity                  = .usable(surface.opacity, plain.opacity)
        surface.mask                     = .usable(surface.mask, plain.mask)
        surface.metallic                 = .usable(surface.metallic, plain.metallic)
        surface.roughness                = .usable(surface.roughness, plain.roughness)
        surface.emissive                 = .usable(surface.emissive, plain.emissive)
        surface.normal                   = .usable(surface.normal, plain.normal)
        surface.occlusion                = .usable(surface.occlusion, plain.occlusion)
        surface.reflectance              = .usable(surface.reflectance, plain.reflectance)
        surface.specular                 = .usable(surface.specular, plain.specular)
        surface.specularColor            = .usable(surface.specularColor, plain.specularColor)
        surface.clearcoat                = .usable(surface.clearcoat, plain.clearcoat)
        surface.clearcoatRoughness       = .usable(surface.clearcoatRoughness, plain.clearcoatRoughness)
        surface.clearcoatNormal          = .usable(surface.clearcoatNormal, plain.clearcoatNormal)
        surface.sheenColor               = .usable(surface.sheenColor, plain.sheenColor)
        surface.sheenRoughness           = .usable(surface.sheenRoughness, plain.sheenRoughness)
        surface.transmission             = .usable(surface.transmission, plain.transmission)
        surface.iridescence              = .usable(surface.iridescence, plain.iridescence)
        surface.filmThickness            = .usable(surface.filmThickness, plain.filmThickness)
        surface.thickness                = .usable(surface.thickness, plain.thickness)
        surface.anisotropyMap            = .usable(surface.anisotropyMap, plain.anisotropyMap)
        surface.diffuseTransmission      = .usable(surface.diffuseTransmission, plain.diffuseTransmission)
        surface.diffuseTransmissionColor = .usable(surface.diffuseTransmissionColor, plain.diffuseTransmissionColor)

        .placeBaseColor(surface)
        .placeMetallicRoughness(surface)
        .placeOcclusion(surface.occlusion)
        .placeEmissive(surface)
        .placeSpecular(surface)
        .material.normalScale = .placeNormal(.Normal, surface.normal)
        .placeLayers(surface)
    }

    // Reads the surface of material `prim`.
    //
    // The universal output comes first: a file made for real-time viewers keeps there the look they
    // can draw. The output of a render context such as MaterialX is preferred when it describes a
    // layer that `UsdPreviewSurface` has no input for, and every node it uses is understood.
    mtd readSurface(prim: u32)->Surface
        where ends .graph.sampled
        where ends any SceneBuilder.scene.ignoredExtensions
    {
        var outputs: Array!{String}
        for ref property in .reader.builder.stage.prims[prim].properties
        {
            if property.name != UniversalOutput and
               property.name.startsWith("outputs:") and
               property.name.endsWith(":surface")
            {
                outputs.add(property.name)
            }
        }

        let universal = .findShader(prim, UniversalOutput)
        for output in outputs
        {
            let shader = .findShader(prim, output.toString())
            if shader == NoPrim
            {
                continue
            }

            var graph   = ShaderGraph{builder: .reader.builder, code: .graph.code}
            let surface = Surface.read(ref graph, shader, .shaderName(shader))
            if universal != NoPrim
            {
                if not graph.readsDisplayColor and
                   not surface.exceedsPreview() and
                   not .exceedsLater(ref graph, shader)
                {
                    continue
                }

                if graph.unknown.count
                {
                    graph.report()
                    continue
                }
            }

            .graph   = graph
            .shader  = shader
            .preview = universal
            return .settle(surface)
        }

        if universal != NoPrim
        {
            .shader = universal
            return .settle(Surface.read(ref .graph, universal, .shaderName(universal)))
        }

        .reportUnknownShader(prim, outputs.toSlice())
        .graph.readsDisplayColor = true
        return {}
    }

    // Reports whether an animated surface gets a layer that `UsdPreviewSurface` has no input for.
    mtd const exceedsLater(graph: *const ShaderGraph, shader: u32)->bool
    {
        var other = ShaderGraph{builder: .reader.builder, sampled: graph.sampled}
        for code in graph.sampleCodes()
        {
            other.restart(code)
            let surface = Surface.read(ref other, shader, .shaderName(shader))
            if surface.exceedsPreview()
            {
                return true
            }
        }

        return false
    }

    // Completes `surface`, what the chosen shader gives at the first time, and lists what is lost.
    //
    // An animated network is read again, once all its animated inputs are known: a layer that one
    // of them hides at the first time is there from the start.
    mtd settle(surface: Surface)->Surface
        where ends .graph.sampled
    {
        var result: #returntype = surface
        if .preview != NoPrim
        {
            .completeFromPreview(ref result, .preview)
        }

        if .graph.isMoving()
        {
            result = .readAt(.graph.code)
        }

        .graph.report()
        return result
    }

    // Reads the chosen shader as it is at `code`.
    mtd readAt(code: f64)->Surface
    {
        if .shader == NoPrim
        {
            return {}
        }

        .graph.restart(code)
        var result: #returntype = Surface.read(ref .graph, .shader, .shaderName(.shader))
        if .preview != NoPrim
        {
            .completeFromPreview(ref result, .preview)
        }

        return result
    }

    // Takes from the preview surface `shader` what the shader of a render context has no input for.
    mtd completeFromPreview(surface: *Surface, shader: u32)
        where ends .graph.sampled
    {
        if .shaderName(shader) == PreviewSurfaceId and not surface.occlusion.isTextured()
        {
            surface.occlusion = .graph.scalarInput(shader, "occlusion", 1)
        }
    }

    mtd const shaderName(shader: u32)->String
    {
        let id = shaderId(ref .reader.builder.stage.prims[shader])
        return surfaceIdentifier(id)
    }

    // Returns the shader that `output` of material `prim` gives, or `NoPrim` when it has none that
    // can be read.
    mtd const findShader(prim: u32, output: string)->u32
    {
        let shader = .graph.outputShader(prim, output)
        return shader != NoPrim and Surface.canRead(.shaderName(shader)) ? shader : NoPrim
    }

    // Names the first surface shader of material `prim`, none of which can be read.
    mtd reportUnknownShader(prim: u32, outputs: [..] const String)
        where ends any SceneBuilder.scene.ignoredExtensions
    {
        var names: Array!{String}
        names.add(UniversalOutput)
        names.add(outputs)
        for name in names
        {
            let shader = .graph.outputShader(prim, name.toString())
            if shader != NoPrim
            {
                let id = shaderId(ref .reader.builder.stage.prims[shader])
                .reader.builder.ignore(id.isEmpty() ? "USD shader without an id" : id.toString())
                return
            }
        }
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
        let placed = .placementOf(source)
        var reference: TextureRef
        if .pose
        {
            reference = .pose.material.textures[cast(u32, slot)]
            if not reference.isPresent()
            {
                return false
            }

            // Other coordinates would read other tiles, which the primitives are cut for.
            if .tileOf(source) != .pose.tileOf(.pose.graph.reads[read])
            {
                .reader.builder.ignore("USD animated coordinates of texture tiles")
                .material.setTexture(slot, reference)
                return true
            }
        }
        else
        {
            let image = .reader.images.imageFor(terms, isColor)
            if image == NoImage
            {
                return false
            }

            reference.texture = .reader.images.textureFor(image, placed.wrapS, placed.wrapT)
        }

        reference.transform = placed.transform
        reference.texCoord  = .setOf(source.coordinates.primvar)
        .material.setTexture(slot, reference)
        return true
    }

    // Returns the texture coordinate set of the primvar `name`, a new one the first time.
    mtd setOf(name: string)->u32
        where ends .texCoordNames
    {
        for known, index in .texCoordNames where deref known == name
        {
            return cast(u32, index)
        }

        .texCoordNames.add(name)
        return cast(u32, .texCoordNames.count - 1)
    }

    // Reports whether two reads fetch the same texel for every vertex.
    mtd const readAlike(first, second: u32)->bool
    {
        let a = ref .graph.reads[first]
        let b = ref .graph.reads[second]
        return a.coordinates.primvar == b.coordinates.primvar and .placementOf(a) == .placementOf(b)
    }

    // Places the scalar `signal` in one channel of `slot` and returns its factor, at most
    // `maximum` when a texture gives the rest.
    mtd placeScalar(slot: TextureSlot, channel: u32, signal: Signal, maximum = 1_f32)->f32
    {
        var terms: [4] TexelTerm
        terms[channel] = .term(signal, 0, false)
        let factor = splitFactor(ref terms[channel], maximum, .range.isAnimated)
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
    //
    // A second texture of the opacity goes to the slot that multiplies that alpha.
    mtd placeBaseColor(source: Surface)
        where ends any SceneBuilder.scene.ignoredExtensions
    {
        let images  = ref .reader.images
        var surface = source
        .orderOpacity(ref surface)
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
            if surface.mask.isTextured()
            {
                .reader.builder.ignore("ND_multiply of two textures")
            }

            // The alpha of the color image is not the opacity, so it must not show.
            let isHidden = base.isTextured() and not images.isOpaque(.sources[base.read])
            alpha = {isUsed: isHidden, scale: 0, offset: 1}
            if isTextured
            {
                factor = .placeScalar(.Opacity, 0, surface.opacity)
            }
        }
        else if surface.mask.isTextured()
        {
            factor *= .placeScalar(.Opacity, 0, surface.mask)
        }

        let color = .placeColor(.BaseColor, surface.baseColor, alpha)
        .material.baseColor = {color.x, color.y, color.z, factor}
    }

    // Leaves in the opacity of `surface` the texture that the base color can hold, and in its mask the
    // other one, if any.
    private mtd orderOpacity(surface: *Surface)
    {
        if not surface.mask.isTextured()
        {
            surface.opacity = surface.opacity.scaled(surface.mask.offset[0])
            return
        }

        // Files often wire the alpha of an opaque image, which changes nothing.
        let first     = .term(surface.opacity, 0, false)
        let isPlain   = first.source == NoImage
        let hasTexels = not isPlain and not (first.channel == 3 and .reader.images.isOpaque(first.source))
        if not hasTexels
        {
            let factor = isPlain ? surface.opacity.offset[0] : first.scale + first.offset
            surface.opacity = surface.mask.scaled(factor)
            surface.mask    = {offset: [1, 1, 1, 1]}
            return
        }

        let base = ref surface.baseColor
        if base.isTextured() and
           surface.opacity.read != base.read and
           surface.mask.read == base.read
        {
            let mask = surface.mask
            surface.mask    = surface.opacity
            surface.opacity = mask
        }
    }

    mtd placeMetallicRoughness(surface: Surface)
        where ends any SceneBuilder.scene.ignoredExtensions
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

        .material.transmission               = .placeScalar(.Transmission, 0, surface.transmission)
        .material.dispersion                 = surface.dispersion
        .material.subsurface                 = surface.subsurface
        .material.volume.thickness           = .placeScalar(.Thickness, 1, surface.thickness, Swag.F32.Max)
        .material.volume.attenuationDistance = surface.attenuationDistance
        .material.volume.attenuationColor    = surface.attenuationColor
        .material.volume.refractionPlane     = surface.refractionPlane
        .material.anisotropy                 = {Math.saturate(surface.anisotropy), surface.anisotropyRotation}
        if surface.anisotropyMap.isTextured()
        {
            var terms: [4] TexelTerm
            for i in 3_u32
            {
                terms[i] = .term(surface.anisotropyMap, i, false)
            }

            discard .place(.Anisotropy, terms, surface.anisotropyMap.read, false)
        }

        if .range.hasFilm or surface.iridescence.isTextured() or surface.iridescence.offset[0] > 0
        {
            .material.iridescence.factor = .placeScalar(.Iridescence, 0, surface.iridescence)
            .material.iridescence.ior    = surface.filmIor
            .placeFilm(surface.filmThickness)
        }

        if .range.isScattering or
           surface.diffuseTransmission.isTextured() or
           surface.diffuseTransmission.offset[0] > 0
        {
            let color = .placeColor(.DiffuseTransmissionColor, surface.diffuseTransmissionColor)
            .material.diffuseTransmission.factor = .placeScalar(.DiffuseTransmission, 3, surface.diffuseTransmission)
            .material.diffuseTransmission.color  = color
        }
    }

    // Places the thickness of the thin film, whose texture goes from the minimum to the maximum.
    mtd placeFilm(signal: Signal)
    {
        let film = ref .material.iridescence
        var terms: [4] TexelTerm
        terms[1] = .term(signal, 0, false)
        film.thicknessMinimum = terms[1].offset
        film.thicknessMaximum = terms[1].offset + terms[1].scale
        if terms[1].source != NoImage
        {
            terms[1].scale  = 1
            terms[1].offset = 0
            discard .place(.IridescenceThickness, terms, signal.read, false)
        }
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
