#global public
#global namespace SoftGpu

using Core

// One of the four pixels of a fragment quad, as the fragment shader sees it.
//
// A quad covers a 2x2 block of pixels whose top left pixel has even coordinates. Lane 0 is the
// top left pixel, lane 1 the top right, lane 2 the bottom left and lane 3 the bottom right, so a
// lane's column is `lane & 1` and its row is `lane >> 1`. A lane is either active, and produces
// output, or a helper, which runs only so that its neighbours can take derivatives: its values
// are still valid, extrapolated from the primitive when its pixel lies outside it.
struct FragmentLane
{
    public
    {
        active:       bool             // Whether the lane produces output; false for a helper lane.
        fragCoord:    Math.Vector4     // `gl_FragCoord`: window x and y, depth with bias, and `1 / w` of the clip position.
        frontFacing:  bool             // `gl_FrontFacing`.
        sampleMaskIn: u32              // `gl_SampleMaskIn`: samples covered by the primitive that still pass the tests run before the shader.
        varyings:     [Raster.MaxVaryings] Math.Vector4     // Interpolated values by location.
    }
}

// A 2x2 block of fragments handed to the fragment shader.
//
// Derivatives come from the lanes: `dFdx` of a value is the difference between the right and the
// left lane of the same row, `dFdy` the difference between the bottom and the top lane of the same
// column (the fine derivatives); the coarse derivatives take the top row and the left column. Every
// lane, helper or not, carries valid values for that purpose, including its `fragCoord`.
struct FragmentQuad
{
    public
    {
        lanes:         [4] FragmentLane     // The four pixels in lane order.
        x:             u32     // Column of the top left pixel; even.
        y:             u32     // Row of the top left pixel; even.
        primitiveId:   u32     // `gl_PrimitiveID`: index of the primitive in the draw, counted from zero.
        layer:         u32     // `gl_Layer`: the one of the provoking vertex.
        viewportIndex: u32     // `gl_ViewportIndex`: the one of the provoking vertex.
        sampleId:      u32     // `gl_SampleID`: the sample a sample-rate invocation shades, zero otherwise.
        varyingCount:  u32     // Number of varying locations that hold values.
    }
}

impl FragmentQuad
{
    // Returns the fine derivative along x of a varying component vector for `lane`.
    mtd const ddx(location, lane: u32)->Math.Vector4
    {
        let left  = lane & 2
        let right = left + 1
        let a     = .lanes[right].varyings[location]
        let b     = .lanes[left].varyings[location]
        return Math.Vector4{a.x - b.x, a.y - b.y, a.z - b.z, a.w - b.w}
    }

    // Returns the fine derivative along y of a varying component vector for `lane`.
    mtd const ddy(location, lane: u32)->Math.Vector4
    {
        let top    = lane & 1
        let bottom = top + 2
        let a      = .lanes[bottom].varyings[location]
        let b      = .lanes[top].varyings[location]
        return Math.Vector4{a.x - b.x, a.y - b.y, a.z - b.z, a.w - b.w}
    }
}

// What the fragment shader produced for one lane.
struct FragmentLaneResult
{
    public
    {
        discarded:   bool                                      // Whether the shader discarded the fragment (`discard`, `OpKill`, `OpTerminateInvocation`).
        writesDepth: bool                                      // Whether the shader wrote `gl_FragDepth`.
        depth:       f32                                       // The written depth, used when `writesDepth` is set.
        sampleMask:  u32                                       // `gl_SampleMask` output: samples that stay covered. All ones when the shader leaves it unwritten.
        colors:      [Raster.MaxColorOutputs] Math.Vector4     // Float color outputs by location.
        colorsUint:  [Raster.MaxColorOutputs] [4] u32          // Unsigned integer outputs by location, for attachments of class `Uint32`.
    }
}

// The outputs of one fragment shader invocation for a quad.
//
// The rasterizer clears it before every call: nothing discarded, no depth written, a full sample
// mask and zero colors. The runner overwrites only what the shader writes.
struct FragmentResult
{
    public
    {
        lanes: [4] FragmentLaneResult     // Outputs of each lane in lane order; helper lanes are ignored.
    }
}

// Executes the fragment shader for a quad.
//
// The device implements it over the SPIR-V interpreter. The four lanes advance together so that
// derivatives and implicit level of detail read the other lanes.
interface IFragmentRunner
{
    // Runs the shader for `quad` and writes its outputs into `result`.
    mtd shade(quad: *FragmentQuad, result: *FragmentResult)
}
