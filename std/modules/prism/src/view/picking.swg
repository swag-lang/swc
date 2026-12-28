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
        inBounds:      bool           // Whether the pixel is inside that snapshot.
        hit:           bool           // Whether the pixel contains a surface.
        surface:       PickingHit     // Valid when `hit` is true.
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

internal func decodePickingHit(pixel: [*] const f32, x, y, width, height: u32, generations: [..] const u32, lifetime: u64, inverseViewProjection: Matrix4x4)->PickingHit
{
    if pixel[3] == 0
    {
        return {}
    }

    let slot  = cast(u32, pixel[1]) | (cast(u32, pixel[2]) << 16)
    let depth = pixel[0]
    let clip  = Vector3{(cast(f32, x) + 0.5) * 2 / width - 1,
                        1 - (cast(f32, y) + 0.5) * 2 / height,
                        depth * 2 - 1}
    let instance = InstanceHandle{slot, generations[slot]}
    return PickingHit{instance: instance, position: inverseViewProjection.transformPoint(clip), depth: depth,
                      reference: {lifetime, instance}}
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
