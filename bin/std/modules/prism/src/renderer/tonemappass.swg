#global internal

using Core, Core.Math

// Constants of the output pass, in std140 layout.
struct OutputUniforms
{
    background: Vector4      // Display color shown where nothing was drawn.
    toneMapper: s32          // [[Prism.ToneMapper]] value.
    padding:    [3] s32
}

// Turns the HDR scene color into the display target: tone mapping, sRGB encoding, and the
// background under the uncovered pixels.
//
// One triangle covers the target; the fragment shader reads the resolved scene color texel for
// texel. Post-processing that works on linear light, such as bloom or exposure metering, belongs
// in passes declared between the forward pass and this one.
struct ToneMapPass
{
    pipeline:   PipelineHandle
    sceneColor: GraphResource     // Resolved HDR scene color it reads.
    display:    GraphResource     // Target it draws into.
    uniforms:   OutputUniforms
}

impl ToneMapPass
{
    const UniformBlocks: [1] string = ["Output"]
    const Samplers: [1] string      = ["sceneColor"]
}

impl IRenderPass for ToneMapPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        commands.beginPass(graph.target(.display), .uniforms.background)
        commands.setPipeline(.pipeline)
        commands.setUniforms(0, .uniforms)
        commands.setTexture(0, graph.target(.sceneColor))
        commands.draw(3)
        commands.endPass()
    }
}
