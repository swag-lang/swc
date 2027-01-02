#global internal

using Core

// Pass a forward shader permutation is compiled for.
enum ShadingPass: u64
{
    Depth                 // Depth prepass of opaque and masked draws: no color, alpha-tested coverage.
    Opaque                // Shading of opaque and masked draws over the prepass depth, tested for equality.
    Transparent           // Shading of blended and transmissive draws, blended over the scene color.
    Shadow                // Depth of shadow casters into a view of the shadow atlas: no color, alpha-tested.
    GBuffer               // Depth, normals, roughness and motion of opaque and masked draws, for the screen-space passes.
    ShadowFilter          // Nearest thin caster and the light it transmits.
    Picking               // Depth and instance of the nearest visible surface.
    TransmissionDepth     // Depth of the nearest pane that participates in the transmission copy.
    AlphaCapture          // Exact nearest alpha layers and weighted color behind them.
    Visibility            // Depth, draw and triangle of opaque and masked draws, for the visibility buffer.
    VisibilityResolve     // Shading of the visibility buffer's pixels whose draw has this permutation, over the tiles that hold them.
}

// Names of the material pipelines of each pass, which name their shaders for debuggers and validation.
const MaterialPipelineNames: [11] string = ["material.Depth", "material.Opaque", "material.Transparent", "material.Shadow", "material.GBuffer", "material.ShadowFilter",
                                            "material.Picking", "material.TransmissionDepth", "material.AlphaCapture", "material.Visibility", "material.VisibilityResolve"]

// Selects one permutation of the forward shaders and the pipeline state it is drawn with.
//
// The key packs everything that changes the compiled code or the fixed-function state, so that
// two draws with equal keys share one pipeline: the textures the material reads, its shading
// features and alpha mode, the vertex streams of the primitive, the pass, and the faces drawn.
// Material parameters are not part of it: they come from the material table at draw time.
struct ShaderKey
{
    bits:      u64
    drawPages: bool     // The draw records use multiple storage descriptors.
    virtualBaseColor: bool // The material can read its base color from a virtual atlas.
    materialShader: u32    // One-based custom source index. Zero uses the built-in shader.
    storedSurface: bool    // The visibility permutation records its material for shared lighting.
    relief: bool           // The material blends terrain layers or has a parallax height, whose code no other one carries.
    wind: bool             // The resolve of the visibility buffer bends the vertices of a mesh that answers to the wind.
}

impl ShaderKey
{
    // Layout of the key, from the least significant bit.
    const TextureMaskBits  = cast(u64, TextureSlot.Reflection)     // The spherical reflection is read through its material descriptor.
    const FeatureShift     = TextureMaskBits     // Prism.MaterialFeatures, 12 bits.
    const FeatureBits      = 12_u64
    const AlphaShift       = FeatureShift + FeatureBits             // Prism.AlphaMode, 2 bits.
    const VertexColorBit   = Shading.SurfaceKey.VertexColor         // The primitive has COLOR_0.
    const TexCoordShift    = Shading.SurfaceKey.ExtraSetShift       // Texture coordinate sets beyond the first, 2 bits.
    const DoubleSidedBit   = 1_u64 << 37                            // Back faces are drawn and lit from their side.
    const MirroredBit      = 1_u64 << 38                            // Front faces wind clockwise on screen.
    const MultisampleBit   = Shading.SurfaceKey.AlphaToCoverage     // The scene color has several samples: masks use alpha to coverage.
    const DeformedBit      = 1_u64 << 40                            // The instance skins or morphs the primitive: kept in every pass.
    const PassShift        = 41_u64                                 // ShadingPass, 3 bits plus the extended-pass bit.
    const FlatNormalBit    = Shading.SurfaceKey.FlatNormals         // The primitive has no normals: it is shaded with the normal of each triangle.
    const ProbesBit        = 1_u64 << 45                            // The shading reads the probe volume of global illumination.
    const LevelFadeBit     = Shading.SurfaceKey.LevelFade           // The primitive draws levels of detail, crossfaded by a dither its draws push.
    const FilteredLightBit = 1_u64 << 47                            // The scene casts thin, colored shadows.
    const SharedTransmissionColorBit = Shading.SurfaceKey.SharedTransmissionColor     // The transmitted and reflected colors read the same texel.

    const DielectricBit = Shading.SurfaceKey.Dielectric     // A zero metallic factor removes the metal lobe for every texel.
    const SharedOcclusionRoughnessBit = Shading.SurfaceKey.SharedOcclusion     // The three ORM channels share a texture lookup.

    const PunctualOnlyBit = 1_u64 << 51     // Only punctual lights, with zero environment intensity.

    const ViewTexturesBit    = Shading.SurfaceKey.ViewTextures     // A color map reads the display-encoded output of a view.
    const SamplesShift       = 53_u64     // Attachment sample count of a pipeline built off-thread, as one more than its base-two logarithm ([[samplesOf]]), or zero.
    const SamplesMask        = 7_u64 << SamplesShift
    const PagedBit           = 1_u64 << 56     // The draws read packed cluster pages from the page pool, without vertex inputs ([[ClusterPagePool]]).
    const NeutralBit         = 1_u64 << 57     // Immediate coverage while a specialized material pipeline cooks.
    // This bit is interpreted by the pass that uses it.
    const GBufferNormalBit   = 1_u64 << 58     // The visibility resolve reads the normal and roughness captured with its IDs.
    const OpaqueSunOnlyBit   = 1_u64 << 58     // Opaque raster shading reads a single sun and its classic shadow maps.
    const MotionOnlyBit      = 1_u64 << 58     // The G-buffer draw leaves its surface to the visibility resolve ([[motionOf]]).
    const GuidesBit          = FilteredLightBit     // A stored surface, which has no light, also fills the material images of the G-buffer.
    const SurfaceLayersBit   = Shading.SurfaceKey.SurfaceLayers     // Project local surface layers into this material.
    const FiberBit           = 1_u64 << 60     // Light scatters around the axis of a dielectric fiber.
    const NoShadowMapsBit    = 1_u64 << 61     // Shading with shadow maps disabled for the view.
    const PointLightsOnlyBit = 1_u64 << 62     // Every light in the unshadowed view is a punctual point light.

    // What the lights of a view select, and not its materials.
    const LightVariantBits = ProbesBit | FilteredLightBit | PunctualOnlyBit | NoShadowMapsBit | PointLightsOnlyBit

    // Extends the pass field: Depth, Opaque and GBuffer use visibility IDs. Transparent captures alpha layers.
    const VisibilityBit = 1_u64 << 63

    // Bits that come from the primitive's vertex streams.
    const PrimitiveMask = VertexColorBit | (3_u64 << TexCoordShift)

    // Bits a depth prepass keeps from every material: the faces drawn, and the dither of a
    // primitive's levels of detail, which decides coverage. A shadow view switches levels
    // instead of fading them, so it drops the dither.
    const CoverageMask = DoubleSidedBit | LevelFadeBit

    // Returns the bits of `material` in the key, with `textureMask` the slots whose texture was uploaded.
    func ofMaterial(material: Material, textureMask: u32)->u64
    {
        var features = material.features()
        if features & .Unlit
        {
            // An unlit surface reads its base color and opacity through their texture transforms.
            features &= .Unlit | .TextureTransform
        }

        var result = cast(u64, textureMask) & ((1_u64 << TextureMaskBits) - 1)

        // Thin and solid scattering share the lighting permutation that reads both sides.
        var lighting = features
        if features & .Subsurface
        {
            lighting |= .DiffuseTransmission
        }

        if features & .Fiber
        {
            result |= FiberBit
        }

        result |= (cast(u64, lighting) & ((1_u64 << FeatureBits) - 1)) << FeatureShift
        result |= cast(u64, material.alphaMode) << AlphaShift
        if material.doubleSided
        {
            result |= DoubleSidedBit
        }

        let base = material.texture(.BaseColor)
        if features & .DiffuseTransmission and
           base.isPresent() and
           base == material.texture(.DiffuseTransmissionColor)
        {
            result |= SharedTransmissionColorBit
        }

        if material.metallic == 0 and not material.unlit
        {
            result |= DielectricBit
        }

        let roughness = material.texture(.MetallicRoughness)
        let orm       = (1_u32 << cast(u32, TextureSlot.MetallicRoughness)) | (1_u32 << cast(u32, TextureSlot.Occlusion))
        if (textureMask & orm) == orm and
           roughness.isPresent() and
           roughness == material.texture(.Occlusion)
        {
            result |= SharedOcclusionRoughnessBit
        }

        return result
    }

    // Returns the key of the pipeline that draws `materialAndPrimitive` in `pass`.
    //
    // The depth prepass and the shadow pass keep only what decides coverage, so that every
    // opaque material shares a few depth pipelines. The G-buffer pass keeps the whole material,
    // whose normal and roughness it stores.
    func forPass(materialAndPrimitive: u64, pass: ShadingPass, mirrored, multisample: bool)->ShaderKey
    {
        var bits = materialAndPrimitive
        if pass == .Depth or
           pass == .Shadow or
           pass == .Picking or
           pass == .TransmissionDepth or
           pass == .Visibility
        {
            let alpha = (bits >> AlphaShift) & 3
            if alpha == cast(u64, AlphaMode.Mask) or (pass == .Picking and alpha == cast(u64, AlphaMode.Blend))
            {
                let transform = cast(u64, MaterialFeatures.TextureTransform) << FeatureShift
                let alphaMaps = (1_u64 << cast(u64, TextureSlot.BaseColor)) | (1_u64 << cast(u64, TextureSlot.Opacity))
                bits &= alphaMaps | transform | (3_u64 << AlphaShift) | PrimitiveMask | CoverageMask
                if multisample and pass == .Depth
                {
                    bits |= MultisampleBit
                }
            }
            else
            {
                bits &= CoverageMask
            }

            if pass == .Shadow
            {
                bits &= ~LevelFadeBit
            }
        }

        if pass == .GBuffer
        {
            bits &= ~FiberBit
        }

        // The visibility buffer already holds the level each pixel shows.
        if pass == .VisibilityResolve
        {
            bits &= ~LevelFadeBit
        }

        if pass == .ShadowFilter
        {
            // The filter reads opacity and tint from the table. The transmission feature
            // selects the dielectric filter for a clear pane.
            let transmission = cast(u64, MaterialFeatures.Transmission) << FeatureShift
            bits &= (3_u64 << AlphaShift) | PrimitiveMask | transmission
        }

        switch pass
        {
        case .AlphaCapture:      bits |= VisibilityBit | (cast(u64, ShadingPass.Transparent) << PassShift)
        case .Visibility:        bits |= VisibilityBit | (cast(u64, ShadingPass.Depth) << PassShift)
        case .VisibilityResolve: bits |= VisibilityBit | (cast(u64, ShadingPass.Opaque) << PassShift)
        default: bits |= cast(u64, pass) << PassShift
        }

        if mirrored
        {
            bits |= MirroredBit
        }

        return {bits}
    }

    mtd const pass()->ShadingPass
    {
        let base = (.bits >> PassShift) & 7
        if .has(VisibilityBit)
        {
            switch base
            {
            case cast(u64, ShadingPass.Transparent): return .AlphaCapture
            case cast(u64, ShadingPass.Opaque):      return .VisibilityResolve
            case cast(u64, ShadingPass.GBuffer):     return .GBuffer
            default: return .Visibility
            }
        }

        switch base
        {
        case cast(u64, ShadingPass.Depth):             return .Depth
        case cast(u64, ShadingPass.Opaque):            return .Opaque
        case cast(u64, ShadingPass.Shadow):            return .Shadow
        case cast(u64, ShadingPass.ShadowFilter):      return .ShadowFilter
        case cast(u64, ShadingPass.GBuffer):           return .GBuffer
        case cast(u64, ShadingPass.Picking):           return .Picking
        case cast(u64, ShadingPass.TransmissionDepth): return .TransmissionDepth
        default: return .Transparent
        }
    }

    mtd const alphaMode()->AlphaMode
    {
        switch (.bits >> AlphaShift) & 3
        {
        case cast(u64, AlphaMode.Mask):  return .Mask
        case cast(u64, AlphaMode.Blend): return .Blend
        default: return .Opaque
        }
    }

    // Returns the neutral permutation of the pass of this key: the code of its pass, alpha mode,
    // deformation, packed cluster pages, flat normals, coverage (the crossfade of levels of
    // detail included, so that the depth prepass and the shading discard the same pixels) and the
    // vertex inputs used for base color and alpha coverage. Transparent and shadow filter
    // variants also preserve specular transmission and read its mask from the material record.
    //
    // A draw whose own permutation is not cooked yet draws with it: its pipeline state still
    // comes from the full key, and it reads a subset of the same inputs. The set of neutral
    // permutations is small and fixed by the code, so it is baked with a program
    // ([[Prism.Renderer.bakeFallbacks]]).
    mtd const fallback()->ShaderKey
    {
        let pass         = .pass()
        let transmits    = pass == .ShadowFilter or pass == .Transparent
        let transmission = transmits ? cast(u64, MaterialFeatures.Transmission) << FeatureShift : 0
        let kept         = transmission |
                           (3_u64 << AlphaShift) |
                           (7_u64 << PassShift) |
                           VisibilityBit |
                           DeformedBit |
                           PagedBit |
                           FlatNormalBit |
                           MultisampleBit |
                           PrimitiveMask |
                           LevelFadeBit |
                           (pass == .GBuffer ? MotionOnlyBit : 0)
        return {.bits & kept, .drawPages, .virtualBaseColor, 0, .storedSurface}
    }

    // Returns the G-buffer variant that writes the depth, the identity and the motion alone. `coverage` is the key of the same
    // draw in the visibility pass, which keeps no more of the material than its cutout.
    func motionOf(coverage: ShaderKey)->ShaderKey
    {
        var result = coverage
        result.bits = (coverage.bits & ~(7_u64 << PassShift)) | VisibilityBit | MotionOnlyBit | (cast(u64, ShadingPass.GBuffer) << PassShift)
        if result.alphaMode() != .Mask
        {
            result.virtualBaseColor = false
        }

        return result
    }

    mtd const isMotionOnly()->bool => .pass() == .GBuffer and .has(MotionOnlyBit)

    mtd const features()->MaterialFeatures => cast(MaterialFeatures, cast(u32, (.bits >> FeatureShift) & ((1_u64 << FeatureBits) - 1)))

    // Returns whether this key shades the surface with the neutral permutation, which reads no more of its
    // material than its base color and coverage.
    mtd const isNeutral()->bool
    {
        let state = DoubleSidedBit | MirroredBit | SamplesMask | NeutralBit
        return not .materialShader and .bits & ~state == .fallback().bits & ~state
    }

    // Returns whether a pipeline of this key can draw a surface of `key` for a moment: they differ by the
    // textures they sample, the dither of a fade or the lights that the shading leaves out alone.
    //
    // Shading that reads the probe volume cannot stand in once the frame has none.
    mtd const sharesLook(key: ShaderKey)->bool
    {
        let lighting = NoShadowMapsBit | PointLightsOnlyBit | PunctualOnlyBit | (.has(ProbesBit) ? 0 : ProbesBit)
        let ignored  = ((1_u64 << TextureMaskBits) - 1) | LevelFadeBit | ViewTexturesBit | lighting
        return .bits & ~ignored == key.bits & ~ignored and .drawPages == key.drawPages and
               .virtualBaseColor == key.virtualBaseColor and .materialShader == key.materialShader and .relief == key.relief and (.wind or not key.wind) and
               (not .storedSurface or key.storedSurface)
    }

    mtd const textureMask()->u32           => cast(u32, .bits & ((1_u64 << TextureMaskBits) - 1))
    mtd const extraTexCoords()->u32        => cast(u32, (.bits >> TexCoordShift) & 3)
    mtd const matches(key: ShaderKey)->bool => .bits == key.bits and .drawPages == key.drawPages and
                                                .virtualBaseColor == key.virtualBaseColor and .materialShader == key.materialShader and .storedSurface == key.storedSurface and
                                                .relief == key.relief and .wind == key.wind
    mtd const has(bit: u64)->bool          => (.bits & bit) != 0

    // The shared lighting record holds the standard lobes, but not a layered material.
    mtd const storesStandardSurface()->bool
        => .pass() == .VisibilityResolve and .alphaMode() != .Blend and
           not .has(FiberBit) and not (.features() & ~(MaterialFeatures.TextureTransform | MaterialFeatures.Ior | MaterialFeatures.Specular))

    // Returns the bits of a sample count of a pipeline built off-thread, zero for none.
    func samplesBits(samples: u32)->u64 => samples ? (cast(u64, Math.trailingZeros(samples)) + 1) << SamplesShift : 0

    // Returns the sample count of the pipeline of `bits`, zero for none.
    func samplesOf(bits: u64)->u32
    {
        let field = cast(u32, (bits & SamplesMask) >> SamplesShift)
        return field ? 1_u32 << (field - 1) : 0
    }
}

// Material pipeline handles, each named by the [[ShaderKey]] it is built for.
//
// The cache hands out the dense indices carried by draw sort keys. A handle keeps its index
// while cooking and after its native pipeline becomes available.
//
// Handles and keys live in blocks that never move, so the jobs that record a frame read the
// pipelines its draws name while the preparation of the next frame adds others on the device
// thread. Only the thread that adds pipelines looks keys up.
#[Swag.NoCopy]
struct PipelineCache
{
    indices: [32] HashTable!{MaterialPipelineVariant, u32}     // Index by draw layout, base-color path, surface recording, relief and wind.
    blocks: [PipelineCache.InlineBlocks] maybe *PipelineBlock     // Common block range, in place.
    directory: maybe *PipelineDirectory     // Stable paths for further blocks, allocated on demand.
    used:    u32     // Pipelines added.
}

// Bits of a cache key and the custom source that accompanies them.
struct MaterialPipelineVariant
{
    bits:   u64
    source: u64
}

impl MaterialPipelineVariant
{
    mtd const opEquals(other: MaterialPipelineVariant)->bool => .bits == other.bits and .source == other.source
}

// One block of a [[PipelineCache]].
struct PipelineBlock
{
    handles:   [PipelineCache.BlockSize] PipelineHandle
    keys:      [PipelineCache.BlockSize] ShaderKey
    originals: [PipelineCache.BlockSize] u32     // Canonical index of an alias, or Missing.
}

// Three byte-indexed levels address every block representable by a u32 pipeline index. Nodes
// and blocks never move: frame recording can keep reading older entries as preparation adds new
// paths. The directory is allocated only after the in-place block range is exhausted.
struct PipelineLeaf
{
    blocks: [256] maybe *PipelineBlock
}

struct PipelineBranch
{
    leaves: [256] maybe *PipelineLeaf
}

struct PipelineDirectory
{
    branches: [256] maybe *PipelineBranch
}

impl PipelineCache
{
    // Returned by [[PipelineCache.find]] for a key that has no pipeline yet.
    const Missing = Swag.U32.Max

    // The low byte selects an entry within a stable block.
    const BlockSize = 256_u32
    const InlineBlocks = 64_u32     // A fast path, not a limit on the number of blocks.

    mtd opDrop()
    {
        for block in .blocks
        {
            Memory.delete(block)
        }
        if let directory = .directory
        {
            for branch in directory.branches where branch
            {
                for leaf in branch.leaves where leaf
                {
                    for block in leaf.blocks
                    {
                        Memory.delete(block)
                    }
                    Memory.delete(leaf)
                }
                Memory.delete(branch)
            }
            Memory.delete(directory)
        }
    }

    // Resolves a block that was already published with the entry a frame reads.
    #[Swag.Inline]
    private mtd const blockOf(index: u32)->*PipelineBlock
    {
        let blockIndex = index / BlockSize
        if blockIndex < InlineBlocks
        {
            return unwrap .blocks[blockIndex]
        }
        let directory = unwrap .directory
        let branch = unwrap directory.branches[index >> 24]
        let leaf = unwrap branch.leaves[(index >> 16) & 255]
        return unwrap leaf.blocks[(index >> 8) & 255]
    }

    // Only the owner adding entries writes the directory; existing paths never change.
    private mtd ensureBlock(index: u32)->*PipelineBlock
    {
        let blockIndex = index / BlockSize
        if blockIndex < InlineBlocks
        {
            if not .blocks[blockIndex]
            {
                .blocks[blockIndex] = Memory.new!{PipelineBlock}()
            }
            return unwrap .blocks[blockIndex]
        }
        if not .directory
        {
            .directory = Memory.new!{PipelineDirectory}()
        }
        let directory = .directory
        let first = index >> 24
        if not directory.branches[first]
        {
            directory.branches[first] = Memory.new!{PipelineBranch}()
        }
        let branch = unwrap directory.branches[first]
        let second = (index >> 16) & 255
        if not branch.leaves[second]
        {
            branch.leaves[second] = Memory.new!{PipelineLeaf}()
        }
        let leaf = unwrap branch.leaves[second]
        let third = (index >> 8) & 255
        if not leaf.blocks[third]
        {
            leaf.blocks[third] = Memory.new!{PipelineBlock}()
        }
        return unwrap leaf.blocks[third]
    }

    private func variantOf(key: ShaderKey)->u32
    {
        return cast(u32, key.drawPages) | (cast(u32, key.virtualBaseColor) << 1) | (cast(u32, key.storedSurface) << 2) |
               (cast(u32, key.relief) << 3) | (cast(u32, key.wind) << 4)
    }

    // Returns the index of the pipeline of `key`, or `Missing`.
    mtd const find(key: ShaderKey)->u32
    {
        let entry = .indices[variantOf(key)].tryFind({key.bits, key.materialShader})
        return entry ? entry.value : Missing
    }

    // Records a pipeline or an alias of a canonical entry and returns the new index.
    mtd add(key: ShaderKey, pipeline: PipelineHandle, original = Missing)->u32
    {
        let index = .used
        // Missing is reserved by draw records; never hand it out as a live index.
        Swag.assert(index != Missing, "the material pipeline index space is exhausted")
        let block = .ensureBlock(index)
        block.handles[index % BlockSize]   = pipeline
        block.keys[index % BlockSize]      = key
        block.originals[index % BlockSize] = original
        .used = index + 1
        discard .indices[variantOf(key)].add({key.bits, key.materialShader}, index)
        return index
    }

    mtd const canonicalIndex(index: u32)->u32
    {
        let original = .blockOf(index).originals[index % BlockSize]
        return original == Missing ? index : original
    }

    mtd mirroredIndex(index: u32)->u32
    {
        var key = .key(index)
        key.bits |= ShaderKey.MirroredBit
        let found = .find(key)
        return found == Missing ? .add(key, {}, index) : found
    }

    // Returns the pipeline at the canonical entry of the draw index.
    #[Swag.Inline]
    mtd const handle(index: u32)->PipelineHandle
    {
        let block = .blockOf(index)
        let offset = index % BlockSize
        let original = block.originals[offset]
        if original == Missing
        {
            return block.handles[offset]
        }
        return .blockOf(original).handles[original % BlockSize]
    }

    mtd const bind(commands: *CommandList, index: u32)
        where ends commands.commands
    {
        commands.setMaterialPipeline(.handle(index), .key(index).has(ShaderKey.MirroredBit))
    }

    // Returns the key of the pipeline at `index`.
    mtd const key(index: u32)->ShaderKey => .blockOf(index).keys[index % BlockSize]

    // Replaces the pipeline at `index`, which keeps its key, and returns the one it held.
    mtd replace(index: u32, pipeline: PipelineHandle)->PipelineHandle
    {
        let block = .blockOf(index)
        Swag.assert(block.originals[index % BlockSize] == Missing)
        let result = block.handles[index % BlockSize]
        block.handles[index % BlockSize] = pipeline
        return result
    }

    // Returns the number of pipeline handles.
    mtd const count()->u64 => .used

    // Destroys every pipeline on `device`.
    mtd release(device: IDevice)
    {
        for index in .used
        {
            device.destroyPipeline(.blockOf(index).handles[index % BlockSize])
        }

        .used = 0
        for ref indices in .indices
        {
            indices.clear()
        }
    }
}
