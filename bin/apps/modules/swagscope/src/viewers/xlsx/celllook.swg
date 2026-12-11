#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

enum CellHorizontal { General, Left, Center, Right }
enum CellVertical { Bottom, Center, Top }

struct CellFont
{
    face:            maybe *TypeFace
    size:            f32 = 11
    color:           u32 = 0xFF000000
    bold:            bool
    italic:          bool
    underline:       bool
    doubleUnderline: bool
    strike:          bool
    mono:            bool
    limited:         bool
}

impl CellFont
{
    mtd const familyStyle()->FontFamilyStyle
    {
        return .bold ? (.italic ? FontFamilyStyle.BoldItalic : .Bold) : (.italic ? FontFamilyStyle.Italic : .Regular)
    }

    mtd resolveFamily(name: string)
    {
        func carlitoFace(style: FontFamilyStyle)->*TypeFace fail
        {
            switch #complete style
            {
            case .Regular, .Light: return try TypeFace.create("scope:carlito-regular", #include("../../../vendor/carlito/Carlito-Regular.ttf"))
            case .Bold, .SemiBold: return try TypeFace.create("scope:carlito-bold", #include("../../../vendor/carlito/Carlito-Bold.ttf"))
            case .Italic:          return try TypeFace.create("scope:carlito-italic", #include("../../../vendor/carlito/Carlito-Italic.ttf"))
            case .BoldItalic:      return try TypeFace.create("scope:carlito-bold-italic", #include("../../../vendor/carlito/Carlito-BoldItalic.ttf"))
            }
        }

        if not name.count
        {
            return
        }

        let family = String.toLower(name)
        .mono = family == "courier new" or
                family == "courier" or
                family == "consolas" or
                family == "cascadia mono" or
                family == "cascadia code" or
                family == "monospace"
        let style = .familyStyle()
        .face = catch FontFamily.createTypeFace(name, style) orelse null
        if not .face
        {
            switch family.toString()
            {
            case "calibri", "carlito":
                if family == "calibri"
                {
                    .face = catch FontFamily.createTypeFace("Carlito", style) orelse null
                }

                if not .face
                {
                    catch { .face = try carlitoFace(style) }
                }

            case "arial":
                .face = catch FontFamily.createTypeFace("Liberation Sans", style) orelse null

            case "times new roman":
                .face = catch FontFamily.createTypeFace("Liberation Serif", style) orelse null
            }
        }
    }

    mtd const pixelSize()->u32 => cast(u32, Math.max(Math.round(.size * 4 / 3), 1))

    mtd const create(theme: *Theme, cache: *FontCache)->*Font
    {
        let size = .pixelSize()
        if let face = .face
        {
            return cache.createFont(face, size)
        }

        let style = .familyStyle()
        return .mono ? theme.createDefaultFontFs(size, style) : theme.createDefaultFont(size, style)
    }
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
    {
        for edge, index in .edges where edge.width > 0 and (mask & (1_u32 << index))
        {
            var first, last: Math.Point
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
