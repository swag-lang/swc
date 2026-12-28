#global internal
#global namespace Viewers.Docx

using Core

struct TabStop
{
    position:  s32
    alignment: String
    leader:    String
}

// The sides of a paragraph's box, in the order of `ParagraphFormat.borders`. `Between` separates the paragraphs that
// share one box.
enum ParagraphSide: u32
{
    Top
    Right
    Bottom
    Left
    Between
}

struct ParagraphBorder
{
    set:   bool
    style: String
    size:  u32     // Eighths of a point.
    color: String
    space: s32     // Points between the text and the line.
}

// Paragraph geometry in Word's twips, with explicit presence for zero and negative indents.
struct ParagraphFormat
{
    alignment:  String
    bidi:       FormatSwitch
    outline:    s32 = -1
    before:     s32 = -1
    after:      s32 = -1
    left:       s32
    right:      s32
    first:      s32
    indentMask: u8
    line:       s32 = -1
    lineRule:   String
    pageBefore: FormatSwitch
    contextual: FormatSwitch     // `w:contextualSpacing`: no space between paragraphs of one style.
    borders:    [ParagraphSide.count] ParagraphBorder
    fill:       String     // `w:shd`: an `RRGGBB` value, or `none` for a direct reset.
    tabs:       [8]TabStop
    tabCount:   u8
    limited:    bool
}

impl ParagraphFormat
{
    mtd overlay(other: *const ParagraphFormat)
        where .alignment keeps other
    {
        if not other.alignment.isEmpty()
        {
            .alignment = other.alignment
        }

        if other.bidi != .Inherit
        {
            .bidi = other.bidi
        }

        if other.outline >= 0
        {
            .outline = other.outline
        }

        if other.before >= 0
        {
            .before = other.before
        }

        if other.after >= 0
        {
            .after = other.after
        }

        if other.indentMask & 1
        {
            .left = other.left
        }

        if other.indentMask & 2
        {
            .right = other.right
        }

        if other.indentMask & 4
        {
            .first = other.first
        }

        .indentMask |= other.indentMask
        if other.line >= 0
        {
            .line = other.line
        }

        if not other.lineRule.isEmpty()
        {
            .lineRule = other.lineRule
        }

        if other.pageBefore != .Inherit
        {
            .pageBefore = other.pageBefore
        }

        if other.contextual != .Inherit
        {
            .contextual = other.contextual
        }

        if not other.fill.isEmpty()
        {
            .fill = other.fill
        }

        for ref border, side in other.borders where border.set
        {
            .borders[side] = deref border
        }

        for index in other.tabCount
        {
            .setTabStop(ref other.tabs[index])
        }

        .limited = .limited or other.limited
    }

    mtd setTabStop(stop: *const TabStop)
    {
        for index in .tabCount
        {
            if .tabs[index].position == stop.position
            {
                .tabs[index] = deref stop
                return
            }
        }

        if .tabCount < .tabs.count
        {
            .tabs[.tabCount] = deref stop
            .tabCount        += 1
        }
        else
        {
            .limited = true
        }
    }

    // The tab ruler of the paragraph as properties of the HTML engine: the explicit stops and, for a hanging
    // indent, the stop at the indent, measured from the text margin, then the default grid. A cleared stop leaves
    // no stop, a stop keeps the leader that fills its tab, and a bar stop is a rule on every line.
    // `shift` is the distance in points between the text margin and the block, which a list gives its items.
    mtd const tabRuler(defaultStop: s32, shift = 0.0_f64)->String
    {
        var result:  #returntype
        let numbers: Globalization.NumberFormatInfo
        result += Format.toString("tab-size:%pt;-swc-tab-origin:%pt;", numbers.format(cast(f64, defaultStop) / 20, 2), numbers.format(cast(f64, -.left) / 20 - shift, 2))

        var stops = String{}
        var count = 0
        var hangingCleared = false
        for index in .tabCount
        {
            let stop = .tabs[index]
            if stop.alignment == "clear"
            {
                hangingCleared = hangingCleared or stop.position == .left
                continue
            }

            stops += count > 0 ? "," : ""
            stops += Format.toString("%pt %", numbers.format(cast(f64, stop.position) / 20, 2), stop.alignment)
            let leader = stop.leader.toString()
            if leader == "dot" or leader == "middleDot"
            {
                stops += " dot"
            }
            else if leader == "hyphen"
            {
                stops += " hyphen"
            }
            else if leader == "underscore" or leader == "heavy"
            {
                stops += " underscore"
            }

            count += 1
        }

        if .first < 0 and .left > 0 and not hangingCleared
        {
            stops += count > 0 ? "," : ""
            stops += Format.toString("%pt left", numbers.format(cast(f64, .left) / 20, 2))
            count += 1
        }

        if count
        {
            result += Format.toString("-swc-tab-stops:%;", stops)
        }

        return result
    }

    mtd read(token: *const Package.Token)
    {
        func distance(value: maybe string)->struct {valid: bool, value: s32}
        {
            var result: #returntype
            if not value
            {
                return result
            }

            result.value = catch StrConv.toS32(value) { return result }
            result.valid = result.value >= -31680 and result.value <= 31680
            return result
        }

        let value = token.attribute("val") orelse ""
        if token.isElement("jc")
        {
            switch value
            {
            case "center":             .alignment = "center"
            case "right", "end":       .alignment = "right"
            case "both", "distribute": .alignment = "justify"
            case "left", "start":      .alignment = "left"
            default:                   .limited = true
            }
        }
        else if token.isElement("bidi")
        {
            .bidi = value != "0" and value != "false" and value != "off" ? .On : .Off
        }
        else if token.isElement("outlineLvl")
        {
            let level = catch StrConv.toS32(value) orelse -1
            if level >= 0 and level <= 9
            {
                .outline = level
            }
            else
            {
                .limited = true
            }
        }
        else if token.isElement("spacing")
        {
            if let before = token.attribute("before")
            {
                let parsed = distance(before)
                if parsed.valid and parsed.value >= 0
                {
                    .before = parsed.value
                }
                else
                {
                    .limited = true
                }
            }

            if let after = token.attribute("after")
            {
                let parsed = distance(after)
                if parsed.valid and parsed.value >= 0
                {
                    .after = parsed.value
                }
                else
                {
                    .limited = true
                }
            }

            if let line = token.attribute("line")
            {
                let parsed = distance(line)
                if parsed.valid and parsed.value > 0
                {
                    .line = parsed.value
                }
                else
                {
                    .limited = true
                }
            }

            if let rule = token.attribute("lineRule")
            {
                if rule == "auto" or rule == "exact" or rule == "atLeast"
                {
                    .lineRule = rule
                }
                else
                {
                    .limited = true
                }
            }

            // Auto spacing is a Word layout hint layered over the explicit fallback spacing.
            // Keep the stored before/after values; a browser cannot reproduce Word's
            // context-sensitive auto-spacing algorithm exactly.
        }
        else if token.isElement("ind")
        {
            if let left = token.attribute("start") orelse token.attribute("left")
            {
                let parsed = distance(left)
                if parsed.valid
                {
                    .left       = parsed.value
                    .indentMask |= 1
                }
                else
                {
                    .limited = true
                }
            }

            if let right = token.attribute("end") orelse token.attribute("right")
            {
                let parsed = distance(right)
                if parsed.valid
                {
                    .right      = parsed.value
                    .indentMask |= 2
                }
                else
                {
                    .limited = true
                }
            }

            let hanging = token.attribute("hanging")
            let first   = hanging orelse token.attribute("firstLine")
            if first
            {
                let parsed = distance(first)
                if parsed.valid and parsed.value >= 0
                {
                    .first      = hanging ? -parsed.value : parsed.value
                    .indentMask |= 4
                }
                else
                {
                    .limited = true
                }
            }
        }
        else if token.isElement("pageBreakBefore")
        {
            .pageBefore = value == "0" or value == "false" or value == "off" ? .Off : .On
        }
        else if token.isElement("contextualSpacing")
        {
            .contextual = value == "0" or value == "false" or value == "off" ? .Off : .On
        }
        else if token.isElement("shd")
        {
            let {color, limited} = readTableFill(token)
            .fill    = color.isEmpty() ? String.from("none") : color
            .limited = .limited or limited
        }
        else if token.isElement("framePr")
        {
            // A frame, such as a dropped capital, is read in the flow.
            .limited = true
        }
        else if token.isElement("top")
        {
            .readBorder(.Top, token)
        }
        else if token.isElement("right") or token.isElement("end")
        {
            .readBorder(.Right, token)
        }
        else if token.isElement("bottom")
        {
            .readBorder(.Bottom, token)
        }
        else if token.isElement("left") or token.isElement("start")
        {
            .readBorder(.Left, token)
        }
        else if token.isElement("between")
        {
            .readBorder(.Between, token)
        }
        else if token.isElement("tab")
        {
            let position  = catch StrConv.toS32(token.attribute("pos") orelse "") orelse -1
            let alignment = token.attribute("val") orelse "left"
            let leader    = token.attribute("leader") orelse "none"
            if position < 0 or
               position > 31680 or
               (alignment != "left" and
                alignment != "center" and
                alignment != "right" and
                alignment != "decimal" and
                alignment != "num" and
                alignment != "bar" and
                alignment != "clear")
            {
                .limited = true
            }
            else
            {
                var stop = TabStop{position, alignment == "num" ? String.from("decimal") : alignment, leader}
                .setTabStop(ref stop)
            }
        }
    }

    // Reads one line of `w:pBdr`.
    private mtd readBorder(side: ParagraphSide, token: *const Package.Token)
    {
        let border = ref .borders[cast(u32, side)]
        border.set = true
        let borderValue = token.attribute("val") orelse "single"
        switch borderValue
        {
        case "single":
            border.style = "solid"

        case "double":
            border.style = "double"

        case "dotted":
            border.style = "dotted"

        case "dash", "dashed", "dotDash", "dashDotStroked", "dashSmallGap":
            border.style = "dashed"

        case "nil", "none":
            border.style = "none"

        default:
            border.style = "solid"
            .limited     = true
        }

        let size = catch StrConv.toS32(token.attribute("sz") orelse "8") orelse -1
        if size > 0 and size <= 96
        {
            border.size = cast(u32, size)
        }
        else
        {
            border.size = 8
            .limited    = .limited or border.style != "none"
        }

        let color = token.attribute("color") orelse "auto"
        border.color = "currentColor"
        if Package.isRgbHex(color)
        {
            border.color = Format.toString("#%", color)
        }
        else if color != "auto"
        {
            .limited = true
        }

        let space = catch StrConv.toS32(token.attribute("space") orelse "0") orelse -1
        border.space = space >= 0 and space <= 31 ? space : 0
        .limited     = .limited or space != border.space
    }

    // Whether the paragraph has a box of its own: a fill or at least one border.
    mtd const isBoxed()->bool
    {
        if not .fill.isEmpty() and .fill != "none"
        {
            return true
        }

        for ref border in .borders where border.set and border.style != "none"
        {
            return true
        }

        return false
    }

    // Whether Word draws one box around this paragraph and the `other` one that touches it.
    mtd const sharesBox(other: *const ParagraphFormat)->bool
    {
        for ref border, side in .borders
        {
            let same  = ref other.borders[side]
            let drawn = border.set and border.style != "none"
            if drawn != (same.set and same.style != "none") or
               drawn and
               (border.style != same.style or
                border.size != same.size or
                border.color != same.color or
                border.space != same.space)
            {
                return false
            }
        }

        return .isBoxed() and
               .fill == other.fill and
               .left == other.left and
               .right == other.right and
               Math.min(.first, 0) == Math.min(other.first, 0)
    }

    // The points a border and its distance to the text take on one side.
    private mtd const borderReach(side: ParagraphSide)->f64
    {
        let border = ref .borders[cast(u32, side)]
        return border.set and border.style != "none" ? cast(f64, border.size) / 8 + border.space : 0.0
    }

    mtd const heading()->u32 => .outline >= 0 and .outline < 9 ? cast(u32, Math.min(.outline + 1, 6)) : 0

    mtd const css()->String
    {
        var result:  #returntype
        let numbers: Globalization.NumberFormatInfo

        // A right-to-left paragraph starts at its right edge, which `left` and `right` name from the start.
        let mirrored = .bidi == .On
        var side     = .alignment
        if mirrored
        {
            if side == "left" or side.isEmpty()
            {
                side = "right"
            }
            else if side == "right"
            {
                side = "left"
            }
        }

        if not side.isEmpty()
        {
            result += Format.toString("text-align:%;", side)
        }

        if .before >= 0
        {
            result += Format.toString("margin-top:%pt;", numbers.format(cast(f64, .before) / 20, 2))
        }

        if .after >= 0
        {
            result += Format.toString("margin-bottom:%pt;", numbers.format(cast(f64, .after) / 20, 2))
        }

        // The side borders stand outside the indents, so the text keeps its place.
        let reachLeft  = .borderReach(.Left)
        let reachRight = .borderReach(.Right)
        if .indentMask & 1 or reachLeft > 0
        {
            result += Format.toString("margin-%:%pt;", mirrored ? "right" : "left", numbers.format(cast(f64, .left) / 20 - reachLeft, 2))
        }

        if .indentMask & 2 or reachRight > 0
        {
            result += Format.toString("margin-%:%pt;", mirrored ? "left" : "right", numbers.format(cast(f64, .right) / 20 - reachRight, 2))
        }

        if .indentMask & 4
        {
            result += Format.toString("text-indent:%pt;", numbers.format(cast(f64, .first) / 20, 2))
        }

        if .line > 0
        {
            if .lineRule == "exact"
            {
                result += Format.toString("line-height:%pt;", numbers.format(cast(f64, .line) / 20, 2))
            }
            else if .lineRule == "atLeast"
            {
                result += Format.toString("line-height:max(1.2em,%pt);", numbers.format(cast(f64, .line) / 20, 2))
            }
            else
            {
                result += Format.toString("line-height:%;", numbers.format(cast(f64, .line) / 240, 3))
            }
        }

        let names: [4] string = ["top", "right", "bottom", "left"]
        for name, side in names where .borders[side].set
        {
            let border = ref .borders[side]
            if border.style == "none"
            {
                result += Format.toString("border-%:none;", name)
                continue
            }

            result += Format.toString("border-%:%pt % %;", name, numbers.format(cast(f64, border.size) / 8, 2), border.style, border.color)
            if border.space
            {
                result += Format.toString("padding-%:%pt;", name, numbers.format(cast(f64, border.space), 2))
            }
        }

        if not .fill.isEmpty() and .fill != "none"
        {
            result += Format.toString("background-color:#%;", .fill)
        }

        return result
    }
}
