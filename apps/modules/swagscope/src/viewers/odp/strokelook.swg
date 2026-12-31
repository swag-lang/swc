#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Odp

using Core

enum StrokeGeometry
{
    Line
    Rectangle
    Ellipse
}

// A marker drawn on one end of a line.
struct StrokeMark
{
    marker:   LineMarker
    width:    f32
    centered: bool
    present:  bool
}

// The treatment of a stroke that a CSS border cannot draw: a dash pattern, markers on a line's ends and
// an opacity. HtmlView paints it as an SVG image, where the stroke is centered on the outline as Impress
// draws it.
struct StrokeLook
{
    color: String
    width: f32 = 1
    alpha: f32 = 1
    round: bool       // Corners are rounded.
    cap:   String     // How the ends of the stroke are cut: `round`, `square` or empty.
    dash:  Array!{f32}
    ends:  [2] StrokeMark
}

impl StrokeLook
{
    // True when a plain solid, opaque CSS border would draw something else.
    mtd const decorated()->bool => .dash.count or
                                   .alpha < 1 or
                                   .round or
                                   not .cap.isEmpty() or
                                   .ends[0].present or
                                   .ends[1].present

    // The room a stroke needs around its geometry, beyond the line itself, for a marker or a thick end.
    mtd const padding()->f32
    {
        var result = 2 * .width
        for end in 2 where .ends[end].present
        {
            result = Math.max(result, .ends[end].marker.reach(.ends[end].width) + .width)
        }

        return result
    }

    // Returns an `<img>` that draws the stroke of `geometry`. The image covers `size` plus the padding on
    // every side. A line runs from `first` to `last` in the coordinates of the `size` box, which a rectangle
    // and an ellipse fill. `style` is the image's CSS.
    mtd const image(geometry: StrokeGeometry, size: Math.Vector2, first, last: Math.Vector2, style, description: string)->String
    {
        let padding = .padding()
        var shapes: String
        let strokes = .attributes()
        switch geometry
        {
        case .Line:
            shapes = Format.toString("<path d=\"M %{f4} %{f4} L %{f4} %{f4}\" %/>",
                                     first.x + padding,
                                     first.y + padding,
                                     last.x + padding,
                                     last.y + padding,
                                     strokes)
            for end in 2 where .ends[end].present
            {
                let at     = end == 0 ? first : last
                let other  = end == 0 ? last : first
                var length = Math.sqrt((at.x - other.x) * (at.x - other.x) + (at.y - other.y) * (at.y - other.y))
                length = Math.max(length, 0.001)
                let direction = Math.Vector2{(at.x - other.x) / length, (at.y - other.y) / length}
                shapes += .ends[end].marker.svg({at.x + padding, at.y + padding},
                                                direction,
                                                .ends[end].width,
                                                .ends[end].centered,
                                                .color.toString())
            }

        case .Rectangle:
            shapes = Format.toString("<rect x=\"%{f4}\" y=\"%{f4}\" width=\"%{f4}\" height=\"%{f4}\" %/>",
                                     padding,
                                     padding,
                                     size.x,
                                     size.y,
                                     strokes)

        case .Ellipse:
            shapes = Format.toString("<ellipse cx=\"%{f4}\" cy=\"%{f4}\" rx=\"%{f4}\" ry=\"%{f4}\" %/>",
                                     padding + size.x / 2,
                                     padding + size.y / 2,
                                     size.x / 2,
                                     size.y / 2,
                                     strokes)
        }

        var svg: String = Format.toString("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %{f4} %{f4}\">",
                                          size.x + 2 * padding,
                                          size.y + 2 * padding)
        svg += .alpha < 1 ? Format.toString("<g opacity=\"%{f4}\">", .alpha) : String.from("<g>")
        svg += shapes
        svg += "</g></svg>"

        var result: String = Format.toString("<img style=\"%\" alt=\"", style)
        Package.appendHtmlEscaped(ref result, description)
        result += "\" src=\"data:image/svg+xml;base64,"
        result += Base64.encode(cast([..] const u8, svg.toString()))
        result += "\">"
        return result
    }

    // The presentation attributes shared by every stroked element.
    mtd const attributes()->String
    {
        var result: String = Format.toString("fill=\"none\" stroke=\"#%\" stroke-width=\"%{f4}\"", .color, .width)
        if .round
        {
            result += " stroke-linejoin=\"round\""
        }

        if not .cap.isEmpty()
        {
            result += Format.toString(" stroke-linecap=\"%\"", .cap)
        }

        if .dash.count
        {
            result += " stroke-dasharray=\""
            for length, index in .dash
            {
                if index
                {
                    result += ","
                }

                result += Format.toString("%{f4}", length)
            }

            result += "\""
        }

        return result
    }
}
