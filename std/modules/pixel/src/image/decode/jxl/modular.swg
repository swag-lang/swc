//! Format: JPEG XL modular reversible color and explicit palette transforms.
//! Role: Selects prediction trees, reconstructs integer planes, and reverses the component transform.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal const ChannelTiers:    [4] Tier = [{3, 0}, {6, 8}, {10, 72}, {13, 1096}]
internal const RctTiers:        [4] Tier = [{0, 6}, {2, 0}, {4, 2}, {6, 10}]
internal const PaletteChannels: [4] Tier = [{0, 1}, {0, 3}, {0, 4}, {13, 1}]
internal const PaletteSizes:    [4] Tier = [{8, 0}, {10, 256}, {12, 1280}, {16, 5376}]
internal const DeltaSizes:      [4] Tier = [{0, 0}, {8, 1}, {10, 257}, {16, 1281}]

internal func selectGroupTree(input: *BitInput, shared: *const ResidualPlan, local: *ResidualPlan, usesShared: bool, samples: u64)->*const ResidualPlan fail
    where result from shared or local
{
    if usesShared
    {
        if not shared.nodes.count
        {
            fail InvalidFormatError{"JPEG XL group is missing its shared prediction tree"}
        }

        return shared
    }

    deref local = #move try readPredictionPlan(input, Math.min(1024 + samples, 1_u64 << 20), samples >= 16_384)
    return local
}

// Preceding planes of the same size, nearest first.
internal alias ReferencePlanes = [(PropertyCount - 16) / 4] maybe [*] const s32

// `T` holds the sums that the samples of the plane can reach.
internal struct Neighbors!{T}
{
    left, top, diagonal, ahead, behind, nextAhead, above: T
}

#[Swag.Inline]
func gradient!{T}(n: *const Neighbors!{T})->T
{
    return Math.clamp(n.left + n.top - n.diagonal, Math.min(n.left, n.top), Math.max(n.left, n.top))
}

internal func predict!{T}(n: *const Neighbors!{T}, mode: u32)->T
{
    switch mode
    {
    case 1:  return n.left
    case 2:  return n.top
    case 3:  return (n.left + n.top) / 2
    case 4:  return Math.abs(n.top - n.diagonal) < Math.abs(n.left - n.diagonal) ? n.left : n.top
    case 5:  return gradient!{T}(n)
    case 7:  return n.ahead
    case 8:  return n.diagonal
    case 9:  return n.behind
    case 10: return (n.left + n.diagonal) / 2
    case 11: return (n.diagonal + n.top) / 2
    case 12: return (n.top + n.ahead) / 2
    case 13: return (6 * n.top - 2 * n.above + 7 * n.left + n.behind + n.nextAhead + 3 * n.ahead + 8) / 16
    default: return 0
    }
}

func readGradientPlane!{Fused: bool}(input: *BitInput, coding: *const EntropyCode, run: *ResidualRun, samples: [..] s32, width, height, context, capacity: u32, table: [*] const u32) fail
{
    let pixels = samples.buffer
    for y in height
    {
        let row      = pixels + y * width
        let previous = y ? row - width : row
        var left     = y ? previous[0] : 0_s32
        var diagonal = left
        for x in width
        {
            let top = y ? previous[x] : left
            var delta: s32
            if Fused and not run.left
            {
                let literal = table[input.peek(FusedLiteralBits)]
                if literal
                {
                    try input.skip((literal >> 1) & 31)
                    delta = unzigzag(run.emit(literal >> 6))
                }
                else
                {
                    delta = try run.read(input, coding, context, capacity)
                }
            }
            else
            {
                delta = try run.read(input, coding, context, capacity)
            }

            let guess = Math.clamp(left + top - diagonal, Math.min(left, top), Math.max(left, top))

            // Along the first row the gradient reduces to the left sample.
            let sample = cast(s64, y ? guess : left) + delta
            if sample < -0x100000 or sample > 0x100000
            {
                fail InvalidFormatError{"JPEG XL modular prediction exceeds the sample range"}
            }

            left     = cast(s32, sample)
            row[x]   = left
            diagonal = top
        }
    }
}

// A tree that only splits on the unbounded gradient needs no other neighborhood properties.
func readGradientContexts(input: *BitInput, plan: *const ResidualPlan, run: *ResidualRun, samples: [..] s32, width, height: u32, properties: *[PropertyCount] s32) fail
{
    const Low  = -384_s32
    const Size = 768_u32
    var contexts: [Size] u32
    for i in Size
    {
        (deref properties)[9] = Low + cast(s32, i)
        contexts[i] = predictionFor(plan, properties).context
    }

    let pixels = samples.buffer
    for y in height
    {
        let row      = pixels + y * width
        let previous = y ? row - width : row
        var left     = y ? previous[0] : 0_s32
        var diagonal = left
        for x in width
        {
            let top = y ? previous[x] : left
            let raw = y ? left + top - diagonal : left
            var context: u32
            if raw >= Low and raw < Low + cast(s32, Size)
            {
                let position = cast(u32, raw - Low)
                context = contexts[position]
            }
            else
            {
                (deref properties)[9] = raw
                context = predictionFor(plan, properties).context
            }

            let delta  = unzigzag(try readValue(input, ref plan.coding, ref run.state, context))
            let guess  = Math.clamp(raw, Math.min(left, top), Math.max(left, top))
            let sample = cast(s64, guess) + delta
            if sample < -0x100000 or sample > 0x100000
            {
                fail InvalidFormatError{"JPEG XL modular prediction exceeds the sample range"}
            }

            left     = cast(s32, sample)
            row[x]   = left
            diagonal = top
        }
    }
}

// A weighted-only tree selects a context from the predictor's existing error.
func readWeightedContexts(input: *BitInput, plan: *const ResidualPlan, run: *ResidualRun, samples: [..] s32, width, height: u32, weights: *const Weights, properties: *[PropertyCount] s32) fail
{
    const Low  = -384_s32
    const Size = 768_u32
    var contexts: [Size] u32
    for i in Size
    {
        (deref properties)[15] = Low + cast(s32, i)
        contexts[i] = predictionFor(plan, properties).context
    }

    var state: WeightedRows
    state.reset(width)
    let pixels   = samples.buffer
    let useAbove = weights.coefficients[5] != 0
    var error: s32
    for y in height
    {
        let row      = pixels + y * width
        let previous = y ? row - width : row
        var left     = y ? previous[0] : 0_s32
        var diagonal = left
        for x in width
        {
            let top    = y ? previous[x] : left
            let ahead  = y and x + 1 < width ? previous[x + 1] : top
            let above  = useAbove and y > 1 ? (previous - width)[x] : top
            let nearby = Neighbors!{s32}{left: left, top: top, diagonal: y ? diagonal : left, ahead: ahead, above: above}
            let guess  = try state.predict(weights, ref nearby, x, width, ref error)
            var context: u32
            if error >= Low and error < Low + cast(s32, Size)
            {
                let position = cast(u32, error - Low)
                context = contexts[position]
            }
            else
            {
                (deref properties)[15] = error
                context = predictionFor(plan, properties).context
            }

            let delta  = unzigzag(try readValue(input, ref plan.coding, ref run.state, context))
            let sample = cast(s64, guess) + delta
            if sample < -0x100000 or sample > 0x100000
            {
                fail InvalidFormatError{"JPEG XL modular prediction exceeds the sample range"}
            }

            left     = cast(s32, sample)
            row[x]   = left
            diagonal = top
            state.accept(x, left)
        }

        state.next()
    }
}

internal func readPlane(input: *BitInput, plan: *const ResidualPlan, run: *ResidualRun, samples: [..] s32, width, height, channel, groupIndex, capacity: u32, weights: *const Weights, references: *const ReferencePlanes, wide: bool) fail
{
    var properties: [PropertyCount] s32
    properties[0] = cast(s32, channel)
    properties[1] = cast(s32, groupIndex)

    // A small plane may see a large shared tree. Preparing it must not cost more than reading the samples.
    let area     = cast(u64, width) * height
    let flattens = plan.nodes.count <= area
    let tree     = flattens ? plan.flatten(properties[0], properties[1]) :
                   PlaneTree{spatial: plan.spatial, weighted: plan.weighted, references: plan.references}
    if wide
    {
        if tree.weighted
        {
            try readTreePlane!{true, WideWeightedRows, s64}(input, plan, ref tree, run, samples, width, height, capacity, weights, references, ref properties)
        }
        else
        {
            try readTreePlane!{false, WideWeightedRows, s64}(input, plan, ref tree, run, samples, width, height, capacity, weights, references, ref properties)
        }

        return
    }

    if tree.spatial and not plan.coding.lzSymbol and area >= 4096
    {
        if tree.simpleGradient
        {
            try readGradientContexts(input, plan, run, samples, width, height, ref properties)
            return
        }

        if tree.simpleWeighted
        {
            try readWeightedContexts(input, plan, run, samples, width, height, weights, ref properties)
            return
        }
    }

    let defaultNode = predictionFor(plan, ref properties)
    if not tree.spatial and
       not tree.weighted and
       defaultNode.predictor == 5 and
       not defaultNode.offset and
       defaultNode.multiplier == 1
    {
        if plan.fused.count
        {
            let cluster = plan.coding.contexts[defaultNode.context]
            try readGradientPlane!{true}(input, ref plan.coding, run, samples, width, height, defaultNode.context,
                                         capacity, plan.fused[cluster].storage())
        }
        else
        {
            const Empty: [1] u32 = [0]
            try readGradientPlane!{false}(input, ref plan.coding, run, samples, width, height, defaultNode.context, capacity, Empty.buffer)
        }

        return
    }

    if tree.weighted
    {
        try readTreePlane!{true, WeightedRows, s32}(input, plan, ref tree, run, samples, width, height, capacity, weights, references, ref properties)
    }
    else
    {
        try readTreePlane!{false, WeightedRows, s32}(input, plan, ref tree, run, samples, width, height, capacity, weights, references, ref properties)
    }
}

// Narrows a property. The reference decoder also keeps the low bits of those of 32-bit samples.
#[Swag.Inline]
func narrow!{T}(value: T)->s32 => cast #wrap(s32, value)

// Stores a reconstructed sample. Narrow samples keep room for the sums of the predictors, while
// samples of up to 32 bits are predicted in wider integers and wrap.
#[Swag.Inline]
internal func checkedSample!{T}(sample: s64)->s32 fail
{
    #static if #typeof(T) == s32
    {
        if sample < -0x100000 or sample > 0x100000
        {
            fail InvalidFormatError{"JPEG XL modular prediction exceeds the sample range"}
        }
    }

    return cast #wrap(s32, sample)
}

// Reads a plane whose prediction depends on the neighborhood of each sample.
func readTreePlane!{Weighted: bool, Rows, T}(input: *BitInput, plan: *const ResidualPlan, tree: *const PlaneTree, run: *ResidualRun, samples: [..] s32, width, height, capacity: u32, weights: *const Weights, references: *const ReferencePlanes, properties: *[PropertyCount] s32) fail
{
    var state: Rows
    #static if Weighted
    {
        state.reset(width)
    }

    let nodes  = plan.nodes.storage()
    let flat   = tree.nodes.storage()
    let single = predictionFor(plan, properties)
    let pixels = samples.buffer
    let values = (deref properties).buffer
    for y in height
    {
        let row      = pixels + y * width
        let previous = y ? row - width : row
        values[2] = cast(s32, y)
        values[9] = 0
        for x in width
        {
            let left         = cast(T, x ? row[x - 1] : (y ? previous[x] : 0_s32))
            let top          = y ? cast(T, previous[x]) : left
            let diagonal     = x and y ? cast(T, previous[x - 1]) : left
            let ahead        = x + 1 < width and y ? cast(T, previous[x + 1]) : top
            let behind       = x > 1 ? cast(T, row[x - 2]) : left
            let nextAhead    = x + 2 < width and y ? cast(T, previous[x + 2]) : ahead
            let above        = y > 1 ? cast(T, (previous - width)[x]) : top
            let neighborhood = Neighbors!{T}{left, top, diagonal, ahead, behind, nextAhead, above}
            var weighted: T
            #static if Weighted
            {
                weighted = try state.predict(weights, ref neighborhood, x, width, ref values[15])
            }

            var node: *const PredictionNode = single
            if tree.spatial
            {
                values[3]  = cast(s32, x)
                values[4]  = narrow!{T}(Math.abs(top))
                values[5]  = narrow!{T}(Math.abs(left))
                values[6]  = narrow!{T}(top)
                values[7]  = narrow!{T}(left)
                values[8]  = narrow!{T}(left - values[9])
                values[9]  = narrow!{T}(left + top - diagonal)
                values[10] = narrow!{T}(left - diagonal)
                values[11] = narrow!{T}(diagonal - top)
                values[12] = narrow!{T}(top - ahead)
                values[13] = narrow!{T}(top - above)
                values[14] = narrow!{T}(left - behind)
                for c in tree.references
                {
                    let reference = (deref references)[c]
                    if reference
                    {
                        let offset    = 16 + 4 * c
                        let position  = y * width + x
                        let value     = cast(T, reference[position])
                        let west      = cast(T, x ? reference[position - 1] : 0_s32)
                        let north     = y ? cast(T, reference[position - width]) : west
                        let northWest = x and y ? cast(T, reference[position - width - 1]) : west
                        let nearby    = Neighbors!{T}{left: west, top: north, diagonal: northWest}
                        let delta     = value - gradient!{T}(ref nearby)
                        values[offset]     = narrow!{T}(Math.abs(value))
                        values[offset + 1] = narrow!{T}(value)
                        values[offset + 2] = narrow!{T}(Math.abs(delta))
                        values[offset + 3] = narrow!{T}(delta)
                    }
                }

                node = tree.nodes.count ? nodes + predictionIn(flat, properties) : predictionFor(plan, properties)
            }

            let delta  = try run.read(input, ref plan.coding, node.context, capacity)
            let guess  = node.predictor == 6 ? weighted : predict!{T}(ref neighborhood, node.predictor)
            let sample = cast(s64, guess) + node.offset + cast(s64, delta) * node.multiplier
            #static if #typeof(T) == s32
            {
                if sample < -0x100000 or sample > 0x100000
                {
                    fail InvalidFormatError{"JPEG XL modular prediction exceeds the sample range"}
                }
            }

            row[x] = cast #wrap(s32, sample)
            #static if Weighted
            {
                state.accept(x, row[x])
            }
        }

        #static if Weighted
        {
            state.next()
        }
    }
}

// Reverses one component transform. Damaged chains of transforms can leave the sample range, so the sums wrap.
internal func reverseColor(first, second, third: *Array!{s32}, value: u32, area: u64)
    where first keeps second
    where first keeps third
    where second keeps first
    where second keeps third
    where third keeps first
    where third keeps second
{
    let a    = first.storage()
    let b    = second.storage()
    let c    = third.storage()
    let mode = value % 7
    if mode == 6
    {
        for i in area
        {
            let partial = a[i] - #wrap (c[i] >> 1)
            let blue    = partial - #wrap (b[i] >> 1)
            let red     = blue + #wrap b[i]
            b[i] = partial + #wrap c[i]
            a[i] = red
            c[i] = blue
        }
    }
    else if mode
    {
        let addsThird  = mode & 1
        let addsSecond = mode >> 1
        for i in area
        {
            let sample = a[i]
            if addsThird
            {
                c[i] = c[i] + #wrap sample
            }

            if addsSecond
            {
                b[i] = b[i] + #wrap (addsSecond == 1 ? sample : (sample + #wrap c[i]) >> 1)
            }
        }
    }

    let permutation = value / 7
    if permutation
    {
        var channels: [3] Array!{s32}
        channels[permutation % 3]                         = #move deref first
        channels[(permutation + 1 + permutation / 3) % 3] = #move deref second
        channels[(permutation + 2 - permutation / 3) % 3] = #move deref third
        deref first                                       = #move channels[0]
        deref second                                      = #move channels[1]
        deref third                                       = #move channels[2]
    }
}
