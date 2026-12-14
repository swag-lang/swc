#global internal

using Core, Core.Math

// Draws the casters of one shadow view into its tile of the shadow atlas.
//
// The renderer declares one such pass per view, each writing the atlas, before the passes that
// read it, so each view records into its own command list and can be recorded by its own job.
// A view of many casters is split into parts recorded in parallel, one item per caster.
// Casters are the draws culling kept against the view's frustum, drawn with the forward
// pipelines of [[ShadingPass.Shadow]] through `recordDraws`: depth only, both faces, the depth
// bias of [[Prism.ShadowSettings]], masked materials tested against their cutoff, and skinned or
// morphed instances deformed as the camera sees them.
struct ShadowPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    view:     *const ShadowView
    frame:    FrameRecord       // Constants of the frame, the view's transform in place of the camera's.
    atlas:    GraphResource     // Shadow atlas it draws into.
}

impl ShadowPass
{
    // Returns the items of the pass: its casters.
    mtd const itemCount()->u32 => cast(u32, .view.keys.count)
}

impl IRenderPass for ShadowPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        let tile = .view.tile
        commands.beginDepthPass({graph.texture(.atlas)}, {tile.x, tile.y, tile.size, tile.size})
        let record = graph.writeRecord(commands, .frame)
        recordDraws(.renderer, .world, .view.keys.toSlice()[items.first until items.first + items.count], .Shadow, commands, record, .view.keySlots + items.first)
        commands.endPass()
    }
}

// Thin casters have their own depth test. An opaque blocker at any distance still shadows
// the receiver through the regular depth atlas.
struct ShadowFilterPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    view:     *const ShadowView
    frame:    FrameRecord
    target:   GraphResource
}

impl IRenderPass for ShadowFilterPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        commands.beginPass(graph.target(.target), {})
        let record = graph.writeRecord(commands, .frame)
        recordDraws(.renderer, .world, .view.filterKeys.toSlice()[items.first until items.first + items.count], .ShadowFilter, commands, record, .view.filterSlots + items.first)
        commands.endPass()
    }
}
