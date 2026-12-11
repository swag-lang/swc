#global internal

using Core, Core.Math

// Draws the casters of one shadow view into its tile of the shadow atlas.
//
// The renderer declares one such pass per view, each writing the atlas, before the passes that
// read it, so each view records into its own command list and can be recorded by its own job.
// Casters are the draws culling kept against the view's frustum, drawn with the forward
// pipelines of [[ShadingPass.Shadow]] through `recordDraws`: depth only, both faces, the depth
// bias of [[Prism.ShadowSettings]], masked materials tested against their cutoff, and skinned or
// morphed instances deformed as the camera sees them.
struct ShadowPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    view:     *const ShadowView
    frame:    FrameUniforms       // Constants of the frame, the view's transform in place of the camera's.
    atlas:    GraphResource       // Shadow atlas it draws into.
}

impl IRenderPass for ShadowPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        let tile = .view.tile
        commands.beginDepthPass({graph.texture(.atlas)}, {tile.x, tile.y, tile.size, tile.size})
        commands.setUniforms(ForwardPass.FrameBinding, .frame)
        recordDraws(.renderer, .world, .view.keys.toSlice(), .Shadow, commands)
        commands.endPass()
    }
}
