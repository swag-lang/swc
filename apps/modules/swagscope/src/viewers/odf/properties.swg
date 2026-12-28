#global internal
#global namespace Viewers.Odf

using Core

enum EdgeKind { None, Dotted, Dashed, Solid, Double }
enum CellSide { Left, Right, Top, Bottom }

struct EdgeLine
{
    kind:  EdgeKind
    width: f64     // In points.
    color: String
}

// What a cell style says beyond the plain CSS of its content.
struct CellLook
{
    edges:    [CellSide] EdgeLine
    edged:    [CellSide] bool     // The style says something of that edge.
    fill:     String     // The background color, or empty.
    painted:  bool       // The style says something of the background.
    align:    String     // `top`, `middle` or `bottom`, or empty.
    turn:     s32        // The text reads upwards when negative, and downwards when positive.
    directed: bool       // The style says how the text reads.
}

func edgeCss(kind: EdgeKind)->string
{
    switch kind
    {
    case .Dotted: return "dotted"
    case .Dashed: return "dashed"
    case .Solid:  return "solid"
    case .Double: return "double"
    default:      return "none"
    }
}

// Reads `0.5pt solid #000000`. The page has no equivalent of some patterns, which take the closest one.
private func parseEdge(value: string)->struct { line: EdgeLine, valid: bool }
{
    if value == "none" or value == "hidden"
    {
        return {{}, true}
    }

    let words = Tokenize.split(value, ' '_rune)
    if words.count != 3
    {
        return {{}, false}
    }

    let width = points(words[0])
    let color = rgb(words[2])
    if not width.valid or width.value < 0 or width.value > 24 or color.isEmpty()
    {
        return {{}, false}
    }

    var line = EdgeLine{.Solid, width.value, color}
    switch words[1]
    {
    case "solid", "groove", "ridge", "inset", "outset":
        break

    case "dotted":
        line.kind = .Dotted

    case "dashed", "fine-dashed", "dash-dot", "dash-dot-dot":
        line.kind = .Dashed

    case "double", "double-thin":
        line.kind = .Double

    default:

        // The other styles draw two lines of unequal widths, such as `thin-thick-medium-gap`.
        if not Utf8.endsWith(words[1], "-gap")
        {
            return {{}, false}
        }

        line.kind = .Double
    }

    if width.value == 0
    {
        line = {}
    }

    return {line, true}
}

// ODF properties adapt to the existing reading typography and point-based paragraph model.
struct Properties
{
    id:          u32     // Tells the looks that a finished `StyleCatalog` gives apart.
    run:         Docx.RunFormat
    paragraph:   Docx.ParagraphFormat
    cellCss:     String
    scale:       f64 = 1
    relWidth:    f64              // The share of the table a column owns, from `style:rel-column-width`.
    exact:       bool             // A row height the content cannot exceed.
    columnBreak: bool             // The paragraph starts a new column.
    masterPage:  String           // The master page the paragraph starts a page with: `style:master-page-name`.
    wrap:        String           // How text flows around a frame: `style:wrap`.
    placement:   String           // Where a frame sits horizontally: `style:horizontal-pos`.
    placeFrom:   String           // What its offset measures from: `style:horizontal-rel`.
    placeUp:     String           // Where a frame sits vertically: `style:vertical-pos`.
    placeUpFrom: String           // What its vertical offset measures from: `style:vertical-rel`.
    section:     PageGeometry     // The columns a text section declares: `style:section-properties`.
    listStyle:   String           // The list style that a paragraph style names, which can be empty: `style:list-style-name`.
    listNamed:   bool
    look:        CellLook
    separate:    bool     // Each cell of the table draws its own borders: `table:border-model`.
    rightFirst:  bool     // The first column of the table is the rightmost.
    padTop:      f64      // Cell padding in points, which a row of the column flow estimate adds.
    padBottom:   f64
    padLeft:     f64
    padRight:    f64
    padded:      bool
    tableWidth:  f64     // The authored table width in points, or 0.
    tableShare:  f64     // The authored table width as a percentage, or 0.
    columnWidth: f64     // The authored width of a table column in points, or 0.
    rowHeight:   f64     // The authored minimum or fixed height of a row in points, or 0.
    limited:     bool
}

private const BorderNames = ["border", "border-left", "border-right", "border-top", "border-bottom"]

impl Properties
{
    mtd overlay(other: *const Properties)
    {
        .run.overlay(ref other.run)
        .paragraph.overlay(ref other.paragraph)
        if other.run.size
        {
            .scale = other.scale
        }
        else if other.scale != 1
        {
            if .run.size
            {
                .run.size = cast(u32, Math.clamp(Math.round(cast(f64, .run.size) * other.scale), 1, 800))
            }
            else
            {
                .scale *= other.scale
            }
        }

        if .scale < 0.05 or .scale > 16
        {
            .scale   = Math.clamp(.scale, 0.05, 16)
            .limited = true
        }

        .overlayFrame(other)
        if not other.cellCss.isEmpty()
        {
            .cellCss += other.cellCss
            if .cellCss.count > 2048
            {
                .cellCss = other.cellCss
                .limited = true
            }
        }

        .limited = .limited or other.limited or .run.limited or .paragraph.limited
    }

    private mtd overlayFrame(other: *const Properties)
    {
        .relWidth    = other.relWidth > 0 ? other.relWidth : .relWidth
        .exact       = .exact or other.exact
        .columnBreak = .columnBreak or other.columnBreak
        .masterPage  = other.masterPage.isEmpty() ? .masterPage : other.masterPage
        .wrap        = other.wrap.isEmpty() ? .wrap : other.wrap
        .placement   = other.placement.isEmpty() ? .placement : other.placement
        .placeFrom   = other.placeFrom.isEmpty() ? .placeFrom : other.placeFrom
        .placeUp     = other.placeUp.isEmpty() ? .placeUp : other.placeUp
        .placeUpFrom = other.placeUpFrom.isEmpty() ? .placeUpFrom : other.placeUpFrom
        if other.listNamed
        {
            .listStyle = other.listStyle
            .listNamed = true
        }

        .section     = other.section.valid ? other.section : .section
        .tableWidth  = other.tableWidth > 0 ? other.tableWidth : .tableWidth
        .tableShare  = other.tableShare > 0 ? other.tableShare : .tableShare
        .columnWidth = other.columnWidth > 0 ? other.columnWidth : .columnWidth
        .rowHeight   = other.rowHeight > 0 ? other.rowHeight : .rowHeight
        .overlayLook(ref other.look)
        .separate   = .separate or other.separate
        .rightFirst = .rightFirst or other.rightFirst
        if other.padded
        {
            .padTop    = other.padTop
            .padBottom = other.padBottom
            .padLeft   = other.padLeft
            .padRight  = other.padRight
            .padded    = true
        }
    }

    private mtd overlayLook(other: *const CellLook)
    {
        for edged, side in other.edged where edged
        {
            .look.edges[side] = other.edges[side]
            .look.edged[side] = true
        }

        if other.painted
        {
            .look.fill    = other.fill
            .look.painted = true
        }

        if other.directed
        {
            .look.turn     = other.turn
            .look.directed = true
        }

        .look.align = other.align.isEmpty() ? .look.align : other.align
    }

    mtd readText(token: *const Package.Token, fonts: *const HashTable!{String, String}, automaticColors: bool)
    {
        if let value = token.attribute("font-weight")
        {
            let weight = catch StrConv.toU32(value) orelse 0
            if value == "bold" or weight >= 600
            {
                .run.bold = .On
            }
            else if value == "normal" or (weight >= 100 and weight <= 500)
            {
                .run.bold = .Off
            }
            else
            {
                .limited = true
            }
        }

        if let value = token.attribute("font-style")
        {
            .run.italic = value == "normal" ? .Off : .On
        }

        if let value = token.attribute("text-underline-style")
        {
            .run.underline = value == "none" ? .Off : .On
        }

        if let value = token.attribute("text-line-through-style")
        {
            .run.strike = value == "none" ? .Off : .On
        }

        if let value = token.attribute("display")
        {
            .run.hidden = value == "none" ? .On : .Off
        }

        if let value = token.attribute("font-size")
        {
            if Utf8.endsWith(value, "%")
            {
                let percent = catch StrConv.toF64(value[until value.count - 1]) orelse 0
                if Math.isFinite(percent) and percent >= 5 and percent <= 400
                {
                    .scale = percent / 100
                }
                else
                {
                    .limited = true
                }
            }
            else
            {
                let size = points(value)
                if size.valid and size.value > 0 and size.value <= 400
                {
                    .run.size = cast(u32, Math.max(Math.round(size.value * 2), 1))
                }
                else
                {
                    .limited = true
                }
            }
        }

        if let value = token.attribute("color")
        {
            let color = rgb(value)
            if not color.isEmpty()
            {
                .run.color = color
            }
            else
            {
                .limited = true
            }
        }
        else if automaticColors and token.attribute("use-window-font-color") == "true"
        {
            .run.color = "auto"
        }

        if let value = token.attribute("background-color")
        {
            if value == "transparent"
            {
                .run.highlight = "none"
            }
            else
            {
                let color = rgb(value)
                if not color.isEmpty()
                {
                    .run.highlight = color
                }
                else
                {
                    .limited = true
                }
            }
        }

        let named  = token.attribute("font-name")
        var family = token.attribute("font-family") orelse ""
        if named
        {
            if let font = fonts.tryFind(String.from(named))
            {
                family = font.value
            }
        }

        if family.count
        {
            .run.family = fontFamily(family)
            if .run.family.isEmpty()
            {
                .limited = true
            }
        }
    }

    mtd readParagraph(token: *const Package.Token)
    {
        if let value = token.attribute("text-align")
        {
            if value == "start" or value == "left"
            {
                .paragraph.alignment = "left"
            }
            else if value == "end" or value == "right"
            {
                .paragraph.alignment = "right"
            }
            else if value == "center" or value == "justify"
            {
                .paragraph.alignment = value
            }
            else
            {
                .limited = true
            }
        }

        let names = ["margin-top", "margin-bottom", "margin-left", "margin-right", "text-indent"]
        for name, index in names
        {
            let value = token.attribute(name)
            if not value
            {
                continue
            }

            let length = points(value)
            if not length.valid
            {
                .limited = true
                continue
            }

            let twips = cast(s32, Math.round(length.value * 20))
            switch index
            {
            case 0:
                .paragraph.before = Math.max(twips, 0)

            case 1:
                .paragraph.after = Math.max(twips, 0)

            case 2:
                .paragraph.left       = twips
                .paragraph.indentMask |= 1

            case 3:
                .paragraph.right      = twips
                .paragraph.indentMask |= 2

            case 4:
                .paragraph.first      = twips
                .paragraph.indentMask |= 4
            }
        }

        if let value = token.attribute("line-height")
        {
            if Utf8.endsWith(value, "%")
            {
                let percent = catch StrConv.toF64(value[until value.count - 1]) orelse 0
                if Math.isFinite(percent) and percent > 0 and percent <= 1000
                {
                    .paragraph.line     = cast(s32, Math.round(percent * 2.4))
                    .paragraph.lineRule = "auto"
                }
                else
                {
                    .limited = true
                }
            }
            else if value == "normal"
            {
                .paragraph.line     = 240
                .paragraph.lineRule = "auto"
            }
            else
            {
                let length = points(value)
                if length.valid and length.value > 0
                {
                    .paragraph.line     = cast(s32, Math.round(length.value * 20))
                    .paragraph.lineRule = "exact"
                }
                else
                {
                    .limited = true
                }
            }
        }

        if let value = token.attribute("break-before")
        {
            .paragraph.pageBefore = value == "page" ? .On : .Off
            .columnBreak = value == "column"
        }
    }

    // A column style carries its authored width and its share of the table. Writer lays the
    // columns out by the share when both exist, so the share wins in the reading projection.
    mtd readColumn(token: *const Package.Token)
    {
        let numbers: Globalization.NumberFormatInfo
        if let value = token.attribute("column-width")
        {
            let width = points(value)
            if width.valid and width.value > 0
            {
                .columnWidth = width.value
                .cellCss     += Format.toString("width:%pt;", numbers.format(width.value, 3))
            }
        }

        if let value = token.attribute("rel-column-width")
        {
            let share = Utf8.endsWith(value, "*") ? catch StrConv.toF64(value[until value.count - 1]) orelse 0 : 0.0_f64
            if Math.isFinite(share) and share > 0 and share <= 1_000_000
            {
                .relWidth = share
            }
            else
            {
                .limited = true
            }
        }
    }

    // A minimum row height can be exceeded by the row's content. A fixed height clips it. The
    // border box counts the cell padding and rules that the authored height includes.
    mtd readRow(token: *const Package.Token)
    {
        let numbers: Globalization.NumberFormatInfo
        .readBackground(token)
        let minimum = token.attribute("min-row-height") orelse ""
        let fixed   = token.attribute("row-height") orelse ""
        let value   = minimum.count ? minimum : fixed
        if not value.count
        {
            return
        }

        let height = points(value)
        if not height.valid or height.value <= 0
        {
            .limited = true
            return
        }

        // Writer saves an exact row as `row-height`. An optimal row grows to fit its content.
        .exact     = not minimum.count and token.attribute("use-optimal-row-height") != "true"
        .rowHeight = height.value
        if .exact
        {
            .cellCss += Format.toString("box-sizing:border-box;height:%pt;overflow:hidden;", numbers.format(height.value, 3))
        }
        else
        {
            .cellCss += Format.toString("box-sizing:border-box;min-height:%pt;", numbers.format(height.value, 3))
        }
    }

    // Carries the authored table measure and alignment into the HTML reading projection.
    mtd readTable(token: *const Package.Token)
    {
        .readBox(token)
        let numbers: Globalization.NumberFormatInfo
        if let value = token.attribute("width")
        {
            let width = points(value)
            if width.valid and width.value > 0
            {
                .tableWidth = width.value
                .cellCss    += Format.toString("width:%pt;", numbers.format(width.value, 3))
            }
            else
            {
                .limited = true
            }
        }

        if let value = token.attribute("rel-width")
        {
            var percent = 0.0_f64
            if Utf8.endsWith(value, "%")
            {
                percent = catch StrConv.toF64(value[until value.count - 1]) orelse 0
            }

            if Math.isFinite(percent) and percent > 0 and percent <= 400
            {
                .tableShare = percent
                .cellCss    += Format.toString("width:%", numbers.format(percent, 3))
                .cellCss    += "%;"
            }
            else
            {
                .limited = true
            }
        }

        .separate   = token.attribute("border-model") == "separating"
        .rightFirst = Utf8.startsWith(token.attribute("writing-mode") orelse "", "rl")
        for edge in ["margin-left", "margin-right", "margin-top", "margin-bottom"]
        {
            if let value = token.attribute(edge)
            {
                let margin = points(value)
                if margin.valid
                {
                    .cellCss += Format.toString("%:%pt;", edge, numbers.format(margin.value, 3))
                }
                else
                {
                    .limited = true
                }
            }
        }

        switch token.attribute("align") orelse ""
        {
        case "left":        .cellCss += "margin-right:auto;"
        case "right":       .cellCss += "margin-left:auto;"
        case "center":      .cellCss += "margin-left:auto;margin-right:auto;"
        case "", "margins": return
        default:            .limited = true
        }
    }

    private mtd readBackground(token: *const Package.Token)
    {
        let value = token.attribute("background-color") orelse ""
        if value.count
        {
            .look.fill    = rgb(value)
            .look.painted = true
            .limited      = .limited or (.look.fill.isEmpty() and value != "transparent")
        }
    }

    mtd readCell(token: *const Package.Token)
    {
        .readBox(token)
        .readBackground(token)
        for name, index in BorderNames
        {
            let value = token.attribute(name)
            if not value
            {
                continue
            }

            let edge = parseEdge(value)
            .limited = .limited or not edge.valid
            for _, side in .look.edges where not index or cast(u64, side) == index - 1
            {
                .look.edges[side] = edge.line
                .look.edged[side] = true
            }
        }

        let align = token.attribute("vertical-align") orelse ""
        if align == "top" or align == "middle" or align == "bottom"
        {
            .look.align = align
        }

        let mode = token.attribute("writing-mode") orelse ""
        if mode.count and mode != "page"
        {
            .look.directed = true
            .look.turn     = Utf8.startsWith(mode, "bt") ? -1 : (Utf8.startsWith(mode, "tb") ? 1 : 0)
        }
    }

    // The background and the padding, in CSS.
    private mtd readBox(token: *const Package.Token)
    {
        let numbers: Globalization.NumberFormatInfo
        if let value = token.attribute("background-color")
        {
            let color = rgb(value)
            if value == "transparent"
            {
                .cellCss += "background-color:transparent;"
            }
            else if not color.isEmpty()
            {
                .cellCss += Format.toString("background-color:#%;", color)
            }
            else
            {
                .limited = true
            }
        }

        for name in ["padding", "padding-left", "padding-right", "padding-top", "padding-bottom"]
        {
            let value = token.attribute(name)
            if not value
            {
                continue
            }

            let length = points(value)
            if length.valid and length.value >= 0
            {
                .cellCss += Format.toString("%:%pt;", name, numbers.format(length.value, 3))
                .padded  = true
                if name == "padding" or name == "padding-top"
                {
                    .padTop = length.value
                }

                if name == "padding" or name == "padding-bottom"
                {
                    .padBottom = length.value
                }

                if name == "padding" or name == "padding-left"
                {
                    .padLeft = length.value
                }

                if name == "padding" or name == "padding-right"
                {
                    .padRight = length.value
                }
            }
            else
            {
                .limited = true
            }
        }
    }

    // A frame style carries the box look of the frame and how its anchor lets text flow.
    mtd readGraphic(token: *const Package.Token)
    {
        let numbers: Globalization.NumberFormatInfo
        .readBox(token)
        for name in BorderNames
        {
            let value = token.attribute(name)
            if not value
            {
                continue
            }

            let edge = parseEdge(value)
            .limited = .limited or not edge.valid
            if edge.valid and edge.line.kind == .None
            {
                .cellCss += Format.toString("%:none;", name)
            }
            else if edge.valid
            {
                .cellCss += Format.toString("%:%pt % #%;", name, numbers.format(edge.line.width, 3), edgeCss(edge.line.kind), edge.line.color)
            }
        }

        .wrap        = token.attribute("wrap") orelse ""
        .placement   = token.attribute("horizontal-pos") orelse ""
        .placeFrom   = token.attribute("horizontal-rel") orelse ""
        .placeUp     = token.attribute("vertical-pos") orelse ""
        .placeUpFrom = token.attribute("vertical-rel") orelse ""
        if token.attribute("fill") == "solid"
        {
            let color = rgb(token.attribute("fill-color") orelse "")
            if not color.isEmpty()
            {
                .cellCss += Format.toString("background-color:#%;", color)
            }
        }

        for name in ["margin-top", "margin-bottom", "margin-left", "margin-right"]
        {
            if let value = token.attribute(name)
            {
                let margin = points(value)
                if margin.valid and margin.value >= 0
                {
                    .cellCss += Format.toString("%:%pt;", name, numbers.format(margin.value, 3))
                }
                else
                {
                    .limited = true
                }
            }
        }
    }

    mtd const applyRun(run: *Docx.RunFormat)
    {
        run.overlay(ref .run)
        if .scale != 1
        {
            run.size = cast(u32, Math.clamp(Math.round(cast(f64, run.size ? run.size : 24) * .scale), 1, 800))
        }
    }
}
