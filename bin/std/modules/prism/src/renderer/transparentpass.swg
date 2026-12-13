#global internal

using Core, Core.Math

// Constants of the transmission copy, in std140 layout.
struct CopyUniforms
{
    background: Vector4     // Linear background radiance under the uncovered samples, pre-exposed.
}

// Push constants of the downsampling of the transmission copy: the storage entries of the level
// read and of the level written.
struct DownsampleConstants
{
    source:      u32
    destination: u32
    unused0:     u32
    unused1:     u32
}

// Copies the scene behind the glass into the mip-chained texture that transmission refracts.
//
// Transmission and volume (`KHR_materials_transmission`, `KHR_materials_volume`) do not blend:
// a transmissive surface reads the light behind it from this copy, at a
// level of detail that grows with its roughness, as the glTF Sample Viewer does. The copy fills
// the samples no surface covers with the background, so glass in front of nothing shows the
// background; then each level is built from the one above by a compute dispatch that averages
// exactly the area each texel covers (`shaders/downsample.comp`). The copy has the size of the
// view, whose levels are rarely half the size of the one above: the linear blits of
// `generateMipmaps` read a fixed two by two neighborhood and skip texels there, which darkened
// or brightened the coarse levels the roughest surfaces read. Without storage textures the
// device's blits remain. The pass is declared only when the frame has transmissive draws.
struct TransmissionCopyPass
{
    pipeline:   PipelineHandle
    downsample: PipelineHandle     // Builds each level from the one above; none to use blits.
    width:      u32     // Size of the first level of the copy.
    height:     u32
    sceneColor: GraphResource     // Resolved scene color behind the glass.
    copy:       GraphResource     // Mip-chained texture it fills.
    uniforms:   CopyUniforms
}

impl IRenderPass for TransmissionCopyPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let copy = graph.texture(.copy)
        commands.beginTexturePass({copy}, {})
        commands.setPipeline(.pipeline)
        commands.setUniforms(0, .uniforms)
        commands.setTexture(0, graph.target(.sceneColor))
        commands.draw(3)
        commands.endPass()

        // The graph knows the copy as drawn into; building its levels happens within the pass,
        // which leaves it in that state.
        if not .downsample.id
        {
            commands.barrier(Barrier.ofTexture(copy, .ColorTarget, .CopyDest))
            commands.generateMipmaps(copy)
            commands.barrier(Barrier.ofTexture(copy, .CopyDest, .ColorTarget))
            return
        }

        commands.barrier(Barrier.ofTexture(copy, .ColorTarget, .ShaderWrite))
        commands.setPipeline(.downsample)
        let levels = 32 - Math.leadingZeros(Math.max(.width, .height))
        for level in 1_u32 until levels
        {
            let width       = Math.max(.width >> level, 1)
            let height      = Math.max(.height >> level, 1)
            let source      = graph.storageDescriptor(.copy, level - 1)
            let destination = graph.storageDescriptor(.copy, level)
            commands.setPushConstants(DownsampleConstants{source.index, destination.index})
            commands.dispatch((width + 7) / 8, (height + 7) / 8)
            commands.barrier({resource: .Texture, texture: copy, before: .ShaderWrite, after: .ShaderWrite, level: level, levelCount: 1})
        }

        commands.barrier(Barrier.ofTexture(copy, .ShaderWrite, .ColorTarget))
    }
}

// Fragment selection against the nearest sampled pane depth, shared with forward.frag.
enum PaneClip
{
    AlphaInFront
    AlphaBehind
    RearGlass
    NearestGlass
    AlphaBetween
}

// Draws the blended and transmissive draws over the shaded opaque scene, in the order given.
//
// The sorted path composites back to front by draw center. The alpha capture keeps two exact
// samples per pixel and sends deeper samples to a weighted tail for the resolve.
//
// Surfaces are shaded by the same material functions as the opaque pass, with the same lighting.
// Blended surfaces write premultiplied color and their alpha, test depth and write none, so they
// do not hide each other; transmissive surfaces that do not blend write depth, as opaque ones.
struct TransparentPass
{
    renderer:     *const Renderer
    world:        *const RenderWorld
    frame:        FrameUniforms
    keys:         [..] const u64 = []  // A slice of the sorted transparent draws.
    color:        GraphResource     // Scene color it draws into.
    transmission: GraphResource     // Copy of the opaque scene, when a draw refracts.
    opaqueDepth:  GraphResource     // Depth for rejecting foreground samples when the G-buffer exists.
    visibility:   GraphResource     // Near-field visibility of the foremost alpha-blended surfaces.
    reflections:  GraphResource     // Mirror reflections of the foremost clear surfaces.
    paneDepth:    GraphResource     // Nearest transmissive depth for clipping alpha or glass layers.
    rearDepth:    GraphResource     // Second pane depth when alpha is split around both panes.
    paneClip:     PaneClip
    capture:      AlphaResources
    unclipped:    [..] const u64 = []  // Draws wholly behind the panes fill the entire transmission source.
}

impl TransparentPass
{
    // Returns the items of the pass: its draws, which split into parts that keep their order.
    mtd const itemCount()->u32 => cast(u32, .keys.count)
}

impl IRenderPass for TransparentPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        let renderer = .renderer
        var frame = .frame
        if .visibility.isValid()
        {
            frame.indirectOcclusion[0] = graph.textureDescriptor(.visibility).index
            frame.indirectOcclusion[1] = renderer.defaultEntry.index
        }

        if .reflections.isValid()
        {
            frame.glassTextures[0] = graph.textureDescriptor(.reflections).index
            frame.glassTextures[1] = renderer.defaultEntry.index
        }

        if .opaqueDepth.isValid()
        {
            frame.transmissionDepth[0] = graph.depthDescriptor(.opaqueDepth).index
            frame.transmissionDepth[1] = renderer.defaultEntry.index
        }

        if .paneDepth.isValid()
        {
            frame.transmissionDepth[1] = renderer.defaultEntry.index
            frame.transmissionDepth[2] = graph.textureDescriptor(.paneDepth).index
            frame.transmissionDepth[3] = cast(u32, .paneClip)
        }

        if .rearDepth.isValid()
        {
            frame.transparentLayers[1] = graph.textureDescriptor(.rearDepth).index
        }

        let target = graph.target(.color)
        if .capture.layers.isValid()
        {
            frame.transparentLayers[0] = graph.bufferDescriptor(.capture.layers).index
            let views: [2] TextureView = [{graph.texture(.capture.weights)}, {graph.texture(.capture.opticalDepth)}]
            commands.beginTexturePass(views, {}, target)
        }
        else
        {
            commands.resumePass(target)
        }

        ForwardPass.bindFrame(renderer, frame, commands)
        if .transmission.isValid()
        {
            commands.setTexture(ForwardPass.TransmissionUnit, graph.texture(.transmission), renderer.clampSampler)
        }

        let keys = .capture.layers.isValid() ? .keys : .keys[items.first until items.first + items.count]
        recordDraws(renderer, .world, keys, .Transparent, commands)
        if .unclipped.count
        {
            frame.transmissionDepth[2] = 0
            commands.setUniforms(ForwardPass.FrameBinding, frame)
            recordDraws(renderer, .world, .unclipped, .Transparent, commands)
        }
        commands.endPass()
    }
}

// Rasterizes pane coverage with the same vertex transforms and alpha mask as the lit pass.
struct TransmissionDepthPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    frame:    FrameUniforms
    keys:     [..] const u64 = []
    depth:    GraphResource
    nearest:  GraphResource     // Read when peeling the next pane behind this depth.
}

impl IRenderPass for TransmissionDepthPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginDepthPass({graph.texture(.depth)})
        var frame = .frame
        if .nearest.isValid()
        {
            frame.transmissionDepth[1] = .renderer.defaultEntry.index
            frame.transmissionDepth[2] = graph.textureDescriptor(.nearest).index
        }

        commands.setUniforms(ForwardPass.FrameBinding, frame)
        recordDraws(.renderer, .world, .keys, .TransmissionDepth, commands)
        commands.endPass()
    }
}
