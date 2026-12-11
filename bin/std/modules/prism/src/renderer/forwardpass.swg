#global internal

using Core, Core.Math

// Per-frame constants of the forward shaders, in std140 layout.
struct FrameUniforms
{
    viewProjection:        Matrix4x4
    inverseViewProjection: Matrix4x4
    cameraPosition:        Vector4
    lightDirection:        Vector4     // Unit direction toward the headlight, in world space.
    lightColor:            Vector4     // Radiance of the headlight; black for none.
    exposure:              Vector4     // Exposure scale in X.
    viewport:              Vector4     // Width and height of the scene color, levels of the transmission source.
    screenTextures:        [4] u32     // Screen-space occlusion, reflections and diffuse light, then a clamped sampler, in the tables; zero for none.
    emissiveLighting:      [4] u32     // Entry of the emissive radiance of each pixel, zero for none, then the width of a row.
}

// Where one texture of a material reads: its coordinate set and its `KHR_texture_transform`, as
// the two rows of an affine map, in std140 layout.
struct TextureMapping
{
    row0: Vector4     // U from U and V, plus the U offset, then the coordinate set in W.
    row1: Vector4     // V from U and V, plus the V offset.
}

// The parameters of one material as the shaders read them, in std140 layout.
//
// The renderer packs one record per material into its material table at upload. A draw reads
// the record of its material; today the record of the bound material is copied into the
// `Material` uniform block when the material changes, and the table becomes a storage buffer
// indexed by a per-draw material index once the device has them, without changing the record.
struct MaterialRecord
{
    baseColor:           Vector4     // Linear base color and opacity.
    emissive:            Vector4     // Emitted radiance, the emissive strength applied.
    surface:             Vector4     // Metallic, roughness, normal scale, occlusion strength.
    dielectric:          Vector4     // Index of refraction, specular factor, alpha cutoff, transmission.
    specularColor:       Vector4     // Color of the dielectric specular reflection at normal incidence.
    clearcoat:           Vector4     // Clearcoat factor, roughness and normal scale.
    sheen:               Vector4     // Sheen color, then sheen roughness in W.
    volume:              Vector4     // Thickness, attenuation distance (zero for none), dispersion.
    attenuationColor:    Vector4     // Color white light takes after the attenuation distance.
    iridescence:         Vector4     // Iridescence factor, film index of refraction, thickness range in nanometers.
    anisotropy:          Vector4     // Anisotropy strength, cosine and sine of its rotation.
    diffuseTransmission: Vector4     // Diffuse transmission color, then its factor in W.
    textures:            [TextureSlotCount] TextureMapping
}

impl MaterialRecord
{
    // Returns the record of `material`.
    func from(material: Material)->MaterialRecord
    {
        let rotation = material.anisotropy.rotation
        var result: #returntype
        with material
        {
            result.baseColor           = .baseColor
            result.emissive            = {.emissive.x * .emissiveStrength, .emissive.y * .emissiveStrength, .emissive.z * .emissiveStrength, 0}
            result.surface             = {.metallic, .roughness, .normalScale, .occlusionStrength}
            result.dielectric          = {.ior, .specular.factor, .alphaCutoff, .transmission}
            result.specularColor       = {.specular.color.x, .specular.color.y, .specular.color.z, 0}
            result.clearcoat           = {.clearcoat.factor, .clearcoat.roughness, .clearcoat.normalScale, 0}
            result.sheen               = {.sheen.color.x, .sheen.color.y, .sheen.color.z, .sheen.roughness}
            result.attenuationColor    = {.volume.attenuationColor.x, .volume.attenuationColor.y, .volume.attenuationColor.z, 0}
            result.iridescence         = {.iridescence.factor, .iridescence.ior, .iridescence.thicknessMinimum, .iridescence.thicknessMaximum}
            result.anisotropy          = {.anisotropy.strength, rotation.cos(), rotation.sin(), 0}
            result.diffuseTransmission = {.diffuseTransmission.color.x, .diffuseTransmission.color.y, .diffuseTransmission.color.z, .diffuseTransmission.factor}

            // The shader reads an infinite distance as zero: no attenuation.
            let distance = .volume.attenuationDistance
            result.volume = {.volume.thickness, distance < Swag.F32.Inf ? distance : 0, .dispersion, 0}
        }

        for reference, slot in material.textures
        {
            // u' = a u + b v + c and v' = d u + e v + f: scale, then rotation, then offset.
            let transform = reference.transform
            let cosine    = transform.rotation.cos()
            let sine      = transform.rotation.sin()
            result.textures[slot].row0 = {cosine * transform.scale.x, sine * transform.scale.y, transform.offset.x, cast(f32, Math.min(reference.texCoord, 3))}
            result.textures[slot].row1 = {-sine * transform.scale.x, cosine * transform.scale.y, transform.offset.y, 0}
        }

        return result
    }
}

// Per-draw constants of the forward shaders, in std140 layout.
struct DrawUniforms
{
    model:        Matrix4x4
    normalMatrix: Matrix4x4
}

// The first vertex stream: what every primitive has.
struct Vertex
{
    position: Vector3
    normal:   Vector3
    texCoord: Vector2
    tangent:  Vector4     // Zero when the primitive has no texture coordinates.
}

// Records the draws listed in `keys` with the pipeline each draw has for one pass.
//
// The draws arrive sorted so that the pass binds a pipeline, a material and a vertex buffer only
// when it changes. The depth prepass and the shadow pass bind the material only for masked draws,
// which read the base color alpha.
func recordDraws(renderer: *const Renderer, world: *const RenderWorld, keys: [..] const u64, pass: ShadingPass, commands: *CommandList)
{
    var pipeline  = Swag.U32.Max
    var material  = Swag.U32.Max
    var primitive = Swag.U32.Max
    for key in keys
    {
        let index     = key & Renderer.DrawIndexMask
        let item      = renderer.drawItems[index]
        let gpu       = ref renderer.primitives[item.primitive]
        let state     = renderer.drawPipelines[index]
        let depthOnly = pass == .Depth or pass == .Shadow
        var drawn     = depthOnly ? state.depth : state.shading
        if pass == .GBuffer
        {
            drawn = state.gbuffer
        }

        if drawn != pipeline
        {
            commands.setPipeline(renderer.pipelines.handle(drawn))
            pipeline = drawn
        }

        let bindsMaterial = not depthOnly or renderer.pipelines.key(drawn).alphaMode() == .Mask
        if bindsMaterial and gpu.material != material
        {
            let surface = ref renderer.materials[gpu.material]
            commands.setUniforms(ForwardPass.MaterialBinding, renderer.materialTable[gpu.material])
            for unit in TextureSlotCount where surface.textures[unit].isValid()
            {
                commands.setTexture(unit, surface.textures[unit], surface.samplers[unit])
            }

            material = gpu.material
        }

        if item.primitive != primitive
        {
            commands.setVertexBuffer(0, gpu.vertices, cast(u32, #sizeof(Vertex)))
            if gpu.extras.isValid()
            {
                commands.setVertexBuffer(1, gpu.extras, gpu.extraStride)
            }

            commands.setIndexBuffer(gpu.indices, .U32)
            primitive = item.primitive
        }

        if renderer.pipelines.key(drawn).has(ShaderKey.DeformedBit)
        {
            renderer.deformation.bind(commands, world, item.instance, item.primitive, gpu.vertices)
        }

        if pass == .GBuffer
        {
            commands.setUniforms(ScreenSpaceLighting.PreviousDrawBinding, renderer.temporal.previousTransform(world, item.instance))
        }

        commands.setUniforms(ForwardPass.DrawBinding, DrawUniforms{world.transforms[item.instance], world.normalMatrices[item.instance]})
        commands.drawIndexed(gpu.indexCount)
    }
}

// Writes the depth of the opaque and masked draws into the scene color's depth, before any
// shading.
//
// Opaque rendering is clustered forward over a depth prepass (std.prism.028): the prepass
// resolves visibility once, cheaply, so the shading pass that follows runs its full material
// evaluation only for the samples that stay visible. Masked draws read their base color alpha;
// with a multisampled scene color they write coverage with alpha to coverage, so their edges are
// anti-aliased, and without it they discard below the cutoff. The pass clears the scene color
// to zero, which the output pass reads as no coverage.
struct DepthPrepass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    frame:    FrameUniforms
    color:    GraphResource      // Scene color whose depth it writes.
}

impl IRenderPass for DepthPrepass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        commands.beginPass(graph.target(.color), {0, 0, 0, 0})
        commands.setUniforms(ForwardPass.FrameBinding, .frame)
        recordDraws(.renderer, .world, .renderer.drawKeys.toSlice(), .Depth, commands)
        commands.endPass()
    }
}

// Shades the opaque and masked draws kept by culling into the linear HDR scene color, then draws
// the environment behind them when the settings ask for it.
//
// The pass resumes the scene color after the depth prepass and draws the same triangles with a
// depth test for equality and no depth write, so each visible sample is shaded once, its
// coverage, masks included, already decided. Every covered sample gets pre-exposed linear
// radiance with an alpha of one; uncovered samples keep zero, which the output pass reads as
// coverage.
//
// The surface is evaluated by the functions of `shaders/material.glsl`, which take the
// interpolated surface attributes and return radiance and do not depend on the pass: the
// transparent pass calls them too, and a future visibility-buffer resolve will. Lighting is the
// prefiltered environment, bound once for the pass on the units after the material maps, the
// headlight of the settings, and the punctual lights of the scene from the clustered light lists
// of [[Prism.LightGrid]], with their shadows (std.prism.022).
struct ForwardPass
{
    renderer:       *const Renderer
    world:          *const RenderWorld
    frame:          FrameUniforms
    color:          GraphResource           // Scene color it draws into.
    screenLighting: ScreenLightingInputs    // What the screen-space passes computed, when the frame has them.
}

impl ForwardPass
{
    // Uniform block bindings of the forward pipelines.
    const FrameBinding       = 0_u32
    const MaterialBinding    = 1_u32
    const DrawBinding        = 2_u32
    const EnvironmentBinding = 3_u32

    // Texture units: material slot `n` reads unit `n`, then the environment, then the copy of
    // the opaque scene that transmission refracts, then the textures of the light grid: the
    // shadow atlas, the table of linearly transformed cosines and the atlas depths.
    const EnvironmentUnit  = TextureSlotCount
    const TransmissionUnit = TextureSlotCount + 4
    const ShadowAtlasUnit  = TextureSlotCount + 5

    // Names of the uniform blocks, by binding.
    const UniformBlocks: [4] string = ["Frame", "Material", "Draw", Environment.UniformBlockName]

    // Names of the samplers, by texture unit.
    const Samplers: [27] string = ["baseColorMap", "metallicRoughnessMap", "normalMap", "occlusionMap", "emissiveMap",
                                   "clearcoatMap", "clearcoatRoughnessMap", "clearcoatNormalMap",
                                   "sheenColorMap", "sheenRoughnessMap", "transmissionMap", "thicknessMap",
                                   "specularMap", "specularColorMap", "iridescenceMap", "iridescenceThicknessMap",
                                   "anisotropyMap", "diffuseTransmissionMap", "diffuseTransmissionColorMap",
                                   "environmentSpecularMap", "environmentIrradianceMap", "environmentBrdfTable", "environmentSheenMap",
                                   "transmissionSource",
                                   LightGrid.SamplerNames[0], LightGrid.SamplerNames[1], LightGrid.SamplerNames[2]]

    // Binds what every shading draw of a pass reads: frame constants, the environment and the
    // lights.
    func bindFrame(renderer: *const Renderer, frame: FrameUniforms, commands: *CommandList)
    {
        commands.setUniforms(FrameBinding, frame)
        renderer.baker.bind(commands, unwrap renderer.environment, EnvironmentUnit, EnvironmentBinding)
        if renderer.lighting
        {
            let probes = ref renderer.globalIllumination
            renderer.lightGrid.bind(commands, ShadowAtlasUnit, probes.probeVolumeIndex(), probes.probeDataIndex())
        }
    }
}

impl IRenderPass for ForwardPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        let renderer = .renderer
        var frame    = .frame
        frame.screenTextures = .screenLighting.textures(graph)
        commands.resumePass(graph.target(.color))
        ForwardPass.bindFrame(renderer, frame, commands)
        recordDraws(renderer, .world, renderer.drawKeys.toSlice(), .Opaque, commands)

        // The environment fills the samples no surface covers, at the far plane.
        if renderer.settings.background == .Environment
        {
            commands.setPipeline(renderer.backgroundPipeline)
            commands.draw(3)
        }

        commands.endPass()
    }
}
