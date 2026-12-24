#global internal
#global namespace Viewers.Odf

using Core

// The deepest list level that OpenDocument defines.
const ListLevels = 10

// How one level of a list style numbers and places its items.
struct ListLevel
{
    defined:  bool
    bullet:   String     // The mark of a bulleted level, or empty for a numbered one.
    format:   String     // The number format: `1`, `a`, `A`, `i` or `I`, or empty for a level without a number.
    prefix:   String
    suffix:   String
    start:    u32 = 1
    display:  u32 = 1            // How many levels the label shows, its own included.
    run:      Docx.RunFormat     // What the label changes in the formatting of its paragraph.
    scale:    f64 = 1            // The size of the label as a part of the size of the text, when it has none of its own.
    aligned:  bool               // The label stands on the margins of the level; otherwise its width adds to those of the paragraph.
    left:     f64                // Points. The margin of the text, and the offset of its first line from it.
    first:    f64
    tab:      f64
    space:    f64     // Points. The space before the label and the least width it takes, in the older placement.
    width:    f64
    gap:      f64
    followed: String     // What separates the label from the text: `listtab`, `space` or `nothing`.
    picture:  String     // The picture that a level shows as its mark, in the package, and its size in points.
    across:   f64
    tall:     f64
}

struct ListStyle
{
    name:   String
    levels: [ListLevels] ListLevel
}

// Where the text of a list paragraph stands, in points, and the room that its label takes before it.
struct LabelPlace
{
    left:  f64
    first: f64
    room:  f64
}

// The numbers of one list, which later lists can continue.
struct ListNumbers
{
    style:   String
    values:  [ListLevels] u32
    started: [ListLevels] bool
}

// Characters of the symbol fonts that office suites use for bullets, for the faces that the reader has.
private func bulletText(value: string)->String
{
    if not value.count
    {
        return "•"
    }

    let {c, eat} = Utf8.decodeRune(value)
    if eat != value.count or c < 0xE000 or c > 0xF8FF
    {
        return value
    }

    switch cast(u32, c) & 0xFF
    {
    case 0x2D:       return "–"
    case 0x6F:       return "◦"
    case 0x71, 0xA8: return "❑"
    case 0xA7, 0x6E: return "▪"
    case 0xD8:       return "➢"
    case 0xE0, 0xE8: return "➔"
    case 0xFC:       return "✓"
    default:         return "•"
    }
}

impl ListLevel
{
    // Reads one attribute element of a level: its kind, its placement or its text.
    mtd readKind(token: *const Package.Token)
    {
        .defined = true
        .prefix  = token.attribute("num-prefix") orelse ""
        .suffix  = token.attribute("num-suffix") orelse ""
        if token.isElement("list-level-style-image")
        {
            // The mark stands in for a picture that cannot be shown.
            .bullet  = "•"
            .picture = token.attribute("href") orelse ""
        }
        else if token.isElement("list-level-style-bullet")
        {
            .bullet = bulletText(token.attribute("bullet-char") orelse "")
        }
        else
        {
            .format  = token.attribute("num-format") orelse ""
            .start   = catch StrConv.toU32(token.attribute("start-value") orelse "1") orelse 1
            .display = catch StrConv.toU32(token.attribute("display-levels") orelse "1") orelse 1
            .display = Math.clamp(.display, 1, ListLevels)
        }
    }

    mtd readPlacement(token: *const Package.Token)
    {
        func length(token: *const Package.Token, name: string)->f64
        {
            let value = points(token.attribute(name) orelse "0")
            return value.valid ? value.value : 0
        }

        if token.isElement("list-level-properties") and .picture.count
        {
            .across = length(token, "width")
            .tall   = length(token, "height")
        }

        if token.isElement("list-level-label-alignment")
        {
            .aligned  = true
            .left     = length(token, "margin-left")
            .first    = length(token, "text-indent")
            .tab      = length(token, "list-tab-stop-position")
            .followed = token.attribute("label-followed-by") orelse "listtab"
        }
        else if not .aligned
        {
            .space = length(token, "space-before")
            .width = length(token, "min-label-width")
            .gap   = length(token, "min-label-distance")
        }
    }

    // The place of a paragraph whose own margin is `left` and whose own first line is offset by `first`. A paragraph
    // that sets its own margins keeps them over those of an aligned level.
    mtd const place(left, first: f64, ownLeft, ownFirst: bool)->LabelPlace
    {
        var result: #returntype
        if not .aligned
        {
            result.left  = left + .space + .width
            result.first = first - .width
            result.room  = Math.max(.width, 0)
            return result
        }

        result.left  = ownLeft ? left : .left
        result.first = ownFirst ? first : ownLeft ? 0.0_f64 : .first
        if .followed == "listtab"
        {
            // The tab ends at its stop, or at the margin when the label starts before it.
            let start = result.left + result.first
            result.room = Math.max(.tab > start and (result.first >= 0 or .tab < result.left) ? .tab - start : -result.first, 0)
        }

        return result
    }

    // The formatting of the label of a paragraph whose text has the formatting `run`.
    mtd const labelRun(run: Docx.RunFormat)->Docx.RunFormat
    {
        var result = run
        if not .bullet.isEmpty()
        {
            // A mark stays upright and light beside a slanted or a heavy text.
            result.bold      = .Inherit
            result.italic    = .Inherit
            result.underline = .Inherit
        }

        result.overlay(ref .run)
        if not .run.size and .scale != 1
        {
            result.size = cast(u32, Math.clamp(Math.round(cast(f64, run.size ? run.size : 24) * .scale), 1, 800))
        }

        return result
    }

    // One part of a label: the number of the level in its own format.
    mtd const number(value: u32)->String => .format.isEmpty() ? String{} : Docx.listMarker(cast(s32, Math.min(value, 0x7FFFFFFF_u32)), .format, "", "")
}

impl ListStyle
{
    // The level at `depth`, counted from 0. A level that the style leaves out keeps the bullets of an unstyled list.
    mtd const level(depth: u64)->ListLevel
    {
        let index = Math.min(depth, ListLevels - 1)
        if .levels[index].defined
        {
            return .levels[index]
        }

        var result: #returntype
        result.bullet = "•"
        result.space  = 18 * cast(f64, index) + 18
        result.width  = 18
        return result
    }

    // The label of an item at `depth`, or empty when its level shows none.
    mtd const label(numbers: *const ListNumbers, depth: u64)->String
    {
        let last  = Math.min(depth, ListLevels - 1)
        let level = .level(last)
        if not level.bullet.isEmpty()
        {
            return level.bullet
        }

        var result: #returntype
        if level.format.isEmpty()
        {
            // A level without a number can still show its fixed text.
            result += level.prefix
            result += level.suffix
            return result
        }

        result += level.prefix
        let shown = Math.min(cast(u64, level.display), last + 1)
        var parts = 0
        for index in last + 1 - shown until last + 1
        {
            let part = .levels[index].number(numbers.started[index] ? numbers.values[index] : .levels[index].start)
            if part.isEmpty()
            {
                continue
            }

            if parts
            {
                result += "."
            }

            result += part
            parts  += 1
        }

        result += level.suffix
        return result
    }
}

impl ListNumbers
{
    // Moves to the next item at `depth`, or to the number that the item sets, and restarts the levels below.
    mtd advance(style: *const ListStyle, depth: u64, value: u32, hasValue: bool)
    {
        let index = Math.min(depth, ListLevels - 1)
        if hasValue
        {
            .values[index] = value
        }
        else
        {
            .values[index] = .started[index] ? Math.min(.values[index], 0x7FFFFFFE_u32) + 1 : style.levels[index].start
        }

        .started[index] = true
        for below in index + 1 until ListLevels
        {
            .started[below] = false
        }
    }
}
