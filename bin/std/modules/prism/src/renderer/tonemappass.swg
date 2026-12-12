#global internal

using Core, Core.Math

// Constants of the output pass, in std140 layout.
struct OutputUniforms
{
    background:  Vector4     // Display color shown where nothing was drawn.
    toneMapper:  s32         // [[Prism.ToneMapper]] value.
    bloomLevels: s32         // Levels of the bloom chain the upsampled level zero adds up.
    padding:     [2] s32
    resources:   [4] u32     // Bloom chain entry, first texel of its upsampled level zero, exposure state entry; zero for none.
    post:        Vector4     // Bloom intensity, then the width and height of bloom level zero.
}

// Turns the HDR scene color into the display target: tone mapping, sRGB encoding, and the
// background under the uncovered pixels.
//
// One triangle covers the target; the fragment shader reads the resolved scene color texel for
// texel. Post-processing that works on linear light, bloom and exposure metering
// ([[PostProcess]]), runs in passes declared between the forward pass and this one, which reads
// their results from the buffers its uniforms name.
struct ToneMapPass
{
    pipeline:   PipelineHandle
    sceneColor: GraphResource     // Resolved HDR scene color it reads.
    display:    GraphResource     // Target it draws into.
    bloom:      GraphResource     // Bloom chain it reads, when bloom is on.
    exposure:   GraphResource     // Metered exposure it reads, when metering is on.
    uniforms:   OutputUniforms
}

impl ToneMapPass
{
    const UniformBlocks: [1] string = ["Output"]
    const Samplers:      [1] string = ["sceneColor"]
}

impl IRenderPass for ToneMapPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.display), .uniforms.background)
        commands.setPipeline(.pipeline)
        commands.setUniforms(0, .uniforms)
        commands.setTexture(0, graph.target(.sceneColor))
        commands.draw(3)
        commands.endPass()
    }
}
