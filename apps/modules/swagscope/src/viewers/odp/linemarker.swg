#global internal
#global namespace Viewers.Odp

using Core

// One named `draw:marker`: an SVG path in its own view box that points up, so that its top center is
// the point it marks.
struct LineMarker
{
    viewBox: String
    data:    String
}

impl LineMarker
{
    func read(token: *const Package.Token)->LineMarker
    {
        var result: #returntype
        result.viewBox = String.from(token.attribute("viewBox") orelse "")
        result.data    = String.from(token.attribute("d") orelse "")
        return result
    }

    // Returns the SVG of the marker placed at `at` and pointing along `direction`, scaled to `width`,
    // or nothing when the authored geometry is not a plain path. The path data is copied into
    // markup, so it is limited to path commands, numbers and separators.
    mtd const svg(at, direction: Math.Vector2, width: f32, centered: bool, color: string)->String
    {
        var result: #returntype
        if .data.count == 0 or .data.count > 2048 or .viewBox.count > 128
        {
            return result
        }

        for byte in .data.toString()
        {
            if not Latin1.isDigit(byte) and not Utf8.contains("MmLlHhVvCcSsQqTtAaZz .,-+", byte)
            {
                return result
            }
        }

        let box = .extent()
        let x   = box.x
        let y   = box.y
        let w   = box.w
        let h   = box.h
        if w <= 0 or h <= 0 or width <= 0
        {
            return result
        }

        let scale = cast(f64, width) / w
        let angle = Math.toDegrees(Math.atan2(direction.x, -direction.y))
        result = Format.toString("<path d=\"%\" fill=\"#%\" transform=\"translate(%{f4} %{f4}) rotate(%{f4}) scale(%{f6}) translate(%{f4} %{f4})\"/>",
                                 .data,
                                 color,
                                 at.x,
                                 at.y,
                                 angle,
                                 scale,
                                 -(x + w / 2),
                                 -(y + (centered ? h / 2 : 0.0_f64)))
        return result
    }

    // The distance the marker reaches from the point it marks, for a marker of `width`.
    mtd const reach(width: f32)->f32
    {
        let box = .extent()
        if box.w <= 0 or box.h <= 0
        {
            return 0
        }

        return cast(f32, Math.max(cast(f64, width), cast(f64, width) * box.h / box.w))
    }

    // The view box as an origin and a size, or a zero size when it is not four numbers.
    private mtd const extent()->struct {x: f64, y: f64, w: f64, h: f64}
    {
        var box = DrawPathReader{source: .viewBox.toString()}
        let x   = catch box.number() orelse 0.0_f64
        let y   = catch box.number() orelse 0.0_f64
        let w   = catch box.number() orelse 0.0_f64
        let h   = catch box.number() orelse 0.0_f64
        return {x, y, w, h}
    }
}
