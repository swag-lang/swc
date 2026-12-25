#global internal

using Core, Core.Math, Swag

// Where the marks of a mesh lie in [[SceneMarks.sets]].
struct MarkRange
{
    first: u32
    count: u32
}

// A run of the points or segments of a [[Prism.MarkSet]] on the GPU.
struct GpuMarks
{
    buffer:   BufferHandle
    vertices: Descriptor     // Buffer table entry of `buffer`.
    count:    u32            // Points or segments.
    kind:     MarkKind
    unit:     MarkUnit
    size:     f32
    box:      WorldBox     // Box of the run in local space.
    material: u32          // Entry of the renderer's materials drawn now.
    authored: u32          // Material without a variant, an index in the scene.
    variants: Array!{VariantMaterial}     // Materials of the variants, as indices in the scene.
}

// One run of marks placed by one instance.
struct MarkDraw
{
    set:      u32
    instance: u32     // Slot of the instance.
}

// A vertex of a run, as the shader pulls it.
struct MarkVertex
{
    position: Vector3
    color:    u32     // Square roots of the linear channels, then the opacity.
}

#assert(#sizeof(MarkVertex) == 16)

// The push constants of the mark shaders.
struct MarkConstants
{
    toClip:    Matrix4x4
    baseColor: Vector4
    emission:  Vector4     // In W, the alpha below which a masked mark is cut.
    view:      Vector4     // Width and height in pixels, view depth where segments are clipped, depth added toward the camera.
    size:      f32
    vertices:  u32
    flags:     u32
    instance:  u32
}

#assert(#sizeof(MarkConstants) == 128)

// How a view turns marks into pixels.
struct MarkView
{
    viewProjection: Matrix4x4
    width, height:  f32
    pixelScale:     f32 = 1     // Pixels of the pass per pixel of the display.
    clipDepth:      f32         // View depth where segments are clipped.
    pull:           f32         // Clip depth added to bring marks toward the camera.
    scenePixels:    f32         // Pixels a world unit takes at a view depth of one, or at any depth without perspective.
    exposure:       f32 = 1
}

impl MarkView
{
    // Pixels a mark moves toward the camera, on a surface that slopes as much as it is wide.
    const PullPixels: f32 = 2

    // Returns the view seen through `viewProjection`, for row vectors, `width` by `height` pixels.
    // A crop or a jitter of the projection changes nothing to the sizes.
    func from(viewProjection: Matrix4x4, eye: Vector3, width, height: u32)->MarkView
    {
        with var result: #returntype
        {
            .viewProjection = viewProjection
            .width          = cast(f32, width)
            .height         = cast(f32, height)
        }

        let m           = viewProjection.m
        let vertical    = Vector3{m[0, 1], m[1, 1], m[2, 1]}
        let forward     = Vector3{m[0, 3], m[1, 3], m[2, 3]}
        let perspective = forward.length()
        if perspective > 0
        {
            // A crop adds a share of the view direction to the vertical axis.
            let axis = forward / perspective
            result.scenePixels = (vertical - axis * vertical.dot(axis)).length() / perspective * result.height * 0.5

            // Moving a point toward the eye by the share `step` of its distance, then dividing its clip
            // position by `1 - step`, adds a multiple of the clip position of the eye, which only has a depth.
            let step = Math.min(PullPixels / result.scenePixels, 0.5)
            let eyeZ = eye.x * m[0, 2] + eye.y * m[1, 2] + eye.z * m[2, 2] + m[3, 2]
            result.pull      = eyeZ * step / (1 - step)
            result.clipDepth = -eyeZ * 0.25
        }
        else
        {
            let depth = Vector3{m[0, 2], m[1, 2], m[2, 2]}
            result.scenePixels = vertical.length() * result.height * 0.5
            result.pull        = -depth.length() * PullPixels / result.scenePixels
            result.clipDepth   = -Swag.F32.Max
        }

        return result
    }
}

// How a pass draws marks.
enum MarkPass
{
    Opaque      // Into the scene color, storing the depth.
    Blended     // Into the scene color, over what it holds: blended marks and the edges of the lines.
    Picking     // Into the picking target.
}

// The points and lines of the uploaded scene, and the instances of the drawn world that place some.
//
// They stay out of the draws of the triangles: a scene without marks only pays one test per frame.
struct SceneMarks
{
    sets:      Array!{GpuMarks}
    ranges:    Array!{MarkRange}     // By mesh, up to the last one with marks.
    instances: Array!{u32}           // Slots of the instances whose mesh has marks.
    origin:    u64                   // Change log and instance revision `instances` was read from.
    revision:  u64
    bytes:     u64     // Memory of the buffers.

    // By number of samples, then the picking pass.
    opaque:  [SampleKinds] PipelineHandle
    blended: [SampleKinds] PipelineHandle
    picking: PipelineHandle
}

impl SceneMarks
{
    // Sample counts from one to eight.
    const SampleKinds = 4_u32

    // Vertices of a run: large clouds are culled run by run, and no buffer gets too large to bind.
    const RunVertices = 1_u64 << 20

    const LinesFlag   = 1_u32
    const SceneFlag   = 2_u32
    const OpaqueFlag  = 4_u32
    const EdgeFlag    = 8_u32
    const PickingFlag = 16_u32

    const VertexShader   = #run shaderText(#include("shaders/marks.vert"))
    const FragmentShader = #run shaderText(#include("shaders/marks.frag"))

    mtd const isEmpty()->bool => .sets.isEmpty()

    // Copies the marks of `scene` to the GPU, whose meshes start at `firstMesh` in the renderer.
    // A mark without a material draws with entry `defaultMaterial`, and entry `firstMaterial` is
    // the first material of the scene.
    mtd append(device: IDevice, scene: *const Scene, firstMesh, firstMaterial, defaultMaterial: u32) fail
    {
        let firstSet = .sets.count
        let kept     = .ranges.count
        defer #fail .truncate(device, firstSet, kept)

        for mesh, index in scene.meshes where not mesh.marks.isEmpty()
        {
            let first = cast(u32, .sets.count)
            for ref marks in mesh.marks
            {
                try .addSet(device, marks, marks.material < scene.materials.count ? firstMaterial + marks.material : defaultMaterial)
            }

            .ranges.resize(firstMesh + index + 1)
            deref .ranges.backPtr() = {first, cast(u32, .sets.count) - first}
        }

        .origin = 0
    }

    // Releases the marks added after the first `sets` and `ranges`.
    mtd truncate(device: IDevice, sets, ranges: u64)
    {
        for index in sets until .sets.count
        {
            .releaseSet(device, ref .sets[index])
        }

        .sets.resize(sets)
        .ranges.resize(ranges)
    }

    private mtd addSet(device: IDevice, marks: *const MarkSet, material: u32) fail
    {
        let perMark = marks.kind == .Lines ? 2_u64 : 1_u64
        let total   = marks.count() * perMark
        var records: Array!{MarkVertex}
        records.reserve(Math.min(total, RunVertices))
        var first = 0_u64
        while first < total
        {
            var box: Bounds
            records.clear()
            for vertex in first until Math.min(first + RunVertices, total)
            {
                let index    = marks.indices.isEmpty() ? vertex : cast(u64, marks.indices[vertex])
                let position = marks.positions[index]
                box.add(position)
                records.add({position, marks.colors.isEmpty() ? Swag.U32.Max : packColor(marks.colors[index])})
            }

            let bytes  = records.count * #sizeof(MarkVertex)
            let buffer = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage}, Swag.makeSlice(cast([*] const u8, records.storage()), bytes))
            defer #fail device.destroyBuffer(buffer)
            let entry = try device.createBufferDescriptor(buffer, 0, bytes)
            .sets.add(GpuMarks{buffer: buffer, vertices: entry, count: cast(u32, records.count / perMark), kind: marks.kind, unit: marks.size > 0 ? marks.unit : .Pixels,
                               size: marks.size > 0 ? marks.size : (marks.kind == .Lines ? MarkSet.LineWidth : MarkSet.PointSize), box: WorldBox.from(box),
                               material: material, authored: marks.material, variants: marks.variants})
            .bytes += bytes
            first  += records.count
        }
    }

    // Packs a linear color as the square root of its channels, which keeps the dark ones apart.
    private func packColor(color: Vector4)->u32
    {
        func channel(value: f32)->u32 => cast(u32, Math.clamp(value, 0, 1) * 255 + 0.5)

        return channel(Math.sqrt(Math.max(color.x, 0))) |
               (channel(Math.sqrt(Math.max(color.y, 0))) << 8) |
               (channel(Math.sqrt(Math.max(color.z, 0))) << 16) |
               (channel(color.w) << 24)
    }

    private mtd releaseSet(device: IDevice, set: *GpuMarks)
    {
        device.destroyDescriptor(set.vertices)
        device.destroyBuffer(set.buffer)
    }

    // Releases the marks of the scene, which no frame in flight may read.
    mtd clear(device: IDevice)
        where ends .sets
    {
        for ref set in .sets
        {
            .releaseSet(device, set)
        }

        .sets.clear()
        .ranges.clear()
        .instances.clear()
        .origin = 0
        .bytes  = 0
    }

    mtd release(device: IDevice)
        where ends .sets
    {
        .clear(device)
        for index in SampleKinds
        {
            device.destroyPipeline(.opaque[index])
            device.destroyPipeline(.blended[index])
            .opaque[index]  = {}
            .blended[index] = {}
        }

        device.destroyPipeline(.picking)
        .picking = {}
    }

    // Draws the marks with the materials of `variant` of `scene`.
    mtd applyVariant(scene: *const Scene, variant, defaultMaterial: u32)
    {
        for ref set in .sets where not set.variants.isEmpty()
        {
            let material = variantMaterial(set.variants.toSlice(), variant, set.authored)
            set.material = material < scene.materials.count ? material : defaultMaterial
        }
    }

    // Lists in `draws` the marks that `world` shows inside `planes`.
    mtd cull(world: *const RenderWorld, planes: CullPlanes, draws: *Array!{MarkDraw})
        where ends .instances
        where ends draws
    {
        draws.clear()
        if .isEmpty()
        {
            return
        }

        .followWorld(world)
        for slot in .instances
        {
            let inside = planes.classify(world.boxes[slot])
            if inside == .Outside
            {
                continue
            }

            let range = .ranges[world.meshes[slot]]
            for set in range.first until range.first + range.count
            {
                if inside == .Inside or
                   range.count == 1 or
                   planes.classify(.sets[set].box.transformed(world.transforms[slot])) != .Outside
                {
                    draws.add({set, slot})
                }
            }
        }
    }

    // Lists the instances with marks again when one came or went in `world`.
    private mtd followWorld(world: *const RenderWorld)
    {
        if .origin and .origin == world.changeOrigin and .revision == world.instancesRevision
        {
            return
        }

        .origin   = world.changeOrigin
        .revision = world.instancesRevision
        .instances.clear()
        for mesh, slot in world.meshes where mesh < .ranges.count and .ranges[mesh].count
        {
            .instances.add(cast(u32, slot))
        }
    }

    // Creates the pipelines that draw into `attachments`, once for each number of samples.
    mtd prepareScenePipelines(device: IDevice, attachments: AttachmentLayout) fail
    {
        let index = sampleKind(attachments.samples)
        if .blended[index].isValid()
        {
            return
        }

        if not .opaque[index].isValid()
        {
            .opaque[index] = try device.createPipeline(pipelineDesc(attachments, .Alpha, depthWrite: true))
        }

        .blended[index] = try device.createPipeline(pipelineDesc(attachments, .Alpha, depthWrite: false))
    }

    mtd preparePickingPipeline(device: IDevice) fail
    {
        if not .picking.isValid()
        {
            .picking = try device.createPipeline(pipelineDesc({color: .Rgba32Float, samples: 1}, .Opaque, depthWrite: true))
        }
    }

    private func pipelineDesc(attachments: AttachmentLayout, blend: BlendMode, depthWrite: bool)->PipelineDesc
    {
        return {shaders: {VertexShader, FragmentShader, name: "marks.frag"},
                cullMode: .None,
                depthWrite: depthWrite,
                depthCompare: .LessEqual,
                blend: blend,
                attachments: attachments,
                pushConstantBytes: cast(u32, #sizeof(MarkConstants))}
    }

    private func sampleKind(samples: u32)->u32 => samples >= 8 ? 3 : samples >= 4 ? 2 : samples >= 2 ? 1 : 0

    // Records `draws` of `world` seen through `view`, with the values `renderer` gives to their
    // materials.
    mtd const record(renderer: *const Renderer, world: *const RenderWorld, draws: [..] const MarkDraw, view: MarkView, pass: MarkPass, samples: u32, commands: *CommandList)
        where ends commands.commands
    {
        var isBound = false
        for draw in draws
        {
            let set      = ref .sets[draw.set]
            let material = ref renderer.materialTable[set.material]
            let key      = ShaderKey{renderer.materials[set.material].key}
            let mode     = key.alphaMode()
            let opaque   = mode != .Blend

            // An opaque line comes back in the blended pass for its edge.
            if (pass == .Opaque and not opaque) or (pass == .Blended and opaque and set.kind != .Lines)
            {
                continue
            }

            if not isBound
            {
                switch pass
                {
                case .Opaque:  commands.setPipeline(.opaque[sampleKind(samples)])
                case .Blended: commands.setPipeline(.blended[sampleKind(samples)])
                case .Picking: commands.setPipeline(.picking)
                }

                isBound = true
            }

            var size  = set.size * view.pixelScale
            var flags = set.kind == .Lines ? LinesFlag : 0_u32
            if set.unit == .Scene
            {
                flags |= SceneFlag
                size  = set.size * view.scenePixels
            }

            if opaque
            {
                flags |= pass == .Blended ? OpaqueFlag | EdgeFlag : OpaqueFlag
            }

            let color    = material.baseColor
            let emission = material.emissive
            let scale    = view.exposure
            var push     = MarkConstants{toClip: world.transforms[draw.instance].multiplied(view.viewProjection),
                                         baseColor: {color.x * scale, color.y * scale, color.z * scale, color.w},
                                         view: {view.width, view.height, view.clipDepth, view.pull},
                                         size: size, vertices: set.vertices.index, flags: flags, instance: draw.instance}
            if not (key.features() & .Unlit)
            {
                push.emission = {emission.x * scale, emission.y * scale, emission.z * scale, 0}
            }

            push.emission.w = mode == .Mask ? material.dielectric.z : 0
            if pass == .Picking
            {
                push.flags |= PickingFlag
            }

            commands.setPushConstants(push)
            commands.draw(set.count * 6)
        }
    }
}

// Draws the marks a view shows into the scene color, over the opaque surfaces.
struct MarksPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    draws:    [..] const MarkDraw = []     // Marks of the view, borrowed until the pass is recorded.
    view:     MarkView
    samples:  u32
    color:    GraphResource
}

impl IRenderPass for MarksPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let marks = ref .renderer.marks
        commands.resumePass(graph.target(.color))
        marks.record(.renderer, .world, .draws, .view, .Opaque, .samples, commands)
        marks.record(.renderer, .world, .draws, .view, .Blended, .samples, commands)
        commands.endPass()
    }
}
