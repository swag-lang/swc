#global #[Swag.StrictSafety]
#global public
#global namespace DebugDraw

using Core, Core.Math

// Where text lies across its anchor.
enum TextAlign: u8
{
    Left       // The anchor is on the left edge.
    Center     // The anchor is in the middle.
    Right      // The anchor is on the right edge.
}

// Where text lies along its anchor.
enum TextVertical: u8
{
    Top        // The anchor is on the top edge.
    Middle     // The anchor is in the middle.
    Bottom     // The anchor is on the bottom edge.
}

// Embedded face of the debug font.
enum TextFace: u8
{
    Regular
    Bold
    Italic
}

// How text is laid out and colored.
//
// The text box holds every line, `padding` pixels on each side, and its edge is placed on the
// anchor by `align` and `vertical`, then moved by `offset`.
struct TextStyle
{
    public
    {
        size:       f32          = 14               // Em of the font, in pixels.
        color:      Vector4      = {1, 1, 1, 1}     // Display color of the glyphs, opacity in W.
        background: Vector4      = {0, 0, 0, 0}     // Display color of the box behind the text; a transparent one draws none.
        padding:    f32          = 3                // Pixels between the text and the edge of its box.
        align:      TextAlign    = .Left            // Where the box lies across the anchor.
        vertical:   TextVertical = .Top             // Where the box lies along the anchor.
        offset:     Vector2                         // Pixels the box moves from the anchor, right and down.
        face:       TextFace                        // Face used for measurement and drawing.
    }
}

// Returns the size in pixels of the box of `text` drawn with `textStyle`, its padding included.
//
// Lines are separated by `\n`. The size is zero when the debug font could not be built.
func measureText(text: string, textStyle: TextStyle = {})->Vector2
{
    let font = debugFont()
    if not font.ready
    {
        return {}
    }

    let layout = textLayout(font, text, textStyle)
    return {layout.width + textStyle.padding * 2, layout.height + textStyle.padding * 2}
}

// Returns the longest complete prefix of the first line that fits the given width.
internal func fitTextPrefix(text: string, width: f32, textStyle: TextStyle)->string
{
    let font = debugFont()
    if not font.ready
    {
        return ""
    }

    let scale = Math.max(textStyle.size, 1) / cast(f32, AtlasEm)
    var used: f32
    for c, index in text where (c & 0xC0) != 0x80
    {
        used += font.advances[glyphIndex(c == 9 ? 32 : cast(u32, c), textStyle.face)] * scale
        if c == '\n' or used > width
        {
            return text[0 until index]
        }
    }

    return text
}

// Text and rectangles.
impl Writer
{
    // Adds `text` facing the view at `position`, `textStyle.size` pixels high whatever its distance.
    //
    // Each visible character is one record, and a visible background one more. Characters the
    // font does not hold, past printable ASCII, are drawn as `?`; lines are separated by `\n`.
    mtd text(position: Vector3, text: string, textStyle: TextStyle = {}, style: Style = {})
    {
        let font = debugFont()
        if not font.ready or not text.count
        {
            return
        }

        let layout = textLayout(font, text, textStyle)
        let scale  = Math.max(textStyle.size, 1) / cast(f32, AtlasEm)
        let box    = boxOrigin(layout, textStyle)
        if textStyle.background.w > 0
        {
            let size = Vector2{layout.width + textStyle.padding * 2, layout.height + textStyle.padding * 2}
            .add(.Rect, style, Record{a: position, color: packColor(textStyle.background), b: {box.x, box.y, size.x}, width: size.y})
        }

        // Each line is placed in the box by the alignment, its baseline an ascender below its top.
        let color   = packColor(textStyle.color)
        var lineTop = box.y + textStyle.padding
        var start   = 0_u64
        for i in text.count + 1
        {
            if i < text.count and text[i] != '\n'
            {
                continue
            }

            let line     = text[start until i]
            let width    = lineWidth(font, line, textStyle.face) * scale
            var pen      = box.x + textStyle.padding + (layout.width - width) * alignFactor(textStyle.align)
            let baseline = lineTop + font.ascender * scale
            for c in line
            {
                // UTF-8 continuation bytes belong to the character their lead byte starts.
                if (c & 0xC0) == 0x80
                {
                    continue
                }

                let glyph = glyphIndex(c == 9 ? 32 : cast(u32, c), textStyle.face)
                if glyph and font.glyphs[glyph].width
                {
                    .add(.Glyph, style, Record{a: position, color: color, b: {pen, baseline, cast #bit (f32, glyph)}, width: textStyle.size})
                }

                pen += font.advances[glyph] * scale
            }

            lineTop += font.lineHeight * scale
            start   = i + 1
        }
    }

    // Adds `text` at `x` and `y` pixels from the top left of the view, over the scene.
    mtd screenText(x, y: f32, text: string, textStyle: TextStyle = {})
    {
        .text({x, y, 0}, text, textStyle, Style.onScreen())
    }

    // Adds `icon` in a square of `size` pixels with its top left at `x` and `y`.
    mtd screenIcon(x, y: f32, icon: HudIcon, size: f32, color: Vector4)
    {
        if icon != .None and size > 0
        {
            .add(.Glyph,
                 Style.onScreen(),
                 Record{a: {x, y, 0}, color: packColor(color),
                        b: {0, 0, cast #bit (f32, iconGlyph(icon))}, width: size})
        }
    }

    // Adds a rectangle facing the view, `width` by `height` pixels, its top left corner `x` and
    // `y` pixels right of and below `position`.
    mtd rect(position: Vector3, x, y, width, height: f32, color: Vector4, style: Style = {})
    {
        .add(.Rect, style, Record{a: position, color: packColor(color), b: {x, y, width}, width: height})
    }

    // Adds a rectangle `width` by `height` pixels at `x` and `y` pixels from the top left of the
    // view, over the scene.
    mtd screenRect(x, y, width, height: f32, color: Vector4)
    {
        .add(.Rect, Style.onScreen(), Record{a: {0, 0, 0}, color: packColor(color), b: {x, y, width}, width: height})
    }

    // Adds a screen rectangle with antialiased corners of `radius` pixels.
    mtd screenRoundedRect(x, y, width, height, radius: f32, color: Vector4)
    {
        .add(.Rect, Style.onScreen(), Record{a: {0, 0, radius}, color: packColor(color), b: {x, y, width}, width: height})
    }
}

// The size of text before its padding, in pixels.
private struct TextLayout
{
    width:  f32
    height: f32
}

// Returns the size of the lines of `text`, drawn with `textStyle`.
private func textLayout(font: *const FontAtlas, text: string, textStyle: TextStyle)->TextLayout
{
    let scale = Math.max(textStyle.size, 1) / cast(f32, AtlasEm)
    var result: #returntype
    var lines = 1_u32
    var start = 0_u64
    for i in text.count + 1
    {
        if i < text.count and text[i] != '\n'
        {
            continue
        }

        result.width = Math.max(result.width, lineWidth(font, text[start until i], textStyle.face) * scale)
        if i < text.count
        {
            lines += 1
        }

        start = i + 1
    }

    // The last line reaches its descender; the others are one line height apart.
    result.height = (cast(f32, lines - 1) * font.lineHeight + font.ascender + font.descender) * scale
    return result
}

// Returns the advance of `line`, in atlas pixels.
private func lineWidth(font: *const FontAtlas, line: string, face: TextFace)->f32
{
    var result: f32
    for c in line where (c & 0xC0) != 0x80
    {
        result += font.advances[glyphIndex(c == 9 ? 32 : cast(u32, c), face)]
    }

    return result
}

// Returns the top left corner of the box of a laid out text from its anchor, in pixels.
private func boxOrigin(layout: TextLayout, textStyle: TextStyle)->Vector2
{
    let width  = layout.width + textStyle.padding * 2
    let height = layout.height + textStyle.padding * 2
    let x      = -width * alignFactor(textStyle.align)
    var y: f32
    switch textStyle.vertical
    {
    case .Top:    y = 0
    case .Middle: y = -height * 0.5
    case .Bottom: y = -height
    }

    return {x + textStyle.offset.x, y + textStyle.offset.y}
}

// Returns the share of its width a box lies left of its anchor.
private func alignFactor(align: TextAlign)->f32
{
    switch align
    {
    case .Left:   return 0
    case .Center: return 0.5
    case .Right:  return 1
    }
}
