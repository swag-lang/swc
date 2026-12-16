#global public

using Core

namespace Raster
{
    // Draws already vertex-shaded vertices as the primitives of `state.topology`.
    //
    // `vertices` are consumed in order. Primitive `n` of the call has `gl_PrimitiveID` equal to `n`.
    // The fragment shader runs through `runner` for 2x2 quads that cover at least one sample, in
    // raster order within each primitive, and primitives are processed one after the other, so
    // results are the same on every host. The call fails when the attachments disagree with each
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
    // With [[SoftGpu.RasterState.primitiveRestart]], an index equal to [[SoftGpu.Raster.RestartIndex]]
    // ends the current strip or fan. An index past the end of `vertices` fails the call.
    func drawIndexed(state: *const RasterState, vertices: [..] const VertexOutput, indices: [..] const u32, attachments: *const Attachments, runner: IFragmentRunner) fail
    {
        var rasterizer: Rasterizer
        try rasterizer.begin(state, attachments, runner)
        try rasterizer.run(vertices, indices, true)
    }
}
