//! Format: JPEG XL layers and patches.
//! Role: Combines frames and reference rectangles with the declared blend rules.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Swag, Core, Core.Errors

// One stored picture with its extra channels.
internal struct Canvas
{
    colors:         ColorPlanes
    extras:         Array!{FloatPlane}
    present, early: bool     // Early pictures keep the internal color representation.
}

impl Canvas
{
    internal mtd const clone()->Canvas
    {
        var result = Canvas{present: .present, early: .early}
        for c in 3
        {
            result.colors[c] = .colors[c].clone()
        }

        for ref plane in .extras
        {
            result.extras.add(plane.clone())
        }

        return #move result
    }

    internal mtd const plane(index: u64)->*const FloatPlane => index < 3 ? ref .colors[index] : ref .extras[index - 3]
}

internal struct MixRule
{
    rule: BlendRule
    skipped, below: bool     // The new samples go under the existing ones.
}

struct MixRows
{
    // Rows of each channel: the existing samples, which receive the result, and the new ones.
    #[Swag.View]
    behind: Array!{#type [..] f32}

    #[Swag.View]
    front: Array!{#type [..] const f32}
}

func mixAlpha(behind, front: f32)->f32 => 1 - (1 - front) * (1 - behind)

// Combines one run of samples over the existing ones.
func mixRow(extras: [..] const ExtraChannel, rules: [..] const MixRule, rows: *const MixRows, width: u32)
{
    var hasAlpha = false
    for extra in extras
    {
        hasAlpha = hasAlpha or extra.kind == .Alpha
    }

    let channels = 3 + extras.count
    var behind, front, output: [3 + MaximumExtraChannels] f32
    for x in width
    {
        for c in channels
        {
            behind[c] = rows.behind[c][x]
            front[c]  = rows.front[c][x]
        }

        for step in extras.count + 1
        {
            // Extra channels come first because color blending can replace their alpha.
            let color = step == extras.count
            let rule  = rules[color ? 0 : step + 1]
            let first = color ? 0_u64 : 3 + step
            let end   = color ? 3_u64 : first + 1
            let below = rule.below ? front[0 to] : behind[0 to]
            let above = rule.below ? behind[0 to] : front[0 to]
            let alpha = 3 + cast(u64, rule.rule.alpha)
            for c in first until end
            {
                if rule.skipped
                {
                    output[c] = behind[c]
                    continue
                }

                switch rule.rule.mode
                {
                case .Replace:
                    output[c] = front[c]

                case .Add:
                    output[c] = behind[c] + front[c]

                case .Multiply:
                    output[c] = behind[c] * (rule.rule.clamped ? Math.saturate(front[c]) : front[c])

                case .WeightedAdd:
                    if not hasAlpha
                    {
                        output[c] = behind[c] + front[c]
                    }
                    else if c == alpha
                    {
                        output[c] = below[c]
                    }
                    else
                    {
                        output[c] = below[c] + above[c] * Math.saturate(above[alpha])
                    }

                case .Over:
                    if not hasAlpha
                    {
                        output[c] = front[c]
                        continue
                    }

                    let weight = rule.rule.clamped ? Math.saturate(above[alpha]) : above[alpha]
                    let total  = mixAlpha(below[alpha], weight)
                    if c == alpha
                    {
                        output[c] = total
                    }
                    else if extras[rule.rule.alpha].associated
                    {
                        output[c] = above[c] + below[c] * (1 - weight)
                    }
                    else
                    {
                        output[c] = total > 0 ? (above[c] * weight + below[c] * below[alpha] * (1 - weight)) / total : 0
                    }

                    if color
                    {
                        output[alpha] = total
                    }
                }
            }
        }

        for c in channels
        {
            rows.behind[c][x] = output[c]
        }
    }
}

// Combines the visible part of a frame with the background that `result` holds.
func mixFrame(image: *const ImageHeader, frame: *const FrameHeader, rules: [..] const MixRule, result: *Canvas, canvas: *const Canvas)
{
    let left   = cast(s64, Math.max(frame.x, 0_s32))
    let top    = cast(s64, Math.max(frame.y, 0_s32))
    let right  = Math.min(cast(s64, frame.x) + frame.width, cast(s64, image.width))
    let bottom = Math.min(cast(s64, frame.y) + frame.height, cast(s64, image.height))
    if left < right
    {
        var y = top
        while y < bottom
        {
            var rows: MixRows
            for c in 3 + image.extras.count
            {
                let plane = c < 3 ? ref result.colors[c] : ref result.extras[c - 3]
                rows.behind.add(plane.row(cast(u32, y))[cast(u64, left) to])
                rows.front.add(canvas.plane(c).row(cast(u32, y - frame.y))[cast(u64, left - frame.x) to])
            }

            mixRow(image.extras.toSlice(), rules, ref rows, cast(u32, right - left))
            y += 1
        }
    }
}

// Draws a frame over its saved background.
internal func blendFrame(image: *const ImageHeader, frame: *const FrameHeader, slots: *const ([4] Canvas), canvas: *Canvas) fail
    where ends canvas
{
    let count = 3 + image.extras.count
    var rules: Array!{MixRule}
    rules.add({rule: frame.blend})
    for rule in frame.extraBlends
    {
        rules.add({rule: rule})
    }

    var result = Canvas{present: true}
    for c in count
    {
        let source = ref (deref slots)[rules[c < 3 ? 0 : c - 2].rule.source]
        var plane: FloatPlane
        if source.present
        {
            if source.early
            {
                fail InvalidFormatError{"JPEG XL frame blends over a picture saved before its color transform"}
            }

            let saved = source.plane(c)
            if saved.width != image.width or saved.height != image.height
            {
                fail InvalidFormatError{"JPEG XL frame blends over a cropped picture"}
            }

            plane = saved.clone()
        }
        else
        {
            plane = makePlane(image.width, image.height)
            plane.clear()
        }

        if c < 3
        {
            result.colors[c] = #move plane
        }
        else
        {
            result.extras.add(#move plane)
        }
    }

    mixFrame(image, frame, rules.toSlice(), ref result, canvas)
    deref canvas = #move result
}

struct PatchSource
{
    slot, x, y, width, height: u32
}

struct PatchPlace
{
    source, x, y: u32
}

internal struct PatchSet
{
    sources: Array!{PatchSource}
    places:  Array!{PatchPlace}
    rules:   Array!{MixRule}     // One color rule then one rule per extra channel for each place.
}

enum PatchContext: u32
{
    SourceCount
    Slot
    Size
    SourcePosition
    Position
    Mode
    Offset
    PlaceCount
    Alpha
    Clamp
}

struct PatchReader
{
    #[Swag.View]
    input:  *BitInput
    coding: EntropyCode
    run:    ResidualRun
}

impl PatchReader
{
    mtd number(context: PatchContext)->u32 fail
    {
        return try .run.readUnsigned(.input, ref .coding, cast(u32, context), Swag.U32.Max)
    }

    mtd rule(extras: u32)->MixRule fail
    {
        const Modes: [8] BlendMode = [.Replace, .Replace, .Add, .Multiply, .Over, .Over, .WeightedAdd, .WeightedAdd]
        let mode = try .number(.Mode)
        if mode >= 8
        {
            fail InvalidFormatError{"JPEG XL patch blend mode is invalid"}
        }

        var result = MixRule{rule: {mode: Modes[mode]}, skipped: mode == 0, below: mode == 5 or mode == 7}
        if mode >= 4 and extras > 1
        {
            result.rule.alpha = try .number(.Alpha)
            if result.rule.alpha >= extras
            {
                fail InvalidFormatError{"JPEG XL patch alpha channel is invalid"}
            }
        }

        if mode >= 3
        {
            result.rule.clamped = try .number(.Clamp) != 0
        }

        return result
    }
}

impl PatchSet
{
    internal mtd read(input: *BitInput, extras: u32, slots: *const ([4] Canvas), width, height: u32) fail
        where ends .places
        where ends .rules
        where ends .sources
    {
        var reader = PatchReader{input: input, coding: try readEntropy(input, 10)}
        reader.run.state = try beginEntropy(input, ref reader.coding)
        reader.run.init(ref reader.coding, Swag.U32.Max, 0)
        let limit = 1024 + cast(u64, width) * height / 4
        let count = try reader.number(.SourceCount)
        if count > limit
        {
            fail InvalidFormatError{"JPEG XL patch dictionary has too many entries"}
        }

        for index in count
        {
            var source: PatchSource
            source.slot = try reader.number(.Slot)
            if source.slot >= 4 or
               not (deref slots)[source.slot].present or
               not (deref slots)[source.slot].early
            {
                fail InvalidFormatError{"JPEG XL patch has no usable reference picture"}
            }

            let picture = ref (deref slots)[source.slot].colors[0]
            source.x      = try reader.number(.SourcePosition)
            source.y      = try reader.number(.SourcePosition)
            source.width  = try reader.number(.Size)
            source.height = try reader.number(.Size)
            if cast(u64, source.x) + source.width >= picture.width or cast(u64, source.y) + source.height >= picture.height
            {
                fail InvalidFormatError{"JPEG XL patch exceeds its reference picture"}
            }

            source.width  += 1
            source.height += 1
            .sources.add(source)
            let places = cast(u64, try reader.number(.PlaceCount)) + 1
            if .places.count + places > 4 * limit or (.places.count + places) * (extras + 1) > 16 * limit
            {
                fail InvalidFormatError{"JPEG XL patch dictionary has too many places"}
            }

            var x, y: s64
            for place in places
            {
                if place
                {
                    x += unzigzag(try reader.number(.Offset))
                    y += unzigzag(try reader.number(.Offset))
                }
                else
                {
                    x = try reader.number(.Position)
                    y = try reader.number(.Position)
                }

                if x < 0 or y < 0 or x + source.width > width or y + source.height > height
                {
                    fail InvalidFormatError{"JPEG XL patch lies outside its frame"}
                }

                .places.add({index, cast(u32, x), cast(u32, y)})
                for _ in extras + 1
                {
                    .rules.add(try reader.rule(extras))
                }
            }
        }

        try finishEntropy(reader.run.state, ref reader.coding)
    }

    // Draws every patch in order over the unscaled planes.
    internal mtd draw(image: *const ImageHeader, slots: *const ([4] Canvas), canvas: *Canvas) fail
    {
        let extras = image.extras.count
        for place, index in .places
        {
            let source  = .sources[place.source]
            let picture = ref (deref slots)[source.slot]
            let rules   = .rules.toSlice()[index * (extras + 1) until (index + 1) * (extras + 1)]

            // A coded frame is padded to whole blocks, and so may be the patches placed on it.
            let bounds = ref canvas.colors[0]
            let width  = Math.min(source.width, bounds.width - Math.min(place.x, bounds.width))
            let height = Math.min(source.height, bounds.height - Math.min(place.y, bounds.height))
            for y in height where width
            {
                var rows: MixRows
                for c in 3 + extras
                {
                    let saved = picture.plane(c)
                    let plane = c < 3 ? ref canvas.colors[c] : ref canvas.extras[c - 3]
                    if saved.width < source.x + source.width or
                       saved.height < source.y + source.height or
                       plane.width < place.x + width or
                       plane.height < place.y + height
                    {
                        fail InvalidFormatError{"JPEG XL patch exceeds one of its planes"}
                    }

                    rows.behind.add(plane.row(place.y + y)[place.x to])
                    rows.front.add(saved.row(source.y + y)[source.x to])
                }

                mixRow(image.extras.toSlice(), rules, ref rows, width)
            }
        }
    }
}
