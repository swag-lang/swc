#global namespace SoftGpu.Spirv

using Swag, Core

// Interpolates the inputs of a fragment shader where the shader asks (`InterpolateAtCentroid`,
// `InterpolateAtSample` and `InterpolateAtOffset`).
//
// The device implements it over the primitive that it is shading. An input keeps its own
// interpolation: `flat` gives the same value everywhere, and `noperspective` stays linear in the
// window. An integer comes back as the bits of a float.
public interface IInterpolator
{
    // Returns the number of samples of a pixel.
    mtd sampleCount()->u32

    // Returns the input at `location` of lane `lane` of the quad where a `centroid` input is read.
    mtd atCentroid(lane, location: u32)->Math.Vector4

    // Returns the input at `location` of lane `lane` of the quad at the sample `sample` of its pixel.
    //
    // A pixel of one sample has it at its center, which any `sample` then names.
    mtd atSample(lane, location, sample: u32)->Math.Vector4

    // Returns the input at `location` of lane `lane` of the quad at (`x`, `y`) pixels from the center of its pixel.
    mtd atOffset(lane, location: u32, x, y: f32)->Math.Vector4
}

// The offsets of `InterpolateAtOffset` that every Vulkan device accepts.
const MinInterpolationOffset = -0.5_f32
const MaxInterpolationOffset = 0.4375_f32

impl Decoder
{
    // Rejects an interpolation of something else than an input that has a location.
    mtd checkInterpolant(pointer, result: u32) fail
    {
        let ptr    = ref .ids[pointer]
        var scalar = .ids[result].type
        if .typeOf(scalar).kind == .Vector
        {
            scalar = .typeOf(scalar).elem
        }

        if .typeOf(ptr.type).storage != cast(u32, SpvStorage.Input) or
           .typeOf(scalar).kind != .Float or
           .typeOf(scalar).bits != 32
        {
            fail reject("unsupported InterpolateAt instruction on a value that is not a 32-bit float input")
        }

        if .hasDeco(pointer, .BuiltIn)
        {
            fail reject("unsupported InterpolateAt instruction on a built-in input")
        }
    }
}

impl Machine
{
    // Executes an `InterpolateAt` instruction, `[op, d, glslOp, resultWords, argCount, (slot, words)*]`.
    //
    // Without an interpolator, the input keeps the value that the lane has.
    mtd interpolate(mod: *const Module, lane: *Lane, rec: [*] u32)
    {
        let mem     = lane.mem.storage()
        let f       = asF32(mem)
        let d       = rec[1]
        let n       = rec[3]
        let pointer = mem[rec[5] + 1]
        .loadValue(mod, lane, mem[rec[5]], pointer, n, NoValue, 0, mem + d)
        if .interpolator == null or .entry == null
        {
            return
        }

        let source = .interpolator
        let entry  = .entry
        for ref leaf in entry.leaves
        {
            if leaf.output or
               leaf.builtIn != NoValue or
               pointer < leaf.slot or
               pointer >= leaf.slot + leaf.words
            {
                continue
            }

            let index = cast(u32, cast([*] Lane, lane) - .lanes.storage())
            var value = Math.Vector4{}
            switch cast(GlslOp, rec[2])
            {
            case GlslOp.InterpolateAtCentroid: value = source.atCentroid(index, leaf.location)
            case GlslOp.InterpolateAtSample:   value = source.atSample(index, leaf.location, mem[rec[7]])
            default: value = source.atOffset(index, leaf.location, f[rec[7]], f[rec[7] + 1])
            }

            let words = [value.x, value.y, value.z, value.w]
            let first = leaf.component + pointer - leaf.slot
            for i in n where first + i < 4
            {
                f[d + i] = words[first + i]
            }

            return
        }
    }

    // Checks an `InterpolateAt` instruction: its sample exists, and its offset is one that every device accepts.
    mtd checkInterpolation(mod: *const Module, lane: *Lane, rec: [*] u32)
    {
        let mem   = lane.mem.storage()
        let unset = lane.unset.storage()
        let op    = cast(GlslOp, rec[2])
        var mask  = anyUnset(unset, rec[5], 2)
        if op != GlslOp.InterpolateAtCentroid
        {
            mask |= anyUnset(unset, rec[7], rec[8])
        }

        fillUnset(unset + rec[1], rec[3], spread(mask))
        if mask != 0 or .interpolator == null
        {
            return
        }

        let source = .interpolator
        if op == GlslOp.InterpolateAtSample
        {
            let count = source.sampleCount()
            if count == 1 or mem[rec[7]] < count
            {
                return
            }

            if let fault = .report(mod, lane, .Index)
            {
                fault.detail = Format.toString("sample % of % samples", cast #bit (s32, mem[rec[7]]), count)
            }
        }
        else if op == GlslOp.InterpolateAtOffset
        {
            let x = asF32(mem)[rec[7]]
            let y = asF32(mem)[rec[7] + 1]
            if x >= MinInterpolationOffset and
               x <= MaxInterpolationOffset and
               y >= MinInterpolationOffset and
               y <= MaxInterpolationOffset
            {
                return
            }

            if let fault = .report(mod, lane, .Domain)
            {
                fault.detail = Format.toString("offset %, % outside % to %, which every device accepts", x, y, MinInterpolationOffset, MaxInterpolationOffset)
            }
        }
    }
}
