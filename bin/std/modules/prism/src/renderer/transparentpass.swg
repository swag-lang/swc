#global internal

using Core, Core.Math

// Constants of the transmission copy, in std140 layout.
struct CopyUniforms
{
    background: Vector4     // Linear background radiance under the uncovered samples, pre-exposed.
}

// Copies the opaque scene color into the mip-chained texture that transmission refracts.
//
// Transmission and volume (`KHR_materials_transmission`, `KHR_materials_volume`) do not blend:
// a transmissive surface reads the light behind it from this copy of the opaque scene, at a
// level of detail that grows with its roughness, as the glTF Sample Viewer does. The copy fills
// the samples no surface covers with the background, so glass in front of nothing shows the
// background; then the device builds the mip chain. The pass is declared only when the frame
// has transmissive draws.
struct TransmissionCopyPass
{
    pipeline:   PipelineHandle
    sceneColor: GraphResource      // Resolved opaque scene color it reads.
    copy:       GraphResource      // Mip-chained texture it fills.
    uniforms:   CopyUniforms
}

impl IRenderPass for TransmissionCopyPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        let copy = graph.texture(.copy)
        commands.beginTexturePass({copy}, {})
        commands.setPipeline(.pipeline)
        commands.setUniforms(0, .uniforms)
        commands.setTexture(0, graph.target(.sceneColor))
        commands.draw(3)
        commands.endPass()

        // The graph knows the copy as drawn into; building its mips is a copy within the pass.
        commands.barrier(Barrier.ofTexture(copy, .ColorTarget, .CopyDest))
        commands.generateMipmaps(copy)
        commands.barrier(Barrier.ofTexture(copy, .CopyDest, .ColorTarget))
    }
}

// Draws the blended and transmissive draws over the shaded opaque scene, in the order given.
//
// The renderer sorts these draws back to front, by the distance of the center of each primitive
// along the view, before the pass records them; the pass only composites. Keeping the two steps
// apart is what lets an order-independent technique replace them later (std.prism.028): weighted
// blended transparency first, for particles and large counts, accumulating into its own targets
// and resolved by a composite pass declared after this one, then a k-buffer or multi-layer alpha
// blending once compute passes exist.
//
// Surfaces are shaded by the same material functions as the opaque pass, with the same lighting.
// Blended surfaces write premultiplied color and their alpha, test depth and write none, so they
// do not hide each other; transmissive surfaces that do not blend write depth, as opaque ones.
struct TransparentPass
{
    renderer:     *const Renderer
    world:        *const RenderWorld
    frame:        FrameUniforms
    color:        GraphResource      // Scene color it draws into.
    transmission: GraphResource      // Copy of the opaque scene, when a draw refracts.
}

impl IRenderPass for TransparentPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        let renderer = .renderer
        commands.resumePass(graph.target(.color))
        ForwardPass.bindFrame(renderer, .frame, commands)
        if .transmission.isValid()
        {
            commands.setTexture(ForwardPass.TransmissionUnit, graph.texture(.transmission), renderer.clampSampler)
        }

        recordDraws(renderer, .world, renderer.transparentKeys.toSlice(), .Transparent, commands)
        commands.endPass()
    }
}
