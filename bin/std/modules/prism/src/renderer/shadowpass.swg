#global internal

using Core, Core.Math

// Constants of the shadow caster shaders, in std140 layout.
struct ShadowViewUniforms
{
    viewProjection: Matrix4x4
}

// Draws the casters of one shadow view into its tile of the shadow atlas.
//
// The renderer declares one such pass per view, each writing the atlas, before the forward pass
// that reads it, so each view records into its own command list and can be recorded by its own
// job. Casters are the draws culling kept against the view's frustum; they write depth only,
// with both faces drawn so that open and single-sided geometry still casts, and with the depth
// bias of [[Prism.ShadowSettings]].
struct ShadowPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    view:     *const ShadowView
    atlas:    GraphResource       // Shadow atlas it draws into.
}

impl ShadowPass
{
    // Uniform block bindings of the shadow pipeline.
    const ViewBinding = 0_u32
    const DrawBinding = 1_u32

    // Names of the uniform blocks, by binding.
    const UniformBlocks: [2] string = ["ShadowView", "Draw"]
}

impl IRenderPass for ShadowPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        let renderer = .renderer
        let world    = .world
        let tile     = .view.tile
        commands.beginDepthPass({graph.texture(.atlas)}, {tile.x, tile.y, tile.size, tile.size})
        commands.setPipeline(renderer.shadowPipeline)
        commands.setUniforms(ViewBinding, ShadowViewUniforms{.view.viewProjection})

        var primitive = Swag.U32.Max
        for item in .view.items where item.primitive < renderer.primitives.count
        {
            let gpu = ref renderer.primitives[item.primitive]
            if item.primitive != primitive
            {
                commands.setVertexBuffer(0, gpu.vertices, cast(u32, #sizeof(Vertex)))
                commands.setIndexBuffer(gpu.indices, .U32)
                primitive = item.primitive
            }

            commands.setUniforms(DrawBinding, DrawUniforms{world.transforms[item.instance], world.normalMatrices[item.instance]})
            commands.drawIndexed(gpu.indexCount)
        }

        commands.endPass()
    }
}
