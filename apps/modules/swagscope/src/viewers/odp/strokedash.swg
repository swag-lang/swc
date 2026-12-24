#global internal
#global namespace Viewers.Odp

using Core

// One named `draw:stroke-dash`: a run of marks of one length, then a run of another, each followed
// by the same gap. A length is absolute or a percentage of the line width.
struct StrokeDash
{
    firstCount:   u64 = 1
    secondCount:  u64
    firstLength:  String
    secondLength: String
    distance:     String
}

impl StrokeDash
{
    func read(token: *const Package.Token)->StrokeDash
    {
        var result: #returntype
        result.firstCount   = catch StrConv.toU64(token.attribute("dots1") orelse "1") orelse 1
        result.secondCount  = catch StrConv.toU64(token.attribute("dots2") orelse "0") orelse 0
        result.firstLength  = String.from(token.attribute("dots1-length") orelse "")
        result.secondLength = String.from(token.attribute("dots2-length") orelse "")
        result.distance     = String.from(token.attribute("distance") orelse "")
        return result
    }

    // Lists the alternating mark and gap lengths in canvas pixels for a stroke of `lineWidth`, or
    // nothing when the dash has no usable run. Impress repeats the pattern from the start of the line
    // with butt ends, even for the round style, so one pattern describes both.
    mtd const pattern(lineWidth: f32)->Array!{f32}
    {
        var result: #returntype
        if .firstCount + .secondCount == 0 or .firstCount > 32 or .secondCount > 32
        {
            return result
        }

        let gap = length(.distance.toString(), lineWidth)
        for run in .firstCount + .secondCount
        {
            result.add(length((run < .firstCount ? .firstLength : .secondLength).toString(), lineWidth))
            result.add(gap)
        }

        return result
    }
}

// An authored length in canvas pixels. A percentage is of the line width, and an empty or zero
// length falls back to the line width so that every mark and gap stays visible.
private func length(text: string, lineWidth: f32)->f32
{
    var result = 0.0_f32
    if text.count > 1 and text[text.count - 1] == '%'_u8
    {
        let percent = catch StrConv.toF64(text[until text.count - 1]) orelse 0.0_f64
        result = cast(f32, percent) * lineWidth / 100
    }
    else
    {
        let points = Odf.canvasPoints(text)
        if points.valid
        {
            result = cast(f32, points.value * 4 / 3)
        }
    }

    return result > 0.01 ? result : Math.max(lineWidth, 1)
}
