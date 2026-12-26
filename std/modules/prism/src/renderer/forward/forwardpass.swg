#global internal

using Core, Core.Math

// The constants of a forward pass, as `renderer/shaders/surface.swg` reads them.
//
// A pass writes one into the graph's records as it records ([[RenderGraph.writeRecord]]) and
// pushes its buffer table entry with every draw ([[ForwardConstants.frameRecord]]), so the shaders
// bind nothing by name. Its layout is the same in std140 and std430.
struct FrameRecord
{
    viewProjection:           Matrix4x4
    inverseViewProjection:    Matrix4x4
    cameraPosition:           Vector4
    lightDirection:           Vector4               // Unit direction toward the headlight, in world space.
    lightColor:               Vector4               // Radiance of the headlight; black for none.
    exposure:                 Vector4               // Exposure scale, neutral-lighting flag, reciprocal exposure.
    viewport:                 Vector4               // Width and height of the scene color, mean extent of the transmission source, level bias of the material maps.
    screenTextures:           [4] u32               // Screen-space occlusion, reflections and diffuse light, then a clamped sampler, in the tables; zero for none.
    contactShadows:           [4] u32               // Contact visibility texture, directional-light slot, traced-shadow flag, then the final gather's temporal state descriptor.
    emissiveLighting:         [4] u32               // Entry of the emissive radiance of each pixel, zero for none, then the grid width and height in 16 bits each.
    indirectOcclusion:        [4] u32               // Transparent visibility texture, sampler and near-field reach in float bits.
    glassTextures:            [4] u32               // Reflection texture, signed roughness limit (negative for temporal samples), packed origin and grid size.
    glassExit:                [4] u32               // Refraction texture, sampler, packed origin and strength.
    transmissionDepth:        [4] u32               // Opaque depth texture and sampler, then nearest pane depth and pane clip mode.
    transparentLayers:        [4] u32               // Alpha storage, second pane depth, filtered glass radiance and filtered glass depth.
    fogVolume:                [4] u32               // Integrated volumetric fog texture, linear sampler, slices, then the far depth in float bits.
    fogView:                  Vector4               // Unit forward direction of the camera, then the near depth of the fog volume; zero without fog.
    unjitteredViewProjection: Matrix4x4             // World to clip of this frame, without jitter, for the motion the G-buffer pass writes.
    previousViewProjection:   Matrix4x4             // World to clip of the previous frame, without jitter.
    environment:              EnvironmentRecord     // The environment the shading passes read.
    transmissionSource:       [4] u32               // Transmission texture and sampler, then the linear backdrop RGB in UNORM16.
    previousTransforms:       [4] u32               // Buffer table entry of the previous model transform of each instance slot ([[PreviousTransformTable]]).
    fogProfile:               Vector4
    fogExtra:                 Vector4
    fogRadiance:              Vector4
    fogAmbient:               Vector4
    fogLights:                [4] u32
    lens:                     Vector4     // Near plane and depth range of an orthographic camera, then those of the previous frame; zero ranges in perspective.
    wind:                     WindSample
    previousWind:             WindSample
    wetnessSources:           [4] u32     // Table, count and clamped sampler of the projected wetness fields.
}

#assert(#sizeof(FrameRecord) <= GraphRecords.RecordBytes)

// Where one texture of a material reads: its coordinate set and its `KHR_texture_transform`, as
// the two rows of an affine map, in std140 layout.
struct TextureMapping
{
    row0: Vector4     // U from U and V, plus the U offset, then the coordinate set in W.
    row1: Vector4     // V from U and V, plus the V offset, then the cooked normal Z descriptor index in W, or zero.
}

impl TextureMapping
{
    func of(reference: TextureRef)->TextureMapping
    {
        let offset = reference.transform.offset
        let axes   = reference.transform.axes()
        return {{axes.u.x, axes.u.y, offset.x, cast(f32, Math.min(reference.texCoord, 3))},
                {axes.v.x, axes.v.y, offset.y, 0}}
    }

    mtd const apply(uv: Vector2)->Vector2
    {
        let point = Vector4{uv.x, uv.y, 1, 0}
        return {.row0.dot(point), .row1.dot(point)}
    }
}

// The table entries of the map of one texture slot: its texture, then its sampler, zero for none.
struct MaterialMap
{
    texture: u32
    sampler: u32
}

// The parameters of one material as the shaders read them, in std430 layout.
//
// The renderer packs one record per material into its material table, a storage buffer of the
// bindless buffer table, at upload. A draw names the table and the record of its material in its
// push constants ([[ForwardConstants]]), and the shaders read the maps through the texture and
// sampler table entries of the record: a material change binds nothing.
struct MaterialRecord
{
    baseColor:           Vector4     // Linear base color and opacity.
    emissive:            Vector4     // Emitted radiance in RGB, mask of display-encoded view maps in W.
    surface:             Vector4     // Metallic, roughness, normal scale, occlusion strength.
    dielectric:          Vector4     // Index of refraction, specular factor, alpha cutoff, transmission.
    specularColor:       Vector4     // Dielectric specular color in RGB, parallax depth in W.
    clearcoat:           Vector4     // Clearcoat factor, roughness, normal scale, diffuse transmission directionality.
    sheen:               Vector4     // Sheen color, then sheen roughness in W.
    volume:              Vector4     // Thickness, attenuation distance (zero for none), dispersion, refraction plane flag.
    attenuationColor:    Vector4     // Color white light takes after the attenuation distance.
    iridescence:         Vector4     // Iridescence factor, film index of refraction, thickness range in nanometers.
    anisotropy:          Vector4     // Strength and rotation, then the fiber cuticle angle plus one, negated for appearance color, or zero.
    diffuseTransmission: Vector4     // Diffuse transmission color, then its factor in W.
    subsurfaceRadius:    Vector4     // Scattering lengths in world units, then the share scattered.
    subsurfaceColor:     Vector4     // Scattering albedo, with W set when supplied.
    textures:            [TextureSlotCount] TextureMapping
    maps:                [TextureSlotCount] MaterialMap     // Set by the renderer from the textures it uploaded.
    terrainLayers:       [4] u32     // Material indices plus one. Zero terminates the palette.
    terrainParameters:   Vector2     // Height blending and projection scale.
    wetnessResponse:     f32
    terrainMacro:        f32
    iris:                Vector4                            // Inverse radius, axial center and limbus in radii, caustic weight.
}

#assert(#sizeof(MaterialRecord) % 16 == 0)

impl MaterialRecord
{
    // Returns the record of `material`.
    func from(material: Material)->MaterialRecord
    {
        let rotation = material.anisotropy.rotation
        var result: #returntype
        with material
        {
            result.baseColor  = .baseColor
            result.emissive   = {.emissive.x * .emissiveStrength, .emissive.y * .emissiveStrength, .emissive.z * .emissiveStrength, 0}
            result.surface    = {.metallic, .roughness, .normalScale, .occlusionStrength}
            result.dielectric = {.ior, .specular.factor, .alphaCutoff, .transmission}
            let height   = .texture(.MetallicRoughness)
            let parallax = .alphaMode == .Opaque and
                           .transmission == 0 and
                           height.isPresent() and
                           height.texCoord == 0 and
                           Math.isFinite(.parallaxDepthUv) ? Math.clamp(.parallaxDepthUv, 0, 0.25) : 0
            result.specularColor    = {.specular.color.x, .specular.color.y, .specular.color.z, parallax}
            result.clearcoat        = {.clearcoat.factor, .clearcoat.roughness, .clearcoat.normalScale, Math.saturate(.diffuseTransmission.directionality)}
            result.sheen            = {.sheen.color.x, .sheen.color.y, .sheen.color.z, .sheen.roughness}
            result.attenuationColor = {.volume.attenuationColor.x, .volume.attenuationColor.y, .volume.attenuationColor.z, 0}
            result.iridescence      = {.iridescence.factor, .iridescence.ior, .iridescence.thicknessMinimum, .iridescence.thicknessMaximum}
            let fiber = .fiber.enabled ? 1 + Math.clamp(.fiber.cuticleTilt.radians, 0, Math.ConstF32.Pi / 18) : 0
            result.anisotropy = {.anisotropy.strength, rotation.cos(), rotation.sin(), .fiber.usesReflectance ? -fiber : fiber}
            result.diffuseTransmission = {.diffuseTransmission.color.x, .diffuseTransmission.color.y, .diffuseTransmission.color.z, .diffuseTransmission.factor}

            let radius = .subsurface.radius
            if .subsurface.factor > 0 and (radius.x > 0 or radius.y > 0 or radius.z > 0)
            {
                result.subsurfaceRadius = {Math.max(radius.x, 0), Math.max(radius.y, 0), Math.max(radius.z, 0), Math.saturate(.subsurface.factor)}
            }

            if not .subsurface.useBaseColor
            {
                let color = .subsurface.color
                result.subsurfaceColor = {Math.saturate(color.x), Math.saturate(color.y), Math.saturate(color.z), 1}
            }

            // The shader reads an infinite distance as zero: no attenuation.
            let distance = .volume.attenuationDistance
            result.volume = {.volume.thickness, distance < Swag.F32.Inf ? distance : 0, .dispersion, .volume.refractionPlane ? 1 : 0}

            // The forward specular permutation also hosts the matte receiver behind a cornea.
            // Its other lobes belong to the separate cornea mesh.
            let iris = .iris
            if iris.isPresent() and
               .alphaMode == .Opaque and
               .metallic == 0 and
               .specular.factor == 0 and
               .transmission == 0 and
               .clearcoat.factor == 0 and
               .sheen.color == Vector3.Zero and
               .diffuseTransmission.factor == 0 and
               .subsurface.factor == 0 and
               .iridescence.factor == 0 and
               not .fiber.enabled
            {
                let inverse = 1 / iris.corneaRadius
                result.iris = {inverse, iris.corneaCenterZ * inverse, iris.apertureRadius * inverse, Math.saturate(iris.caustic)}
            }
        }

        for reference, slot in material.textures
        {
            result.textures[slot] = TextureMapping.of(reference)
        }

        return result
    }
}

// The transforms and deformation range of one instance in the forward shader's std430 table.
struct DrawRecord
{
    model:        Matrix4x4
    normalMatrix: [3] Vector4     // Normal columns. Their first two W components hold invertibility and tangent handedness.
    deformation:  [4] u32         // First joint element, joint count, first weight element, weight count.
    wind:         Vector4         // Base Y, inverse height, branch bend, leaf flutter.
}

#assert(#offsetof(DrawRecord.normalMatrix) == 64)
#assert(#offsetof(DrawRecord.deformation) == 112)
#assert(#sizeof(DrawRecord) == 144)

impl DrawRecord
{
    // Updates the record after its transform or deformation range changed.
    mtd refresh(world: *const RenderWorld, slot: u64, uploaded: bool)->bool
    {
        let model = ref world.transforms[slot]
        let range = world.deformationOf(slot)
        let deformation: [4] u32 = [range.joints, world.jointCounts[slot], range.weights, world.weightCounts[slot]]
        let wind  = world.windOf(world.meshes[slot])
        if uploaded and
           Memory.bytesEqual(ref .wind, ref wind) and
           Memory.bytesEqual(ref .model, model) and
           Memory.bytesEqual(ref .deformation, ref deformation)
        {
            return false
        }

        .model       = deref model
        .deformation = deformation
        .wind        = wind
        Memory.copy(ref .normalMatrix, ref world.normalMatrices[slot], 3 * #sizeof(Vector4))
        .normalMatrix[0].w = world.singular[slot] ? 0 : 1
        .normalMatrix[1].w = world.mirrored[slot] ? -1 : 1
        return true
    }
}

// The push constants of a forward draw, as the prelude of the forward shaders declares them.
//
// Everything that changes from draw to draw is an index: the draw records nothing else, so a
// material or instance change costs one push and no descriptor set.
struct ForwardConstants
{
    lightData:      u32     // Buffer table entry of the light data, first as the light functions read it.
    drawTable:      u32     // Buffer table entry of the frame's draw records.
    materialTable:  u32     // Buffer table entry of the material records.
    drawIndex:      u32     // Instance whose record the draw reads; with `drawSlots`, position of the draw's first instance in that table.
    materialIndex:  u32     // Material whose record the draw reads.
    probeVolume:    u32     // Buffer table entry of the constants of the probe volume, zero when shading does not read it.
    probeData:      u32     // Buffer table entry of the data of its probes.
    levelFade:      f32     // Dither threshold: positive keeps lower ranks, negative keeps ranks at or above its magnitude, zero keeps every pixel.
    casterOffset:   f32     // World distance a shadow caster moves away from the light: the error of the level it draws.
    drawSlots:      u32     // Buffer table entry of the instances of an instanced draw ([[DrawSlotTable]]), zero for one instance.
    frameRecord:    u32     // Buffer table entry of the pass's [[FrameRecord]].
    visibilityDraw: u32     // Position of the draw in the frame's opaque draws, which the visibility pass stores; unused elsewhere. The constants of a deformation start on 16 bytes after it, as the shaders place them.
}

#assert(#sizeof(ForwardConstants) % 16 == 0)
#assert(#sizeof(ForwardConstants) == #sizeof(Shading.ForwardPush))
#assert(#sizeof(FrameRecord) == #sizeof(Shading.FrameConstants))

// The push constants of a deformed forward draw: its forward constants, then those of its
// deformation, as `renderer/shaders/deformedvertex.swg` reads them.
struct DeformedConstants
{
    forward: ForwardConstants
    deform:  DeformUniforms
}

#assert(#sizeof(DeformedConstants) <= 128)

// The push constants of a draw of a packed cluster page ([[ClusterPagePool]]): its forward
// constants, then the storage entry of the words of the chunk that holds the page, as the paged
// permutation of `shaders/forward.swg` reads them. The vertex offset of the draw is the corner
// address of the page.
struct PagedConstants
{
    forward: ForwardConstants
    pages:   [4] u32     // Storage entry of the chunk, then three unused words.
}

#assert(#sizeof(PagedConstants) <= 128)

// The first vertex stream: what every primitive has.
struct Vertex
{
    position: Vector3
    normal:   Vector3
    texCoord: Vector2
    tangent:  Vector4     // Zero when the primitive has no texture coordinates.
}

// The draws of the frame whose passes record, as the renderer hands them to its passes once their
// declaration has completed: the renderer's own lists may then take the next frame while the
// passes record from these.
internal struct FrameDraws
{
    items:            [..] const DrawItem      = []
    pipelines:        [..] const DrawPipelines = []     // Pipelines of each of `items`.
    keys:             [..] const u64           = []     // Opaque draws, sorted.
    transparentKeys:  [..] const u64           = []     // Transparent draws, sorted.
    constants:        ForwardConstants                  // The tables the draws read.
    drawSlots:        u32                               // Entry of the frame's draw slot table, or zero.
    deformation:      DeformationFrame                  // The joint matrices and morph weights the deformed draws read.
    culled:           CulledDraws                       // The opaque draws culled on the GPU, drawn after `keys` ([[GpuCulling]]).
    visibilityDraws:  u32                      = 0      // Entry of what the visibility-buffer resolve reads of each draw, zero for none.
    visibilityBlocks: u32                      = 0      // Entry of the bucket of each block of the identifiers past the CPU draws ([[VisibilityPass]]).
    visibilityGroups: [..] const u32           = []     // Pipelines of the resolve permutations of the visibility buffer.
    visibilityChunks: u32                      = 0      // Entry of the draw position of each chunk of a software-rasterized visibility buffer.
    softwareRaster:   bool                              // Whether the visibility buffer rasterizes its small triangles in software ([[VisibilityRaster]]).
    meshClusters:     u32                      = 0      // Entry of the frame's clusters drawn through the mesh stages ([[MeshClusterTable]]), zero for none.
}

// The indirect arguments a pass draws its keys through in place of direct draws, five words a key
// from `offset` bytes into `buffer`, which the GPU writes before the pass runs ([[Renderer.planVirtualSlotDraws]]);
// for the buckets of a view culled on the GPU, five words a bucket, and for the buckets of the
// cut, the count of the draws of each.
struct DrawGate
{
    buffer: BufferHandle
    offset: u64     // Bytes of the arguments of the first key.
    entry:  u32     // Buffer table entry of `buffer`, for the draws whose instances it lists.
}

impl DrawGate
{
    const ArgumentBytes = 20_u64     // Bytes of the indexed arguments of one key.

    mtd const isValid()->bool => .buffer.isValid()
}

// The indices a draw of a primitive draws: those of the level of detail it chose, or those of the
// primitive.
struct DrawRange
{
    indexCount: u32
    firstIndex: u32
    page:       u32     // Base vertex: the corner address of a packed cluster page.
}

impl DrawRange
{
    // Returns the indices a draw of state `state` of primitive `gpu` draws.
    func of(renderer: *const Renderer, gpu: *const GpuPrimitive, state: DrawPipelines)->DrawRange
    {
        if state.level == NoLevel
        {
            return {gpu.indexCount, 0, 0}
        }

        let level = ref renderer.meshLevels[state.level]
        return {level.indexCount, level.firstIndex, level.page}
    }
}

// Records the draws listed in `keys` with the pipeline each draw has for one pass.
//
// The draws arrive sorted so that the pass binds a pipeline and a vertex buffer only when it
// changes. Each draw pushes the indices of its instance and of its material; the shaders read
// their records and maps through the bindless tables.
//
// `slots` is the position of `keys[0]` in the frame's [[DrawSlotTable]], or `DrawSlotTable.None`.
// With a position, consecutive draws that differ only by their instance become one instanced
// draw that reads its instances and deformation ranges from the table; the G-buffer pass reads
// the previous transform of each instance by slot, so its draws merge too. Every draw pushes
// `frameRecord`, the buffer table entry of the pass's [[FrameRecord]]. The keys index the draws
// the renderer handed to the passes that record ([[Renderer.recordedDraws]]). The clusters drawn
// through the mesh stages test their boxes against the depth pyramid `occlusion`, when it is set.
// With `gate`, each draw is one indirect draw of the arguments of its key in `gate`, which the GPU
// may leave with no instance. The arguments name the position of the key in the table as their first
// instance, so consecutive draws that differ only by their instance become one indirect draw of
// several records.
func recordDraws(renderer: *const Renderer, world: *const RenderWorld, keys: [..] const u64, pass: ShadingPass, commands: *CommandList, frameRecord: u32, slots: u32 = DrawSlotTable.None, occlusion: MeshOcclusion = {}, gate: DrawGate = {})
    where ends commands.commands
{
    let draws  = ref renderer.recordedDraws
    let gated  = gate.isValid()
    let merges = slots != DrawSlotTable.None and
                 draws.drawSlots and
                 (not gated or renderer.device.features().indirectCount)
    var skipped    = 0_u64
    let pipelines  = pass == .Shadow and renderer.activeView.isValid() ? ref renderer.viewState.shadowPipelines : ref renderer.pipelines
    var pipeline   = Swag.U32.Max
    var primitive  = Swag.U32.Max
    var indexBound = BufferHandle{}
    var constants  = draws.constants
    constants.frameRecord = frameRecord
    for key, position in keys
    {
        if skipped
        {
            skipped -= 1
            continue
        }

        let index = key & Renderer.DrawIndexMask
        let item  = draws.items[index]
        let gpu   = ref renderer.primitives[item.primitive]
        let state = draws.pipelines[index]

        // A draw the visibility buffer resolves is not shaded again, and one it rasterizes in
        // software is not drawn into it.
        if (pass == .Opaque and state.resolve != PipelineCache.Missing) or
           (pass == .Visibility and state.software and draws.softwareRaster)
        {
            continue
        }

        // A cluster that takes the mesh stages draws with the clusters that follow it.
        let meshed = meshPipelineOf(state, pass)
        if meshed != PipelineCache.Missing and slots != DrawSlotTable.None and not gated
        {
            renderer.meshPipelines.bind(commands, meshed)
            pipeline = Swag.U32.Max
            skipped  = recordMeshClusters(renderer, keys, position, pass, constants, slots + cast(u32, position), commands, occlusion) - 1
            continue
        }

        let depthOnly = pass == .Depth or pass == .Shadow or pass == .ShadowFilter or pass == .TransmissionDepth
        var drawn     = depthOnly ? state.depth : state.shading
        switch pass
        {
        case .GBuffer:    drawn = state.gbuffer
        case .Picking:    drawn = state.picking
        case .Visibility: drawn = state.visibility
        default:          break
        }

        if drawn != pipeline
        {
            pipelines.bind(commands, drawn)
            pipeline = drawn
        }

        // A cooked primitive draws the buffers of the level of detail the draw chose. A packed
        // cluster page binds no vertex buffer: its draw indexes its corners from its corner
        // address, and the vertex stage decodes its vertices ([[ClusterPagePool]]).
        var vertices = gpu.vertices
        var extras   = gpu.extras
        var indices  = gpu.indices
        var storage  = 0_u32
        var packed   = false
        var range    = DrawRange.of(renderer, gpu, state)
        if state.level != NoLevel
        {
            let level = ref renderer.meshLevels[state.level]
            vertices = level.vertices
            extras   = level.extras
            indices  = level.indices
            storage  = level.storage
            packed   = level.packed
        }

        if item.primitive != primitive or indices.id != indexBound.id
        {
            if not packed
            {
                commands.setVertexBuffer(0, vertices, cast(u32, #sizeof(Vertex)))
                if extras.isValid()
                {
                    commands.setVertexBuffer(1, extras, gpu.extraStride)
                }
            }

            commands.setIndexBuffer(indices, packed ? .U16 : .U32)
            primitive  = item.primitive
            indexBound = indices
        }

        let deformed = pipelines.key(drawn).has(ShaderKey.DeformedBit)
        let run      = merges ? sameDraws(draws, keys, position, item.primitive, state) : 1
        constants.drawIndex     = run == 1 ? item.instance : gated ? 0 : slots + cast(u32, position)
        constants.drawSlots     = run > 1 ? draws.drawSlots : 0
        constants.materialIndex = gpu.material
        constants.levelFade     = state.fade
        constants.casterOffset  = state.casterOffset
        if pass == .Visibility or pass == .GBuffer
        {
            constants.visibilityDraw = slots + cast(u32, position)
        }

        if deformed
        {
            let deform = renderer.deformation.bind(commands, world, item.instance, item.primitive, gpu.vertices, run > 1, draws.deformation)
            commands.setPushConstants(DeformedConstants{constants, deform})
        }
        else if packed
        {
            commands.setPushConstants(PagedConstants{constants, [storage, 0, 0, 0]})
        }
        else
        {
            commands.setPushConstants(constants)
        }

        // Clusters of one range of indices drawn one after the other draw as one range; each
        // packed page draws alone, from its own corner address.
        var merged = 1_u32
        if run == 1 and state.level != NoLevel and not packed and not gated
        {
            let adjacent = adjacentClusters(renderer, draws, keys, position, state, indices, range.firstIndex + range.indexCount)
            range.indexCount += adjacent.indexCount
            merged = adjacent.draws
        }

        if gated
        {
            commands.drawIndexedIndirect(gate.buffer, gate.offset + position * DrawGate.ArgumentBytes, run)
        }
        else
        {
            commands.drawIndexed(range.indexCount, range.firstIndex, baseVertex: cast(s32, range.page), instances: run)
        }

        skipped = run - 1 + merged - 1
    }
}

// Returns how many draws from `keys[first]` on draw the clusters of the same instance that follow
// each other in `indices` from index `end` on, with the same state, and their indices past the
// first draw, so that they draw as one range.
func adjacentClusters(renderer: *const Renderer, draws: *const FrameDraws, keys: [..] const u64, first: u64, state: DrawPipelines, indices: BufferHandle, end: u32)->{draws: u32, indexCount: u32}
{
    let item   = draws.items[keys[first] & Renderer.DrawIndexMask]
    var next   = first + 1
    var finish = end
    while next < keys.count
    {
        let index = keys[next] & Renderer.DrawIndexMask
        let other = draws.pipelines[index]
        if other.level == NoLevel or
           draws.items[index].id() != item.id() or
           other.fade != state.fade or
           other.casterOffset != state.casterOffset or
           other.depth != state.depth or
           other.shading != state.shading or
           other.gbuffer != state.gbuffer or
           other.picking != state.picking
        {
            break
        }

        let level = ref renderer.meshLevels[other.level]
        if level.indices.id != indices.id or level.firstIndex != finish
        {
            break
        }

        finish += level.indexCount
        next   += 1
    }

    return {cast(u32, next - first), finish - end}
}

// Returns how many draws from `keys[first]` on draw `primitive` with the same state, so that
// they differ only by their instance. Every pipeline of the state must match: the pass reads one
// of them.
func sameDraws(draws: *const FrameDraws, keys: [..] const u64, first: u64, primitive: u32, state: DrawPipelines)->u32
{
    var next = first + 1
    while next < keys.count
    {
        let index = keys[next] & Renderer.DrawIndexMask
        let other = draws.pipelines[index]
        if draws.items[index].primitive != primitive or
           other.level != state.level or
           other.fade != state.fade or
           other.casterOffset != state.casterOffset or
           other.depth != state.depth or
           other.shading != state.shading or
           other.picking != state.picking or
           other.visibility != state.visibility or
           other.resolve != state.resolve
        {
            break
        }

        next += 1
    }

    return cast(u32, next - first)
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
//
// When the frame culls occluded instances in two phases ([[GpuCulling]]), a `second` pass
// resumes the first after the second phase and draws the second lists of the buckets: the
// instances the first phase left out that the depth pyramid did not hide.
struct DepthPrepass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    frame:    FrameRecord
    color:    GraphResource     // Scene color whose depth it writes.
    second:   bool     // Whether it draws the second lists of the buckets alone.
}

impl DepthPrepass
{
    // Returns the items of the pass: its draws, then the buckets of the instances culled on the
    // GPU; the buckets alone for the `second` pass.
    mtd const itemCount()->u32
    {
        let buckets = cast(u32, .renderer.gpuCulling.buckets.count)
        return .second ? buckets : cast(u32, .renderer.drawKeys.count) + buckets
    }
}

impl IRenderPass for DepthPrepass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        if .second
        {
            commands.resumePass(graph.target(.color))
            let record = graph.writeRecord(commands, .frame)
            recordCulledDraws(.renderer, secondItems(ref .renderer.recordedDraws, items), .Depth, commands, record, second: true)
            commands.endPass()
            return
        }

        commands.beginPass(graph.target(.color), {0, 0, 0, 0})
        let record = graph.writeRecord(commands, .frame)
        let draws  = ref .renderer.recordedDraws
        let keys   = cast(u32, draws.keys.count)
        let first  = Math.min(items.first, keys)
        recordDraws(.renderer, .world, draws.keys[first until Math.min(items.first + items.count, keys)], .Depth, commands, record, first)
        recordCulledDraws(.renderer, culledItems(draws, items), .Depth, commands, record)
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
// coverage. Its items are the draws, then the environment behind them when the settings ask for
// it, so a pass of many draws splits into parts recorded in parallel.
//
// The surface is evaluated by the functions of `renderer/shaders/material.swg`, which take the
// interpolated surface attributes and return radiance and do not depend on the pass: the
// transparent pass calls them too, and a future visibility-buffer resolve will. Lighting is the
// prefiltered environment, which the frame record of the pass names with the light data, the
// headlight of the settings, and the punctual lights of the scene from the clustered light lists
// of [[Prism.LightGrid]], with their shadows (std.prism.022).
struct ForwardPass
{
    renderer:         *const Renderer
    world:            *const RenderWorld
    frame:            FrameRecord
    color:            GraphResource             // Scene color it draws into.
    screenLighting:   ScreenLightingInputs      // What the screen-space passes computed, when the frame has them.
    visibility:       GraphResource             // Visibility buffer whose resolved draws it shades last, when the frame has one.
    materialBuffer:   GraphResource             // G-buffer that captured the same visible surface as its draw ID.
    visibilityRaster: VisibilityRasterFrame     // Its 64-bit buffer, when the frame rasterizes in software.
    visibilityTiles:  VisibilityTileFrame       // Its pixels, decoded and classified by permutation.
    pyramid:          GraphResource             // Depth pyramid the task stage tests the clusters of the CPU cut against, when the frame has one,
    occlusion:        MeshOcclusion             // and how it reads it, but for its texture table entry.
}

impl ForwardPass
{
    // Returns `frame` with what every shading pass reads besides: the environment, and the solar
    // disk of the background.
    func shadingRecord(renderer: *const Renderer, frame: FrameRecord)->FrameRecord
    {
        let environment = unwrap renderer.frameEnvironment
        var result      = frame
        result.environment = renderer.baker.record(environment)
        return result
    }
}

impl ForwardPass
{
    // Returns the items of the pass: its draws, the buckets of the instances culled on the GPU,
    // then the environment when it is drawn, then the resolve of the visibility buffer when the
    // frame has one.
    mtd const itemCount()->u32
    {
        let background = .renderer.settings.background == .Environment ? 1_u32 : 0_u32
        let resolve    = .visibility.isValid() ? 1_u32 : 0_u32
        return cast(u32, .renderer.drawKeys.count + .renderer.gpuCulling.buckets.count) + background + resolve
    }
}

impl IRenderPass for ForwardPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        let renderer = .renderer
        var frame    = ForwardPass.shadingRecord(renderer, .frame)
        frame.screenTextures = .screenLighting.textures(graph)
        frame.contactShadows = .screenLighting.contactTexture(graph)
        commands.resumePass(graph.target(.color))
        let record = graph.writeRecord(commands, frame)

        let keys      = renderer.recordedDraws.keys
        let end       = items.first + items.count
        let draws     = cast(u32, keys.count)
        var occlusion = .occlusion
        if .pyramid.isValid()
        {
            occlusion.texture = graph.textureDescriptor(.pyramid).index
        }

        // The pixels of the visibility buffer that no draw of the pass shades: the last item. No
        // draw shades its pixels, so it records first, before the indirect draws whose count
        // comes from the GPU: after such a draw that drew nothing, an indirect draw without a
        // count drew nothing on lavapipe, which keeps the count buffer of the last draw.
        let drawn      = draws + cast(u32, renderer.recordedDraws.culled.buckets.count)
        let background = renderer.settings.background == .Environment ? 1_u32 : 0_u32
        if .visibility.isValid() and end > drawn + background
        {
            recordVisibilityResolve(renderer, graph, commands, record, .visibilityTiles, .materialBuffer)
        }

        recordDraws(renderer, .world, keys[Math.min(items.first, draws) until Math.min(end, draws)], .Opaque, commands, record, Math.min(items.first, draws), occlusion)
        recordCulledDraws(renderer, culledItems(ref renderer.recordedDraws, items), .Opaque, commands, record)

        // The environment fills the samples no surface covers, at the far plane: the item after
        // the draws and the buckets.
        if background and items.first <= drawn and end > drawn
        {
            var constants = renderer.recordedDraws.constants
            constants.frameRecord = record
            commands.setPipeline(renderer.backgroundPipeline)
            commands.setPushConstants(constants)
            commands.draw(3)
        }

        commands.endPass()
    }
}
