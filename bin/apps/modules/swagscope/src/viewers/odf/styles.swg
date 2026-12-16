#global internal
#global namespace Viewers.Odf

using Core

enum StyleFamily { Other, Paragraph, Text, Table, Cell, Column, Row, Graphic, Presentation }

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
    default:             return .Other
    }
}

private func styleKey(name: string, family: StyleFamily)->String => Format.toString("%:%", cast(u32, family), name)

private struct NamedStyle
{
    name:       String
    parent:     String
    family:     StyleFamily
    properties: Properties
    resolved:   Properties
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
    columns:  u32 = 1     // Text columns of the first page layout.
    gap:      f64         // The space between two of them.
    declared: u32         // How many of them the layout describes with a `style:column`.
    shares:   [16] f64    // The relative width of each column box, indents included.
    starts:   [16] f64    // The inner space before each column's text.
    ends:     [16] f64    // The inner space after each column's text.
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

// Common and automatic ODF styles share bounded names and an acyclic reading projection.
struct StyleCatalog
{
    fonts:     HashTable!{String, String}
    styles:    Array!{NamedStyle}
    index:     HashTable!{String, u64}
    defaults:  [StyleFamily.count] Properties
    lists:     HashTable!{String, bool}
    pageColor: String
    page:      PageGeometry
}

impl StyleCatalog
{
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
        var current:  NamedStyle
        var inStyle     = false
        var isDefault   = false
        var listName: String
        var firstLayout = false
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
                else if inStyle
                {
                    if token.isElement("text-properties")
                    {
                        current.properties.readText(ref token, ref .fonts, automaticColors)
                    }
                    else if token.isElement("paragraph-properties")
                    {
                        current.properties.readParagraph(ref token)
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
                    else if token.isElement("map")
                    {
                        current.properties.limited = true
                    }
                }
                else if token.isElement("page-layout-properties")
                {
                    if .page.valid
                    {
                        .page.limited = true
                    }
                    else
                    {
                        let width = Odf.points(token.attribute("page-width") orelse "")
                        if width.valid and width.value > 0
                        {
                            .page.width = width.value
                            let height = Odf.points(token.attribute("page-height") orelse "")
                            .page.height = height.valid and height.value > 0 ? height.value : 0
                            .page.valid = true
                            firstLayout = true
                            .page.readMargin(ref token, "margin-top", .Top)
                            .page.readMargin(ref token, "margin-bottom", .Bottom)
                            .page.readMargin(ref token, "margin-left", .Left)
                            .page.readMargin(ref token, "margin-right", .Right)

                            if .page.width <= .page.left + .page.right or .page.width > 1584
                            {
                                .page.limited = true
                            }
                        }
                        else if token.attribute("page-width") != null
                        {
                            .page.limited = true
                        }
                    }

                    let color = rgb(token.attribute("background-color") orelse "")
                    if not color.isEmpty()
                    {
                        .pageColor = color
                    }
                }

                if token.isElement("columns") and firstLayout
                {
                    let count = catch StrConv.toU32(token.attribute("column-count") orelse "1") orelse 1
                    let gap   = Odf.points(token.attribute("column-gap") orelse "0")
                    .page.columns = Math.clamp(count, 1, 16)
                    .page.gap     = gap.valid ? gap.value : 0
                }
                else if token.isElement("column") and firstLayout and .page.declared < .page.columns
                {
                    let share = Odf.relativeShare(token.attribute("rel-width") orelse "")
                    let start = Odf.points(token.attribute("start-indent") orelse "0")
                    let end   = Odf.points(token.attribute("end-indent") orelse "0")
                    let index = .page.declared
                    .page.shares[index] = share
                    .page.starts[index] = start.valid ? Math.max(start.value, 0) : 0
                    .page.ends[index]   = end.valid ? Math.max(end.value, 0) : 0
                    .page.declared      += 1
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
                            .styles[item.value] = current
                        }
                        else
                        {
                            .index.add(key, .styles.count)
                            .styles.add(current)
                        }
                    }

                    inStyle = false
                }

                if token.isElement("page-layout")
                {
                    firstLayout = false
                }

                if token.isElement("list-style")
                {
                    listName.clear()
                }
            }

            if .styles.count > 4096 or .lists.count > 1024
            {
                fail Errors.UnsupportedFormatError{Odt.texts().err_TooLarge}
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{Odt.texts().err_Invalid}
        }
    }

    mtd finish()
    {
        for index in .styles.count
        {
            let resolved = .resolve(index)
            .styles[index].resolved = resolved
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

    mtd const lookup(name: string, family: StyleFamily)->Properties
    {
        if not name.count
        {
            return .defaults[cast(u32, family)]
        }

        let item = .index.tryFind(styleKey(name, family))
        if item
        {
            return .styles[item.value].resolved
        }

        var result = .defaults[cast(u32, family)]
        result.limited = true
        return result
    }
}
