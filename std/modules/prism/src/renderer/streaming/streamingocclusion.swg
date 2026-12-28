#global internal

using Core, Core.Math

struct StreamingDepthLayout
{
    width, height: u32
    tile: u32
    columns, rows: u32
}

impl StreamingDepthLayout
{
    func of(width, height: u32)->StreamingDepthLayout
    {
        let tile = Math.max(8_u32, (Math.max(width, height) + 63) / 64)
        return {width, height, tile, (width + tile - 1) / tile, (height + tile - 1) / tile}
    }

    mtd const bytes()->u64 => cast(u64, .columns) * .rows * #sizeof(StreamingDepthRange)
}

// The extrema of a tile's opaque depth, in device depth coordinates.
struct StreamingDepthRange
{
    nearest, farthest: f32
}

// The reduced depths and the exact camera that produced them, including its raster jitter.
struct StreamingDepthSnapshot
{
    layout:        StreamingDepthLayout
    camera:        OrbitCamera
    view:          Matrix4x4
    projection:    Matrix4x4
    focal:         Vector2
    worldLog:      u64     // Change log of the world drawn, which the mirrors of one source share.
    worldRevision: u64
    epoch:         u64
    serial:        u64
    explicitCamera: bool
    outputProjection: Matrix4x4
}

// Pose and extent of the logical view that produced a demand sample. The generation
// also separates views that return to the same pose after a discontinuity.
struct StreamingDemandView
{
    camera:           OrbitCamera
    outputProjection: Matrix4x4
    width, height:    u32
    explicitCamera:   bool
    generation:       u64
}

impl StreamingDemandView
{
    mtd const matches(previous: *const StreamingDemandView)->bool
    {
        if not .width or .width != previous.width or .height != previous.height or
           .generation != previous.generation or .explicitCamera != previous.explicitCamera
        {
            return false
        }

        return .explicitCamera ? StreamingOcclusion.sameProjection(previous.outputProjection, .outputProjection) :
                                 not StreamingOcclusion.isCut(previous.camera, .camera)
    }
}

struct StreamingDepthSlot
{
    output, readback: BufferHandle
    entry:            Descriptor
    ticket:           SubmitTicket
    snapshot:         StreamingDepthSnapshot
    published:        bool
    capacity:         u64
}

impl StreamingDepthSlot
{
    mtd prepare(device: IDevice, bytes: u64) fail
    {
        if bytes <= .capacity
        {
            return
        }

        let output = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage | .CopySource}, [])
        defer #fail device.destroyBuffer(output)
        let readback = try device.createBuffer(BufferDesc{size: bytes, usage: .CopyDest, memory: .Readback}, [])
        defer #fail device.destroyBuffer(readback)
        let entry = try device.createBufferDescriptor(output, 0, bytes)
        .release(device)
        .output   = output
        .readback = readback
        .entry    = entry
        .capacity = bytes
    }

    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.entry)
        device.destroyBuffer(.output)
        device.destroyBuffer(.readback)
        deref me = {}
    }
}

// Feedback owned by one logical view. A slot in flight is never mapped or reused.
struct StreamingOcclusion
{
    slots:      [3] StreamingDepthSlot
    depths:     Array!{StreamingDepthRange}
    snapshot:   StreamingDepthSnapshot
    camera:     OrbitCamera
    explicitCamera: bool
    outputProjection: Matrix4x4
    viewport:   struct {width, height: u32}     // Zero width until the first poll after a reset.
    serial:     u64
    epoch:      u64
    usable:     bool
    hidden:     u64     // Draws this view removed from its streaming demand in the current frame.
    candidates: HashSet!{u64}     // Historically hidden draws to verify against current geometry.
    padding:    u32     // Tiles added around the historical box to tolerate eye movement.
    minDepth:   f32     // A closer surface can shift by more than that padding.
}

impl StreamingOcclusion
{
    const DepthShaders = ShaderSources{
        compute: #run swagShader("reduceStreamingDepth", "streamingdepth.swg", #include("shaders/streamingdepth.swg")),
        name: "streamingdepth.comp"}

    mtd reset()
    {
        .epoch    += 1
        .viewport = {0, 0}
        .depths.clear()
        .candidates.clear()
        .usable = false
        .hidden = 0
    }

    mtd release(device: IDevice)
    {
        .reset()
        for ref slot in .slots
        {
            slot.release(device)
        }
    }

    mtd capture(device: IDevice, world: *const RenderWorld, frame: *const CameraFrame, camera: OrbitCamera)->maybe *StreamingDepthSlot fail
    {
        for ref slot in .slots where not slot.ticket.isValid()
        {
            let layout = StreamingDepthLayout.of(frame.width, frame.height)
            try slot.prepare(device, layout.bytes())
            let focal = Vector2{frame.projection.m[0, 0], frame.projection.m[1, 1]}
            slot.snapshot = {layout, camera, frame.view, frame.viewProjection, focal, world.changeOrigin, world.depthRevision,
                             .epoch, .serial, frame.explicitCamera, frame.outputProjection}
            return slot
        }

        return null
    }

    // Polls the GPU timeline. A camera cut, resize, or change of world discards the old hint.
    mtd poll(device: IDevice, world: *const RenderWorld, frame: *const CameraFrame, camera: OrbitCamera)
        where ends .depths
    {
        .serial += 1
        .candidates.clear()
        let cut = .explicitCamera != frame.explicitCamera or
                  (frame.explicitCamera ? not sameProjection(.outputProjection, frame.outputProjection) : isCut(.camera, camera))
        if .viewport.width and (.viewport.width != frame.width or .viewport.height != frame.height or cut)
        {
            .reset()
        }

        .camera           = camera
        .explicitCamera   = frame.explicitCamera
        .outputProjection = frame.outputProjection
        .viewport         = {frame.width, frame.height}
        .hidden           = 0
        for ref slot in .slots where slot.ticket.isValid() and device.isComplete(slot.ticket)
        {
            slot.ticket = {}
            let snapshot = ref slot.snapshot
            if not slot.published or snapshot.epoch != .epoch or snapshot.serial <= .snapshot.serial
            {
                continue
            }

            let bytes = snapshot.layout.bytes()
            catch device.invalidateBuffer(slot.readback, 0, bytes)
            {
                continue
            }

            let mapped = catch device.mapBuffer(slot.readback)
            {
                continue
            }

            if mapped.count >= bytes
            {
                .depths.resize(bytes / #sizeof(StreamingDepthRange))
                Memory.copy(.depths.storage(), mapped.buffer, bytes)
                .snapshot = deref snapshot
            }
        }

        let sameCamera = .snapshot.explicitCamera == frame.explicitCamera and
                         (frame.explicitCamera ? sameProjection(.snapshot.outputProjection, frame.outputProjection) : not isCut(.snapshot.camera, camera))
        .usable = .depths.count != 0 and
                  .snapshot.worldLog == world.changeOrigin and
                  .snapshot.worldRevision == world.depthRevision and
                  .snapshot.layout.width == frame.width and
                  .snapshot.layout.height == frame.height and
                  sameCamera and
                  .serial - .snapshot.serial <= .slots.count
        if not .usable
        {
            return
        }

        if frame.explicitCamera
        {
            .padding  = 0
            .minDepth = 0
        }
        else
        {
            .accountForParallax(camera)
        }
    }

    // A changed host projection or pose needs fresh depth feedback. Jitter is excluded.
    func sameProjection(a, b: Matrix4x4)->bool
    {
        for row in 4
        {
            for column in 4 where a.m[row, column] != b.m[row, column]
            {
                return false
            }
        }

        return true
    }

    // Compare both successive poses and the pose that produced the feedback. A series of
    // individually small steps can still make an older capture unsuitable.
    func isCut(previous, current: OrbitCamera)->bool
    {
        const CutAlignment = 0.9659258_f32     // Cosine of a 15 degree turn.
        let step  = Math.min(previous.distance, current.distance) * 0.25
        let moved = current.position() - previous.position()
        return previous.verticalFov.radians != current.verticalFov.radians or
               previous.halfHeight != current.halfHeight or
               moved.lengthSquared() > step * step or
               previous.axes().back.dot(current.axes().back) < CutAlignment
    }

    // Pad the footprint for eye translation and trust it only where even the nearest
    // depth can shift by at most that margin. Rotation uses the historical projection.
    private mtd accountForParallax(camera: OrbitCamera)
    {
        let previous = .snapshot.camera
        let delta    = .snapshot.view.transformDirection(camera.position() - previous.position())
        .padding  = 0
        .minDepth = 0
        if delta.lengthSquared() <= 1e-10
        {
            return
        }

        let layout = .snapshot.layout
        .padding = Math.min(layout.columns, layout.rows) >= 24 ? 2 : 1
        let focal  = .snapshot.focal
        let axial  = Math.abs(delta.z)
        let shiftX = (focal.x * Math.abs(delta.x) + axial) * layout.width
        let shiftY = (focal.y * Math.abs(delta.y) + axial) * layout.height
        if previous.isOrthographic()
        {
            // The whole image moves as much, whatever the depth.
            let shift = Math.max(focal.x * Math.abs(delta.x) * layout.width, focal.y * Math.abs(delta.y) * layout.height)
            .minDepth = shift <= 2 * layout.tile * .padding ? 0 : 1
            return
        }

        let distance = axial + Math.max(shiftX, shiftY) / (2 * layout.tile * .padding)
        let range    = previous.depthRange()
        .minDepth = Math.clamp((1 - range.nearPlane / Math.max(distance, range.nearPlane)) *
                               range.farPlane / (range.farPlane - range.nearPlane),
                               0,
                               1)
    }

    // A tile reports its farthest depth, including clear pixels. Reject only if every
    // tile touched by the projected box lies in front of the nearest box corner.
    mtd const occludes(box: WorldBox)->bool
    {
        if box.isEmpty()
        {
            return false
        }

        var low  = Vector2{1, 1}
        var high = Vector2{-1, -1}
        var near = 1_f32
        for corner in 8
        {
            let x     = corner & 1 ? box.extent.x : -box.extent.x
            let y     = corner & 2 ? box.extent.y : -box.extent.y
            let z     = corner & 4 ? box.extent.z : -box.extent.z
            let point = box.center + Vector3{x, y, z}
            let clip  = .snapshot.projection.transformVector({point.x, point.y, point.z, 1})
            if clip.w <= 0 or clip.z <= -clip.w
            {
                return false
            }

            let px = clip.x / clip.w
            let py = clip.y / clip.w
            low  = {Math.min(low.x, px), Math.min(low.y, py)}
            high = {Math.max(high.x, px), Math.max(high.y, py)}
            near = Math.min(near, clip.z / clip.w * 0.5 + 0.5)
        }

        if low.x < -1 or low.y < -1 or high.x > 1 or high.y > 1
        {
            return false
        }

        let layout = .snapshot.layout
        let x0     = tileOf(low.x, layout.width, layout.tile)
        let x1     = tileOf(high.x, layout.width, layout.tile)
        let y0     = tileOf(low.y, layout.height, layout.tile)
        let y1     = tileOf(high.y, layout.height, layout.tile)
        let pad    = .padding
        if x0 < pad or
           y0 < pad or
           x1 + pad >= layout.columns or
           y1 + pad >= layout.rows or
           (x1 - x0 + 1 + 2 * pad) * (y1 - y0 + 1 + 2 * pad) > 64
        {
            return false
        }

        for y in y0 - pad to y1 + pad
        {
            for x in x0 - pad to x1 + pad
            {
                let depth = .depths[y * layout.columns + x]
                if depth.nearest < .minDepth or depth.farthest + 0.0001 >= near
                {
                    return false
                }
            }
        }

        return true
    }

    private func tileOf(ndc: f32, size, tile: u32)->u32
    {
        let pixel = cast(u32, Math.clamp(ndc * 0.5 + 0.5, 0, 1) * size)
        return Math.min(pixel, size - 1) / tile
    }
}

struct StreamingDepthPass
{
    pipeline: PipelineHandle
    depth:    GraphResource
    output:   GraphResource
    target:   GraphResource
    slot:     *const StreamingDepthSlot
    shift:    u32     // Zero for raw depth, otherwise log2 of the reduction block.
    pyramidWidth, pyramidHeight: u32
    copy:     bool
}

impl IRenderPass for StreamingDepthPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let layout = .slot.snapshot.layout
        if .copy
        {
            commands.copyBuffer(graph.buffer(.output), 0, graph.buffer(.target), 0, layout.bytes())
            return
        }

        let depth = .shift ? graph.textureDescriptor(.depth) : graph.depthDescriptor(.depth)
        Swag.assert(depth.isValid(), "streaming feedback needs a sampled depth descriptor")
        let extent = .pyramidWidth | (.pyramidHeight << 16)
        let tables: Shading.U32x4 = [depth.index, extent, .slot.entry.index, .shift]
        let block = 1_u32 << .shift
        let size:   Shading.U32x4 = [(layout.width + block - 1) / block, (layout.height + block - 1) / block, layout.tile / block, layout.columns]
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.StreamingDepthPush{tables, size})
        if layout.tile == block
        {
            commands.dispatch((layout.columns + 7) / 8, (layout.rows + 7) / 8)
        }
        else
        {
            commands.dispatch(layout.columns, layout.rows)
        }
    }
}
