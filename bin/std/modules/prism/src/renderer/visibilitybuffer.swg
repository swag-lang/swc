#global internal

using Core, Core.Math

// What the resolve of the visibility buffer reads of one draw of the visibility pass, by its
// position in the frame's opaque draws, as `shaders/visibility.glsl` declares it.
struct VisibilityDraw
{
    instance:    u32     // Draw record of its instance.
    material:    u32     // Material record.
    vertices:    u32     // Buffer table entry of the first vertex stream.
    indices:     u32     // Buffer table entry of the indices.
    extras:      u32     // Buffer table entry of the second vertex stream, zero for none.
    extraStride: u32     // Floats per vertex of the second stream.
    group:       u32     // Resolve permutation that shades it, from one; zero when the forward pass does.
    unused:      u32
}

#assert(#sizeof(VisibilityDraw) == 2 * #sizeof(Vector4))

// The push constants of one resolve of the visibility buffer: the forward constants, then where
// the visibility buffer and its draws are, and the permutation the resolve shades.
struct VisibilityResolveConstants
{
    forward:    ForwardConstants
    visibility: [4] u32     // Texture of the visibility buffer, buffer table entry of its draws, permutation, unused.
}

#assert(#sizeof(VisibilityResolveConstants) <= 128)

// The storage entries of the vertex streams and indices of one primitive, through which a
// resolve fetches the triangles it shades. They are made on first use and follow the buffers
// they were made for.
struct VisibilityStorage
{
    buffers:  BufferHandle     // The first vertex stream they were made for.
    vertices: Descriptor
    indices:  Descriptor
    extras:   Descriptor
}

impl VisibilityStorage
{
    // Releases the entries.
    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.vertices)
        device.destroyDescriptor(.indices)
        device.destroyDescriptor(.extras)
        deref me = {}
    }
}

// Draws the depth, the draw and the triangle of each opaque and masked draw into the visibility
// buffer (std.prism.028), in place of the depth prepass.
//
// Every opaque draw of the frame enters it, the deformed ones and the levels of detail included,
// so that its depth is the depth of the opaque scene. A pixel stores the position of its draw in
// the frame's opaque draws plus one, shifted over the bit of the face seen, then the triangle of
// the draw (`gl_PrimitiveID`); zero marks a pixel no draw covers. Masked draws test their alpha
// as in the prepass. The draws the resolve cannot shade keep their forward shading, which tests
// this depth for equality as it would the prepass's.
struct VisibilityPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    frame:    FrameRecord
    target:   GraphResource     // The visibility buffer and its depth.
}

impl VisibilityPass
{
    // Format of the visibility buffer.
    const Format = TextureFormat.Rg32Uint

    // Returns the description of the visibility buffer of a view of `width` by `height` pixels.
    func targetDesc(width, height: u32)->TargetDesc => {width: width, height: height, format: Format, sampled: true, sampledDepth: true}

    // Returns the items of the pass: its draws.
    mtd const itemCount()->u32 => cast(u32, .renderer.drawKeys.count)
}

impl IRenderPass for VisibilityPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        commands.beginPass(graph.target(.target), {0, 0, 0, 0})
        let record = graph.writeRecord(commands, .frame)
        recordDraws(.renderer, .world, .renderer.recordedDraws.keys[items.first until items.first + items.count], .Visibility, commands, record, items.first)
        commands.endPass()
    }
}

// Shades the pixels of the visibility buffer whose draws a resolve shades, inside the forward
// pass, over the same scene color.
//
// This prototype draws one full-screen triangle per resolve permutation of the frame. Each
// keeps the pixels of its permutation's draws and rejects the others in its fragment stage, so
// a frame of many permutations reads the whole buffer once per permutation. Binning the pixels
// by permutation first, as Nanite classifies tiles by material, would read each pixel once.
func recordVisibilityResolve(renderer: *const Renderer, commands: *CommandList, frameRecord: u32, visibility: u32)
{
    var constants = VisibilityResolveConstants{forward: renderer.recordedDraws.constants}
    constants.forward.frameRecord = frameRecord
    constants.visibility[0]       = visibility
    constants.visibility[1]       = renderer.recordedDraws.visibilityDraws
    for pipeline, group in renderer.recordedDraws.visibilityGroups
    {
        constants.visibility[2] = cast(u32, group + 1)
        commands.setPipeline(renderer.pipelines.handle(pipeline))
        commands.setPushConstants(constants)
        commands.draw(3)
    }
}

impl Renderer
{
    // Reports whether the frames of the current settings may draw their opaque surfaces through
    // the visibility buffer.
    mtd const supportsVisibilityBuffer()->bool => .visibilityBufferFor(ref .settings)

    // Reports whether frames of `settings` draw their opaque surfaces through the visibility
    // buffer: a single-sampled scene color, on a device whose fragment stages read the triangle
    // they cover and whose shaders read buffers. Such a frame draws every opaque surface from
    // the CPU draw list, whose positions name the draws of the buffer, so it does not cull on
    // the GPU ([[Renderer.cullFilter]]).
    mtd const visibilityBufferFor(settings: *const RenderSettings)->bool
    {
        let features = .device.features()
        return settings.visibilityBuffer and
               settings.samples <= 1 and
               features.primitiveIds and
               features.storageBuffers
    }

    // Returns the storage entries of the buffers of `gpu`, making them when the buffers changed,
    // or null when the device cannot make them.
    mtd visibilityStorage(gpu: *GpuPrimitive)->maybe *const VisibilityStorage
    {
        let storage = ref gpu.visibility
        if storage.buffers.isValid() and storage.buffers.id == gpu.vertices.id
        {
            return storage
        }

        storage.release(.device)
        storage.vertices = catch .device.createBufferDescriptor(gpu.vertices, 0, 0) orelse Descriptor{}
        storage.indices  = catch .device.createBufferDescriptor(gpu.indices, 0, 0) orelse Descriptor{}
        if gpu.extras.isValid()
        {
            storage.extras = catch .device.createBufferDescriptor(gpu.extras, 0, 0) orelse Descriptor{}
        }

        if not storage.vertices.isValid() or
           not storage.indices.isValid() or
           (gpu.extras.isValid() and not storage.extras.isValid())
        {
            storage.release(.device)
            return null
        }

        storage.buffers = gpu.vertices
        return storage
    }

    // Writes what the resolve reads of each opaque draw of the frame, by position in `drawKeys`,
    // and lists the resolve permutations the frame draws.
    mtd writeVisibilityDraws() fail
    {
        .visibilityRecords.clear()
        .visibilityGroups.clear()
        for key in .drawKeys
        {
            let index = key & DrawIndexMask
            let item  = .drawItems[index]
            let state = .drawPipelines[index]
            var draw: VisibilityDraw
            if state.resolve != PipelineCache.Missing
            {
                let gpu     = ref .primitives[item.primitive]
                let storage = gpu.visibility
                var group   = Slice.findLinear(.visibilityGroups.toSlice(), state.resolve)
                if group == Swag.U64.Max
                {
                    group = .visibilityGroups.count
                    .visibilityGroups.add(state.resolve)
                }

                draw = {instance: item.instance,
                        material: gpu.material,
                        vertices: storage.vertices.index,
                        indices: storage.indices.index,
                        extras: storage.extras.index,
                        extraStride: gpu.extraStride / cast(u32, #sizeof(f32)),
                        group: cast(u32, group + 1)}
            }

            .visibilityRecords.add(draw)
        }

        let elements = Swag.makeSlice(cast([*] const Vector4, cast(*void, .visibilityRecords.toSlice().buffer)), .visibilityRecords.count * 2)
        try .visibilityDraws.write(.device, elements)
    }
}
