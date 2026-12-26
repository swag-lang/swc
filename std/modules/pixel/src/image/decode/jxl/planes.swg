//! Format: JPEG XL modular images.
//! Role: Reads any arrangement of integer planes and reverses its declared transforms.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal struct ModularPlane
{
    width, height: u32
    horizontalShift, verticalShift: s32
    samples:       Array!{s32}
}

internal enum ModularStepKind
{
    Color
    Palette
    Squeeze
}

internal struct ModularStep
{
    kind:                ModularStepKind
    first, count, value: u32
    deltas, predictor:   u32
    squeezes:            Array!{SqueezeStep}
}

internal struct ModularImage
{
    planes:    Array!{ModularPlane}
    metaCount: u32     // Leading planes that hold palettes rather than pixels.
    steps:     Array!{ModularStep}
    weights:   Weights
    depth:     u32
    wide:      bool     // Samples can exceed the range of the 32-bit predictors.
}

const MaximumModularPlanes = 4096_u64

impl ModularImage
{
    internal mtd addPlane(width, height: u32, horizontalShift = 0_s32, verticalShift = 0_s32)
        where ends .planes
    {
        .planes.add({width, height, horizontalShift, verticalShift})
    }

    // Reads the group header, applies every transform to the plane layout, and returns whether the shared tree is used.
    internal mtd readLayout(input: *BitInput)->bool fail
        where ends .planes
        where ends .steps
    {
        let sharesTree = try input.read(1) != 0
        .weights = try readWeights(input)
        const CountTiers: [4] Tier = [{0, 0}, {0, 1}, {4, 2}, {8, 18}]
        let count = try input.tier(CountTiers)
        for count
        {
            switch try input.read(2)
            {
            case 0:  try .readColorStep(input)
            case 1:  try .readPaletteStep(input)
            case 2:  try .readSqueezeStep(input)
            default: fail InvalidFormatError{"JPEG XL group declares a reserved modular transform"}
            }
        }

        return sharesTree
    }

    mtd requireEqualPlanes(first, count: u32) fail
    {
        let end = cast(u64, first) + count
        if not count or end > .planes.count or (first < .metaCount and end > .metaCount)
        {
            fail InvalidFormatError{"JPEG XL transform addresses invalid planes"}
        }

        let model = ref .planes[first]
        for i in first + 1 until cast(u32, end)
        {
            let plane = ref .planes[i]
            if plane.width != model.width or
               plane.height != model.height or
               plane.horizontalShift != model.horizontalShift or
               plane.verticalShift != model.verticalShift
            {
                fail InvalidFormatError{"JPEG XL transform combines planes of different sizes"}
            }
        }
    }

    mtd readColorStep(input: *BitInput) fail
    {
        let first = try input.tier(ChannelTiers)
        let value = try input.tier(RctTiers)
        if value >= 42
        {
            fail InvalidFormatError{"JPEG XL reversible color transform is invalid"}
        }

        try .requireEqualPlanes(first, 3)
        .steps.add(ModularStep{kind: .Color, first: first, count: 3, value: value})
    }

    mtd readPaletteStep(input: *BitInput) fail
        where ends .planes
        where ends .steps
    {
        let first     = try input.tier(ChannelTiers)
        let count     = try input.tier(PaletteChannels)
        let colors    = try input.tier(PaletteSizes)
        let deltas    = try input.tier(DeltaSizes)
        let predictor = try input.read(4)
        if predictor >= 14
        {
            fail InvalidFormatError{"JPEG XL palette transform is invalid"}
        }

        try .requireEqualPlanes(first, count)
        .steps.add(ModularStep{kind: .Palette, first: first, count: count, value: colors + deltas, deltas: deltas, predictor: predictor})
        .metaCount = first < .metaCount ? .metaCount + 2 - count : .metaCount + 1
        .planes.removeAtOrdered(first + 1, count - 1)
        .planes.insertAt(0, {colors + deltas, count, -1, 0})
    }

    mtd readSqueezeStep(input: *BitInput) fail
        where ends .planes
        where ends .steps
    {
        if .metaCount >= .planes.count
        {
            fail InvalidFormatError{"JPEG XL squeeze has no plane to split"}
        }

        let model = ref .planes[.metaCount]
        let count = cast(u32, .planes.count) - .metaCount
        let pairs = count > 2 and
                    .planes[.metaCount + 1].width == model.width and
                    .planes[.metaCount + 1].height == model.height
        var step = ModularStep{kind: .Squeeze, squeezes: try readSqueezes(input, model.width, model.height, .metaCount, count, pairs)}
        for squeeze in step.squeezes
        {
            try .splitPlanes(squeeze)
        }

        .steps.add(#move step)
    }

    mtd splitPlanes(step: SqueezeStep) fail
        where ends .planes
    {
        let end = cast(u64, step.first) + step.count
        if not step.count or end > .planes.count or .planes.count + step.count > MaximumModularPlanes
        {
            fail InvalidFormatError{"JPEG XL squeeze addresses invalid planes"}
        }

        if step.first < .metaCount
        {
            if end > .metaCount or not step.adjacent
            {
                fail InvalidFormatError{"JPEG XL squeeze combines palette and pixel planes"}
            }

            .metaCount += step.count
        }

        let offset = step.adjacent ? cast(u32, end) : cast(u32, .planes.count)
        for i in step.count
        {
            let mean = ref .planes[step.first + i]
            if mean.horizontalShift > 30 or mean.verticalShift > 30
            {
                fail InvalidFormatError{"JPEG XL squeeze is repeated too many times"}
            }

            var detail: ModularPlane
            if step.horizontal
            {
                detail.width         = mean.width / 2
                detail.height        = mean.height
                mean.width           -= detail.width
                mean.horizontalShift += 1
            }
            else
            {
                detail.width       = mean.width
                detail.height      = mean.height / 2
                mean.height        -= detail.height
                mean.verticalShift += 1
            }

            detail.horizontalShift = mean.horizontalShift
            detail.verticalShift   = mean.verticalShift
            .planes.insertAt(offset + i, #move detail)
        }
    }

    // Reads one plane, which can be predicted from the ones before it.
    mtd readPlaneAt(input: *BitInput, plan: *const ResidualPlan, run: *ResidualRun, index, stream, capacity: u32) fail
        where ends .planes
    {
        let width  = .planes[index].width
        let height = .planes[index].height
        var values: Array!{s32}
        values.resizeUninitialized(cast(u64, width) * height)
        var references: ReferencePlanes = [[], [], [], []]
        var before = index
        var count:      u32
        while before and count < plan.references
        {
            before -= 1
            let source = ref .planes[before]
            if source.width == width and
               source.height == height and
               source.horizontalShift == .planes[index].horizontalShift and
               source.verticalShift == .planes[index].verticalShift
            {
                references[count] = source.samples.toSlice()
                count += 1
            }
        }

        try readPlane(input, plan, run, values.toSlice(), width, height, index, stream, capacity, ref .weights, ref references, .wide)
        .planes[index].samples = #move values
    }

    // Reads the leading planes that fit within a side limit. Returns the first plane left to later sections.
    internal mtd readPlanes(input: *BitInput, shared: *const ResidualPlan, sharesTree: bool, stream, sideLimit: u32)->u32 fail
        where ends .planes
    {
        var end:           u32
        var capacity:      u64
        var distanceWidth: u32
        for ref plane, index in .planes
        {
            if plane.width and
               plane.height and
               index >= .metaCount and
               (plane.width > sideLimit or plane.height > sideLimit)
            {
                break
            }

            end      = cast(u32, index) + 1
            capacity += cast(u64, plane.width) * plane.height
            if plane.width and plane.height
            {
                distanceWidth = Math.max(distanceWidth, plane.width)
            }
        }

        if not capacity
        {
            return end
        }

        if capacity > Swag.S32.Max
        {
            fail UnsupportedFormatError{"JPEG XL modular section exceeds the sample limit"}
        }

        let samples = cast(u32, capacity)
        var local: ResidualPlan
        let plan    = try selectGroupTree(input, shared, ref local, sharesTree, samples)
        var run     = ResidualRun{state: try beginEntropy(input, ref plan.coding)}
        run.init(ref plan.coding, samples, distanceWidth)
        for index in end where .planes[index].width and .planes[index].height
        {
            try .readPlaneAt(input, plan, ref run, cast(u32, index), stream, samples)
        }

        try finishEntropy(run.state, ref plan.coding)
        return end
    }

    internal mtd read(input: *BitInput, shared: *const ResidualPlan, stream: u32) fail
        where ends .planes
        where ends .steps
    {
        if .planes.count
        {
            let sharesTree = try .readLayout(input)
            discard try .readPlanes(input, shared, sharesTree, stream, Swag.U32.Max)
            try .restore()
        }
    }

    // Reverses every transform, leaving the planes declared before the group header.
    internal mtd restore() fail
        where ends .planes
        where ends .steps
    {
        var index = .steps.count
        while index
        {
            index -= 1
            let step = ref .steps[index]
            switch step.kind
            {
            case .Color:   .restoreColor(step)
            case .Palette: try .restorePalette(step)
            case .Squeeze: try .restoreSqueezes(step.squeezes.toSlice())
            }
        }

        .steps.clear()
    }

    mtd restoreColor(step: *const ModularStep)
        where ends .planes
    {
        // The three planes are taken out, then come back in the order that the permutation gives.
        var first  = #move .planes[step.first].samples
        var second = #move .planes[step.first + 1].samples
        var third  = #move .planes[step.first + 2].samples
        reverseColor(first.toSlice(), second.toSlice(), third.toSlice(), step.value)
        let permutation = step.value / 7
        var channels: [3] Array!{s32}
        channels[permutation % 3]                         = #move first
        channels[(permutation + 1 + permutation / 3) % 3] = #move second
        channels[(permutation + 2 - permutation / 3) % 3] = #move third
        .planes[step.first].samples                       = #move channels[0]
        .planes[step.first + 1].samples                   = #move channels[1]
        .planes[step.first + 2].samples                   = #move channels[2]
    }

    mtd restorePalette(step: *const ModularStep) fail
        where ends .planes
    {
        let table   = #move .planes[0]
        let target  = step.first + 1
        let width   = .planes[target].width
        let height  = .planes[target].height
        let area    = cast(u64, width) * height
        let indices = #move .planes[target].samples
        for component in step.count
        {
            var plane = ModularPlane{width, height, .planes[target].horizontalShift, .planes[target].verticalShift}
            plane.samples.resizeUninitialized(area)
            if area
            {
                let start  = cast(u64, component) * step.value
                let colors = table.samples.toSlice()[start until start + step.value]
                if .wide
                {
                    try restorePalettePlane!{WideWeightedRows, s64}(plane.samples.toSlice(), indices.toSlice(), colors, step,
                                                                    width, height, component, .depth, ref .weights)
                }
                else
                {
                    try restorePalettePlane!{WeightedRows, s32}(plane.samples.toSlice(), indices.toSlice(), colors, step,
                                                                width, height, component, .depth, ref .weights)
                }
            }

            if component
            {
                .planes.insertAt(target + component, #move plane)
            }
            else
            {
                .planes[target] = #move plane
            }
        }

        .planes.removeAtOrdered(0)
        .metaCount = step.first >= .metaCount - 1 ? .metaCount - 1 : .metaCount + step.count - 2
    }

    mtd restoreSqueezes(squeezes: [..] const SqueezeStep) fail
        where ends .planes
    {
        var index = squeezes.count
        while index
        {
            index -= 1
            let step   = squeezes[index]
            let offset = step.adjacent ? step.first + step.count : cast(u32, .planes.count) - step.count
            if step.first < .metaCount
            {
                .metaCount -= step.count
            }

            for i in step.count
            {
                let detail = #move .planes[offset + i]
                let mean   = ref .planes[step.first + i]
                if .wide
                {
                    try restoreSqueezed!{s64}(mean, ref detail, step.horizontal)
                }
                else
                {
                    try restoreSqueezed!{s32}(mean, ref detail, step.horizontal)
                }
            }

            .planes.removeAtOrdered(offset, step.count)
        }
    }
}
