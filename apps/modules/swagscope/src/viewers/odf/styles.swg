#global internal
#global namespace Viewers.Odf

using Core

enum StyleFamily { Other, Paragraph, Text, Table, Cell, Column, Row, Graphic, Presentation, Section }

private func familyOf(value: string)->StyleFamily
{
    switch value
    {
    case "paragraph":    return .Paragraph
    case "text":         return .Text
    case "table":        return .Table
    case "table-cell":   return .Cell
    case "table-column": return .Column
    case "table-row":    return .Row
    case "presentation": return .Presentation
    case "graphic":      return .Graphic
    case "section":      return .Section
    default:             return .Other
    }
}

private func styleKey(name: string, family: StyleFamily)->String
{
    var result: #returntype
    result.reserve(name.count + 2)
    result += cast(u8, '0'_u8 + cast(u8, family))
    result += ':'_u8
    result += name
    return result
}

private struct NamedStyle
{
    name:       String
    parent:     String
    family:     StyleFamily
    properties: Properties
    resolved:   Properties
}

// Returns the part of a content member before its body, which holds the automatic styles.
func contentHead(source: string)->string
{
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("body")
        {
            return source[0 until token.nameStart - 1]
        }
    }

    return source
}

// The first authored page geometry supplies a bounded reading measure and inset.
enum PageMargin { Top, Bottom, Left, Right }

struct PageGeometry
{
    width:    f64
    height:   f64
    top:      f64
    bottom:   f64
    left:     f64
    right:    f64
    columns:  u32 = 1      // Text columns of the first page layout.
    gap:      f64          // The space between two of them.
    declared: u32          // How many of them the layout describes with a `style:column`.
    shares:   [16] f64     // The relative width of each column box, indents included.
    starts:   [16] f64     // The inner space before each column's text.
    ends:     [16] f64     // The inner space after each column's text.
    valid:    bool
    limited:  bool
}

impl PageGeometry
{
    mtd const pageWidthCssPixels()->f32
    {
        if not .valid or .width <= .left + .right or .width > 1584
        {
            return 680
        }

        return cast(f32, Math.clamp(.width * 4 / 3, 320, 1200))
    }

    // The width of the text area that the columns divide.
    mtd const textWidth()->f64 => .valid ? .width - .left - .right : 480

    // The space before the text of a column and after it. A layout without `style:column`
    // children shares the column gap between the two neighbors.
    mtd const columnStart(index: u32)->f64
    {
        if .declared >= .columns
        {
            return .starts[index]
        }

        return index ? .gap * 0.5 : 0
    }

    mtd const columnEnd(index: u32)->f64
    {
        if .declared >= .columns
        {
            return .ends[index]
        }

        return index + 1 < .columns ? .gap * 0.5 : 0
    }

    // The width of a column box, including the space it keeps around its text.
    mtd const columnBox(index: u32)->f64
    {
        let total = .textWidth()
        if .declared >= .columns
        {
            var sum = 0.0_f64
            for column in .columns
            {
                sum += .shares[column]
            }

            if sum > 0
            {
                return total * .shares[index] / sum
            }
        }

        let columns = cast(f64, .columns)
        let content = (total - .gap * (columns - 1)) / columns
        return content + .columnStart(index) + .columnEnd(index)
    }

    // The horizontal position of the text of a column, from the left of the text area.
    mtd const columnText(index: u32)->f64
    {
        var result = 0.0_f64
        for column in index
        {
            result += .columnBox(column)
        }

        return result + .columnStart(index)
    }

    mtd const columnWidth(index: u32)->f64 => .columnBox(index) - .columnStart(index) - .columnEnd(index)

    // The height of the text of a column, or 0 when the layout does not say it.
    mtd const columnHeight()->f64 => .height > .top + .bottom ? .height - .top - .bottom : 0

    mtd const cssInsets()->String
    {
        if not .valid or .width <= .left + .right or .width > 1584
        {
            return String.from("24px")
        }

        return Format.toString("%px %px %px %px",
                               cast(u32, Math.round(.top * 4 / 3)),
                               cast(u32, Math.round(.right * 4 / 3)),
                               cast(u32, Math.round(.bottom * 4 / 3)),
                               cast(u32, Math.round(.left * 4 / 3)))
    }

    mtd readMargin(token: *const Package.Token, attribute: string, side: PageMargin)
    {
        if let value = token.attribute(attribute)
        {
            let margin = Odf.points(value)
            if not margin.valid or margin.value < 0
            {
                .limited = true
                return
            }

            switch side
            {
            case .Top:    .top = margin.value
            case .Bottom: .bottom = margin.value
            case .Left:   .left = margin.value
            case .Right:  .right = margin.value
            }
        }
    }
}

// One `style:page-layout`: its geometry, columns and background.
struct PageLayout
{
    name:  String
    page:  PageGeometry
    color: String
}

// One `style:master-page` and the layout it names.
struct MasterPage
{
    name:   String
    layout: String
    next:   String     // The master page that follows a page of this one: `style:next-style-name`.
}

// Common and automatic ODF styles share bounded names and an acyclic reading projection.
struct StyleCatalog
{
    fonts:     HashTable!{String, String}
    styles:    Array!{NamedStyle}
    index:     HashTable!{String, u64}
    defaults:  [StyleFamily.count] Properties
    unknown:   [StyleFamily.count] Properties     // What a name that no style declares gives, once the catalog is finished.
    lists:     HashTable!{String, bool}
    labels:    Array!{ListStyle}     // How the lists number and place their items.
    outline:   ListStyle             // How the headings do.
    tabs:      f64 = 72 / 1.27       // Points between the default tab stops.
    pageColor: String
    page:      PageGeometry     // The layout of the first master page, which gives the reading surface.
    layouts:   Array!{PageLayout}
    masters:   Array!{MasterPage}
    first:     String     // The master page of the first page.
}

impl StyleCatalog
{
    // The geometry of the layout that a master page names, and whether the master and its layout exist.
    mtd const layoutOf(master: string)->struct { page: PageGeometry, color: String, found: bool }
    {
        var result: #returntype
        for entry in .masters where entry.name == master
        {
            for layout in .layouts where layout.name == entry.layout
            {
                result.page  = layout.page
                result.color = layout.color
                result.found = true
                return result
            }
        }

        return result
    }

    // The properties of the text of a presentation object at every outline level. Impress gives each master page one
    // style per level, and an object that descends from that of the first level changes them all.
    mtd const outlineLevels(name: string)->Array!{Properties}
    {
        const First = "outline1"
        var result: #returntype
        var own:    Array!{u64}
        var at = String.from(name)
        for 32
        {
            if Utf8.endsWith(at, First)
            {
                let stem = at.toString()[until at.count - 1]
                for level in 9
                {
                    var other = String.from(stem)
                    other += Format.toString("%", level + 1)
                    let known = .index.tryFind(styleKey(other, .Presentation))
                    if not known
                    {
                        break
                    }

                    var properties = .styles[known.value].resolved
                    for index in own.count
                    {
                        properties.overlay(ref .styles[own[own.count - 1 - index]].properties)
                    }

                    result.add(#move properties)
                }

                break
            }

            let entry = .index.tryFind(styleKey(at, .Presentation))
            if not entry
            {
                break
            }

            own.add(entry.value)
            at = .styles[entry.value].parent
        }

        return result
    }

    // The position of a list style, or `Swag.U64.Max` for one that the document does not declare.
    mtd const labelsOf(name: string)->u64
    {
        for index in .labels.count
        {
            let entry = .labels.count - 1 - index
            if .labels[entry].name == name
            {
                return entry
            }
        }

        return Swag.U64.Max
    }

    // The master page that follows a page of `master` when Writer breaks it, or empty.
    mtd const nextOf(master: string)->String
    {
        for entry in .masters where entry.name == master
        {
            return entry.next == entry.name ? String.from("") : entry.next
        }

        return {}
    }

    mtd read(source: string, automaticColors = false) fail
    {
        var scan = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind != .Start or not token.isElement("font-face")
            {
                continue
            }

            let name   = String.from(token.attribute("name") orelse "")
            let family = fontFamily(token.attribute("font-family") orelse "")
            if name.count > 256 or .fonts.count >= 1024
            {
                fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
            }

            if not name.isEmpty() and not family.isEmpty()
            {
                if let entry = .fonts.tryFind(name)
                {
                    entry.value = family
                }
                else
                {
                    .fonts.add(name, family)
                }
            }
        }

        scan = Package.Scanner.create(source)
        var current:     NamedStyle
        var inStyle   = false
        var inList    = false     // A graphic style can hold a list style, whose text properties are those of its labels.
        var isDefault = false
        var listName:    String
        var labels:      ListStyle
        var level     = Swag.U64.Max     // The open level of `labels`.
        var building:    PageGeometry
        var layoutName:  String
        var layoutColor: String
        var inLayout  = false
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("style") or token.isElement("default-style")
                {
                    current        = {}
                    current.name   = token.attribute("name") orelse ""
                    current.parent = token.attribute("parent-style-name") orelse ""
                    current.family = familyOf(token.attribute("family") orelse "")
                    let master = token.attribute("master-page-name") orelse ""
                    if master.count > 256
                    {
                        fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
                    }

                    current.properties.masterPage = master
                    if let name = token.attribute("list-style-name")
                    {
                        current.properties.listNamed = true
                        current.properties.listStyle = name.count <= 256 ? name : ""
                    }

                    if current.name.count > 256 or current.parent.count > 256
                    {
                        fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
                    }

                    let outline = catch StrConv.toS32(token.attribute("default-outline-level") orelse "0") orelse 0
                    if outline > 0 and outline <= 10
                    {
                        current.properties.paragraph.outline = outline - 1
                    }

                    inStyle   = current.family != .Other
                    isDefault = token.isElement("default-style")
                }
                else if inStyle and not inList
                {
                    if token.isElement("text-properties")
                    {
                        current.properties.readText(ref token, ref .fonts, automaticColors)
                    }
                    else if token.isElement("paragraph-properties")
                    {
                        current.properties.readParagraph(ref token)
                        let stop = Odf.points(token.attribute("tab-stop-distance") orelse "")
                        if isDefault and current.family == .Paragraph and stop.valid and stop.value > 0
                        {
                            .tabs = stop.value
                        }
                    }
                    else if token.isElement("table-properties") and current.family == .Table
                    {
                        current.properties.readTable(ref token)
                    }
                    else if token.isElement("table-column-properties")
                    {
                        current.properties.readColumn(ref token)
                    }
                    else if token.isElement("table-row-properties")
                    {
                        current.properties.readRow(ref token)
                    }
                    else if token.isElement("table-cell-properties") or token.isElement("table-properties")
                    {
                        current.properties.readCell(ref token)
                    }
                    else if token.isElement("graphic-properties") and current.family == .Graphic
                    {
                        current.properties.readGraphic(ref token)
                    }
                    else if token.isElement("map") or (token.isElement("background-image") and token.attribute("href"))
                    {
                        current.properties.limited = true
                    }
                }
                else if token.isElement("page-layout-properties")
                {
                    if building.valid
                    {
                        building.limited = true
                    }
                    else
                    {
                        let width = Odf.points(token.attribute("page-width") orelse "")
                        if width.valid and width.value > 0
                        {
                            building.width = width.value
                            let height = Odf.points(token.attribute("page-height") orelse "")
                            building.height = height.valid and height.value > 0 ? height.value : 0
                            building.valid  = true
                            building.readMargin(ref token, "margin-top", .Top)
                            building.readMargin(ref token, "margin-bottom", .Bottom)
                            building.readMargin(ref token, "margin-left", .Left)
                            building.readMargin(ref token, "margin-right", .Right)

                            if building.width <= building.left + building.right or building.width > 1584
                            {
                                building.limited = true
                            }
                        }
                        else if token.attribute("page-width") != null
                        {
                            building.limited = true
                        }
                    }

                    let color = rgb(token.attribute("background-color") orelse "")
                    if not color.isEmpty()
                    {
                        layoutColor = color
                    }
                }
                else if token.isElement("page-layout")
                {
                    building    = {}
                    layoutName  = token.attribute("name") orelse ""
                    layoutColor = {}
                    inLayout    = not token.empty
                    if layoutName.count > 256
                    {
                        fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
                    }
                }
                else if token.isElement("master-page")
                {
                    let name   = token.attribute("name") orelse ""
                    let layout = token.attribute("page-layout-name") orelse ""
                    if name.count > 256 or layout.count > 256 or .masters.count >= 1024
                    {
                        fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
                    }

                    let next = token.attribute("next-style-name") orelse ""
                    if next.count > 256
                    {
                        fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
                    }

                    if name.count and layout.count
                    {
                        .masters.add({String.from(name), String.from(layout), String.from(next)})
                    }
                }

                if token.isElement("columns") and inStyle and current.family == .Section
                {
                    // The columns of a text section divide the width of the page's text area.
                    let count = catch StrConv.toU32(token.attribute("column-count") orelse "1") orelse 1
                    let gap   = Odf.points(token.attribute("column-gap") orelse "0")
                    current.properties.section.valid   = true
                    current.properties.section.columns = Math.clamp(count, 1, 16)
                    current.properties.section.gap     = gap.valid ? gap.value : 0
                }
                else if token.isElement("column") and inStyle and current.family == .Section
                {
                    if current.properties.section.declared < current.properties.section.columns
                    {
                        let share = Odf.relativeShare(token.attribute("rel-width") orelse "")
                        let start = Odf.points(token.attribute("start-indent") orelse "0")
                        let end   = Odf.points(token.attribute("end-indent") orelse "0")
                        let index = current.properties.section.declared
                        current.properties.section.shares[index] = share
                        current.properties.section.starts[index] = start.valid ? Math.max(start.value, 0) : 0
                        current.properties.section.ends[index]   = end.valid ? Math.max(end.value, 0) : 0
                        current.properties.section.declared      += 1
                    }
                }
                else if token.isElement("columns")
                {
                    let count = catch StrConv.toU32(token.attribute("column-count") orelse "1") orelse 1
                    let gap   = Odf.points(token.attribute("column-gap") orelse "0")
                    building.columns = Math.clamp(count, 1, 16)
                    building.gap     = gap.valid ? gap.value : 0
                }
                else if token.isElement("column") and building.declared < building.columns
                {
                    let share = Odf.relativeShare(token.attribute("rel-width") orelse "")
                    let start = Odf.points(token.attribute("start-indent") orelse "0")
                    let end   = Odf.points(token.attribute("end-indent") orelse "0")
                    let index = building.declared
                    building.shares[index] = share
                    building.starts[index] = start.valid ? Math.max(start.value, 0) : 0
                    building.ends[index]   = end.valid ? Math.max(end.value, 0) : 0
                    building.declared      += 1
                }

                if token.isElement("list-style") or token.isElement("outline-style")
                {
                    labels      = {}
                    inList      = not token.empty
                    labels.name = token.attribute("name") orelse ""
                    level       = Swag.U64.Max
                }
                else if token.isElement("list-level-style-number") or
                        token.isElement("list-level-style-bullet") or
                        token.isElement("list-level-style-image") or
                        token.isElement("outline-level-style")
                {
                    let depth = catch StrConv.toU64(token.attribute("level") orelse "") orelse 0
                    level = Swag.U64.Max
                    if depth and depth <= ListLevels
                    {
                        level = depth - 1
                        labels.levels[level].readKind(ref token)
                    }
                }
                else if level != Swag.U64.Max and (token.isElement("list-level-properties") or token.isElement("list-level-label-alignment"))
                {
                    labels.levels[level].readPlacement(ref token)
                }
                else if level != Swag.U64.Max and token.isElement("text-properties")
                {
                    var look: Properties
                    look.readText(ref token, ref .fonts, automaticColors)
                    labels.levels[level].run   = look.run
                    labels.levels[level].scale = look.scale
                    if labels.levels[level].bullet.count
                    {
                        // The marks of symbol fonts are read as the characters that they draw.
                        labels.levels[level].run.family.clear()
                    }
                }

                if token.isElement("list-style")
                {
                    listName = token.attribute("name") orelse ""
                }
                else if not listName.isEmpty() and token.isElement("list-level-style-number")
                {
                    if let entry = .lists.tryFind(listName)
                    {
                        entry.value = true
                    }
                    else
                    {
                        .lists.add(listName, true)
                    }
                }
            }

            if token.kind == .End or token.empty
            {
                if (token.isElement("style") or token.isElement("default-style")) and inStyle
                {
                    if isDefault
                    {
                        .defaults[cast(u32, current.family)].overlay(ref current.properties)
                    }
                    else if not current.name.isEmpty()
                    {
                        let key = styleKey(current.name, current.family)
                        if let item = .index.tryFind(key)
                        {
                            .styles[item.value] = #move current
                        }
                        else
                        {
                            .index.add(key, .styles.count)
                            .styles.add(#move current)
                        }
                    }

                    inStyle = false
                }

                if token.isElement("page-layout") and inLayout
                {
                    inLayout = false
                    if .layouts.count >= 1024
                    {
                        fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
                    }

                    .layouts.add({layoutName, building, layoutColor})
                }

                inList = inList and not token.isElement("list-style") and not token.isElement("outline-style")
                if token.isElement("list-style")
                {
                    listName.clear()
                    .labels.add(labels)
                }
                else if token.isElement("outline-style")
                {
                    .outline = labels
                }
            }

            if .styles.count > 4096 or .lists.count > 1024 or .labels.count > 2048
            {
                fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{Odt.texts().err_Invalid}
        }

        // The first page is the master page named Standard, else the first one declared. A document without master
        // pages takes the first layout.
        var first = ""
        for entry in .masters where first.count == 0 or entry.name == "Standard"
        {
            first = entry.name.toString()
            if entry.name == "Standard"
            {
                break
            }
        }

        .first = String.from(first)
        let initial = .layoutOf(first)
        if initial.found
        {
            .page      = initial.page
            .pageColor = initial.color
        }
        else if .layouts.count
        {
            .page      = .layouts[0].page
            .pageColor = .layouts[0].color
        }
        else if building.valid or building.limited or layoutColor.count
        {
            // Page properties outside a named layout still describe the page.
            .page      = building
            .pageColor = layoutColor
        }
    }

    // Resolves what every style inherits, once all the parts are read and before the first `lookup`.
    mtd finish()
    {
        // The identities run over the defaults, the unknown names and then the styles.
        for ref style, index in .styles
        {
            style.resolved    = .resolve(index)
            style.resolved.id = cast(u32, 2 * StyleFamily.count + index)
        }

        for ref properties, family in .defaults
        {
            properties.id            = cast(u32, family)
            .unknown[family]         = deref properties
            .unknown[family].id      = cast(u32, StyleFamily.count + family)
            .unknown[family].limited = true
        }
    }

    private mtd const resolve(index: u64)->Properties
    {
        let family  = .styles[index].family
        var result  = .defaults[cast(u32, family)]
        var chain: Array!{u64}
        var current = index
        while true
        {
            var repeated = false
            for previous in chain where previous == current
            {
                repeated = true
            }

            if repeated or chain.count >= 64
            {
                result.limited = true
                break
            }

            chain.add(current)
            let style = ref .styles[current]
            if style.parent.isEmpty()
            {
                break
            }

            let parent = .index.tryFind(styleKey(style.parent, family))
            if not parent
            {
                result.limited = true
                break
            }

            current = parent.value
        }

        for offset in chain.count
        {
            result.overlay(ref .styles[chain[chain.count - offset - 1]].properties)
        }

        return result
    }

    // The properties of a style, which stay in the catalog.
    mtd const lookup(name: string, family: StyleFamily)->*const Properties
    {
        if not name.count
        {
            return ref .defaults[cast(u32, family)]
        }

        let item = .index.tryFind(styleKey(name, family))
        return item ? ref .styles[item.value].resolved : ref .unknown[cast(u32, family)]
    }
}
