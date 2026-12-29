#global public

using Core, Core.Math

// A rendered surface selected at one pixel of a [[Prism.PickingBuffer]].
struct PickingHit
{
    public
    {
        instance: InstanceHandle     // Instance in the render world of the captured frame.
        position: Vector3            // World-space position at the center of the pixel.
        depth:    f32                // Device depth from zero at the near plane to one at the far plane.
        reference: InstanceReference // World-scoped reference to resolve before applying the selection.
    }
}

impl PickingHit
{
    // Reports whether this sample contains a surface.
    mtd const isValid()->bool => .instance.isValid()
}

// Reports a pixel sample from a specific completed or presented frame.
struct ViewPick
{
    public
    {
        frameRequest:  u64            // Serial of the snapshot offered by the target.
        width, height: u32            // Size of the snapshot in output pixels.
        available:     bool           // Whether the requested snapshot is available.
        inBounds:      bool           // Whether the pixel is inside the snapshot's pickable region.
        hit:           bool           // Whether the pixel contains a surface.
        surface:       PickingHit     // Valid when `hit` is true.
        originRevision: u64           // Coordinate-origin revision of the snapshot, or zero when unspecified or unavailable.
    }
}

// Owns the depth and instance readback of an editor frame at its output resolution.
//
// The snapshot stays usable after the next render. Resolve the hit's reference in the world
// that produced the frame. Pixel coordinates start at the top left of the output. See
// [[Prism.Renderer.renderPicking]] and [[Prism.View.takePickingFrame]].
#[Swag.Opaque]
struct PickingBuffer
{
    width, height:         u32
    texels:                Array!{u8}
    generations:           Array!{u32}
    lifetime:              u64
    originRevision:        u64
    inverseViewProjection: Matrix4x4
}

impl PickingBuffer
{
    // Returns the output dimensions in pixels, or zeroes for an empty buffer.
    mtd const size()->struct {width: u32, height: u32} => {.width, .height}

    // Samples output pixel `(x, y)` without consuming the snapshot.
    //
    // `frameRequest` identifies this buffer's frame. Pass zero for `expectedFrame`
    // to use this buffer, or pass its expected request serial to detect a stale frame.
    mtd const sample(x, y: u32, frameRequest, expectedFrame: u64)->ViewPick
    {
        var result = ViewPick{frameRequest: frameRequest, width: .width, height: .height,
                              available: frameRequest != 0 and
                                         .width != 0 and
                                         .height != 0 and
                                         (expectedFrame == 0 or frameRequest == expectedFrame)}
        result.originRevision = result.available ? .originRevision : 0
        result.inBounds = result.available and x < .width and y < .height
        if result.inBounds
        {
            result.surface = .hit(x, y)
            result.hit     = result.surface.isValid()
        }

        return result
    }

    // Finds the frontmost rendered surface at `(x, y)`, or an empty hit for the background or outside the view.
    mtd const hit(x, y: u32)->PickingHit
    {
        if x >= .width or y >= .height
        {
            return {}
        }

        let index  = (cast(u64, .height - y - 1) * .width + x) * 4
        let pixels = cast([*] const f32, .texels.storage())
        return decodePickingHit(pixels + index, x, y, .width, .height, .generations.toSlice(), .lifetime, .inverseViewProjection)
    }
}

internal const PickTileSize = 8_u32

internal struct PickTile
{
    projection: Matrix4x4
    inverse:    Matrix4x4
    byteOffset: u64
}

// Keeps the readback and the identities of the instances the tile can name while the GPU runs.
internal struct PickReadback
{
    buffer:      BufferHandle
    ticket:      SubmitTicket
    inverse:     Matrix4x4
    byteOffset:  u64
    lifetime:    u64
    x, y:        u32
    width, height: u32
    generations: HashTable!{u32, u32}
}

internal impl PickReadback
{
    const Bytes = cast(u64, PickTileSize) * PickTileSize * 4 * #sizeof(f32)

    mtd read(device: IDevice)->PickingHit fail
    {
        let offset = .byteOffset
        try device.invalidateBuffer(.buffer, offset, 4 * #sizeof(f32))
        let mapped = try device.mapBuffer(.buffer)
        let pixel  = cast([*] const f32, mapped.buffer + offset)
        if pixel[3] == 0
        {
            return {}
        }

        let slot = pickingSlot(pixel)
        if let generation = .generations.tryFind(slot)
        {
            return pickingSurface(pixel[0], .x, .y, .width, .height, {slot, generation.value}, .lifetime, .inverse)
        }

        return {}
    }
}

private func pickingSlot(pixel: [*] const f32)->u32
    => cast(u32, pixel[1]) | (cast(u32, pixel[2]) << 16)

private func pickingSurface(depth: f32, x, y, width, height: u32, instance: InstanceHandle, lifetime: u64, inverseViewProjection: Matrix4x4)->PickingHit
{
    let clip = Vector3{(cast(f32, x) + 0.5) * 2 / width - 1,
                       1 - (cast(f32, y) + 0.5) * 2 / height,
                       depth * 2 - 1}
    return PickingHit{instance: instance, position: inverseViewProjection.transformPoint(clip), depth: depth,
                      reference: {lifetime, instance}}
}

internal func decodePickingHit(pixel: [*] const f32, x, y, width, height: u32, generations: [..] const u32, lifetime: u64, inverseViewProjection: Matrix4x4)->PickingHit
{
    if pixel[3] == 0
    {
        return {}
    }

    let slot = pickingSlot(pixel)
    return pickingSurface(pixel[0], x, y, width, height, {slot, generations[slot]}, lifetime, inverseViewProjection)
}

internal struct PickingPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    frame:    Shading.FrameConstants
    target:   GraphResource
    marks:    [..] const MarkDraw = []     // Marks of the view, borrowed until the pass is recorded.
    markView: MarkView
}

internal impl IRenderPass for PickingPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        .recordTarget(graph.target(.target), commands, graph.writeRecord(commands, .frame))
    }
}

internal impl PickingPass
{
    // Records the draws into `target`, reading the pass's frame record at buffer table entry
    // `frameRecord`.
    mtd const recordTarget(target: TargetHandle, commands: *CommandList, frameRecord: u32)
        where ends commands.commands
    {
        commands.beginPass(target, {})
        recordDraws(.renderer, .world, .renderer.recordedDraws.keys, .Picking, commands, frameRecord)
        recordDraws(.renderer, .world, .renderer.recordedDraws.transparentKeys, .Picking, commands, frameRecord)
        .renderer.marks.record(.renderer, .world, .marks, .markView, .Picking, 1, commands)
        commands.endPass()
    }
}
