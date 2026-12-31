#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

enum CellHorizontal { General, Left, Center, Right }
enum CellVertical { Bottom, Center, Top }

struct CellFont
{
    size:            f32 = 11
    color:           u32 = 0xFF000000
    bold:            bool
    italic:          bool
    underline:       bool
    doubleUnderline: bool
    strike:          bool
    mono:            bool
    limited:         bool
    digitEm:         f32     // Advance of a decimal digit in em units, or zero when unknown.
}

impl CellFont
{
    mtd const familyStyle()->FontFamilyStyle
    {
        return .bold ? (.italic ? FontFamilyStyle.BoldItalic : .Bold) : (.italic ? FontFamilyStyle.Italic : .Regular)
    }

    mtd resolveFamily(name: string)
    {
        if not name.count
        {
            return
        }

        let family = String.toLower(name)
        .mono = Utf8.contains(family, "mono") or
                Utf8.contains(family, "courier") or
                Utf8.contains(family, "consolas")

        // Digit advances of the common Office faces and their metric-compatible substitutes.
        if .mono
        {
            .digitEm = Utf8.contains(family, "consolas") ? 0.55 : 0.6
        }
        else if Utf8.contains(family, "calibri") or Utf8.contains(family, "carlito")
        {
            .digitEm = 0.507
        }
        else if Utf8.contains(family, "arial") or
                Utf8.contains(family, "liberation sans") or
                Utf8.contains(family, "helvetica")
        {
            .digitEm = 0.556
        }
        else if Utf8.contains(family, "verdana") or Utf8.contains(family, "dejavu sans")
        {
            .digitEm = 0.636
        }
        else if Utf8.contains(family, "times") or Utf8.contains(family, "liberation serif")
        {
            .digitEm = 0.5
        }
        else if Utf8.contains(family, "tahoma")
        {
            .digitEm = 0.546
        }
        else if Utf8.contains(family, "segoe ui")
        {
            .digitEm = 0.55
        }
    }

    mtd const pixelSize(scale = 1.0_f32)->u32 => cast(u32, Math.max(Math.round(.size * 4 / 3 * scale), 1))
}

// Creates the face of a cell font, enlarged or reduced by the view `scale`.
func createCellFont(font: CellFont, theme: *Theme, scale = 1.0_f32)->*Font
{
    let size  = font.pixelSize(scale)
    let style = font.familyStyle()
    return font.mono ? theme.createDefaultFontFs(size, style) : theme.createDefaultFont(size, style)
}

struct CellEdge
{
    color:      u32 = 0xFF000000
    width:      f32
    dash:       DashStyle
    doubleLine: bool
}

impl CellEdge
{
    mtd readStyle(kind: string)->bool
    {
        deref me = {}
        switch kind
        {
        case "none":
            .width = 0

        case "hair":
            .width = 0.5

        case "thin":
            .width = 1

        case "medium":
            .width = 2

        case "thick":
            .width = 3

        case "double":
            .width      = 1
            .doubleLine = true

        case "dotted":
            .width = 1
            .dash  = .Dot

        case "dashed":
            .width = 1
            .dash  = .Dash

        case "mediumDashed":
            .width = 2
            .dash  = .Dash

        case "dashDot":
            .width = 1
            .dash  = .DashDot

        case "mediumDashDot":
            .width = 2
            .dash  = .DashDot

        default:
            return false
        }

        return true
    }
}

struct CellAlignment
{
    horizontal: CellHorizontal
    vertical:   CellVertical
    wrap:       bool
    indent:     u32
    rotation:   s16
    mask:       u32
    limited:    bool
}

impl CellAlignment
{
    mtd read(token: *const Package.Token)
    {
        if let value = token.attribute("horizontal")
        {
            .mask |= 1
            switch value
            {
            case "general": .horizontal = .General
            case "left":    .horizontal = .Left
            case "center":  .horizontal = .Center
            case "right":   .horizontal = .Right
            default:        .limited = true
            }
        }

        if let value = token.attribute("vertical")
        {
            .mask |= 2
            switch value
            {
            case "bottom": .vertical = .Bottom
            case "center": .vertical = .Center
            case "top":    .vertical = .Top
            default:       .limited = true
            }
        }

        if let value = token.attribute("wrapText")
        {
            .mask |= 4
            .wrap = value == "1" or value == "true"
        }

        if let value = token.attribute("indent")
        {
            .mask   |= 8
            .indent = catch StrConv.toU32(value) orelse Swag.U32.Max
            if .indent > 250
            {
                .indent  = 0
                .limited = true
            }
        }

        if let value = token.attribute("textRotation")
        {
            .mask |= 16
            let rotation = catch StrConv.toS16(value) orelse -1
            if rotation >= 0 and rotation <= 180
            {
                .rotation = rotation <= 90 ? -rotation : rotation - 90
            }
            else
            {
                .limited = true
            }
        }

        if token.attribute("shrinkToFit") == "1"
        {
            .limited = true
        }
    }

    mtd apply(other: *const CellAlignment)
    {
        if other.mask & 1
        {
            .horizontal = other.horizontal
        }

        if other.mask & 2
        {
            .vertical = other.vertical
        }

        if other.mask & 4
        {
            .wrap = other.wrap
        }

        if other.mask & 8
        {
            .indent = other.indent
        }

        if other.mask & 16
        {
            .rotation = other.rotation
        }

        .mask    |= other.mask
        .limited = .limited or other.limited
    }
}

struct CellLook
{
    font:      CellFont
    fill:      u32
    edges:     [4] CellEdge
    alignment: CellAlignment
    limited:   bool
}

impl CellLook
{
    mtd const hasBorder()->bool
    {
        for edge in .edges where edge.width > 0
        {
            return true
        }

        return false
    }

    mtd const paintBorders(painter: *Painter, rect: Math.Rectangle, mask = 15_u32)
        where ends painter.commandBuffer
        where ends painter.vertexBuffer
    {
        for edge, index in .edges where edge.width > 0 and (mask & (1_u32 << index))
        {
            var first, last: Math.Vector2
            switch index
            {
            case 0: first = {rect.x, rect.y}
                last = {rect.x, rect.bottom()}

            case 1: first = {rect.right(), rect.y}
                last = {rect.right(), rect.bottom()}

            case 2: first = {rect.x, rect.y}
                last = {rect.right(), rect.y}

            case 3: first = {rect.x, rect.bottom()}
                last = {rect.right(), rect.bottom()}
            }

            var pen = Pen.createDash(edge.dash, Color.fromArgb(edge.color), edge.width)
            pen.begCapStyle = .None
            pen.endCapStyle = .None
            painter.drawLine(first, last, pen)
            if edge.doubleLine
            {
                if index < 2
                {
                    first.x += index == 0 ? 2 : -2
                    last.x  = first.x
                }
                else
                {
                    first.y += index == 2 ? 2 : -2
                    last.y  = first.y
                }

                painter.drawLine(first, last, pen)
            }
        }
    }
}

// A left-aligned text cell can use empty, unstyled cells to its right.
func canSpillRight(cell: *const Cell, look: *const CellLook)->bool
{
    return not cell.numeric and
           cell.text.count and
           not look.alignment.wrap and
           not look.alignment.rotation and
           (look.alignment.horizontal == .General or look.alignment.horizontal == .Left) and
           not look.fill and
           not look.hasBorder()
}

func spillStop(sheet: *const Sheet, styles: *const CellStyles, row: u32, neighbors: [..] const Cell)->u32
{
    for ref cell in neighbors
    {
        let look = sheet.namedLook({row, cell.column}, cell.style, styles, includeFont: false)
        if cell.text.count or cell.merge != Swag.U32.Max or look.fill or look.hasBorder()
        {
            return cell.column
        }
    }

    return cast(u32, sheet.columns.count)
}
