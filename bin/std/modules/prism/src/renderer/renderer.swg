#global public

using Core, Core.Math

// GPU copy of one scene primitive.
private struct GpuPrimitive
{
    vertices:   BufferHandle
    indices:    BufferHandle
    indexCount: u32
    material:   u32               // Index in `Renderer.materials`, never `NoMaterial`.
}

// What the forward pass binds for one material.
private struct GpuMaterial
{
    uniforms:    MaterialUniforms
    textures:    [ForwardPass.MaterialUnitCount] TextureHandle
    doubleSided: bool
}

// Draws a [[Prism.RenderWorld]] through an [[Prism.IDevice]], with physically based shading.
//
// The renderer borrows the device, which must outlive it. [[Prism.Renderer.upload]] copies the
// geometry, images and materials of a scene to the GPU; [[Prism.Renderer.render]] then draws a
// render world extracted from that same scene, from a camera into a target, as many times as
// needed.
//
// A frame culls the instances of the world against the view frustum, sorts the kept draws by
// pipeline and material, then runs two passes: the forward pass draws linear, pre-exposed
// radiance into a multisampled 16-bit float scene color, and the output pass tone maps it with
// [[Prism.RenderSettings.toneMapper]], encodes it as sRGB and composites it over the background
// into the target. Shading follows the glTF metallic-roughness model with a sky and ground ambient
// term. The world's punctual lights are assigned to clusters of the view by a [[Prism.LightGrid]]
// and evaluated by its shader functions; a world without lights gets a directional light that
// follows the camera. Every material texture is applied:
// base color, metallic-roughness, tangent-space normal, ambient occlusion and emissive.
#[Swag.NoCopy]
struct Renderer
{
    public settings: RenderSettings             // Exposure, tone mapping and anti-aliasing of following frames.

    device:           IDevice
    forwardPipelines: [4] PipelineHandle         // Indexed by variant: one for double-sided, two for mirrored.
    toneMapPipeline:  PipelineHandle
    whiteTexture:     TextureHandle              // Stands for a missing color, metallic-roughness or occlusion texture.
    flatTexture:      TextureHandle              // Stands for a missing normal texture.
    primitives:       Array!{GpuPrimitive}       // Every primitive, mesh by mesh.
    meshFirst:        Array!{u32}                // First primitive of each mesh in `primitives`, then their count.
    materials:        Array!{GpuMaterial}        // Each scene material, then the default material.
    colorTextures:    Array!{TextureHandle}      // sRGB copy of each scene image a material reads as a color.
    dataTextures:     Array!{TextureHandle}      // Linear copy of each scene image a material reads as data.
    graph:            RenderGraph
    lightGrid:        LightGrid                  // Lights of the current frame, by cluster.
    shadows:          ShadowMaps                 // Shadow views of the current frame and their atlas.
    shadowPipeline:   PipelineHandle             // Draws shadow casters, depth only.
    shadowBias:       Math.Vector2               // Constant and slope bias `shadowPipeline` was built with.

    // Draw list of the current frame, kept between frames to allocate nothing in a steady state.
    drawItems:        Array!{DrawItem}
    drawKeys:         Array!{u64}                // Sort key of each draw, its index in `drawItems` in the low bits.
    cullBatches:      Array!{Array!{DrawItem}}   // Draws kept by each culling job.
}

impl Renderer
{
    private const VertexShader     = #include("shaders/forward.vert")
    private const FragmentShader   = #include("shaders/forward.frag")
    private const FullScreenShader = #include("shaders/fullscreen.vert")
    private const ToneMapShader    = #include("shaders/tonemap.frag")
    private const ShadowVertex     = #include("shaders/shadow.vert")
    private const ShadowFragment   = #include("shaders/shadow.frag")

    // Layout of a draw sort key, from the most significant bit: the pipeline variant, the
    // material, then the index of the draw, which keeps the cull order within a material.
    internal const VariantShift   = 62_u64
    internal const MaterialShift  = 40_u64
    internal const MaterialMask   = (1_u64 << 22) - 1
    internal const DrawIndexMask  = (1_u64 << 40) - 1
    private const DoubleSidedBit  = 1_u64
    private const MirroredBit     = 2_u64

    // Instance slots one culling job tests. A world of fewer slots than two jobs is culled on the
    // calling thread, where distributing would cost more than it saves.
    internal const CullBatch = 16384_u64

    // Creates a renderer and compiles its pipelines on `device`.
    func create(device: IDevice)->Renderer fail
    {
        var result = Renderer{device: device}

        let attributes: [4] VertexAttribute = [
            {location: 0, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.position))},
            {location: 1, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.normal))},
            {location: 2, format: .Float2, slot: 0, offset: cast(u32, #offsetof(Vertex.texCoord))},
            {location: 3, format: .Float4, slot: 0, offset: cast(u32, #offsetof(Vertex.tangent))}]
        let fragment = withChunk(cast(string, FragmentShader), LightGrid.glslSource())
        var desc = PipelineDesc{shaders: {cast(string, VertexShader), fragment},
                                attributes: attributes,
                                uniformBlocks: ForwardPass.UniformBlocks,
                                samplers: ForwardPass.Samplers}
        for variant in 4
        {
            desc.cullMode  = variant & DoubleSidedBit ? .None : .Back
            desc.frontFace = variant & MirroredBit ? .Clockwise : .CounterClockwise
            result.forwardPipelines[variant] = try device.createPipeline(desc)
        }

        let output = PipelineDesc{shaders: {cast(string, FullScreenShader), cast(string, ToneMapShader)},
                                  uniformBlocks: ToneMapPass.UniformBlocks,
                                  samplers: ToneMapPass.Samplers,
                                  cullMode: .None,
                                  depthTest: false}
        result.toneMapPipeline = try device.createPipeline(output)
        try result.createShadowPipeline(ShadowSettings{})

        // White leaves every factor as is, and the flat normal leaves the surface normal unchanged.
        let white: [4] u8 = [255, 255, 255, 255]
        let flat:  [4] u8 = [128, 128, 255, 255]
        result.whiteTexture = try device.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, white)
        result.flatTexture  = try device.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, flat)
        result.release()
        return result
    }

    mtd opDrop()
    {
        .release()
        .graph.release(.device)
        .lightGrid.release(.device)
        for pipeline in .forwardPipelines
        {
            .device.destroyPipeline(pipeline)
        }

        .device.destroyPipeline(.toneMapPipeline)
        .device.destroyPipeline(.shadowPipeline)
        .shadows.release(.device)
        .device.destroyTexture(.whiteTexture)
        .device.destroyTexture(.flatTexture)
    }

    // Releases the GPU copy of the uploaded scene.
    mtd release()
    {
        for primitive in .primitives
        {
            .device.destroyBuffer(primitive.vertices)
            .device.destroyBuffer(primitive.indices)
        }

        for texture in .colorTextures
        {
            .device.destroyTexture(texture)
        }

        for texture in .dataTextures
        {
            .device.destroyTexture(texture)
        }

        .primitives.clear()
        .meshFirst.clear()
        .colorTextures.clear()
        .dataTextures.clear()

        // Only the default material remains: a world draws nothing it does not know.
        .materials.clear()
        .materials.add(.gpuMaterial(null, {}))
    }

    // Copies the geometry, images and materials of `scene` to the GPU, replacing the previous
    // scene.
    //
    // Missing normals are computed from the faces, and missing tangents from the faces and texture
    // coordinates. Only the images that materials use are copied. The scene is not retained: draw
    // it with a [[Prism.RenderWorld]] extracted from the same scene.
    mtd upload(scene: *const Scene) fail
    {
        .release()
        defer #fail .release()

        // An image holds sRGB values where a material reads it as a color, linear data elsewhere.
        // One read both ways gets two textures.
        func mark(uses: *Array!{bool}, image: u32)
        {
            if image < uses.count
            {
                uses[image] = true
            }
        }

        var colorUse: Array!{bool}
        var dataUse:  Array!{bool}
        colorUse.resize(scene.images.count)
        dataUse.resize(scene.images.count)
        for material in scene.materials
        {
            mark(ref colorUse, scene.imageOf(material.texture(.BaseColor)))
            mark(ref colorUse, scene.imageOf(material.texture(.Emissive)))
            mark(ref dataUse, scene.imageOf(material.texture(.MetallicRoughness)))
            mark(ref dataUse, scene.imageOf(material.texture(.Normal)))
            mark(ref dataUse, scene.imageOf(material.texture(.Occlusion)))
        }

        .colorTextures.resize(scene.images.count)
        .dataTextures.resize(scene.images.count)
        for image, index in scene.images where colorUse[index] or dataUse[index]
        {
            var pixels = image.convertedTo(.RGBA8)
            pixels.flip()
            var desc = TextureDesc{width: cast(u32, pixels.width), height: cast(u32, pixels.height)}
            if colorUse[index]
            {
                .colorTextures[index] = try .device.createTexture(desc, pixels.pixels.toSlice())
            }

            if dataUse[index]
            {
                desc.format          = .Rgba8
                .dataTextures[index] = try .device.createTexture(desc, pixels.pixels.toSlice())
            }
        }

        // Scene materials keep their index; the default material moves after them.
        .materials.clear()
        for material in scene.materials
        {
            .materials.add(.gpuMaterial(scene, material))
        }

        .materials.add(.gpuMaterial(scene, {}))
        let defaultMaterial = cast(u32, scene.materials.count)

        for mesh in scene.meshes
        {
            .meshFirst.add(cast(u32, .primitives.count))
            for primitive in mesh.primitives
            {
                // Listed before its buffers exist, so that a failure releases the ones created.
                let material = primitive.material < defaultMaterial ? primitive.material : defaultMaterial
                .primitives.add(GpuPrimitive{material: material, indexCount: cast(u32, primitive.indices.count)})
                let gpu      = .primitives.backPtr()
                let vertices = buildVertices(primitive)
                gpu.vertices = try .device.createBuffer(.Vertex, Swag.makeSlice(cast([*] const u8, vertices.buffer), vertices.count * #sizeof(Vertex)))
                gpu.indices  = try .device.createBuffer(.Index, Swag.makeSlice(cast([*] const u8, primitive.indices.buffer), primitive.indices.count * #sizeof(u32)))
            }
        }

        .meshFirst.add(cast(u32, .primitives.count))
    }

    // Draws `world` seen from `camera` into `target`, over `background`, then `overlays`.
    //
    // `world` must come from the scene last uploaded; instances placing a mesh the renderer does
    // not hold are skipped. `background` is a display color, shown as is where nothing is drawn.
    // The image fills the whole target, whose aspect ratio the projection follows. Each overlay is
    // prepared, then recorded after the scene, in order; see [[Prism.IRenderOverlay]].
    mtd render(world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, background: Vector4, overlays: [..] const IRenderOverlay = []) fail
    {
        let targetDesc = try .device.targetDesc(target)
        let aspect     = cast(f32, targetDesc.width) / targetDesc.height
        let eye        = camera.position()

        // The key light comes from above and to the left of the viewer, wherever it stands.
        let forward = (camera.target - eye).normalized()
        let right   = forward.cross({0, 1, 0}).normalized()
        let up      = right.cross(forward)
        let toLight = (up * 0.7 - right * 0.4 - forward * 0.6).normalized()

        var frame: FrameUniforms
        frame.viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(aspect))
        frame.cameraPosition = {eye.x, eye.y, eye.z, 1}
        frame.lightDirection = {toLight.x, toLight.y, toLight.z, 0}
        frame.lightColor     = {2.6, 2.5, 2.4, 1}
        frame.skyColor       = {0.42, 0.45, 0.5, 1}
        frame.groundColor    = {0.18, 0.17, 0.16, 1}
        frame.exposure       = {.settings.exposure.scale, 0, 0, 0}

        // Keep what the camera may see, then group the draws by the state they bind.
        .cull(world, CullPlanes.from(frame.viewProjection))
        .sortDraws(world)

        // Assign the scene's lights to clusters. A scene with lights is lit by them alone; the
        // key light stands in for them in a scene without any.
        let range = camera.depthRange()
        var lightView: LightView
        lightView.view       = camera.viewMatrix()
        lightView.projection = camera.projectionMatrix(aspect)
        lightView.nearPlane  = range.nearPlane
        lightView.farPlane   = range.farPlane
        lightView.width      = targetDesc.width
        lightView.height     = targetDesc.height
        lightView.exposure   = .settings.exposure.scale
        .lightGrid.build(world, lightView)

        // Shadow views by importance within the budget, each culled against the world.
        let shadowing = .settings.shadows.enabled and world.lightCount() != 0
        if shadowing
        {
            try .shadows.prepare(.device, .settings.shadows)
            try .createShadowPipeline(.settings.shadows)
            .shadows.plan(ref .lightGrid, .settings.shadows, world.bounds())
            .shadows.cull(world)
        }

        try .lightGrid.upload(.device)
        if world.lightCount()
        {
            frame.lightColor = {}
        }

        // Overlays are prepared before anything of the frame is recorded.
        for overlay in overlays
        {
            try overlay.prepare(.device)
        }

        // The frame: the forward pass fills the HDR scene color, overlays draw over it when there
        // are some, and the output pass maps it into the target.
        var forwardPass = ForwardPass{renderer: me, world: world, frame: frame}
        var overlayPass = OverlayPass{overlays: overlays}
        var outputPass  = ToneMapPass{pipeline: .toneMapPipeline}
        outputPass.uniforms.background = background
        outputPass.uniforms.toneMapper = cast(s32, .settings.toneMapper)
        if overlays.count
        {
            with ref overlayPass.context
            {
                .viewProjection        = frame.viewProjection
                .inverseViewProjection = frame.viewProjection.inverted()
                .eye                   = eye
                .nearPlane             = range.nearPlane
                .farPlane              = range.farPlane
                .exposure              = me.settings.exposure.scale
                .width                 = targetDesc.width
                .height                = targetDesc.height
            }
        }

        let sceneColorDesc = TargetDesc{width: targetDesc.width,
                                        height: targetDesc.height,
                                        samples: Math.max(.settings.samples, 1),
                                        format: .Rgba16Float,
                                        sampled: true}
        // One recorder per declared pass, in order: the shadow views first, as the forward pass
        // reads the atlas they draw.
        // The passes borrow this frame's locals, so their lists live in the frame.
        var shadowPasses: Array!{ShadowPass}
        var recorders:    Array!{IRenderPass}
        if shadowing
        {
            for index in .shadows.viewCount
            {
                shadowPasses.add(ShadowPass{renderer: me, world: world, view: ref .shadows.views[index]})
            }
        }

        with let graph = ref .graph
        {
            .begin()
            let sceneColor = .createTarget("scene color", sceneColorDesc)
            let display    = .importTarget("display", target)

            var atlas: GraphResource
            if not shadowPasses.isEmpty()
            {
                atlas = .importTexture("shadow atlas", me.shadows.atlas)
                for ref pass in shadowPasses
                {
                    pass.atlas = atlas
                    .write(.addPass("shadow"), atlas)
                    recorders.add(pass)
                }
            }

            forwardPass.color = sceneColor
            let forward = .addPass("forward")
            .write(forward, sceneColor)
            if atlas.isValid()
            {
                .read(forward, atlas)
            }

            recorders.add(ref forwardPass)

            if overlays.count
            {
                overlayPass.color = sceneColor
                let drawn = .addPass("overlays")
                .read(drawn, sceneColor)
                .write(drawn, sceneColor)
                recorders.add(ref overlayPass)
            }

            outputPass.sceneColor = sceneColor
            outputPass.display    = display
            let output = .addPass("output")
            .read(output, sceneColor)
            .write(output, display)
            recorders.add(ref outputPass)
        }

        try .graph.execute(.device, recorders.toSlice())
    }
}

private impl Renderer
{
    // Compiles the shadow caster pipeline with the depth bias of `settings`, unless the current
    // one already has it.
    mtd createShadowPipeline(settings: ShadowSettings) fail
    {
        let bias = Math.Vector2{settings.depthBias, settings.slopeBias}
        if .shadowPipeline.isValid() and bias.x == .shadowBias.x and bias.y == .shadowBias.y
        {
            return
        }

        let attributes: [1] VertexAttribute = [{location: 0, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.position))}]
        let desc = PipelineDesc{shaders: {cast(string, ShadowVertex), cast(string, ShadowFragment)},
                                attributes: attributes,
                                uniformBlocks: ShadowPass.UniformBlocks,
                                cullMode: .None,
                                depthBias: bias.x,
                                slopeBias: bias.y}
        let pipeline = try .device.createPipeline(desc)
        .device.destroyPipeline(.shadowPipeline)
        .shadowPipeline = pipeline
        .shadowBias     = bias
    }

    // Returns what the forward pass binds for `material`.
    mtd const gpuMaterial(scene: maybe *const Scene, material: Material)->GpuMaterial
    {
        // The image a slot of the material reads; none without a scene.
        func imageOf(scene: maybe *const Scene, material: Material, slot: TextureSlot)->u32 => scene ? scene.imageOf(material.texture(slot)) : Swag.U32.Max

        // Without a normal texture the scale is zero, so the flat normal is exact.
        let normalTexture = .texture(.dataTextures, imageOf(scene, material, .Normal), .flatTexture)
        let normalScale   = normalTexture.id != .flatTexture.id ? material.normalScale : 0

        var result: #returntype
        result.uniforms.baseColor = material.baseColor
        result.uniforms.emissive  = {material.emissive.x, material.emissive.y, material.emissive.z, 0}
        result.uniforms.surface   = {material.metallic, material.roughness, normalScale, material.occlusionStrength}
        result.doubleSided        = material.doubleSided

        result.textures[ForwardPass.BaseColorUnit]         = .texture(.colorTextures, imageOf(scene, material, .BaseColor), .whiteTexture)
        result.textures[ForwardPass.MetallicRoughnessUnit] = .texture(.dataTextures, imageOf(scene, material, .MetallicRoughness), .whiteTexture)
        result.textures[ForwardPass.NormalUnit]            = normalTexture
        result.textures[ForwardPass.OcclusionUnit]         = .texture(.dataTextures, imageOf(scene, material, .Occlusion), .whiteTexture)
        result.textures[ForwardPass.EmissiveUnit]          = .texture(.colorTextures, imageOf(scene, material, .Emissive), .whiteTexture)
        return result
    }

    // Returns the uploaded copy in `textures` of `image`, or `fallback` when there is none.
    mtd const texture(textures: Array!{TextureHandle}, image: u32, fallback: TextureHandle)->TextureHandle
    {
        if image < textures.count and textures[image].isValid()
        {
            return textures[image]
        }

        return fallback
    }

    // Fills `drawItems` with the draws of `world` that `planes` may see, in slot order.
    //
    // Slots are culled in batches by parallel jobs, each into its own list kept between frames;
    // the lists are then joined in order, so the result does not depend on the scheduling.
    internal mtd cull(world: *const RenderWorld, planes: CullPlanes)
    {
        .drawItems.clear()
        let slots = world.slotCount()
        if slots < CullBatch * 2
        {
            world.cull(planes, 0, slots, ref .drawItems)
            return
        }

        let jobs = (slots + CullBatch - 1) / CullBatch
        if .cullBatches.count < jobs
        {
            .cullBatches.resize(jobs)
        }

        let batches = ref .cullBatches
        let frustum = ref planes
        parallel for |world, frustum, batches, slots| job in jobs
        {
            let batch = ref batches[job]
            batch.clear()
            world.cull(deref frustum, job * CullBatch, Math.min(slots, (job + 1) * CullBatch), batch)
        }

        for job in jobs
        {
            .drawItems.add(.cullBatches[job].toSlice())
        }
    }

    // Drops the draws of primitives the renderer does not hold, then sorts the others by
    // pipeline variant and material.
    mtd sortDraws(world: *const RenderWorld)
    {
        .drawKeys.clear()
        var kept = 0_u64
        for item in .drawItems where item.primitive < .primitives.count
        {
            let material = .primitives[item.primitive].material
            var variant  = .materials[material].doubleSided ? DoubleSidedBit : 0
            if world.mirrored[item.instance]
            {
                // A mirroring transform turns the outside of its triangles toward the inside.
                variant |= MirroredBit
            }

            .drawItems[kept] = deref item
            .drawKeys.add((variant << VariantShift) | ((material & MaterialMask) << MaterialShift) | kept)
            kept += 1
        }

        .drawItems.resize(kept)
        Slice.sort(.drawKeys.toSlice())
    }
}

// Returns `source` with `chunk` inserted after its first line, the `#version` line of a GLSL stage.
private func withChunk(source: string, chunk: string)->String
{
    let lineEnd = Utf8.indexOf(source, "\n")
    var result  = String.from(source)
    result.insert(lineEnd == Swag.U64.Max ? source.count : lineEnd + 1, chunk)
    return result
}

// Interleaves the attributes of `primitive`, computing the normals and tangents it lacks.
private func buildVertices(primitive: *const Primitive)->Array!{Vertex}
{
    let count     = primitive.positions.count
    let texCoords = primitive.texCoords()
    var result: #returntype
    result.resize(count)
    for ref vertex, index in result
    {
        vertex.position = primitive.positions[index]
        if index < primitive.normals.count
        {
            vertex.normal = primitive.normals[index]
        }

        if index < texCoords.count
        {
            vertex.texCoord = texCoords[index]
        }

        if index < primitive.tangents.count
        {
            vertex.tangent = primitive.tangents[index]
        }
    }

    if primitive.normals.count != count
    {
        computeNormals(ref result, primitive.indices)
    }

    if primitive.tangents.count != count and primitive.texCoords().count == count
    {
        computeTangents(ref result, primitive.indices)
    }

    return result
}

// Gives each vertex the area-weighted sum of the face normals around it.
private func computeNormals(vertices: *Array!{Vertex}, indices: Array!{u32})
{
    for triangle in indices.count / 3
    {
        let a      = indices[triangle * 3]
        let b      = indices[triangle * 3 + 1]
        let c      = indices[triangle * 3 + 2]
        let normal = (vertices[b].position - vertices[a].position).cross(vertices[c].position - vertices[a].position)
        vertices[a].normal += normal
        vertices[b].normal += normal
        vertices[c].normal += normal
    }

    for ref vertex in deref vertices
    {
        let length = vertex.normal.length()
        vertex.normal = length > 0 ? vertex.normal * (1 / length) : Vector3{0, 1, 0}
    }
}

// Gives each vertex a tangent along increasing U, from the faces around it.
//
// glTF image rows run downward, so the bitangent follows decreasing V, as MikkTSpace gives for a
// glTF export. A vertex whose faces have no usable texture mapping keeps a zero tangent, which
// the shaders read as no tangent frame.
private func computeTangents(vertices: *Array!{Vertex}, indices: Array!{u32})
{
    var tangents:   Array!{Vector3}
    var bitangents: Array!{Vector3}
    tangents.resize(vertices.count)
    bitangents.resize(vertices.count)

    for triangle in indices.count / 3
    {
        let a     = indices[triangle * 3]
        let b     = indices[triangle * 3 + 1]
        let c     = indices[triangle * 3 + 2]
        let edge1 = vertices[b].position - vertices[a].position
        let edge2 = vertices[c].position - vertices[a].position
        let du1   = vertices[b].texCoord.x - vertices[a].texCoord.x
        let du2   = vertices[c].texCoord.x - vertices[a].texCoord.x
        let dv1   = vertices[a].texCoord.y - vertices[b].texCoord.y
        let dv2   = vertices[a].texCoord.y - vertices[c].texCoord.y
        let area  = du1 * dv2 - du2 * dv1     // Twice the signed area of the face in texture space.
        if area == 0
        {
            continue
        }

        // Solve the edges for the position derivatives along U and V.
        let inverse   = 1 / area
        let tangent   = (edge1 * dv2 - edge2 * dv1) * inverse
        let bitangent = (edge2 * du1 - edge1 * du2) * inverse
        tangents[a]   += tangent
        tangents[b]   += tangent
        tangents[c]   += tangent
        bitangents[a] += bitangent
        bitangents[b] += bitangent
        bitangents[c] += bitangent
    }

    for ref vertex, index in deref vertices
    {
        // Keep the part of the tangent across the normal, then orient the bitangent.
        let normal  = vertex.normal
        let tangent = tangents[index] - normal * normal.dot(tangents[index])
        let length  = tangent.length()
        if length <= 1e-12
        {
            continue
        }

        let unit = tangent * (1 / length)
        let sign: f32 = normal.cross(unit).dot(bitangents[index]) < 0 ? -1 : 1
        vertex.tangent = {unit.x, unit.y, unit.z, sign}
    }
}
