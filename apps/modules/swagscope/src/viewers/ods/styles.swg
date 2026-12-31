#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Ods

using Core, Pixel

private struct Delta
{
    look:    Xlsx.CellLook
    mask:    u32
    width:   f32 = -1
    height:  f32 = -1
    display: Docx.FormatSwitch
}

private impl Delta
{
    mtd overlay(other: *const Delta)
    {
        if other.mask & 1
        {
            .look.fill = other.look.fill
        }

        for index in 4 where other.mask & (2_u32 << index)
        {
            .look.edges[index] = other.look.edges[index]
        }

        .mask |= other.mask
        .look.alignment.apply(ref other.look.alignment)
        .look.limited = .look.limited or other.look.limited
        if other.width >= 0
        {
            .width = other.width
        }

        if other.height >= 0
        {
            .height = other.height
        }

        if other.display != .Inherit
        {
            .display = other.display
        }
    }
}

// A condition that a cell style carries itself, as writers other than Calc save it.
struct StyleCondition
{
    condition: String
    style:     String
    anchor:    String
}

private struct Named
{
    name:   String
    family: String
    parent: String
    delta:  Delta
    data:   String
    maps:   Array!{StyleCondition}
}

// ODF style geometry and cell paint adapt directly to the native workbook model.
struct Styles
{
    typography:    Odf.StyleCatalog
    names:         Array!{Named}
    index:         HashTable!{String, u64}
    displayed:     HashTable!{String, String}     // Cell style names by the name Calc shows.
    cellIds:       HashTable!{String, u32}
    defaults:      HashTable!{String, Delta}
    cells:         Xlsx.CellStyles
    data:          DataStyles
    formats:       Array!{String}
    conditions:    Array!{u64}     // For each entry of `cells`, the style that holds its conditions, or `Swag.U64.Max`.
    cellData:      String
    hasConditions: bool
}

private func key(name, family: string)->String => Format.toString("%:%", family, name)

private func color(value: string)->u32
{
    let rgb = Odf.rgb(value)
    if rgb.isEmpty()
    {
        return 0
    }

    return (catch StrConv.toU32(Format.toString("0x%", rgb)) orelse 0) | 0xFF000000
}

private func edge(value: string)->Xlsx.CellEdge
{
    var result: #returntype
    if value == "none"
    {
        return result
    }

    let words = Tokenize.split(value, ' '_rune)
    if words.count != 3
    {
        return result
    }

    let width = Odf.points(words[0])
    if not width.valid or width.value < 0 or width.value > 24
    {
        return result
    }

    result.color = color(words[2])
    if not result.color
    {
        return {}
    }

    result.width = cast(f32, width.value * 4 / 3)
    switch words[1]
    {
    case "solid":  result.dash = .None
    case "dotted": result.dash = .Dot
    case "dashed": result.dash = .Dash
    case "double": result.doubleLine = true
    default:       return {}
    }

    return result
}

private func readDelta(result: *Delta, token: *const Package.Token)
{
    if let value = token.attribute("background-color")
    {
        result.mask      |= 1
        result.look.fill = color(value)
        if value != "transparent" and not result.look.fill
        {
            result.look.limited = true
        }
    }

    for name, index in ["border-left", "border-right", "border-top", "border-bottom"]
    {
        let value = token.attribute(name) orelse token.attribute("border")
        if not value
        {
            continue
        }

        result.mask |= 2_u32 << index
        result.look.edges[index] = edge(value)
        if value != "none" and not result.look.edges[index].width
        {
            result.look.limited = true
        }
    }

    if let value = token.attribute("vertical-align")
    {
        result.look.alignment.mask |= 2
        switch value
        {
        case "top":    result.look.alignment.vertical = .Top
        case "middle": result.look.alignment.vertical = .Center
        case "bottom", "automatic": result.look.alignment.vertical = .Bottom
        default:       result.look.limited = true
        }
    }

    if let value = token.attribute("wrap-option")
    {
        result.look.alignment.mask |= 4
        result.look.alignment.wrap = value == "wrap"
    }

    if let value = token.attribute("text-align")
    {
        result.look.alignment.mask |= 1
        switch value
        {
        case "left", "start": result.look.alignment.horizontal = .Left
        case "right", "end":  result.look.alignment.horizontal = .Right
        case "center":        result.look.alignment.horizontal = .Center
        default:              result.look.limited = true
        }
    }

    if token.attribute("text-align-source") == "value-type"
    {
        result.look.alignment.mask       |= 1
        result.look.alignment.horizontal = .General
    }

    if let value = token.attribute("column-width")
    {
        let size = Odf.points(value)
        if size.valid and size.value >= 0
        {
            result.width = cast(f32, size.value * 4 / 3)
        }
        else
        {
            result.look.limited = true
        }
    }

    if let value = token.attribute("row-height")
    {
        let size = Odf.points(value)
        if size.valid and size.value >= 0
        {
            result.height = cast(f32, size.value * 4 / 3)
        }
        else
        {
            result.look.limited = true
        }
    }

    if let value = token.attribute("display")
    {
        result.display = value == "false" ? .Off : .On
    }

    if (token.attribute("rotation-angle") orelse "0") != "0" or
       token.attribute("shrink-to-fit") == "true" or
       token.attribute("repeat-content") == "true"
    {
        result.look.limited = true
    }
}

// The source without its `style:map` elements: their conditions are read with the cell styles, and would
// otherwise mark the shared typography as incomplete.
private func withoutStyleMaps(source: string)->String
{
    var result: #returntype
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var last   = 0_u64
    var inside = false
    for
    {
        let at = scan.offset
        if not scan.next(ref token)
        {
            break
        }

        if token.kind == .Text or not token.isElement("map")
        {
            continue
        }

        if not inside
        {
            result += source[last until at]
        }

        inside = token.kind == .Start and not token.empty
        last   = scan.offset
    }

    result += source[last to]
    return result
}

impl Styles
{
    mtd read(source: string) fail
        where ends .names
        where ends .index
        where ends .defaults
        where ends .cellData
        where ends .displayed
        where ends .data
    {
        if Utf8.contains(source, "style:map")
        {
            try .typography.read(withoutStyleMaps(source))
        }
        else
        {
            try .typography.read(source)
        }

        .data.read(source)
        var scan      = Package.Scanner.create(source)
        var token:   Package.Token
        var current: Named
        var inStyle   = false
        var isDefault = false
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("style") or token.isElement("default-style")
                {
                    current        = {}
                    current.name   = token.attribute("name") orelse ""
                    current.family = token.attribute("family") orelse ""
                    current.parent = token.attribute("parent-style-name") orelse ""
                    current.data   = token.attribute("data-style-name") orelse ""
                    inStyle        = current.family == "table-cell" or
                                     current.family == "table-column" or
                                     current.family == "table-row" or
                                     current.family == "table"
                    isDefault = token.isElement("default-style")
                    if current.family == "table-cell" and token.attribute("display-name") != null
                    {
                        .displayed.add(token.attribute("display-name") orelse "", current.name)
                    }

                    if current.name.count > 256 or current.parent.count > 256
                    {
                        fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
                    }
                }
                else if inStyle and token.isElement("map")
                {
                    if current.maps.count < 64
                    {
                        current.maps.add(StyleCondition{token.attribute("condition") orelse "",
                                                        token.attribute("apply-style-name") orelse "",
                                                        token.attribute("base-cell-address") orelse ""})
                    }
                }
                else if inStyle
                {
                    readDelta(ref current.delta, ref token)
                }
            }

            if token.kind == .End or token.empty
            {
                if (token.isElement("style") or token.isElement("default-style")) and inStyle
                {
                    if isDefault
                    {
                        if current.family == "table-cell"
                        {
                            .cellData = current.data
                        }

                        if let entry = .defaults.tryFind(current.family)
                        {
                            entry.value.overlay(ref current.delta)
                        }
                        else
                        {
                            .defaults.add(current.family, current.delta)
                        }
                    }
                    else if not current.name.isEmpty()
                    {
                        let name = key(current.name, current.family)
                        if let entry = .index.tryFind(name)
                        {
                            .names[entry.value] = current
                        }
                        else
                        {
                            .index.add(name, .names.count)
                            .names.add(current)
                        }
                    }

                    inStyle = false
                }
            }

            if .names.count > 4096
            {
                fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
            }
        }
    }

    mtd const geometry(name, family: string)->Delta
    {
        var result: Delta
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
                result.look.limited = true
                break
            }

            chain.add(next.value)
            let parent = .names[next.value].parent
            if parent.isEmpty()
            {
                break
            }

            next = .index.tryFind(key(parent, family))
            if not next
            {
                result.look.limited = true
            }
        }

        if chain.isEmpty()
        {
            result.look.limited = true
        }

        for offset in chain.count
        {
            result.overlay(ref .names[chain[chain.count - offset - 1]].delta)
        }

        return result
    }

    mtd finish()
        where ends .conditions
        where ends .formats
        where ends .cells.styles
        where ends .cellIds
    {
        .typography.finish()
        .cells.styles.add(.cellLook(""))
        .conditions.add(Swag.U64.Max)
        .formats.add(.data.code(.cellData))
        for style in .names where style.family == "table-cell"
        {
            .cellIds.add(style.name, cast(u32, .cells.styles.count))
            .cells.styles.add(.cellLook(style.name))
            .formats.add(.data.code(.dataStyleName(style.name)))
            .conditions.add(.conditionStyle(style.name))
            .hasConditions = .hasConditions or not style.maps.isEmpty()
        }

        .cells.normalFont = .cells.styles[0].font
    }

    // The nearest data style along the parent chain, or the default cell style's.
    private mtd const dataStyleName(name: string)->string
    {
        var next  = name
        var depth = 0
        while depth < 64
        {
            let entry = .index.tryFind(key(next, "table-cell"))
            if not entry
            {
                break
            }

            let style = ref .names[entry.value]
            if not style.data.isEmpty()
            {
                return style.data
            }

            next  = style.parent
            depth += 1
        }

        return .cellData
    }

    // The nearest style along the parent chain that carries conditions.
    private mtd const conditionStyle(name: string)->u64
    {
        var next = name
        for _ in 64
        {
            let entry = .index.tryFind(key(next, "table-cell"))
            if not entry
            {
                break
            }

            let style = ref .names[entry.value]
            if not style.maps.isEmpty()
            {
                return entry.value
            }

            next = style.parent
        }

        return Swag.U64.Max
    }

    // What a conditional style changes in the cell it applies to. `name` is saved or shown by Calc.
    mtd const differential(name: string)->struct {style: Xlsx.DifferentialStyle, found: bool}
    {
        func flag(value: Docx.FormatSwitch)->s8 => value == .On ? 1 : value == .Off ? 0 : -1

        var saved = String.from(name)
        if let entry = .displayed.tryFind(saved)
        {
            saved = entry.value
        }

        if not .index.tryFind(key(saved, "table-cell"))
        {
            return {{}, false}
        }

        var result: Xlsx.DifferentialStyle
        let delta      = .geometry(saved, "table-cell")
        let properties = .typography.lookup(saved, .Cell)
        var run:    Docx.RunFormat
        properties.applyRun(ref run)
        result.fill      = delta.mask & 1 ? delta.look.fill : 0
        result.bold      = flag(run.bold)
        result.italic    = flag(run.italic)
        result.strike    = flag(run.strike)
        result.underline = flag(run.underline)
        result.limited   = delta.look.limited or properties.limited
        if not run.color.isEmpty()
        {
            result.fontColor = color(Format.toString("#%", run.color))
        }

        for index in 4 where delta.mask & (2_u32 << index)
        {
            result.edges[index] = delta.look.edges[index]
        }

        let data = .dataStyleName(saved)
        if data != .cellData
        {
            result.format.code = .data.code(data)
        }

        return {result, true}
    }

    private mtd const cellLook(name: string)->Xlsx.CellLook
    {
        var result     = .geometry(name, "table-cell").look
        let properties = .typography.lookup(name, .Cell)
        var run: Docx.RunFormat
        run.size = 20     // Calc's built-in size for a style that never states one.
        properties.applyRun(ref run)
        result.font.size      = cast(f32, run.size) / 2
        result.font.bold      = run.bold == .On
        result.font.italic    = run.italic == .On
        result.font.underline = run.underline == .On
        result.font.strike    = run.strike == .On
        if not run.color.isEmpty()
        {
            result.font.color = color(Format.toString("#%", run.color))
        }

        result.font.resolveFamily(run.family)

        if properties.paragraph.left > 0
        {
            result.alignment.indent = cast(u32, Math.round(cast(f64, properties.paragraph.left) / 240))
            result.limited = true
        }

        result.limited = result.limited or properties.limited
        return result
    }

    mtd const cellId(name: string)->u32
    {
        if not name.count
        {
            return 0
        }

        if let entry = .cellIds.tryFind(String.from(name))
        {
            return entry.value
        }

        return Swag.U32.Max
    }
}
