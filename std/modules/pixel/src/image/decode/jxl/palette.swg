#global #[Swag.StrictSafety]

//! Format: JPEG XL modular implicit and predicted palettes.
//! Role: Reconstructs entries outside the stored table and applies sample deltas.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

// Implicit colors of deeper samples have the range of this depth.
const MaximumColorDepth = 24_u32

// The fixed RGB offsets for negative palette indices in the JPEG XL bitstream.
const ImplicitDeltas: [72][3] s16 = [
    [0, 0, 0], [4, 4, 4], [11, 0, 0], [0, 0, -13],
    [0, -12, 0], [-10, -10, -10], [-18, -18, -18], [-27, -27, -27],
    [-18, -18, 0], [0, 0, -32], [-32, 0, 0], [-37, -37, -37],
    [0, -32, -32], [24, 24, 45], [50, 50, 50], [-45, -24, -24],
    [-24, -45, -45], [0, -24, -24], [-34, -34, 0], [-24, 0, -24],
    [-45, -45, -24], [64, 64, 64], [-32, 0, -32], [0, -32, 0],
    [-32, 0, 32], [-24, -45, -24], [45, 24, 45], [24, -24, -45],
    [-45, -24, 24], [80, 80, 80], [64, 0, 0], [0, 0, -64],
    [0, -64, -64], [-24, -24, 45], [96, 96, 96], [64, 64, 0],
    [45, -24, -24], [34, -34, 0], [112, 112, 112], [24, -45, -45],
    [45, 45, -24], [0, -32, 32], [24, -24, 45], [0, 96, 96],
    [45, -24, 24], [24, -45, -24], [-24, -45, 24], [0, -64, 0],
    [96, 0, 0], [128, 128, 128], [64, 0, 64], [144, 144, 144],
    [96, 96, 0], [-36, -36, 36], [45, -24, -45], [45, -45, -24],
    [0, 0, -96], [0, 128, 128], [0, 96, 0], [45, 24, -45],
    [-128, 0, 0], [24, -45, 24], [-45, 24, -45], [64, 0, -64],
    [64, -64, -64], [96, 0, 96], [45, -45, 24], [24, 45, -45],
    [64, 64, -64], [128, 128, 0], [0, 0, -128], [-24, 45, -45]]

#[Swag.Inline]
internal func paletteValue(colors: [..] const s32, index: s32, size, component, depth: u32)->s32
{
    if index >= 0 and cast(u32, index) < size
    {
        return colors[index]
    }

    if component >= 3
    {
        return 0
    }

    if index < 0
    {
        let rank  = cast(u32, -(index + 1)) % (2 * ImplicitDeltas.count - 1)
        let entry = cast(s32, ImplicitDeltas[(rank + 1) / 2][component])
        let scale = 1_s32 << (Math.max(8_u32, depth) - 8)
        return (rank & 1 ? entry : -entry) * scale
    }

    let code  = cast(u32, index) - size
    let range = (1_u32 << depth) - 1
    if code < 64
    {
        // The smaller cube is shifted half a step between the entries of the larger one.
        let shade = (code >> (2 * component)) & 3
        return cast(s32, ((shade * range) >> 2) + (1_u32 << (Math.max(3_u32, depth) - 3)))
    }

    const Multipliers: [3] u32 = [1, 5, 25]
    let shade = ((code - 64) / Multipliers[component]) % 5
    return cast(s32, (shade * range) >> 2)
}

internal func restorePalettePlane!{Rows, T}(output: [..] s32, indices: [..] const s32, colors: [..] const s32, palette: *const ModularStep, width, height, component, storedDepth: u32, weights: *const Weights) fail
    where drops Rows
{
    let depth    = Math.min(storedDepth, MaximumColorDepth)
    let mode     = palette.predictor
    let weighted = mode == 6
    var state: Rows
    if weighted
    {
        state.reset(width)
    }

    for y in height
    {
        let row      = output[y * width until (y + 1) * width]
        let previous = y ? output[(y - 1) * width until y * width] : row
        for x in width
        {
            let at     = y * width + x
            let index  = indices[at]
            var sample = cast(T, paletteValue(colors, index, palette.value, component, depth))
            if mode and index < cast(s32, palette.deltas)
            {
                let left      = cast(T, x ? row[x - 1] : (y ? previous[x] : 0_s32))
                let top       = y ? cast(T, previous[x]) : left
                let diagonal  = x and y ? cast(T, previous[x - 1]) : left
                let ahead     = x + 1 < width and y ? cast(T, previous[x + 1]) : top
                let behind    = x > 1 ? cast(T, row[x - 2]) : left
                let nextAhead = x + 2 < width and y ? cast(T, previous[x + 2]) : ahead
                let above     = y > 1 ? cast(T, output[(y - 2) * width + x]) : top
                let nearby    = Neighbors!{T}{left, top, diagonal, ahead, behind, nextAhead, above}
                var unusedProperty: s32
                sample += weighted ? (try state.predict(weights, ref nearby, x, width, ref unusedProperty)) : predict!{T}(ref nearby, mode)
            }

            row[x] = try checkedSample!{T}(sample)
            if weighted
            {
                state.accept(x, row[x])
            }
        }

        if weighted
        {
            state.next()
        }
    }
}
