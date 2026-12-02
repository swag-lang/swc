//! Format: JPEG XL modular reversible color and explicit palette transforms.
//! Role: Reads transform parameters and reconstructs display samples from modular planes.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

const ChannelTiers: [4] Tier = [{3, 0}, {6, 8}, {10, 72}, {13, 1096}]
const RctTiers: [4] Tier = [{0, 6}, {2, 0}, {4, 2}, {6, 10}]
const PaletteChannels: [4] Tier = [{0, 1}, {0, 3}, {0, 4}, {13, 1}]
const PaletteSizes: [4] Tier = [{8, 0}, {10, 256}, {12, 1280}, {16, 5376}]
const DeltaSizes: [4] Tier = [{0, 0}, {8, 1}, {10, 257}, {16, 1281}]

enum TransformKind
{
    None
    Color
    Palette
}

struct ModularTransform
{
    kind: TransformKind
    first, count, value: u32
    weights: Weights
}

func readGroupHeader(input: *BitInput, channels: u32)->ModularTransform fail
{
    try input.ensure(1, 1)  // Shared prediction tree.
    let weights = try readWeights(input)
    let transforms = try input.read(2)
    if not transforms
    {
        return {weights: weights}
    }
    if transforms != 1
    {
        fail UnsupportedFormatError{"JPEG XL group uses several modular transforms"}
    }

    let kind = try input.read(2)
    if kind > 1
    {
        fail UnsupportedFormatError{"JPEG XL group uses a modular squeeze transform"}
    }
    let first = try input.tier(ChannelTiers)
    if kind == 0
    {
        let type = try input.tier(RctTiers)
        if first + 3 > channels or type >= 42
        {
            fail InvalidFormatError{"JPEG XL reversible color transform is invalid"}
        }
        return {.Color, first, 3, type, weights}
    }

    let count = try input.tier(PaletteChannels)
    let colors = try input.tier(PaletteSizes)
    let deltas = try input.tier(DeltaSizes)
    let predictor = try input.read(4)
    if first + count > channels or not colors or predictor >= 14
    {
        fail InvalidFormatError{"JPEG XL palette transform is invalid"}
    }
    if deltas
    {
        fail UnsupportedFormatError{"JPEG XL supports explicit palettes without delta entries"}
    }
    return {.Palette, first, count, colors, weights}
}

struct Neighbors
{
    left, top, diagonal, ahead, behind, nextAhead, above: s32
}

#[Swag.Inline]
func gradient(n: Neighbors)->s32
{
    return Math.clamp(n.left + n.top - n.diagonal, Math.min(n.left, n.top), Math.max(n.left, n.top))
}

func predict(n: Neighbors, mode: u32)->s32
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

func readGradientPlane(input: *BitInput, coding: const *EntropyCode, run: *ResidualRun, samples: [..] s32,
                       width, height, context, capacity: u32) fail
{
    let pixels = samples.buffer
    for y in height
    {
        let row = pixels + y * width
        let previous = y ? row - width : row
        var left = y ? previous[0] : 0_s32
        var diagonal = left
        for x in width
        {
            let top = y ? previous[x] : left
            let delta = try run.read(input, coding, context, capacity)
            let guess = Math.clamp(left + top - diagonal, Math.min(left, top), Math.max(left, top))
            // Along the first row the gradient reduces to the left sample.
            let sample = cast(s64, y ? guess : left) + delta
            if sample < -0x100000 or sample > 0x100000
            {
                fail InvalidFormatError{"JPEG XL modular prediction exceeds the sample range"}
            }
            left = cast(s32, sample)
            row[x] = left
            diagonal = top
        }
    }
}

func readPlane(input: *BitInput, plan: const *ResidualPlan, run: *ResidualRun, samples: [..] s32,
               width, height, channel, groupIndex, capacity: u32, weights: const *Weights,
               references: const *[4] (const [*] s32?)) fail
{
    var properties: [PropertyCount] s32
    properties[0] = cast(s32, channel)
    properties[1] = cast(s32, groupIndex)
    let defaultNode = predictionFor(plan, &properties)
    if not plan.spatial and not plan.weighted and defaultNode.predictor == 5 and not defaultNode.offset and defaultNode.multiplier == 1
    {
        try readGradientPlane(input, &plan.coding, run, samples, width, height, defaultNode.context, capacity)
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
        let row = pixels + y * width
        let previous = y ? row - width : row
        properties[2] = cast(s32, y)
        properties[9] = 0
        for x in width
        {
            let left = x ? row[x - 1] : (y ? previous[x] : 0_s32)
            let top = y ? previous[x] : left
            let diagonal = x and y ? previous[x - 1] : left
            let ahead = x + 1 < width and y ? previous[x + 1] : top
            let behind = x > 1 ? row[x - 2] : left
            let nextAhead = x + 2 < width and y ? previous[x + 2] : ahead
            let above = y > 1 ? (previous - width)[x] : top
            let neighborhood = Neighbors{left, top, diagonal, ahead, behind, nextAhead, above}
            let weighted = plan.weighted ? try state.predict(weights, neighborhood, x, width, &properties[15]) : 0_s32
            var node = defaultNode
            if plan.spatial
            {
                properties[3] = cast(s32, x)
                properties[4] = Math.abs(top)
                properties[5] = Math.abs(left)
                properties[6] = top
                properties[7] = left
                properties[8] = left - properties[9]
                properties[9] = left + top - diagonal
                properties[10] = left - diagonal
                properties[11] = diagonal - top
                properties[12] = top - ahead
                properties[13] = top - above
                properties[14] = left - behind
                for c in plan.references
                {
                    let reference = references[][c]
                    if reference
                    {
                        let offset = 16 + 4 * c
                        let position = y * width + x
                        let value = reference[position]
                        let west = x ? reference[position - 1] : 0_s32
                        let north = y ? reference[position - width] : west
                        let northWest = x and y ? reference[position - width - 1] : west
                        let delta = residual(value, west, north, northWest)
                        properties[offset] = Math.abs(value)
                        properties[offset + 1] = value
                        properties[offset + 2] = Math.abs(delta)
                        properties[offset + 3] = delta
                    }
                }
                node = predictionFor(plan, &properties)
            }
            let delta = try run.read(input, &plan.coding, node.context, capacity)
            let guess = node.predictor == 6 ? weighted : predict(neighborhood, node.predictor)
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
    let a = planes[][first].storage()
    let b = planes[][first + 1].storage()
    let c = planes[][first + 2].storage()
    let mode = transform.value % 7
    if mode == 6
    {
        for i in area
        {
            let partial = a[i] - (c[i] >> 1)
            let blue = partial - (b[i] >> 1)
            let red = blue + b[i]
            b[i] = partial + c[i]
            a[i] = red
            c[i] = blue
        }
    }
    else if mode
    {
        let third = mode & 1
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
            channels[c] = #move planes[][first + c]
        }
        planes[][first + permutation % 3] = #move channels[0]
        planes[][first + (permutation + 1 + permutation / 3) % 3] = #move channels[1]
        planes[][first + (permutation + 2 - permutation / 3) % 3] = #move channels[2]
    }
}

struct SampleLayout
{
    channels, depth, alphaDepth: u32
    wide: bool
}

#[Swag.Inline]
func(T) toDisplay(sample: s32, maximum: u32)->T fail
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

func(T) writeGroupPixels(image: *Image, planes: const *[5] Array!{s32}, transform: ModularTransform,
                         left, top, width, height: u32, layout: SampleLayout, shared: const [..] s32) fail
{
    let data = image.pixels.storage()
    let stride = cast(u64, image.rowStride)
    let channels = layout.channels
    let palette = transform.kind == .Palette
    var maximum: [4] u32
    for c in channels
    {
        let depth = layout.alphaDepth and c + 1 == channels ? layout.alphaDepth : layout.depth
        maximum[c] = (1_u32 << depth) - 1
    }
    for y in height
    {
        let offset = cast(u64, cast(u32, image.height) - 1 - top - y) * stride + cast(u64, left) * channels * #sizeof(T)
        let row = cast([*] T, data + offset)
        let base = y * width
        for c in channels
        {
            if palette and c >= transform.first and c < transform.first + transform.count
            {
                let indices = planes[][1 + transform.first].storage() + base
                let table = shared.count ? shared.buffer : planes[][0].storage()
                let colors = table + (c - transform.first) * transform.value
                for x in width
                {
                    let index = cast(u32, indices[x])
                    if index >= transform.value
                    {
                        fail UnsupportedFormatError{"JPEG XL palette index uses an implicit entry"}
                    }
                    row[x * channels + c] = try toDisplay!{T}(colors[index], maximum[c])
                }
            }
            else
            {
                let channel = not palette ? c : (c < transform.first ? c + 1 : c + 2 - transform.count)
                let source = planes[][channel].storage() + base
                for x in width
                {
                    row[x * channels + c] = try toDisplay!{T}(source[x], maximum[c])
                }
            }
        }
    }
}

func readGroup(input: *BitInput, plan: const *ResidualPlan, image: *Image, transform: ModularTransform,
               left, top, width, height: u32, layout: SampleLayout, groupIndex: u32,
               after: ModularTransform = {}, shared: const [..] s32 = []) fail
{
    let channels = layout.channels
    let palette = transform.kind == .Palette
    let count = palette ? channels + 2 - transform.count : channels
    let area = width * height
    let inherited = cast(u32, shared.count != 0)
    let paletteSamples = palette and not inherited ? transform.count * transform.value : 0_u32
    let capacity = area * (count - cast(u32, palette)) + paletteSamples
    var run = ResidualRun{state: try beginEntropy(input, &plan.coding)}
    run.init(&plan.coding, capacity, paletteSamples ? Math.max(width, transform.value) : width)
    var planes: [5] Array!{s32}

    for plane in inherited until count
    {
        let metadata = palette and not plane
        let w = metadata ? transform.value : width
        let h = metadata ? transform.count : height
        planes[plane].reserve(cast(u64, w) * h)
        planes[plane].count = cast(u64, w) * h
        var references: [4] (const [*] s32?)
        let first = cast(u32, palette)
        if plane > first
        {
            for i in Math.min(plan.references, plane - first)
            {
                references[i] = planes[plane - 1 - i].storage()
            }
        }
        try readPlane(input, plan, &run, planes[plane].toSlice(), w, h, plane - inherited, groupIndex, capacity, &transform.weights, &references)
    }
    try finishEntropy(run.state, &plan.coding)
    try input.align()
    if (input.offset >> 3) != input.source.count
    {
        fail InvalidFormatError{"JPEG XL modular group has unexpected trailing bytes"}
    }

    if transform.kind == .Color
    {
        reverseColor(&planes, transform, area)
    }
    if after.kind == .Color
    {
        reverseColor(&planes, after, area)
    }
    if layout.wide
    {
        try writeGroupPixels!{u16}(image, &planes, transform, left, top, width, height, layout, shared)
    }
    else
    {
        try writeGroupPixels!{u8}(image, &planes, transform, left, top, width, height, layout, shared)
    }
}

func readGlobalPalette(input: *BitInput, plan: const *ResidualPlan, transform: ModularTransform)->Array!{s32} fail
{
    var result: Array!{s32}
    let count = transform.count * transform.value
    result.reserve(count)
    result.count = count
    var run = ResidualRun{state: try beginEntropy(input, &plan.coding)}
    run.init(&plan.coding, count, transform.value)
    var references: [4] (const [*] s32?)
    try readPlane(input, plan, &run, result.toSlice(), transform.value, transform.count, 0, 0,
                  count, &transform.weights, &references)
    try finishEntropy(run.state, &plan.coding)
    return #move result
}
