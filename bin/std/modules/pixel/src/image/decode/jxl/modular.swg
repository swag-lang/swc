//! Format: JPEG XL modular reversible color and explicit palette transforms.
//! Role: Reads transform parameters and reconstructs display samples from modular planes.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal const ChannelTiers: [4] Tier = [{3, 0}, {6, 8}, {10, 72}, {13, 1096}]
const RctTiers:              [4] Tier = [{0, 6}, {2, 0}, {4, 2}, {6, 10}]
const PaletteChannels:       [4] Tier = [{0, 1}, {0, 3}, {0, 4}, {13, 1}]
internal const PaletteSizes: [4] Tier = [{8, 0}, {10, 256}, {12, 1280}, {16, 5376}]
const DeltaSizes:            [4] Tier = [{0, 0}, {8, 1}, {10, 257}, {16, 1281}]

enum TransformKind
{
    None
    Color
    Palette
}

internal struct ModularTransform
{
    kind: TransformKind
    first, count, value: u32
    deltas, predictor:   u32
}

const MaximumColorTransforms = 16

internal struct GroupTransforms
{
    palette:    ModularTransform
    colors:     [MaximumColorTransforms] ModularTransform
    beforePalette, colorCount: u32
    weights:    Weights
    sharedTree: bool
    squeezes:   Array!{SqueezeStep}
}

internal func readGroupHeader(input: *BitInput, channels: u32, width = 0_u32, height = 0_u32)->GroupTransforms fail
{
    const CountTiers: [4] Tier = [{0, 0}, {0, 1}, {4, 2}, {8, 18}]
    let sharesTree = try input.read(1) != 0
    var result     = GroupTransforms{weights: try readWeights(input), sharedTree: sharesTree}
    let transforms = try input.tier(CountTiers)
    if transforms > MaximumColorTransforms
    {
        fail UnsupportedFormatError{"JPEG XL group exceeds its supported transform count"}
    }

    var planes = channels
    for operation in transforms
    {
        let kind = try input.read(2)
        if kind == 2
        {
            if not width or
               not height or
               result.palette.kind == .Palette or
               result.squeezes.count or
               operation + 1 != transforms
            {
                fail UnsupportedFormatError{"JPEG XL squeeze requires a single group followed by no transforms"}
            }

            result.squeezes = try readSqueezes(input, width, height, planes)
            continue
        }

        if kind == 3
        {
            fail InvalidFormatError{"JPEG XL group declares a reserved modular transform"}
        }

        let first = try input.tier(ChannelTiers)
        if kind == 0
        {
            let type = try input.tier(RctTiers)
            if first + 3 > planes or (not first and result.palette.kind == .Palette) or type >= 42
            {
                fail InvalidFormatError{"JPEG XL reversible color transform is invalid"}
            }

            result.colors[result.colorCount] = {.Color, first, 3, type}
            result.colorCount += 1
            continue
        }

        let count     = try input.tier(PaletteChannels)
        let colors    = try input.tier(PaletteSizes)
        let deltas    = try input.tier(DeltaSizes)
        let predictor = try input.read(4)
        if first + count > planes or not count or not (colors + deltas) or predictor >= 14
        {
            fail InvalidFormatError{"JPEG XL palette transform is invalid"}
        }

        if result.palette.kind == .Palette
        {
            fail UnsupportedFormatError{"JPEG XL group uses several palette transforms"}
        }

        result.palette       = {.Palette, first, count, colors + deltas, deltas, predictor}
        result.beforePalette = result.colorCount
        planes               = planes + 2 - count
    }

    return result
}

internal func selectGroupTree(input: *BitInput, shared: *const ResidualPlan, local: *ResidualPlan, usesShared, large: bool)->*const ResidualPlan fail
{
    if usesShared
    {
        if not shared.nodes.count
        {
            fail InvalidFormatError{"JPEG XL group is missing its shared prediction tree"}
        }

        return shared
    }

    deref local = #move try readPredictionPlan(input, large)
    return local
}

internal func combineTransforms(sharedTransforms, local: *const GroupTransforms)->GroupTransforms fail
{
    var result = deref sharedTransforms
    result.weights = local.weights
    let inherited = sharedTransforms.palette.kind == .Palette
    if local.palette.kind == .Palette
    {
        if inherited
        {
            fail UnsupportedFormatError{"JPEG XL group uses both a shared and a local palette"}
        }

        result.palette       = local.palette
        result.beforePalette = sharedTransforms.colorCount + local.beforePalette
    }

    if result.colorCount + local.colorCount > MaximumColorTransforms
    {
        fail UnsupportedFormatError{"JPEG XL combined group exceeds its supported transform count"}
    }

    for i in local.colorCount
    {
        var operation = local.colors[i]
        operation.first   += cast(u32, inherited)
        result.colors[result.colorCount] = operation
        result.colorCount += 1
    }

    return result
}

internal struct Neighbors
{
    left, top, diagonal, ahead, behind, nextAhead, above: s32
}

#[Swag.Inline]
func gradient(n: Neighbors)->s32
{
    return Math.clamp(n.left + n.top - n.diagonal, Math.min(n.left, n.top), Math.max(n.left, n.top))
}

internal func predict(n: Neighbors, mode: u32)->s32
{
    switch mode
    {
    case 1:  return n.left
    case 2:  return n.top
    case 3:  return (n.left + n.top) / 2
    case 4:  return Math.abs(n.top - n.diagonal) < Math.abs(n.left - n.diagonal) ? n.left : n.top
    case 5:  return gradient(n)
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
            let nearby = Neighbors{left: left, top: top, diagonal: y ? diagonal : left, ahead: ahead, above: above}
            let guess  = try state.predict(weights, nearby, x, width, ref error)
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

internal func readPlane(input: *BitInput, plan: *const ResidualPlan, run: *ResidualRun, samples: [..] s32, width, height, channel, groupIndex, capacity: u32, weights: *const Weights, references: *const ([4] maybe [*] const s32)) fail
{
    var properties: [PropertyCount] s32
    properties[0] = cast(s32, channel)
    properties[1] = cast(s32, groupIndex)
    if plan.simpleGradient and
       not plan.coding.lzSymbol and
       (plan.propertyMask & ~3_u64) == (1_u64 << 9) and
       width * height >= 4096
    {
        try readGradientContexts(input, plan, run, samples, width, height, ref properties)
        return
    }

    if plan.simpleWeighted and
       not plan.coding.lzSymbol and
       (plan.propertyMask & ~3_u64) == (1_u64 << 15) and
       width * height >= 4096
    {
        try readWeightedContexts(input, plan, run, samples, width, height, weights, ref properties)
        return
    }

    let defaultNode = predictionFor(plan, ref properties)
    if not plan.spatial and
       not plan.weighted and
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

    var state: WeightedRows
    if plan.weighted
    {
        state.reset(width)
    }

    let pixels = samples.buffer
    for y in height
    {
        let row      = pixels + y * width
        let previous = y ? row - width : row
        properties[2] = cast(s32, y)
        properties[9] = 0
        for x in width
        {
            let left         = x ? row[x - 1] : (y ? previous[x] : 0_s32)
            let top          = y ? previous[x] : left
            let diagonal     = x and y ? previous[x - 1] : left
            let ahead        = x + 1 < width and y ? previous[x + 1] : top
            let behind       = x > 1 ? row[x - 2] : left
            let nextAhead    = x + 2 < width and y ? previous[x + 2] : ahead
            let above        = y > 1 ? (previous - width)[x] : top
            let neighborhood = Neighbors{left, top, diagonal, ahead, behind, nextAhead, above}
            let weighted     = plan.weighted ? try state.predict(weights, neighborhood, x, width, ref properties[15]) : 0_s32
            var node         = defaultNode
            if plan.spatial
            {
                properties[3]  = cast(s32, x)
                properties[4]  = Math.abs(top)
                properties[5]  = Math.abs(left)
                properties[6]  = top
                properties[7]  = left
                properties[8]  = left - properties[9]
                properties[9]  = left + top - diagonal
                properties[10] = left - diagonal
                properties[11] = diagonal - top
                properties[12] = top - ahead
                properties[13] = top - above
                properties[14] = left - behind
                for c in plan.references
                {
                    let reference = (deref references)[c]
                    if reference
                    {
                        let offset    = 16 + 4 * c
                        let position  = y * width + x
                        let value     = reference[position]
                        let west      = x ? reference[position - 1] : 0_s32
                        let north     = y ? reference[position - width] : west
                        let northWest = x and y ? reference[position - width - 1] : west
                        let delta     = residual(value, west, north, northWest)
                        properties[offset]     = Math.abs(value)
                        properties[offset + 1] = value
                        properties[offset + 2] = Math.abs(delta)
                        properties[offset + 3] = delta
                    }
                }

                node = predictionFor(plan, ref properties)
            }

            let delta  = try run.read(input, ref plan.coding, node.context, capacity)
            let guess  = node.predictor == 6 ? weighted : predict(neighborhood, node.predictor)
            let sample = cast(s64, guess) + node.offset + cast(s64, delta) * node.multiplier
            if sample < -0x100000 or sample > 0x100000
            {
                fail InvalidFormatError{"JPEG XL modular prediction exceeds the sample range"}
            }

            row[x] = cast(s32, sample)
            if plan.weighted
            {
                state.accept(x, row[x])
            }
        }

        if plan.weighted
        {
            state.next()
        }
    }
}

func reverseColor(planes: *[5] Array!{s32}, transform: ModularTransform, area: u32)
{
    let first = transform.first
    let a     = (deref planes)[first].storage()
    let b     = (deref planes)[first + 1].storage()
    let c     = (deref planes)[first + 2].storage()
    let mode  = transform.value % 7
    if mode == 6
    {
        for i in area
        {
            let partial = a[i] - (c[i] >> 1)
            let blue    = partial - (b[i] >> 1)
            let red     = blue + b[i]
            b[i] = partial + c[i]
            a[i] = red
            c[i] = blue
        }
    }
    else if mode
    {
        let third  = mode & 1
        let second = mode >> 1
        for i in area
        {
            let firstSample = a[i]
            if third
            {
                c[i] += firstSample
            }

            if second
            {
                b[i] += second == 1 ? firstSample : (firstSample + c[i]) >> 1
            }
        }
    }

    let permutation = transform.value / 7
    if permutation
    {
        var channels: [3] Array!{s32}
        for c in 3_u32
        {
            channels[c] = #move (deref planes)[first + c]
        }

        (deref planes)[first + permutation % 3] = #move channels[0]
        (deref planes)[first + (permutation + 1 + permutation / 3) % 3] = #move channels[1]
        (deref planes)[first + (permutation + 2 - permutation / 3) % 3] = #move channels[2]
    }
}

internal struct SampleLayout
{
    channels, depth, alphaDepth: u32
    wide: bool
}

#[Swag.Inline]
func toDisplay!{T}(sample: s32, maximum: u32)->T fail
{
    let value = cast(u32, sample)
    if value > maximum
    {
        fail InvalidFormatError{"JPEG XL display sample is outside its bit depth"}
    }

    const Full = (1_u32 << (8 * #sizeof(T))) - 1
    if maximum == Full
    {
        return cast(T, value)
    }

    return cast(T, (value * Full + (maximum >> 1)) / maximum)
}

internal func writeGroupPixels!{T}(image: *Image, planes: *const ([5] Array!{s32}), transform: ModularTransform, left, top, width, height: u32, layout: SampleLayout, shared: [..] const s32) fail
{
    let data     = image.pixels.storage()
    let stride   = cast(u64, image.rowStride)
    let channels = layout.channels
    let palette  = transform.kind == .Palette
    var maximum: [4] u32
    for c in channels
    {
        let depth = layout.alphaDepth and c + 1 == channels ? layout.alphaDepth : layout.depth
        maximum[c] = (1_u32 << depth) - 1
    }

    for y in height
    {
        let offset = cast(u64, cast(u32, image.height) - 1 - top - y) * stride + cast(u64, left) * channels * #sizeof(T)
        let row    = cast([*] T, data + offset)
        let base   = y * width
        for c in channels
        {
            if palette and c >= transform.first and c < transform.first + transform.count
            {
                let indices = (deref planes)[1 + transform.first].storage() + base
                let table   = shared.count ? shared.buffer : (deref planes)[0].storage()
                let colors  = table + (c - transform.first) * transform.value
                for x in width
                {
                    let index = indices[x]
                    var sample: s32
                    if cast(u32, index) < transform.value
                    {
                        sample = colors[index]
                    }
                    else if transform.count == 1 and not transform.deltas and not transform.predictor
                    {
                        sample = colors[Math.clamp(index, 0_s32, cast(s32, transform.value) - 1)]
                    }
                    else
                    {
                        let entry = paletteValue(colors, index, transform.value, c - transform.first, layout.depth)
                        sample = Math.clamp(entry, 0_s32, cast(s32, maximum[c]))
                    }

                    row[x * channels + c] = try toDisplay!{T}(sample, maximum[c])
                }
            }
            else
            {
                let channel = not palette ? c : (c < transform.first ? c + 1 : c + 2 - transform.count)
                let source  = (deref planes)[channel].storage() + base
                for x in width
                {
                    row[x * channels + c] = try toDisplay!{T}(source[x], maximum[c])
                }
            }
        }
    }
}

internal func clampDisplayPlanes(planes: *[5] Array!{s32}, layout: SampleLayout)
{
    for c in layout.channels
    {
        let depth   = layout.alphaDepth and c + 1 == layout.channels ? layout.alphaDepth : layout.depth
        let maximum = cast(s32, (1_u32 << depth) - 1)
        for ref sample in (deref planes)[c]
        {
            deref sample = Math.clamp(deref sample, 0_s32, maximum)
        }
    }
}

func expandPalette(planes: *[5] Array!{s32}, palette: ModularTransform, width, height: u32, layout: SampleLayout, shared: [..] const s32, weights: *const Weights) fail
{
    let table   = shared.count ? shared.buffer : (deref planes)[0].storage()
    let indices = (deref planes)[1 + palette.first].storage()
    var restored: [5] Array!{s32}
    for c in layout.channels
    {
        if c < palette.first or c >= palette.first + palette.count
        {
            let source = c < palette.first ? c + 1 : c + 2 - palette.count
            restored[c] = #move (deref planes)[source]
            continue
        }

        let colors = table + (c - palette.first) * palette.value
        restored[c].resize(cast(u64, width) * height)
        try restorePalettePlane(restored[c].toSlice(), indices, colors, palette, width, height, c - palette.first, layout.depth, weights)
    }

    deref planes = #move restored
}

internal func undoColorRange(planes: *[5] Array!{s32}, transforms: *const GroupTransforms, first, end, area: u32)
{
    var index = end
    while index > first
    {
        index -= 1
        reverseColor(planes, transforms.colors[index], area)
    }
}

internal func readGroup(input: *BitInput, plan: *const ResidualPlan, image: *Image, transforms: *const GroupTransforms, left, top, width, height: u32, layout: SampleLayout, groupIndex: u32, shared: [..] const s32 = []) fail
{
    let channels       = layout.channels
    var transform      = transforms.palette
    let palette        = transform.kind == .Palette
    let count          = palette ? channels + 2 - transform.count : channels
    let area           = width * height
    let inherited      = cast(u32, shared.count != 0)
    let paletteSamples = palette and not inherited ? transform.count * transform.value : 0_u32
    let capacity       = area * (count - cast(u32, palette)) + paletteSamples
    var run            = ResidualRun{state: try beginEntropy(input, ref plan.coding)}
    run.init(ref plan.coding, capacity, paletteSamples ? Math.max(width, transform.value) : width)
    var planes: [5] Array!{s32}

    for plane in inherited until count
    {
        let metadata = palette and not plane
        let w        = metadata ? transform.value : width
        let h        = metadata ? transform.count : height
        planes[plane].reserve(cast(u64, w) * h)
        planes[plane].count = cast(u64, w) * h
        var references: [4] maybe [*] const s32
        let first = cast(u32, palette)
        if plane > first
        {
            for i in Math.min(plan.references, plane - first)
            {
                references[i] = planes[plane - 1 - i].storage()
            }
        }

        try readPlane(input, plan, ref run, planes[plane].toSlice(), w, h, plane - inherited, groupIndex, capacity, ref transforms.weights, ref references)
    }

    try finishEntropy(run.state, ref plan.coding)
    try input.align()
    if (input.offset >> 3) != input.source.count
    {
        fail InvalidFormatError{"JPEG XL modular group has unexpected trailing bytes"}
    }

    let preceding = palette ? transforms.beforePalette : 0_u32
    undoColorRange(ref planes, transforms, preceding, transforms.colorCount, area)
    if preceding or transform.predictor
    {
        try expandPalette(ref planes, transform, width, height, layout, shared, ref transforms.weights)
        undoColorRange(ref planes, transforms, 0, preceding, area)
        if transform.predictor or transform.deltas
        {
            clampDisplayPlanes(ref planes, layout)
        }

        transform = {}
    }

    if layout.wide
    {
        try writeGroupPixels!{u16}(image, ref planes, transform, left, top, width, height, layout, shared)
    }
    else
    {
        try writeGroupPixels!{u8}(image, ref planes, transform, left, top, width, height, layout, shared)
    }
}

internal func readGlobalPalette(input: *BitInput, plan: *const ResidualPlan, transforms: *const GroupTransforms)->Array!{s32} fail
{
    var result: Array!{s32}
    let transform = transforms.palette
    let count     = transform.count * transform.value
    result.reserve(count)
    result.count = count
    var run = ResidualRun{state: try beginEntropy(input, ref plan.coding)}
    run.init(ref plan.coding, count, transform.value)
    var references: [4] maybe [*] const s32
    try readPlane(input, plan, ref run, result.toSlice(), transform.value, transform.count, 0, 0, count, ref transforms.weights, ref references)
    try finishEntropy(run.state, ref plan.coding)
    return #move result
}
