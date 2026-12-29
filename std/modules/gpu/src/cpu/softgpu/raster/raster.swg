#global #[Swag.StrictSafety]
#global public
#global namespace SoftGpu

using Core

namespace Raster
{
    // Draws already vertex-shaded vertices as the primitives of `state.topology`.
    //
    // `vertices` are consumed in order. Primitive `n` of the call has `gl_PrimitiveID` equal to `n`.
    // The fragment shader runs through `runner` for 2x2 quads that cover at least one sample.
    // Primitives are processed one after the other; within a primitive the quads are visited in 16x16
    // pixel blocks from the top left, each block in rows of quads. Results are the same on every host. The call fails when the attachments disagree with each
    // other or with `state`.
    func draw(state: *const RasterState, vertices: [..] const VertexOutput, attachments: *const Attachments, runner: IFragmentRunner) fail
    {
        var rasterizer: Rasterizer
        try rasterizer.begin(state, attachments, runner)
        let none: [..] const u32 = []
        try rasterizer.run(vertices, none, false)
    }

    // Draws the vertices that `indices` selects as the primitives of `state.topology`.
    //
    // With [[Gpu.SoftGpu.RasterState.primitiveRestart]], an index equal to [[Gpu.SoftGpu.Raster.RestartIndex]]
    // ends the current strip or fan. An index past the end of `vertices` fails the call.
    func drawIndexed(state: *const RasterState, vertices: [..] const VertexOutput, indices: [..] const u32, attachments: *const Attachments, runner: IFragmentRunner) fail
    {
        var rasterizer: Rasterizer
        try rasterizer.begin(state, attachments, runner)
        try rasterizer.run(vertices, indices, true)
    }

    // Draws the vertices that 16-bit `indices` select; see the 32-bit overload for the contract.
    //
    // The restart value of 16-bit indices is `0xFFFF`.
    func drawIndexed(state: *const RasterState, vertices: [..] const VertexOutput, indices: [..] const u16, attachments: *const Attachments, runner: IFragmentRunner) fail
    {
        var wide: Array!{u32}
        wide.reserve(indices.count)
        for index in indices
        {
            wide.add(index == 0xFFFF ? RestartIndex : cast(u32, index))
        }

        try drawIndexed(state, vertices, wide.toSlice(), attachments, runner)
    }
}
