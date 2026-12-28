#global internal
#global namespace Viewers.Odp

using Core

enum BitmapFillField
{
    Name
    Mode
    Anchor
    Width
    Height
    OffsetX
    OffsetY
    TileOffset
}

struct BitmapFill
{
    private fields: [BitmapFillField.count] String
}

impl BitmapFill
{
    mtd const value(field: BitmapFillField)->string => .fields[cast(u64, field)].toString()

    // A repeat is supported when the single anchored tile already covers the canvas.
    mtd const bounds(canvas, intrinsic: Math.Vector2)->Math.Rectangle
    {
        func length(value: string, natural: f32)->f32
        {
            if not value.count
            {
                return natural
            }

            let authored = Odf.canvasPoints(value)
            if not authored.valid or authored.value < 0
            {
                return 0
            }

            return authored.value == 0 ? natural : cast(f32, authored.value * 4 / 3)
        }

        let mode = .value(.Mode)
        if mode == "stretch"
        {
            return {0, 0, canvas.x, canvas.y}
        }

        if mode.count and mode != "repeat" and mode != "no-repeat"
        {
            return {}
        }

        for field in [BitmapFillField.OffsetX, .OffsetY]
        {
            let offset = .value(field)
            if offset.count and offset != "0%" and offset != "0"
            {
                return {}
            }
        }

        let tileOffset = .value(.TileOffset)
        if tileOffset.count and tileOffset != "0% vertical" and tileOffset != "0% horizontal"
        {
            return {}
        }

        var anchor: Math.Vector2
        switch .value(.Anchor)
        {
        case "", "top-left": break
        case "top":          anchor = {0.5, 0}
        case "top-right":    anchor = {1, 0}
        case "left":         anchor = {0, 0.5}
        case "center":       anchor = {0.5, 0.5}
        case "right":        anchor = {1, 0.5}
        case "bottom-left":  anchor = {0, 1}
        case "bottom":       anchor = {0.5, 1}
        case "bottom-right": anchor = {1, 1}
        default:             return {}
        }

        let width  = length(.value(.Width), intrinsic.x)
        let height = length(.value(.Height), intrinsic.y)
        if width <= 0 or
           height <= 0 or
           width > 10_500 or
           height > 10_500 or
           (mode != "no-repeat" and (width < canvas.x or height < canvas.y))
        {
            return {}
        }

        return {(canvas.x - width) * anchor.x, (canvas.y - height) * anchor.y, width, height}
    }

    private mtd read(token: *const Package.Token)
    {
        let attributes: [BitmapFillField.count] string = [
            "fill-image-name", "repeat", "fill-image-ref-point", "fill-image-width", "fill-image-height",
            "fill-image-ref-point-x", "fill-image-ref-point-y", "tile-repeat-offset"]
        for attribute, index in attributes
        {
            if let value = token.attribute(attribute)
            {
                .fields[index] = value
            }
        }
    }

    private mtd overlay(other: *const BitmapFill)
    {
        for value, index in other.fields where value.count
        {
            .fields[index] = value
        }
    }
}

enum CellSide
{
    Left
    Top
    Right
    Bottom
}

// One line around a table cell, in canvas pixels. A line without a width is not drawn.
struct CellEdge
{
    width: f32
    kind:  String
    color: String
}

struct Paint
{
    fill:           String
    line:           String
    lineWidth:      f32     = 1
    inset:          [4] f32
    mask:           u32
    centered:       Docx.FormatSwitch
    bottomed:       Docx.FormatSwitch
    textAlign:      String
    wrap:           Docx.FormatSwitch     // Whether the text of the shape breaks at its sides (`fo:wrap-option`).
    showMaster:     Docx.FormatSwitch
    showBackground: Docx.FormatSwitch
    showPageNumber: Docx.FormatSwitch
    fillEnabled:    Docx.FormatSwitch
    fillBitmap:     bool
    fillGradient:   bool
    fillHatch:      bool
    hatchSolid:     bool
    gradientName:   String
    hatchName:      String
    bitmap:         BitmapFill
    lineEnabled:    Docx.FormatSwitch
    lineDashed:     Docx.FormatSwitch
    roundedJoin:    Docx.FormatSwitch
    lineCap:        String     // `butt`, `round` or `square`.
    pathRule:       String
    dashName:       String
    markerStart:    String
    markerEnd:      String
    markerWidth:    [2] f32 = [-1, -1]
    markerCentered: [2] Docx.FormatSwitch
    fillAlpha:      f32     = 1
    lineAlpha:      f32     = 1
    edges:          [4] CellEdge     // The lines around a table cell, by `CellSide`.
    edgeMask:       u32
    limited:        bool
}

// Reads an opacity written as a percentage or a fraction, or its complement for a transparency.
// Returns a negative value when the text is not one.
private func opacity(value: string, transparency: bool)->f32
{
    var text    = Latin1.trim(value)
    var percent = false
    if text.count > 1 and text[text.count - 1] == '%'_u8
    {
        text    = text[until text.count - 1]
        percent = true
    }

    let number = catch StrConv.toF64(text) orelse -1.0_f64
    let scaled = percent ? number / 100 : number
    if not Math.isFinite(scaled) or scaled < 0 or scaled > 1
    {
        return -1
    }

    return cast(f32, transparency ? 1 - scaled : scaled)
}

private impl Paint
{
    internal mtd overlay(other: *const Paint)
        where .fill keeps other
    {
        if other.mask & 1
        {
            .fill = other.fill
        }

        if other.mask & 2
        {
            .line = other.line
        }

        if other.mask & 4
        {
            .lineWidth = other.lineWidth
        }

        for index in 4 where other.mask & (8_u32 << index)
        {
            .inset[index] = other.inset[index]
        }

        if other.centered != .Inherit
        {
            .centered = other.centered
        }

        if other.bottomed != .Inherit
        {
            .bottomed = other.bottomed
        }

        if other.wrap != .Inherit
        {
            .wrap = other.wrap
        }

        if other.textAlign.count
        {
            .textAlign = other.textAlign
        }

        if other.showMaster != .Inherit
        {
            .showMaster = other.showMaster
        }

        if other.showBackground != .Inherit
        {
            .showBackground = other.showBackground
        }

        if other.showPageNumber != .Inherit
        {
            .showPageNumber = other.showPageNumber
        }

        if other.fillEnabled != .Inherit
        {
            .fillEnabled  = other.fillEnabled
            .fillBitmap   = other.fillBitmap
            .fillGradient = other.fillGradient
            .fillHatch    = other.fillHatch
        }

        if other.gradientName.count
        {
            .gradientName = other.gradientName
        }

        if other.hatchName.count
        {
            .hatchName = other.hatchName
        }

        if other.mask & 0x80000000
        {
            .hatchSolid = other.hatchSolid
        }

        .bitmap.overlay(ref other.bitmap)
        if other.lineEnabled != .Inherit
        {
            .lineEnabled = other.lineEnabled
        }

        if other.lineDashed != .Inherit
        {
            .lineDashed = other.lineDashed
        }

        if other.roundedJoin != .Inherit
        {
            .roundedJoin = other.roundedJoin
        }

        if other.lineCap.count
        {
            .lineCap = other.lineCap
        }

        if other.dashName.count
        {
            .dashName = other.dashName
        }

        if other.markerStart.count
        {
            .markerStart = other.markerStart
        }

        if other.markerEnd.count
        {
            .markerEnd = other.markerEnd
        }

        for end in 2
        {
            if other.markerWidth[end] >= 0
            {
                .markerWidth[end] = other.markerWidth[end]
            }

            if other.markerCentered[end] != .Inherit
            {
                .markerCentered[end] = other.markerCentered[end]
            }
        }

        if other.mask & 0x80
        {
            .fillAlpha = other.fillAlpha
        }

        if other.mask & 0x100
        {
            .lineAlpha = other.lineAlpha
        }

        if other.pathRule.count
        {
            .pathRule = other.pathRule
        }

        for side in 4 where other.edgeMask & (1_u32 << side)
        {
            .edges[side] = other.edges[side]
        }

        .edgeMask |= other.edgeMask
        .mask     |= other.mask
        .limited  = .limited or other.limited
    }

    // Reads the lines and the room around the text of a table cell. Draw writes the lines with the paragraph
    // properties of the cell style, and other producers with its cell properties.
    mtd readCell(token: *const Package.Token)
    {
        for name, index in ["border-left", "border-top", "border-right", "border-bottom"]
        {
            let value = token.attribute(name) orelse token.attribute("border")
            if not value
            {
                continue
            }

            .edgeMask     |= 1_u32 << index
            .edges[index] = {}
            let words = Tokenize.split(value, ' '_rune)
            if words.count != 3
            {
                .limited = .limited or value != "none"
                continue
            }

            let width = Odf.canvasPoints(words[0])
            let color = Odf.rgb(words[2])
            let kind  = words[1]
            if width.valid and width.value >= 0 and width.value <= 24 and not color.isEmpty()
            {
                let known = kind == "dotted" or kind == "dashed" or kind == "double"
                .edges[index] = {cast(f32, width.value * 4 / 3), known ? kind : "solid", color}
            }
            else
            {
                .limited = true
            }
        }
    }

    mtd read(token: *const Package.Token, drawingPage: bool)
    {
        if let value = token.attribute("marker-start")
        {
            .markerStart = String.from(value)
        }

        if let value = token.attribute("marker-end")
        {
            .markerEnd = String.from(value)
        }

        for name, end in ["marker-start-width", "marker-end-width"]
        {
            if let value = token.attribute(name)
            {
                let size = Odf.points(value)
                if size.valid and size.value >= 0 and size.value <= 144
                {
                    .markerWidth[end] = cast(f32, size.value * 4 / 3)
                }
                else
                {
                    .limited = true
                }
            }
        }

        for name, end in ["marker-start-center", "marker-end-center"]
        {
            if let value = token.attribute(name)
            {
                .markerCentered[end] = value == "true" or value == "1" ? .On : .Off
            }
        }

        for name in ["stroke-dash", "stroke-dash-name"]
        {
            if let value = token.attribute(name)
            {
                .dashName = String.from(value)
            }
        }

        if let value = token.attribute("stroke-linejoin")
        {
            switch value
            {
            case "miter": .roundedJoin = .Off
            case "round": .roundedJoin = .On
            default:      .limited = true
            }
        }

        if let value = token.attribute("stroke-linecap")
        {
            if value == "butt" or value == "round" or value == "square"
            {
                .lineCap = value
            }
            else
            {
                .limited = true
            }
        }

        if let value = token.attribute("stroke-miterlimit")
        {
            if value != "4"
            {
                .limited = true
            }
        }

        if let value = token.attribute("shadow")
        {
            if value != "hidden"
            {
                .limited = true
                for name in ["shadow-offset-x", "shadow-offset-y", "shadow-color", "shadow-blur"]
                {
                    if token.attribute(name) != null
                    {
                        .limited = true
                    }
                }
            }
        }

        for name in ["opacity", "fill-opacity", "stroke-opacity", "transparency", "fill-transparency", "stroke-transparency"]
        {
            if let value = token.attribute(name)
            {
                let alpha = opacity(value, transparency: Utf8.contains(name, "transparency"))
                if alpha < 0
                {
                    .limited = true
                }
                else if Utf8.contains(name, "stroke")
                {
                    .mask      |= 0x100
                    .lineAlpha = alpha
                }
                else
                {
                    .mask      |= 0x80
                    .fillAlpha = alpha
                }
            }
        }

        if let value = token.attribute("image-opacity")
        {
            if value != "100%"
            {
                .limited = true
            }
        }

        if let value = token.attribute("color-mode")
        {
            if value != "standard"
            {
                .limited = true
            }
        }

        if let value = token.attribute("gamma")
        {
            if value != "100%"
            {
                .limited = true
            }
        }

        for name in ["luminance", "contrast", "red", "green", "blue"]
        {
            if let value = token.attribute(name)
            {
                if value != "0%"
                {
                    .limited = true
                }
            }
        }

        if let value = token.attribute("mirror")
        {
            if value != "none"
            {
                .limited = true
            }
        }

        if let value = token.attribute("textarea-horizontal-align")
        {
            if value == "left" or
               value == "right" or
               value == "center" or
               value == "justify" or
               value == "start" or
               value == "end"
            {
                .textAlign = value
            }
            else
            {
                .limited = true
            }
        }

        if let value = token.attribute("background-objects-visible")
        {
            .showMaster = value == "false" ? .Off : .On
        }

        if let value = token.attribute("background-visible")
        {
            .showBackground = value == "false" ? .Off : .On
        }

        if drawingPage
        {
            if let value = token.attribute("display-page-number")
            {
                .showPageNumber = value == "true" or value == "1" ? .On : .Off
            }
        }

        if let value = token.attribute("fill")
        {
            if value == "none"
            {
                .fillEnabled = .Off
            }
            else if value == "solid" or (drawingPage and value == "bitmap")
            {
                .fillEnabled  = .On
                .fillBitmap   = value == "bitmap"
                .fillGradient = false
                .fillHatch    = false
            }
            else if value == "gradient" or value == "hatch"
            {
                .fillEnabled  = .On
                .fillBitmap   = false
                .fillGradient = value == "gradient"
                .fillHatch    = value == "hatch"
            }
            else
            {
                .fillEnabled = .Off
                .limited     = true
            }
        }

        if drawingPage
        {
            .bitmap.read(token)
        }

        if let value = token.attribute("svg:fill-rule")
        {
            .pathRule = value
        }

        if let value = token.attribute("fill-gradient-name")
        {
            .gradientName = String.from(value)
        }

        if let value = token.attribute("fill-hatch-name")
        {
            .hatchName = String.from(value)
        }

        if let value = token.attribute("fill-hatch-solid")
        {
            .mask       |= 0x80000000
            .hatchSolid = value == "true" or value == "1"
        }

        if let value = token.attribute("fill-color")
        {
            .mask |= 1
            .fill = Odf.rgb(value)
            if .fill.isEmpty()
            {
                .limited = true
            }
        }

        if let value = token.attribute("stroke")
        {
            if value == "none"
            {
                .lineEnabled = .Off
            }
            else if value == "solid" or value == "dash"
            {
                .lineEnabled = .On
                .lineDashed  = value == "dash" ? .On : .Off
            }
            else
            {
                .lineEnabled = .Off
                .limited     = true
            }
        }

        if let value = token.attribute("stroke-color")
        {
            .mask |= 2
            .line = Odf.rgb(value)
            if .line.isEmpty()
            {
                .limited = true
            }
        }

        if let value = token.attribute("stroke-width")
        {
            let size = Odf.points(value)
            if size.valid and size.value >= 0 and size.value <= 24
            {
                .mask      |= 4
                .lineWidth = cast(f32, size.value * 4 / 3)
            }
            else
            {
                .limited = true
            }
        }

        if let value = token.attribute("wrap-option")
        {
            .wrap = value == "wrap" ? .On : .Off
        }

        for name, index in ["padding-left", "padding-top", "padding-right", "padding-bottom"]
        {
            let value = token.attribute(name) orelse token.attribute("padding")
            if not value
            {
                continue
            }

            let size = Odf.points(value)
            if size.valid and size.value >= 0
            {
                .mask         |= 8_u32 << index
                .inset[index] = cast(f32, size.value * 4 / 3)
            }
            else
            {
                .limited = true
            }
        }

        if let value = token.attribute("textarea-vertical-align")
        {
            if value == "middle"
            {
                .centered = .On
                .bottomed = .Off
            }
            else if value == "bottom"
            {
                .centered = .Off
                .bottomed = .On
            }
            else if value == "top"
            {
                .centered = .Off
                .bottomed = .Off
            }
            else
            {
                .limited = true
            }
        }
    }
}

private struct Named
{
    name:      String
    family:    String
    parent:    String
    paint:     Paint
    automatic: bool     // The style belongs to one document part instead of the styles that a reader can choose.
}

struct Master
{
    layout:  String
    style:   String
    source:  String
    limited: bool
}

struct Layer
{
    visible: bool = true
    limited: bool
}

struct PageLayout
{
    size: Math.Point
    decimalNumbering: bool
}

struct Styles
{
    typography: Odf.StyleCatalog
    paints:     Array!{Named}
    index:      HashTable!{String, u64}
    defaults:   HashTable!{String, Paint}
    layouts:    HashTable!{String, PageLayout}
    masters:    HashTable!{String, Master}
    layers:     HashTable!{String, Layer}
    bitmaps:    HashTable!{String, String}
    gradients:  HashTable!{String, Gradient}
    hatches:    HashTable!{String, Hatch}
    dashes:     HashTable!{String, StrokeDash}
    markers:    HashTable!{String, LineMarker}
}

private func key(name, family: string)->String => Format.toString("%:%", family, name)

impl Styles
{
    mtd read(source: string) fail
    {
        try .typography.read(source, automaticColors: true)
        var scan      = Package.Scanner.create(source)
        var token:      Package.Token
        var current:    Named
        var inStyle   = false
        var isDefault = false
        var automatic = false
        var layout:     String
        var masterName: String
        var master:     Master
        var masterAt  = Swag.U64.Max
        while true
        {
            let at = scan.offset
            if not scan.next(ref token)
            {
                break
            }

            if token.kind == .Start
            {
                if token.isElement("style") or token.isElement("default-style")
                {
                    current        = {}
                    current.name   = token.attribute("name") orelse ""
                    current.family = token.attribute("family") orelse ""
                    current.parent = token.attribute("parent-style-name") orelse ""
                    inStyle        = current.family == "graphic" or
                                     current.family == "presentation" or
                                     current.family == "drawing-page" or
                                     current.family == "table-cell"
                    current.automatic = automatic
                    isDefault         = token.isElement("default-style")
                    if current.name.count > 256 or current.parent.count > 256
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }
                }
                else if token.isElement("fill-image")
                {
                    let name = token.attribute("name") orelse ""
                    let path = token.attribute("href") orelse ""
                    if name.count and path.count
                    {
                        if name.count > 256 or path.count > 2048
                        {
                            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                        }

                        if let entry = .bitmaps.tryFind(String.from(name))
                        {
                            entry.value = path
                        }
                        else
                        {
                            .bitmaps.add(String.from(name), String.from(path))
                        }
                    }
                }
                else if token.isElement("gradient") and (token.attribute("name") orelse "").count
                {
                    .gradients.add(String.from(token.attribute("name") orelse ""), Gradient.read(ref token))
                }
                else if token.isElement("hatch") and (token.attribute("name") orelse "").count
                {
                    .hatches.add(String.from(token.attribute("name") orelse ""), Hatch.read(ref token))
                }
                else if token.isElement("stroke-dash") and (token.attribute("name") orelse "").count
                {
                    .dashes.add(String.from(token.attribute("name") orelse ""), StrokeDash.read(ref token))
                }
                else if token.isElement("marker") and (token.attribute("name") orelse "").count
                {
                    .markers.add(String.from(token.attribute("name") orelse ""), LineMarker.read(ref token))
                }
                else if token.isElement("background-image")
                {
                    if inStyle and current.family == "drawing-page"
                    {
                        current.paint.limited = true
                    }

                    if masterAt != Swag.U64.Max
                    {
                        master.limited = true
                    }
                }
                else if token.isElement("layer")
                {
                    let name = token.attribute("name") orelse ""
                    if name.count
                    {
                        var layer: Layer
                        if let value = token.attribute("display")
                        {
                            if value == "none" or value == "printer"
                            {
                                layer.visible = false
                            }
                            else if value != "always" and value != "screen"
                            {
                                layer.limited = true
                            }
                        }

                        if let entry = .layers.tryFind(String.from(name))
                        {
                            entry.value = layer
                        }
                        else
                        {
                            .layers.add(String.from(name), layer)
                        }
                    }
                }
                else if inStyle and (token.isElement("graphic-properties") or token.isElement("drawing-page-properties"))
                {
                    current.paint.read(ref token, current.family == "drawing-page")
                }
                else if inStyle and
                        current.family == "table-cell" and
                        (token.isElement("paragraph-properties") or token.isElement("table-cell-properties"))
                {
                    current.paint.readCell(ref token)
                }
                else if token.isElement("automatic-styles")
                {
                    automatic = not token.empty
                }

                if token.isElement("page-layout")
                {
                    layout = token.attribute("name") orelse ""
                }
                else if not layout.isEmpty() and token.isElement("page-layout-properties")
                {
                    let width  = Odf.canvasPoints(token.attribute("page-width") orelse "")
                    let height = Odf.canvasPoints(token.attribute("page-height") orelse "")
                    if not width.valid or not height.valid or width.value < 1 or height.value < 1
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    let size     = Math.Point{cast(f32, width.value * 4 / 3), cast(f32, height.value * 4 / 3)}
                    let geometry = PageLayout{size, (token.attribute("num-format") orelse "1") == "1"}
                    if let entry = .layouts.tryFind(layout)
                    {
                        entry.value = geometry
                    }
                    else
                    {
                        .layouts.add(layout, geometry)
                    }
                }

                if token.isElement("master-page")
                {
                    master        = {}
                    masterName    = token.attribute("name") orelse ""
                    master.layout = token.attribute("page-layout-name") orelse ""
                    master.style  = token.attribute("style-name") orelse ""
                    masterAt      = at
                }
            }

            if token.kind == .End or token.empty
            {
                automatic = automatic and not token.isElement("automatic-styles")
                if (token.isElement("style") or token.isElement("default-style")) and inStyle
                {
                    if isDefault
                    {
                        if let entry = .defaults.tryFind(current.family)
                        {
                            entry.value.overlay(ref current.paint)
                        }
                        else
                        {
                            .defaults.add(current.family, current.paint)
                        }
                    }
                    else if not current.name.isEmpty()
                    {
                        let name = key(current.name, current.family)
                        if let entry = .index.tryFind(name)
                        {
                            .paints[entry.value] = current
                        }
                        else
                        {
                            .index.add(name, .paints.count)
                            .paints.add(current)
                        }
                    }

                    inStyle = false
                }

                if token.isElement("page-layout")
                {
                    layout.clear()
                }

                if token.isElement("master-page") and masterAt != Swag.U64.Max
                {
                    master.source = source[masterAt until scan.offset]
                    if let entry = .masters.tryFind(masterName)
                    {
                        entry.value = master
                    }
                    else
                    {
                        .masters.add(masterName, master)
                    }

                    masterAt = Swag.U64.Max
                }
            }

            if .paints.count > 4096 or
               .bitmaps.count > 4096 or
               .gradients.count > 4096 or
               .hatches.count > 4096 or
               .dashes.count > 4096 or
               .markers.count > 4096 or
               .masters.count > 200 or
               .layouts.count > 200
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }
        }
    }

    mtd const paint(name, family: string)->Paint
    {
        var result: Paint
        if let entry = .defaults.tryFind(String.from(family))
        {
            result = entry.value
        }

        if not name.count
        {
            return result
        }

        var chain: Array!{u64}
        var next = .index.tryFind(key(name, family))
        while next
        {
            var repeated = false
            for previous in chain where previous == next.value
            {
                repeated = true
            }

            if repeated or chain.count >= 64
            {
                result.limited = true
                break
            }

            chain.add(next.value)
            let parent = .paints[next.value].parent
            if parent.isEmpty()
            {
                break
            }

            next = .index.tryFind(key(parent, family))
            if not next
            {
                result.limited = true
            }
        }

        if chain.isEmpty()
        {
            result.limited = true
        }

        for offset in chain.count
        {
            result.overlay(ref .paints[chain[chain.count - offset - 1]].paint)
        }

        return result
    }

    // The paint and the text of a table cell. Draw gives a cell with a style of its own the standard drawing style beneath
    // it, and a cell of a table design only the defaults.
    mtd const cellLook(name: string, base: Docx.RunFormat)->struct {paint: Paint, run: Docx.RunFormat, alignment: String}
    {
        const Standard = "standard"
        var result: #returntype
        let entry    = .index.tryFind(key(name, "table-cell"))
        let designed = entry and not .paints[entry.value].automatic
        result.paint = designed ? .paint("", "graphic") : .paint(entry or not name.count ? Standard : name, "graphic")
        result.run   = base
        let ground = designed ? .typography.lookup("", .Graphic) : .typography.lookup(entry or not name.count ? Standard : name, .Graphic)
        ground.applyRun(ref result.run)
        result.alignment = ground.paragraph.alignment
        if entry
        {
            let own = .paint(name, "table-cell")
            result.paint.overlay(ref own)
            let text = .typography.lookup(name, .Cell)
            text.applyRun(ref result.run)
            if text.paragraph.alignment.count
            {
                result.alignment = text.paragraph.alignment
            }
        }

        return result
    }

    // The SVG definition of a named gradient for a box of `size`, or an empty string when SVG has none like it.
    mtd const gradientSvg(name: string, size: Math.Vector2)->String
    {
        if let entry = .gradients.tryFind(String.from(name))
        {
            return entry.value.svg(size)
        }

        return {}
    }

    // The color halfway through a named gradient, for a shape that cannot show it.
    mtd const gradientColor(name: string)->String
    {
        if let entry = .gradients.tryFind(String.from(name))
        {
            return entry.value.middle()
        }

        return {}
    }

    // The CSS for a named gradient, or an empty string when it is undefined or has no CSS form.
    mtd const gradientCss(name: string)->String
    {
        if let entry = .gradients.tryFind(String.from(name))
        {
            return entry.value.css()
        }

        return {}
    }

    // The stacked polygons of a named gradient with no CSS form, drawn in a `width` by `height` box.
    mtd const gradientLayers(name: string, width, height: f32)->String
    {
        if let entry = .gradients.tryFind(String.from(name))
        {
            return entry.value.layers(width, height)
        }

        return {}
    }

    // The stroked lines of a named hatch over `solid` (a color or empty) in a `width` by `height` box.
    mtd const hatchLayers(name, solid: string, width, height: f32)->String
    {
        if let entry = .hatches.tryFind(String.from(name))
        {
            return entry.value.layers(solid, width, height)
        }

        return {}
    }

    // The CSS for a named hatch over `solid` (a color or empty), or an empty string.
    mtd const hatchCss(name, solid: string, pageWidth: f32)->String
    {
        if let entry = .hatches.tryFind(String.from(name))
        {
            return entry.value.css(solid, pageWidth)
        }

        return {}
    }

    // The mark and gap lengths of a named dash for a stroke of `lineWidth`, or nothing when it is undefined.
    mtd const dashPattern(name: string, lineWidth: f32)->Array!{f32}
    {
        if let entry = .dashes.tryFind(String.from(name))
        {
            return entry.value.pattern(lineWidth)
        }

        return {}
    }

    mtd const layer(name: string)->Layer
    {
        if let entry = .layers.tryFind(String.from(name))
        {
            return entry.value
        }

        return {}
    }
}
