#global namespace Usd

using Core, Core.Math

// Clips that a template can name.
private const MaxTemplateClips = 65536_u64

// Digits of a number in the name of a clip.
private const MaxTemplateDigits = 16_u64

// How long before a jump of the clip times what comes before it is sampled, in time codes of the
// stage. OpenUSD does it 4e-9 before, which the 32-bit seconds of an animation cannot tell from the
// jump: the scene would lose what comes after it.
private const ClipJumpStep     = 1e-4
private const RelativeJumpStep = 1e-6

private struct ActiveClip
{
    start: f64
    clip:  u32     // Index in `ClipSet.layers`.
}

// Time `clip` of the clips plays at time `stage`.
private struct ClipKnot
{
    stage: f64
    clip:  f64
}

// Layers that give the samples of a prim and of what is below it, each one during some time.
struct ClipSet
{
    stack:      u32     // Site of the prim that has the clips.
    path:       String
    stackLayer: u32     // The layer that names the clips: only what is stronger hides them.
    variables:  u32
    offset:     LayerOffset
    primPath:   String                 // The prim of the clips that stands for `path`.
    layers:     Array!{u32}            // Index in `LayerSet` of each clip, `NoLayer` when it cannot be read.
    manifest:   u32 = NoLayer          // Layer that declares the attributes, when there is one.
    active:     Array!{ActiveClip}     // Sorted by time. The first one also holds before its start.
    knots:      Array!{ClipKnot}       // Sorted by time. Empty when the clips have the time of the stage.
}

// The part of a clip set that describes one prim.
struct PrimClips
{
    set:      u64             // Index in the sets of the composer.
    site:     u64             // Rank of the site that has the clips, among those of the prim.
    place:    u64             // Opinions of the prim that are stronger than the clips.
    prims:    Array!{u32}     // The prim in each clip, or `NoPrim`.
    manifest: u32
}

// One value of a clip set, with the opinion that authors it.
struct ClipField
{
    value: Value
    rank:  u32     // Index of the opinion, the strongest first.
}

// What the opinions of a prim say of one clip set.
struct ClipInfo
{
    fields: HashTable!{String, ClipField}
}

// Returns the pairs of numbers of a field, sorted by the first one.
private func readPairs(info: ClipInfo, name: string)->Array!{ClipKnot} fail
{
    var result: #returntype
    let field = info.fields.tryFind(name)
    if not field
    {
        return result
    }

    if field.value.value.type != .Vec2d or not field.value.value.isArray
    {
        fail invalidError("\"%\" is not an array of pairs", name)
    }

    for index in field.value.value.count()
    {
        let pair = ClipKnot{field.value.value.number(index * 2), field.value.value.number(index * 2 + 1)}
        if not Math.isFinite(pair.stage) or not Math.isFinite(pair.clip)
        {
            fail invalidError("\"%\" has a number that is not finite", name)
        }

        result.add(pair)
    }

    // The two values of a jump keep their order.
    var order: Array!{u64}
    for index in result.count
    {
        order.add(index)
    }

    order.sort(func|ref result|(a, b) => result[a].stage != result[b].stage ? result[a].stage <=> result[b].stage : a <=> b)
    var sorted: #returntype
    for index in order
    {
        sorted.add(result[index])
    }

    return sorted
}

private func readNumber(info: ClipInfo, name: string, fallback: f64)->f64 fail
{
    let field = info.fields.tryFind(name)
    if not field
    {
        return fallback
    }

    let number = field.value.value.number(0)
    if field.value.value.isArray or
       elementLayout(field.value.value.type).count != 1 or
       not Math.isFinite(number)
    {
        fail invalidError("\"%\" is not a number", name)
    }

    return number
}

// The name of the clips of a template: `head`, the time, and `tail`.
private struct ClipPattern
{
    head:     string = ""
    tail:     string = ""
    digits:   u64
    decimals: u64
}

// Reads a template such as `clip.###.usd` or `clip.###.##.usd`.
private func readPattern(text: string)->ClipPattern fail
{
    var result = ClipPattern{}
    var start  = 0_u64
    for index in text.count where text[index] == '/' or text[index] == '\\'
    {
        start = index + 1
    }

    while start < text.count and text[start] != '#'
    {
        start += 1
    }

    var end = start
    while end < text.count and text[end] == '#'
    {
        end += 1
    }

    result.head   = text[0 until start]
    result.digits = end - start
    if end + 1 < text.count and text[end] == '.' and text[end + 1] == '#'
    {
        end += 1
        while end < text.count and text[end] == '#'
        {
            end += 1
            result.decimals += 1
        }
    }

    result.tail = text[end until text.count]
    let isPart = start != 0 and text[start - 1] == '.' and result.tail.count and result.tail[0] == '.'
    if not isPart or
       result.digits == 0 or
       result.digits > MaxTemplateDigits or
       result.decimals > MaxTemplateDigits or
       Utf8.contains(result.tail, "#")
    {
        fail invalidError("the template \"%\" does not have one group of # for the time", text)
    }

    return result
}

// Returns the name of the clip of a time.
private func nameOf(pattern: ClipPattern, time: f64)->String
{
    var scale = 1.0_f64
    for _ in pattern.decimals
    {
        scale *= 10
    }

    // The times are the sums of steps that decimals may not hold exactly.
    let isNegative = time < 0
    let steps      = Math.floor(Math.abs(time) * scale + (pattern.decimals ? 0.5 : 1e-6))
    let whole      = Math.floor(steps / scale)
    let pad        = func(number: f64, width: u64)->String
    {
        var digits = Format.toString("%", cast(u64, Math.min(number, 1e18)))
        while digits.count < width
        {
            digits = String.join("0", digits)
        }

        return digits
    }

    var result = String.from(pattern.head)
    result += isNegative ? "-" : ""
    result += pad(whole, isNegative ? pattern.digits - 1 : pattern.digits)
    if pattern.decimals
    {
        result += "."
        result += pad(steps - whole * scale, pattern.decimals)
    }

    result += pattern.tail
    return result
}

impl ClipSet
{
    // Finds the clips of the set that `info` describes. `anchor` is the layer that names them.
    mtd open(layers: *LayerSet, info: ClipInfo, anchor: u32) fail
        where ends .active
        where ends .knots
        where ends .layers
    {
        let text = func|ref info|(name: string)->String
        {
            let field = info.fields.tryFind(name)
            return field ? String.from(field.value.value.text()) : String{}
        }

        .primPath = text("primPath")
        if not isPrimPath(.primPath, layers.limits.maxDepth)
        {
            fail invalidError("they do not name the prim to read")
        }

        if let assets = info.fields.tryFind("assetPaths")
        {
            for ref path in assets.value.value.strings
            {
                .layers.add(path.isEmpty() ? NoLayer : try layers.load((deref path).toString()))
            }

            for ref pair in try readPairs(info, "active")
            {
                if pair.clip < 0 or
                   pair.clip >= cast(f64, .layers.count) or
                   pair.clip != Math.floor(pair.clip)
                {
                    fail invalidError("\"active\" refers to the clip %, which does not exist", pair.clip)
                }

                .active.add(ActiveClip{pair.stage, cast(u32, pair.clip)})
            }

            .knots = try readPairs(info, "times")
        }
        else
        {
            try .openTemplate(layers, info, text("templateAssetPath"), anchor)
        }

        if .active.isEmpty()
        {
            fail invalidError("no clip is active")
        }

        for index in 1 until .active.count where .active[index].start == .active[index - 1].start
        {
            fail invalidError("two clips are active at time %", .active[index].start)
        }

        for index in 2 until .knots.count where .knots[index].stage == .knots[index - 2].stage
        {
            fail invalidError("\"times\" has more than two values at time %", .knots[index].stage)
        }

        let manifest = text("manifestAssetPath")
        if manifest.count
        {
            .manifest = try layers.load(manifest)
            if .manifest == NoLayer
            {
                fail invalidError("their manifest cannot be read")
            }
        }

        let interpolates = info.fields.tryFind("interpolateMissingClipValues")
        if interpolates and interpolates.value.value.number(0) != 0
        {
            layers.report("USD value clips of <%>: an attribute has no value during the clips that do not give it", .path)
        }
    }

    // Finds the clips that a template names, one for each time that has a file.
    private mtd openTemplate(layers: *LayerSet, info: ClipInfo, template: string, anchor: u32) fail
    {
        let pattern = try readPattern(template)
        let start   = try readNumber(info, "templateStartTime", Swag.F64.Max)
        let end     = try readNumber(info, "templateEndTime", -Swag.F64.Max)
        let stride  = try readNumber(info, "templateStride", 0)
        let shift   = try readNumber(info, "templateActiveOffset", 0)
        let steps   = Math.floor((end - start) / stride + 1e-6)
        if not (stride > 0) or not (steps >= 0) or not (Math.abs(shift) <= stride)
        {
            fail invalidError("the times of the template are not valid")
        }

        if steps >= cast(f64, MaxTemplateClips)
        {
            fail invalidError("the template names more than % clips", MaxTemplateClips)
        }

        var times: Array!{f64}
        for step in cast(u64, steps) + 1
        {
            let time  = start + cast(f64, step) * stride
            let path  = nameOf(pattern, time)
            let layer = try layers.load(layers.assetPath(path, .variables, anchor), isOptional: true)
            if layer != NoLayer
            {
                .active.add(ActiveClip{time + shift, cast(u32, .layers.count)})
                .layers.add(layer)
                times.add(time)
            }
        }

        if times.isEmpty()
        {
            fail invalidError("no file matches the template \"%\"", template)
        }

        // The clips have the time of the stage. OpenUSD samples them at each of these times.
        var known: Array!{f64} = times
        if shift != 0
        {
            known.add(times[0] - Math.abs(shift))
            known.add(times[times.count - 1] + Math.abs(shift))
            for time in times
            {
                known.add(time + shift)
            }
        }

        known.sort()
        for time, index in known where index == 0 or time != known[index - 1]
        {
            .knots.add(ClipKnot{time, time})
        }
    }

    // Returns the first knot after `time`.
    private mtd const knotAfter(time: f64)->u64
    {
        var low  = 0_u64
        var high = .knots.count
        while low < high
        {
            let middle = (low + high) / 2
            if .knots[middle].stage <= time
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Returns the time of the clips at a time of the stage. They stop before the first knot and
    // after the last one.
    private mtd const clipTime(time: f64)->f64
    {
        if .knots.isEmpty()
        {
            return time
        }

        let place = Math.max(time, .knots[0].stage)
        let after = .knotAfter(place)
        if after == .knots.count
        {
            return .knots[after - 1].clip
        }

        let from = .knots[after - 1]
        let goal = .knots[after]
        return (place - from.stage) * (goal.clip - from.clip) / (goal.stage - from.stage) + from.clip
    }

    // Adds the times from `start` until `end` at which the stage meets the samples `samples` of a clip.
    private mtd const addTimes(times: *Array!{f64}, samples: TimeSamples, start, end: f64)
    {
        let add = func|times, start, end|(time: f64)
        {
            if time >= start and time < end
            {
                times.add(time)
            }
        }

        if .knots.isEmpty()
        {
            for index in samples.before(start) until samples.times.count
            {
                if samples.times[index] >= end
                {
                    break
                }

                add(samples.times[index])
            }

            return
        }

        let first = .knotAfter(start)
        for index in (first ? first - 1 : 0) until .knots.count - 1
        {
            let from = .knots[index]
            let goal = .knots[index + 1]
            if from.stage >= end
            {
                break
            }

            if from.stage == goal.stage or from.clip == goal.clip
            {
                continue
            }

            let low  = Math.min(from.clip, goal.clip)
            let high = Math.max(from.clip, goal.clip)
            for sample in samples.before(low) until samples.times.count
            {
                let time = samples.times[sample]
                if time > high
                {
                    break
                }

                if time >= low
                {
                    add((time - from.clip) * (goal.stage - from.stage) / (goal.clip - from.clip) + from.stage)
                }
            }
        }
    }

    // Returns the times of the stage at which the attribute `name` has samples, sorted, or nothing
    // when the clips do not give it.
    mtd const timesOf(layers: *const LayerSet, clips: PrimClips, name: string)->Array!{f64}
    {
        var result: #returntype
        if .manifest != NoLayer
        {
            let declared = clips.manifest == NoPrim ? null : layers.layer(.manifest).prims[clips.manifest].property(name)
            if not declared or declared.isRelationship or declared.uniform
            {
                return result
            }
        }
        else
        {
            var isFound = false
            for ref entry in .active where clips.prims[entry.clip] != NoPrim
            {
                let clip   = layers.layer(.layers[entry.clip])
                let source = clip.prims[clips.prims[entry.clip]].property(name)
                if source and source.sampleCount()
                {
                    isFound = true
                    break
                }
            }

            if not isFound
            {
                return result
            }
        }

        for ref entry, index in .active
        {
            let start = index ? entry.start : -Swag.F64.Max
            let end   = index + 1 < .active.count ? .active[index + 1].start : Swag.F64.Max
            let prim  = clips.prims[entry.clip]
            result.add(entry.start)
            if prim != NoPrim
            {
                if let source = layers.layer(.layers[entry.clip]).prims[prim].property(name)
                {
                    .addTimes(ref result, source.samples, start, end)
                }
            }
        }

        for ref knot, index in .knots
        {
            result.add(knot.stage)
            if index > 1 and .knots[index - 1].stage == knot.stage
            {
                let code = Math.abs(knot.stage * .offset.scale + .offset.offset)
                let step = Math.max(ClipJumpStep, code * RelativeJumpStep) / Math.abs(.offset.scale)
                result.add(Math.max(knot.stage - step, (knot.stage + .knots[index - 2].stage) / 2))
            }
        }

        result.sort()
        var count = 0_u64
        for time, index in result where index == 0 or time != result[count - 1]
        {
            result[count] = time
            count         += 1
        }

        result.resize(count)
        return result
    }

    // Returns the value of an attribute at a time of the stage, and the layer that gives it. An
    // attribute that the active clip does not have has the default of the manifest, or none.
    mtd const valueAt(layers: *const LayerSet, clips: PrimClips, name: string, time: f64, layer: *u32)->Value
    {
        var low  = 0_u64
        var high = .active.count
        while high - low > 1
        {
            let middle = (low + high) / 2
            if .active[middle].start <= time
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        let clip = .active[low].clip
        if clips.prims[clip] != NoPrim
        {
            deref layer = .layers[clip]
            let source = layers.layer(.layers[clip]).prims[clips.prims[clip]].property(name)
            if source and source.sampleCount()
            {
                return blendedValue(source, .clipTime(time))
            }
        }

        if clips.manifest != NoPrim
        {
            deref layer = .manifest
            if let declared = layers.layer(.manifest).prims[clips.manifest].property(name)
            {
                if declared.value.isValid()
                {
                    return declared.value
                }
            }
        }

        return Value{type: .ValueBlock}
    }
}

// Returns the value of an attribute between its samples.
private func blendedValue(source: *const Property, code: f64)->Value
{
    // The time of a sample comes back from the stage with rounding errors.
    let error  = 1e-12 * Math.max(1.0, Math.abs(code))
    let near   = source.samples.before(code + error)
    let time   = Math.abs(source.samples.times[near] - code) <= error ? source.samples.times[near] : code
    let before = source.samples.before(time)
    let sample = ref source.samples.values[before]
    let layout = elementLayout(sample.type)
    let blends = layout.kind == .Half or layout.kind == .Float or layout.kind == .Double
    if not blends or before + 1 >= source.sampleCount() or time <= source.samples.times[before]
    {
        return deref sample
    }

    let numbers = source.numbersAt(time)
    var result: Value
    result.type    = sample.type
    result.isArray = sample.isArray
    result.bytes.reserve(sample.bytes.count)

    func append!{T}(bytes: *Array!{u8}, value: T)
    {
        var copy = value
        bytes.add(Swag.makeSlice(cast([*] const u8, ref copy), #sizeof(T)))
    }

    for number in numbers
    {
        switch layout.kind
        {
        case .Half:  append!{u16}(ref result.bytes, floatToHalf(cast(f32, number)))
        case .Float: append!{f32}(ref result.bytes, cast(f32, number))
        default:     append!{f64}(ref result.bytes, number)
        }
    }

    return result
}
