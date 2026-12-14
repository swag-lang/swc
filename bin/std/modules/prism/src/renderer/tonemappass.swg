#global internal

using Core, Core.Math

// Push constants of the output pass.
struct OutputConstants
{
    background:  Vector4         // Display color shown where nothing was drawn.
    toneMapper:  s32             // [[Prism.ToneMapper]] value.
    bloomLevels: s32             // Levels of the bloom chain the upsampled level zero adds up.
    localGrid:   [2] s32         // Local exposure map size, or zero when it is off.
    resources:   [4] u32         // Bloom chain entry, first texel of its upsampled level zero, exposure state entry; zero for none.
    post:        Vector4         // Bloom intensity, then the width and height of bloom level zero.
    local:       Vector4         // Local strength, source width and height, then map spacing.
    sceneColor:  ColorSource     // Table entries of the resolved scene color.
}

// Turns the HDR scene color into the display target: tone mapping, sRGB encoding, and the
// background under the uncovered pixels.
//
// One triangle covers the target; the fragment shader reads the resolved scene color texel for
// texel. Post-processing that works on linear light, bloom and exposure metering
// ([[PostProcess]]), runs in passes declared between the forward pass and this one, which reads
// their results from the buffers its push constants name.
struct ToneMapPass
{
    pipeline:      PipelineHandle
    sceneColor:    GraphResource     // Resolved HDR scene color it reads: a target, or the anti-aliased texture.
    display:       GraphResource     // Target it draws into.
    bloom:         GraphResource     // Bloom chain it reads, when bloom is on.
    exposure:      GraphResource     // Metered exposure it reads, when metering is on.
    localExposure: GraphResource     // Edge-preserving local log luminance, when local tone mapping is on.
    sampler:       u32     // Sampler table entry the scene color is read with.
    constants:     OutputConstants
}

impl IRenderPass for ToneMapPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.display), .constants.background)
        commands.setPipeline(.pipeline)
        var constants = .constants
        if .bloom.isValid()
        {
            constants.resources[0] = graph.bufferDescriptor(.bloom).index
        }

        if .localExposure.isValid()
        {
            constants.resources[3] = graph.bufferDescriptor(.localExposure).index
        }

        constants.sceneColor = ColorSource.of(graph, .sceneColor, .sampler)
        commands.setPushConstants(constants)
        commands.draw(3)
        commands.endPass()
    }
}

// The table entries of the color image a full-screen pass reads, as its push constants carry them.
struct ColorSource
{
    texture: u32     // Texture table entry of the image.
    sampler: u32     // Sampler table entry it is read with.
}

impl ColorSource
{
    // Returns the entries of the color image of `color` read with sampler entry `sampler`: color
    // image zero of a target the graph created with descriptors, or a texture of the graph, such
    // as the anti-aliased scene color.
    func of(graph: *const RenderGraph, color: GraphResource, sampler: u32)->ColorSource
    {
        let texture = graph.textureDescriptor(color).index
        Swag.assert(texture != 0, "a full-screen pass reads a graph texture, or a target the graph creates with descriptors")
        return {texture, sampler}
    }
}
