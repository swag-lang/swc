#global public
#global namespace DebugDraw

using Core, Core.Math

// Pipelines of one kind of record, by how they test depth.
#[Swag.NoDoc]
enum DepthPipeline: u8
{
    Test       // Kept where nearer than the scene.
    Front      // Kept everywhere.
    Hidden     // Kept where the scene is nearer, dimmed.
}

// The push constants of the debug draw shaders.
#[Swag.NoDoc]
struct DrawPush
{
    viewProjection: Matrix4x4
    eye:            Vector4     // Camera position, view depth where segments are clipped.
    viewport:       Vector4     // Width, height, alpha scale, color scale for the target.
    records:        u32         // Buffer descriptor of the records.
    styles:         u32         // Buffer descriptor of the block styles.
    edges:          u32         // Buffer descriptor of the edges of the shapes.
    vertices:       u32         // Buffer descriptor of the faces of the shapes.
    glyphs:         u32         // Buffer descriptor of the glyph table.
    atlas:          u32         // Texture descriptor of the font atlas.
    sampler:        u32         // Sampler descriptor of the font atlas.
    placement:      u32         // Block style entry where the rows of a batch's transform start, zero for none.
}

#assert(#sizeof(DrawPush) == 128)

// A run of blocks of one kind and depth mode, drawn by one indirect draw.
#[Swag.NoDoc]
struct DrawGroup
{
    start: u32     // First block, in upload order.
    count: u32     // Blocks.
}

// Depth modes and depth pipelines, in the order of their values.
#[Swag.NoDoc]
const DepthModes: [3] DepthMode = [.Test, .Front, .Xray]
#[Swag.NoDoc]
const DepthPipelines: [3] DepthPipeline = [.Test, .Front, .Hidden]

// Kinds of record, and groups of the blocks: by kind, then by depth mode.
#[Swag.NoDoc]
const KindCount = 6_u32
#[Swag.NoDoc]
const SceneGroupCount = KindCount * 3
#[Swag.NoDoc]
const GroupCount = SceneGroupCount + KindCount

// Kinds in the order they draw: faces first, under the lines and points, then rectangles, and
// glyphs last, over the backgrounds of text.
#[Swag.NoDoc]
const DrawOrder: [KindCount] RecordKind = [.Solid, .Line, .Wire, .Point, .Rect, .Glyph]

// Alpha of what the scene hides, drawn in the x-ray depth mode.
#[Swag.NoDoc]
const HiddenAlpha: f32 = 0.3

// The push constants of the culling shader.
#[Swag.NoDoc]
struct CullPush
{
    viewProjection: Matrix4x4
    viewport:       Vector4     // Width, height, view depth where segments are clipped, unused.
    bounds:         u32         // Buffer descriptor of the block bounds.
    ranges:         u32         // Buffer descriptor of the shape ranges.
    args:           u32         // Buffer descriptor of the arguments written.
    count:          u32         // Blocks.
    first:          u32         // First argument written.
    shapes:         u32         // Shape ranges.
    styles:         u32         // Buffer descriptor of the block styles.
    placement:      u32         // Block style entry where the rows of a batch's transform start, zero for none.
}

#assert(#sizeof(CullPush) == 112)

// The blocks of a frame or a batch the culling pass writes the arguments of.
#[Swag.NoDoc]
struct CullDispatch
{
    bounds:    u32     // Buffer descriptor of their bounds.
    count:     u32
    first:     u32     // First argument.
    styles:    u32     // Buffer descriptor of their block styles.
    placement: u32     // Block style entry of the transform that places them, zero for none.
}

// Invocations of the culling shader in a group.
#[Swag.NoDoc]
const CullGroupSize = 64_u32

// Records the culling pass: a dispatch a frame or a batch, an invocation a block.
#[Swag.NoDoc]
struct CullRecorder
{
    pipeline:   PipelineHandle
    dispatches: Array!{CullDispatch}
    push:       CullPush
}

impl IOverlayRecorder for CullRecorder
{
    mtd impl record(commands: *CommandList)
    {
        commands.setPipeline(.pipeline)
        for dispatch in .dispatches where dispatch.count
        {
            var push = .push
            push.bounds    = dispatch.bounds
            push.count     = dispatch.count
            push.first     = dispatch.first
            push.styles    = dispatch.styles
            push.placement = dispatch.placement
            commands.setPushConstants(push)
            commands.dispatch((dispatch.count + CullGroupSize - 1) / CullGroupSize)
        }
    }
}

// Records and block styles drawn from, as storage descriptors, with their groups of blocks,
// where their indirect arguments start in the upload buffer, in entries, and where the transform
// of a batch lies among its styles.
#[Swag.NoDoc]
struct DrawSource
{
    records:   u32
    styles:    u32
    groups:    [GroupCount] DrawGroup
    argsBase:  u32
    placement: u32     // Block style entry of the transform that places them, zero for none.
}

// Records the draws of a frame of debug geometry: what it reads was written by `declare`.
#[Swag.NoDoc]
struct DrawRecorder
{
    pipelines:  [SceneGroupCount] PipelineHandle     // By kind, then by depth pipeline.
    sources:    Array!{DrawSource}     // The frame, then the batches drawn.
    buffer:     BufferHandle
    argsOffset: u64
    push:       DrawPush
}

impl IOverlayRecorder for DrawRecorder
{
    mtd impl record(commands: *CommandList)
    {
        for drawn in DrawOrder
        {
            let kind = cast(u32, drawn)
            for depth in 3
            {
                for source in .sources
                {
                    let group = source.groups[kind * 3 + depth]
                    if not group.count
                    {
                        continue
                    }

                    // X-ray draws what the scene hides first, dimmed, then the rest as tested.
                    switch DepthModes[depth]
                    {
                    case .Test:
                        .draw(commands, kind, .Test, source, group, 1)

                    case .Front:
                        .draw(commands, kind, .Front, source, group, 1)

                    case .Xray:
                        .draw(commands, kind, .Hidden, source, group, HiddenAlpha)
                        .draw(commands, kind, .Test, source, group, 1)
                    }
                }
            }
        }
    }
}

#[Swag.NoDoc]
struct ScreenDrawRecorder
{
    draw:       maybe *const DrawRecorder
    outputSize: Vector2
}

impl IOverlayRecorder for ScreenDrawRecorder
{
    mtd impl record(commands: *CommandList)
    {
        let draws = unwrap .draw
        for drawn in DrawOrder
        {
            let kind = cast(u32, drawn)
            for source in draws.sources
            {
                let group = source.groups[SceneGroupCount + kind]
                if group.count
                {
                    draws.draw(commands, kind, .Front, source, group, 1, outputSize: .outputSize)
                }
            }
        }
    }
}

private impl DrawRecorder
{
    mtd const draw(commands: *CommandList, kind: u32, pipeline: DepthPipeline, source: DrawSource, group: DrawGroup, alpha: f32, outputSize: Vector2 = {})
    {
        var push = .push
        push.viewport.z = alpha
        if outputSize.x
        {
            push.viewport = {outputSize.x, outputSize.y, alpha, 1}
        }

        push.records   = source.records
        push.styles    = source.styles
        push.placement = source.placement
        commands.setPipeline(.pipelines[kind * 3 + cast(u32, pipeline)])
        commands.setPushConstants(push)
        commands.drawIndirect(.buffer, .argsOffset + cast(u64, source.argsBase + group.start) * UploadSlot.StyleBytes, group.count)
    }
}

internal func useDrawBuffers(graph: *OverlayGraph, pass: OverlayPass, records, arguments, shapes: OverlayBuffer, batches: [..] const OverlayBuffer)
{
    graph.use(pass, records, .StorageRead)
    graph.use(pass, arguments, .IndirectArgument)
    graph.use(pass, shapes, .StorageRead)
    for batch in batches
    {
        graph.use(pass, batch, .StorageRead)
    }
}
