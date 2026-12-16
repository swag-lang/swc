#global public
#global namespace Spirv

using Swag, Core

// Number of interface locations that vertex outputs, fragment inputs and fragment outputs carry.
const MaxLocations = 32

// Number of 32-bit words of the interface of one invocation: four per location.
const LocationWords = 128

// The inputs of one fragment shader invocation.
//
// `varyings` holds the interpolated inputs by location: the word of component `c` of location `l`
// is `varyings[l * 4 + c]`. A float input stores its bits, an integer input its value. The caller
// fills the locations that the shader reads and leaves the others at zero.
struct FragmentInputs
{
    public
    {
        varyings:      [LocationWords] u32     // Interpolated inputs, four words per location.
        fragCoord:     [4] f32                 // Value of `FragCoord`: window position, depth and reciprocal of `w`.
        pointCoord:    [2] f32                 // Value of `PointCoord`.
        frontFacing:   bool                    // Value of `FrontFacing`.
        helper:        bool                    // The lane covers no sample and only feeds derivatives.
        primitiveId:   u32                     // Value of `PrimitiveId`.
        sampleId:      u32                     // Value of `SampleId`.
        sampleMask:    u32                     // Value of the input `SampleMask`.
        layer:         u32                     // Value of `Layer`.
        viewportIndex: u32                     // Value of `ViewportIndex`.
    }
}

// The results of one fragment shader invocation.
//
// `colors` holds the outputs by location with the same layout as
// [[SoftGpu.Spirv.FragmentInputs.varyings]].
struct FragmentOutputs
{
    public
    {
        colors:           [LocationWords] u32  // Outputs by location, four words per location.
        depth:            f32                  // Value written to `FragDepth`.
        sampleMask:       u32                  // Value written to the output `SampleMask`.
        writesDepth:      bool                 // The shader wrote `FragDepth`.
        writesSampleMask: bool                 // The shader wrote the output `SampleMask`.
        discarded:        bool                 // The shader executed a discard, kill or terminate instruction.
    }
}

// The 2 by 2 quad of fragment invocations that a fragment shader runs on.
//
// Lane `i` is the pixel at column `i & 1` and row `i >> 1` of the quad. Derivatives compare lanes
// 0 and 1 (and 2 and 3) along x, and lanes 0 and 2 (and 1 and 3) along y.
struct FragmentQuad
{
    public
    {
        inputs:  [4] FragmentInputs            // Inputs of each lane.
        outputs: [4] FragmentOutputs           // Results of each lane, written by the run.
    }
}

// The inputs of one vertex shader invocation.
//
// `attributes` holds the vertex inputs by location, with the layout of
// [[SoftGpu.Spirv.FragmentInputs.varyings]]. A location the vertex fetch does not provide reads as
// zero.
struct VertexInputs
{
    public
    {
        attributes:    [LocationWords] u32     // Vertex inputs, four words per location.
        vertexIndex:   u32                     // Value of `VertexIndex`.
        instanceIndex: u32                     // Value of `InstanceIndex`.
        baseVertex:    u32                     // Value of `BaseVertex`.
        baseInstance:  u32                     // Value of `BaseInstance`.
        drawIndex:     u32                     // Value of `DrawIndex`.
        viewIndex:     u32                     // Value of `ViewIndex`.
    }
}

// The results of one vertex shader invocation.
struct VertexOutputs
{
    public
    {
        varyings:      [LocationWords] u32     // Outputs by location, four words per location.
        position:      [4] f32                 // Value of `Position`, in clip space.
        pointSize:     f32                     // Value of `PointSize`, one when unwritten.
        clipDistance:  [8] f32                 // Values of `ClipDistance`.
        layer:         u32                     // Value of `Layer`.
        viewportIndex: u32                     // Value of `ViewportIndex`.
    }
}
