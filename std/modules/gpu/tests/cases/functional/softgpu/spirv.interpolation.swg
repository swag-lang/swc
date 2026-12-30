#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// What `interpolate.frag` does with its inputs.
enum InterpolateMode
{
    Centroid
    Sample
    Offset
    LinearOffset
    Flat
    CentroidInput
    Slope
    Plain
}

// The arguments of one draw of `interpolate.frag`.
struct InterpolateCase
{
    mode:    InterpolateMode
    sample:  s32
    x, y:    f32
    samples: u32 = 1
}

// Returns a vertex at window pixel (`px`, `py`) of an 8 by 8 target, whose inputs hold that position.
func positionVertex(px, py: f32, w: f32 = 1)->VertexOutput
{
    var v = valueVertex(px, py, 8, {px, py, 3, 4}, w)
    v.varyings[1] = {px, py, 3, 4}
    v.varyings[2] = {px + 100, 0, 0, 0}
    v.varyings[3] = {px, py, 0, 0}
    return v
}

// Draws a triangle with `interpolate.frag` and returns the target. `faults` receives what a checked module reports.
func drawInterpolated(vertices: [3] VertexOutput, what: InterpolateCase, faults: maybe *Array!{String} = null, loc: Swag.SourceCodeLocation = #callerlocation)->MemoryAttachment
    where ends faults.buffer
{
    var target      = MemoryAttachment.create(8, 8, what.samples)
    var attachments = colorOnly(ref target)
    var module      = loadModule("interpolate.spv", true, loc)
    var binds       = TestBindings{}
    binds.setPush([cast(u32, what.mode), cast #bit (u32, what.sample), bits(what.x), bits(what.y)])
    var runner = CpuFragmentRunner{module: ref module, entry: unwrap module.entry("main"), bindings: ref binds, count: 4}
    var state: RasterState
    state.samples           = what.samples
    state.varyingCount      = 4
    state.noPerspectiveMask = 0b0010
    state.flatMask          = 0b0100
    state.centroidMask      = 0b1000
    expect Raster.draw(ref state, vertices, ref attachments, cast(IFragmentRunner, ref runner))
    if faults
    {
        var messages: Array!{String}
        for ref fault in module.faults()
        {
            messages.add(fault.message())
        }

        faults.add(messages.toSlice())
    }
    else
    {
        requireNoFault(ref module)
    }

    return target
}

// Requires the exact color of a sample.
func requireColor(target: *const MemoryAttachment, x, y, sample: u32, expected: Math.Vector4, loc: Swag.SourceCodeLocation = #callerlocation)
{
    let got = target.colors[target.slot(x, y, sample)]
    if got.x != expected.x or got.y != expected.y or got.z != expected.z or got.w != expected.w
    {
        Console.println(Format.toString("pixel %, %: % % % %, expected % % % % (line %)", x, y, got.x, got.y, got.z, got.w, expected.x, expected.y, expected.z, expected.w, loc.lineStart))
        Swag.require(false)
    }
}

// A triangle over the whole target, whose inputs are the window position.
func wholeTarget()->[3] VertexOutput => [positionVertex(0, 0), positionVertex(16, 0), positionVertex(0, 16)]

// An offset counts from the center of the pixel, for a `smooth` and for a `noperspective` input.
#test
{
    let limits: [4] [2] f32 = [[0, 0], [0.25, -0.125], [-0.5, -0.5], [0.4375, 0.4375]]
    for offset in limits
    {
        for mode in [InterpolateMode.Offset, InterpolateMode.LinearOffset]
        {
            let target = drawInterpolated(wholeTarget(), {mode: mode, x: offset[0], y: offset[1]})
            requireColor(ref target, 0, 0, 0, {0.5 + offset[0], 0.5 + offset[1], 3, 4})
            requireColor(ref target, 5, 2, 0, {5.5 + offset[0], 2.5 + offset[1], 3, 4})
        }
    }
}

// One component of an input, and the derivative of an interpolated value.
#test
{
    let target = drawInterpolated(wholeTarget(), {mode: .Slope, x: 0.25, y: 0.125})
    requireColor(ref target, 3, 4, 0, {4.625, 1, 0, 1})
}

// A `flat` input has the value of the provoking vertex everywhere, and a `centroid` one obeys the instruction.
#test
{
    let flat = drawInterpolated(wholeTarget(), {mode: .Flat, x: 0.25, y: 0.25})
    requireColor(ref flat, 2, 2, 0, {100, 100, 0, 1})
    let centroid = drawInterpolated(wholeTarget(), {mode: .CentroidInput, sample: 1, x: 0.25, y: -0.25, samples: 4})
    requireColor(ref centroid, 2, 1, 0, {2.75, 1.25, 2.875, 1.375})
}

// A sample is at its standard position, and at the center of a pixel that has one sample.
#test
{
    let positions: [4] [2] f32 = [[0.375, 0.125], [0.875, 0.375], [0.125, 0.625], [0.625, 0.875]]
    for i in 4
    {
        let target = drawInterpolated(wholeTarget(), {mode: .Sample, sample: i, samples: 4})
        requireColor(ref target, 1, 3, 2, {1 + positions[i][0], 3 + positions[i][1], 3, 4})
    }

    let single = drawInterpolated(wholeTarget(), {mode: .Sample, sample: 0})
    requireColor(ref single, 1, 3, 0, {1.5, 3.5, 3, 4})
}

// The centroid is the center of a pixel covered whole, and the first covered sample of another.
#test
{
    let vertices = [positionVertex(0.5, -8), positionVertex(0.5, 24), positionVertex(32.5, -8)]
    let target   = drawInterpolated(vertices, {mode: .Centroid, samples: 4})
    requireColor(ref target, 0, 0, 1, {0.875, 0.375, 3, 4})
    requireColor(ref target, 0, 0, 3, {0.875, 0.375, 3, 4})
    requireColor(ref target, 1, 1, 0, {1.5, 1.5, 3, 4})
}

// A `smooth` input follows the perspective where it is interpolated, and a `noperspective` one does not.
#test
{
    let vertices = [positionVertex(0, 0, 1), positionVertex(8, 0, 4), positionVertex(0, 8, 1)]
    let b1       = (2.5 + 0.25) / 8
    let b2       = (1.5 - 0.375) / 8
    let whole    = 1 - b1 - b2 + b1 / 4 + b2
    let smooth   = drawInterpolated(vertices, {mode: .Offset, x: 0.25, y: -0.375}).colors[1 * 8 + 2]
    Swag.require(Math.abs(smooth.x - 8 * (b1 / 4) / whole) < 0.00001)
    Swag.require(Math.abs(smooth.y - 8 * b2 / whole) < 0.00001)
    let linear = drawInterpolated(vertices, {mode: .LinearOffset, x: 0.25, y: -0.375}).colors[1 * 8 + 2]
    Swag.require(Math.abs(linear.x - 2.75) < 0.00001)
    Swag.require(Math.abs(linear.y - 1.125) < 0.00001)
}

// A checked module reports a sample that the pixel does not have, and an offset that a device may refuse.
#test
{
    var faults: Array!{String}
    discard drawInterpolated(wholeTarget(), {mode: .Sample, sample: 4, samples: 4}, ref faults)
    Swag.require(faults.count == 1 and faults[0].contains("InterpolateAtSample: sample 4 of 4 samples"))

    faults.clear()
    discard drawInterpolated(wholeTarget(), {mode: .Offset, x: 0.5, y: 0}, ref faults)
    Swag.require(faults.count == 1 and faults[0].contains("InterpolateAtOffset: offset 0.5"))

    faults.clear()
    discard drawInterpolated(wholeTarget(), {mode: .Sample, sample: 3, samples: 4}, ref faults)
    Swag.require(faults.count == 0)
}

// Without an interpolator, the instructions read the input as the caller gives it.
#test
{
    var module = loadModule("interpolate.spv", checked: true)
    var binds  = TestBindings{}
    binds.setPush([cast(u32, InterpolateMode.Offset), 0, bits(0.25), bits(0.25)])
    var quad = Gpu.SoftGpu.Spirv.FragmentQuad{}
    for l in 4
    {
        quad.inputs[l].varyings[0] = bits(cast(f32, l) + 7)
    }

    module.runFragmentQuad(unwrap module.entry("main"), ref binds, ref quad)
    requireNoFault(ref module)
    for l in 4
    {
        Swag.require(colorF(quad.outputs[l], 0, 0) == cast(f32, l) + 7)
    }
}
