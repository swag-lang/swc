#global internal

using Core, Core.Math

// Constants of the output pass, in std140 layout.
struct OutputUniforms
{
    background:  Vector4     // Display color shown where nothing was drawn.
    toneMapper:  s32         // [[Prism.ToneMapper]] value.
    bloomLevels: s32         // Levels of the bloom chain the upsampled level zero adds up.
    localGrid:   [2] s32     // Local exposure map size, or zero when it is off.
    resources:   [4] u32     // Bloom chain entry, first texel of its upsampled level zero, exposure state entry; zero for none.
    post:        Vector4     // Bloom intensity, then the width and height of bloom level zero.
    local:       Vector4     // Local strength, source width and height, then map spacing.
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
    pipeline:      PipelineHandle
    sceneColor:    GraphResource     // Resolved HDR scene color it reads: a target, or the anti-aliased texture.
    display:       GraphResource     // Target it draws into.
    bloom:         GraphResource     // Bloom chain it reads, when bloom is on.
    exposure:      GraphResource     // Metered exposure it reads, when metering is on.
    localExposure: GraphResource     // Edge-preserving local log luminance, when local tone mapping is on.
    uniforms:      OutputUniforms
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
        var uniforms = .uniforms
        if .bloom.isValid()
        {
            uniforms.resources[0] = graph.bufferDescriptor(.bloom).index
        }

        if .localExposure.isValid()
        {
            uniforms.resources[3] = graph.bufferDescriptor(.localExposure).index
        }

        commands.setUniforms(0, uniforms)
        bindColor(graph, commands, 0, .sceneColor)
        commands.draw(3)
        commands.endPass()
    }
}

// Binds to texture unit `unit` the color image a full-screen pass reads: the resolved color image
// of a target, or a texture, such as the anti-aliased scene color.
func bindColor(graph: *const RenderGraph, commands: *CommandList, unit: u32, color: GraphResource)
{
    if graph.resources[color.id - 1].kind == .Target
    {
        commands.setTexture(unit, graph.target(color))
    }
    else
    {
        commands.setTexture(unit, graph.texture(color))
    }
}
