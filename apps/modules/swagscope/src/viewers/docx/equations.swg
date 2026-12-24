#global internal
#global namespace Viewers.Docx

using Core

private const EquationNodeLimit  = 20_000
private const EquationDepthLimit = 48

// What a formula contains besides its text: objects this reader draws, and containers it reads through.
private const EquationObjects = ["f", "sSub", "sSup", "sSubSup", "sPre", "rad", "m", "d", "nary", "func", "acc", "bar",
                                 "eqArr", "limLow", "limUpp", "borderBox", "groupChr", "phant"]
private const EquationContainers = ["oMath", "oMathPara", "box", "e", "num", "den", "sup", "sub", "deg", "fName", "lim", "mr", "r", "t",
                                    "delText", "br", "ins", "del", "moveFrom", "moveTo", "smartTag", "customXml", "hyperlink",
                                    "sdt", "sdtContent", "AlternateContent", "Choice", "Fallback"]

// The parts that objects place.
private const EquationParts = ["e", "num", "den", "sup", "sub", "deg", "fName", "lim", "mr"]

// Markers without a visible form of their own.
private const EquationMarkers = ["proofErr", "bookmarkStart", "bookmarkEnd", "commentRangeStart", "commentRangeEnd",
                                 "permStart", "permEnd", "lastRenderedPageBreak", "annotationRef"]

private struct EquationSetting
{
    name:  String
    value: String
}

private struct EquationNode
{
    name:     String
    text:     String
    css:      String     // The markup of the revision that the element stands for.
    settings: Array!{EquationSetting}
    children: Array!{u32}
}

private impl EquationNode
{
    mtd const setting(name: string)->maybe string
    {
        for ref item in .settings where item.name == name
        {
            return item.value.toString()
        }

        return null
    }

    // The characters of a property, which can be empty, or `fallback` when the formula does not state it.
    mtd const characters(name, fallback: string)->String
    {
        for ref item in .settings where item.name == name
        {
            return item.value
        }

        return fallback
    }

    // An on/off property that is present counts as on unless its value turns it off.
    mtd const enabled(name: string)->bool
    {
        let value = .setting(name) orelse "0"
        return value != "0" and value != "false" and value != "off"
    }
}

// How far a line of text reaches over and under its baseline, and how high the axis of its fractions lies, in ems.
private const LetterAbove = 0.96_f32
private const LetterBelow = 0.24_f32
private const AxisHeight  = 0.33_f32
private const SmallScale  = 0.7_f32

// The markup of a part of a formula, with its reach over and under the baseline in ems of the text around it.
//
// The page aligns text only on the last line of a box, so a part that stacks lines states its own baseline.
private struct EquationBox
{
    html:  String
    above: f32 = 0.96
    below: f32 = 0.24
}

private impl EquationBox
{
    mtd const height()->f32 => .above + .below
}

// Reads one Office Math formula from the tokens of the part around it, and projects it as inert inline markup.
//
// Text that belongs to an element this reader does not draw stays in reading order, and `limited` reports it.
struct EquationReader
{
    limited:         bool
    colored:         bool     // Some of the formula states its own color.
    private nodes:   Array!{EquationNode}
    private open:    Array!{u32}     // The elements the next token is inside, outermost first.
    private skip:    u32             // Elements left of content that has no visible form.
    private inner:   u32             // Elements left of the property list being read.
    private array:   u32             // Equation arrays being projected, whose `&` marks an alignment point.
    private upright: u32             // Function names and runs being projected that keep their letters straight.
    private doubled: bool            // The run being projected is set in double-struck letters.
}

private impl EquationReader
{
    mtd const child(index: u32, name: string)->u32
    {
        for item in .nodes[index].children where .nodes[item].name == name
        {
            return item
        }

        return Swag.U32.Max
    }

    mtd boxes(index: u32, name: string)->Array!{EquationBox}
    {
        var result: #returntype
        for at in .nodes[index].children.count where .nodes[.nodes[index].children[at]].name == name
        {
            result.add(.row(.nodes[index].children[at], true))
        }

        return result
    }

    mtd part(index: u32, name: string)->EquationBox
    {
        let item = .child(index, name)
        return item == Swag.U32.Max ? {} : .row(item, true)
    }

    // The children of an element, side by side. `first` tells that nothing stands before them, which makes a sign unary.
    mtd row(index: u32, first: bool)->EquationBox
    {
        var result: EquationBox
        let count = .nodes[index].children.count
        for at in count
        {
            let box = .project(.nodes[index].children[at], first and result.html.isEmpty())
            result.html  += box.html
            result.above = Math.max(result.above, box.above)
            result.below = Math.max(result.below, box.below)
        }

        return result
    }

    mtd project(index: u32, first: bool)->EquationBox
    {
        let name = .nodes[index].name
        switch name.toString()
        {
        case "t", "delText":
            return {html: .letters(index, first)}

        case "br":
            return {html: "<br>"}

        case "r":
            return .run(index, first)

        case "f":
            return .fraction(index)

        case "rad":
            return .radical(index)

        case "m":
            return .matrix(index)

        case "d":
            return .delimited(index)

        case "nary":
            return .operation(index)

        case "acc":
            return .accent(index)

        case "bar":
            return .barred(index)

        case "eqArr":
            return .lines(index)

        case "borderBox":
            return .bordered(index)

        case "sSub", "sSup", "sSubSup", "sPre":
            let base = .part(index, "e")
            let mark = scripts(.part(index, "sup"), .part(index, "sub"), base)
            let html = name == "sPre" ? joined(mark.html, base.html) : joined(base.html, mark.html)
            return {html, Math.max(base.above, mark.above), Math.max(base.below, mark.below)}

        case "func":
            .upright += 1
            let title = .part(index, "fName")
            .upright -= 1
            let value = .part(index, "e")
            return {Format.toString("%\u2009%", title.html, value.html), Math.max(title.above, value.above), Math.max(title.below, value.below)}

        case "limLow", "limUpp":
            let base  = .part(index, "e")
            let plain = .upright
            .upright = 0
            let limit = small(.part(index, "lim"))
            .upright = plain
            return name == "limLow" ? stack([base, limit], base.below + limit.height()) : stack([limit, base], base.below)

        case "groupChr":
            let base  = .part(index, "e")
            let sign  = .nodes[index].characters("chr", "⏟")
            let above = .nodes[index].setting("pos") == "top"
            var mark  = EquationBox{escaped(sign), 0.96, 0.24}
            if Utf8.contains("⏞⏟⏜⏝⎴⎵", sign.toString())
            {
                // A horizontal brace spans what it groups, which one glyph does not.
                mark = {Format.toString("<span style=\"display:block;height:0.2em;margin:0.1em 0;border:1px solid;border-%:0\"></span>", above ? "bottom" : "top"), 0.4, 0}
            }

            return above ? stack([mark, base], base.below) : stack([base, mark], base.below + mark.height())

        case "phant":
            var base   = .part(index, "e")
            let hidden = .nodes[index].setting("show") and not .nodes[index].enabled("show")
            if hidden
            {
                base.html = Format.toString("<span style=\"visibility:hidden\">%</span>", base.html)
            }

            return base
        }

        var result = .row(index, first)
        if not .nodes[index].css.isEmpty() and not result.html.isEmpty()
        {
            result.html = Format.toString("<span style=\"%\">%</span>", .nodes[index].css, result.html)
        }

        return result
    }

    mtd run(index: u32, first: bool)->EquationBox
    {
        let style = .nodes[index].setting("sty") orelse ""
        let plain = .nodes[index].enabled("nor") or style == "p" or style == "b"
        .upright += plain ? 1 : 0
        .doubled = .nodes[index].setting("scr") == "double-struck"
        var result = .row(index, first)
        .upright -= plain ? 1 : 0
        .doubled = false
        if style == "b" or style == "bi"
        {
            result.html = Format.toString("<b>%</b>", result.html)
        }

        let color = .nodes[index].setting("color") orelse ""
        if Package.isRgbHex(color)
        {
            .colored    = true
            result.html = Format.toString("<span style=\"color:#%\">%</span>", color, result.html)
        }

        let script = .nodes[index].setting("scr") orelse "roman"
        .limited = .limited or (script != "roman" and script != "double-struck")
        return result
    }

    // Variables are slanted unless the run says otherwise, and a relation or binary operator has room around it.
    mtd letters(index: u32, first: bool)->String
    {
        var result: String
        let source   = .nodes[index].text.toString()
        let upright  = .upright != 0
        let doubled  = .doubled
        var slanted  = false
        var previous = first ? '('_rune : 'x'_rune
        var at       = 0_u64
        while at < source.count
        {
            let {c, eat} = Utf8.decodeRune(source[at to])
            var letter   = c
            at += Math.max(cast(u64, eat), 1)
            if letter == '&' and .array
            {
                continue
            }

            if doubled
            {
                letter = doubleStruck(letter)
            }

            let variable = not upright and
                           not doubled and
                           ((letter >= 'a' and letter <= 'z') or
                            (letter >= 'A' and letter <= 'Z') or
                            (letter >= 0x391 and letter <= 0x3D6))
            if variable != slanted
            {
                result  += variable ? "<i>" : "</i>"
                slanted = variable
            }

            var text: String
            text += letter
            let sign   = Utf8.contains("+-−±∓", letter)
            let spaced = Utf8.contains("=≠<>≤≥≈≡≅∼∝→←↔⇒⇐⇔∈∉⊂⊆∪∩×÷", letter) or
                         (sign and not Utf8.contains("(+-−±∓=≠<>≤≥≈≡→⇒⇔×÷,", previous))
            result += spaced ? "\u2009" : ""
            Package.appendHtmlEscaped(ref result, text)
            result += spaced ? "\u2009" : ""

            previous = letter
        }

        if slanted
        {
            result += "</i>"
        }

        return result
    }

    mtd fraction(index: u32)->EquationBox
    {
        let upper = .part(index, "num")
        let lower = .part(index, "den")
        let kind  = .nodes[index].setting("type") orelse "bar"
        if kind == "lin"
        {
            return {Format.toString("%/%", upper.html, lower.html), Math.max(upper.above, lower.above), Math.max(upper.below, lower.below)}
        }

        if kind == "skw"
        {
            let raised  = scripts(upper, {}, {})
            let lowered = scripts({}, lower, {})
            return {Format.toString("%/%", raised.html, lowered.html), raised.above, lowered.below}
        }

        let line  = kind == "noBar" ? "" : ";border-bottom:1px solid"
        let below = lower.height() - AxisHeight
        return {atom(Format.toString("<span style=\"padding:0 0.2em%\">%</span><span style=\"padding:0 0.2em\">%</span>", line, upper.html, lower.html), below, "margin-left:0.1em;margin-right:0.1em;"),
                upper.height() + AxisHeight,
                below}
    }

    mtd radical(index: u32)->EquationBox
    {
        let base   = .part(index, "e")
        let degree = .nodes[index].enabled("degHide") ? EquationBox{} : .part(index, "deg")
        let sign   = Math.min(base.height() * 1.25, 12)
        var html: String
        if not degree.html.isEmpty()
        {
            html = scripts(degree, {}, base).html
        }

        html += atom(Format.toString("<span style=\"font-size:%{f2}em;line-height:1;font-weight:lighter\">√</span>", sign), base.below + sign * 0.1)
        html += atom(Format.toString("<span style=\"padding:0 0.1em\">%</span>", base.html), base.below, "border-top:1px solid;")
        return {html, base.above + 0.1, base.below}
    }

    // The columns stand side by side, and the cells of a row share the reach of the tallest one.
    mtd matrix(index: u32)->EquationBox
    {
        var rows: Array!{Array!{EquationBox}}
        var columns = 0_u64
        for at in .nodes[index].children.count where .nodes[.nodes[index].children[at]].name == "mr"
        {
            let cells = .boxes(.nodes[index].children[at], "e")
            columns = Math.max(columns, cells.count)
            rows.add(cells)
        }

        var lines: Array!{EquationBox}
        var height = 0.0_f32
        for ref row in rows
        {
            var line = EquationBox{}
            for ref cell in row
            {
                line.above = Math.max(line.above, cell.above)
                line.below = Math.max(line.below, cell.below)
            }

            height += line.height()
            lines.add(line)
        }

        let align = .nodes[index].setting("mcJc") orelse "center"
        var html: String
        for column in columns
        {
            html += Format.toString("<span style=\"padding:0 %em 0 %em;text-align:%\">", column + 1 == columns ? "0" : "0.4", column ? "0.4" : "0", align)
            for ref row, at in rows
            {
                let cell = column < row.count ? row[column] : EquationBox{}
                html += Format.toString("<span style=\"display:block;padding-top:%{f2}em;padding-bottom:%{f2}em\">%</span>",
                                        lines[at].above - cell.above,
                                        lines[at].below - cell.below,
                                        cell.html.isEmpty() ? "&nbsp;" : cell.html.toString())
            }

            html += "</span>"
        }

        let below = height / 2 - AxisHeight
        return {atom(html, below, "flex-direction:row;"), height - below, below}
    }

    mtd delimited(index: u32)->EquationBox
    {
        let opening   = .nodes[index].characters("begChr", "(")
        let closing   = .nodes[index].characters("endChr", ")")
        let separator = .nodes[index].characters("sepChr", "|")
        let parts     = .boxes(index, "e")
        var reach     = EquationBox{}
        for ref item in parts
        {
            reach.above = Math.max(reach.above, item.above)
            reach.below = Math.max(reach.below, item.below)
        }

        var html = stretched(opening, reach)
        for ref item, at in parts
        {
            if at
            {
                html += stretched(separator, reach)
            }

            html += item.html
        }

        html += stretched(closing, reach)
        return {html, reach.above, reach.below}
    }

    // A sum, product or integral with its limits above and below, or beside it.
    mtd operation(index: u32)->EquationBox
    {
        const SignScale = 1.6_f32
        let symbol   = .nodes[index].characters("chr", "∫")
        let integral = Utf8.contains("∫∬∭∮∯∰", symbol.toString())
        let beside   = (.nodes[index].setting("limLoc") orelse (integral ? "subSup" : "undOvr")) == "subSup"
        let upper    = .nodes[index].enabled("supHide") ? EquationBox{} : .part(index, "sup")
        let lower    = .nodes[index].enabled("subHide") ? EquationBox{} : .part(index, "sub")
        let base     = .part(index, "e")
        let sign     = EquationBox{Format.toString("<span style=\"font-size:%{f1}em;line-height:1\">%</span>", SignScale, escaped(symbol)),
                                   SignScale / 2 + AxisHeight,
                                   SignScale / 2 - AxisHeight}
        var result: EquationBox
        if beside
        {
            let mark = scripts(upper, lower, sign)
            result = {joined(atom(sign.html, sign.below), mark.html), Math.max(sign.above, mark.above), Math.max(sign.below, mark.below)}
        }
        else
        {
            var rows: Array!{EquationBox}
            var below = sign.below
            if not upper.html.isEmpty()
            {
                rows.add(small(upper))
            }

            rows.add(sign)
            if not lower.html.isEmpty()
            {
                rows.add(small(lower))
                below += rows.back().height()
            }

            result = stack(rows.toSlice(), below)
        }

        result.html  += "\u2009"
        result.html  += base.html
        result.above = Math.max(result.above, base.above)
        result.below = Math.max(result.below, base.below)
        return result
    }

    mtd accent(index: u32)->EquationBox
    {
        let base  = .part(index, "e")
        let saved = .nodes[index].characters("chr", "\u0302")
        let code  = saved.isEmpty() ? 0x302_rune : Utf8.decodeRune(saved).c
        if code == 0x304 or code == 0x305 or code == 0xAF
        {
            return ruled(base, "top")
        }

        // A combining mark has no letter to combine with once it stands on its own line.
        var mark = saved
        switch code
        {
        case 0x300:  mark = "`"
        case 0x301:  mark = "´"
        case 0x302:  mark = "ˆ"
        case 0x303:  mark = "˜"
        case 0x306:  mark = "˘"
        case 0x307:  mark = "˙"
        case 0x308:  mark = "¨"
        case 0x30C:  mark = "ˇ"
        case 0x20D6: mark = "←"
        case 0x20D7: mark = "→"
        case 0x20E1: mark = "↔"
        }

        // The spacing marks already stand high in their line; an arrow needs a line of its own.
        let arrow = code >= 0x20D0 and code <= 0x20FF
        let line  = arrow ? 0.5_f32 : 0.2
        let html  = Format.toString("<span style=\"display:block;font-size:%em;height:%{f2}em;line-height:%\">%</span>",
                                    arrow ? "0.7" : "1",
                                    arrow ? line / 0.7 : line,
                                    arrow ? "0.7" : "1.2",
                                    escaped(mark))
        return stack([EquationBox{html, line, 0}, base], base.below)
    }

    mtd barred(index: u32)->EquationBox
    {
        return ruled(.part(index, "e"), .nodes[index].setting("pos") == "top" ? "top" : "bottom")
    }

    mtd lines(index: u32)->EquationBox
    {
        .array += 1
        let rows = .boxes(index, "e")
        .array -= 1
        var html: String
        var height = 0.0_f32
        for ref item in rows
        {
            html   += Format.toString("<span>%</span>", item.html)
            height += item.height()
        }

        let below = height / 2 - AxisHeight
        return {atom(html, below, .alignsRows(index) ? "text-align:left;" : ""), height - below, below}
    }

    mtd const alignsRows(index: u32)->bool
    {
        if Utf8.contains(.nodes[index].text.toString(), '&'_rune)
        {
            return true
        }

        for item in .nodes[index].children where .alignsRows(item)
        {
            return true
        }

        return false
    }

    mtd bordered(index: u32)->EquationBox
    {
        const Hides = ["hideTop", "hideBot", "hideLeft", "hideRight"]
        let base = .part(index, "e")
        let node = ref .nodes[index]
        var css: String
        for side, at in ["top", "bottom", "left", "right"] where not node.enabled(Hides[at])
        {
            css += Format.toString("border-%:1px solid;", side)
        }

        for name in ["strikeH", "strikeV", "strikeBLTR", "strikeTLBR"] where node.enabled(name)
        {
            .limited = true
        }

        return {atom(Format.toString("<span style=\"padding:0 0.2em\">%</span>", base.html), base.below, css), base.above + 0.1, base.below + 0.1}
    }
}

private func escaped(text: string)->String
{
    var result: #returntype
    Package.appendHtmlEscaped(ref result, text)
    return result
}

private func joined(first, second: string)->String
{
    var result = String.from(first)
    result += second
    return result
}

// Sets rows one over the other in a box that reaches `below` ems under the baseline.
private func atom(rows: string, below: f32, css: string = "")->String
{
    var result = Format.toString("<span style=\"display:inline-flex;flex-direction:column;text-align:center;white-space:nowrap;line-height:1.2;margin-bottom:%{f2}em;%\">%</span>", -below, css, rows)
    if below > LetterBelow
    {
        // The line leaves room only for boxes that state a baseline of their own, so an empty one holds that room.
        result += Format.toString("<span style=\"display:inline-block;line-height:0;padding-bottom:%{f2}em\"><span style=\"display:inline-block\"></span></span>", below)
    }

    return result
}

private func small(box: EquationBox)->EquationBox
{
    return {Format.toString("<span style=\"display:block;font-size:0.7em\">%</span>", box.html), box.above * SmallScale, box.below * SmallScale}
}

private func stack(rows: [..] const EquationBox, below: f32)->EquationBox
{
    var html: String
    var height = 0.0_f32
    for ref item in rows
    {
        html   += Format.toString("<span>%</span>", item.html)
        height += item.height()
    }

    return {atom(html, below), height - below, below}
}

private func ruled(base: EquationBox, edge: string)->EquationBox
{
    return {atom(Format.toString("<span>%</span>", base.html), base.below, Format.toString("border-%:1px solid;", edge)), base.above + 0.05, base.below + 0.05}
}

// The marks at the upper and lower corner of `base`.
private func scripts(upper, lower, base: EquationBox)->EquationBox
{
    let raised  = small(upper)
    let lowered = small(lower)
    let drop    = Math.max(base.below + 0.1, 0.34)
    let lift    = Math.max(base.above - LetterAbove, 0) + 0.24
    if lower.html.isEmpty()
    {
        return upper.html.isEmpty() ? {} : {atom(raised.html, -lift), lift + raised.height(), LetterBelow}
    }

    if upper.html.isEmpty()
    {
        return {atom(lowered.html, drop), LetterAbove, drop}
    }

    // The two marks keep apart when what they follow is tall.
    let gap = Math.max(lift + drop - lowered.height(), 0)
    return {atom(Format.toString("%<span style=\"padding-top:%{f2}em\">%</span>", raised.html, gap, lowered.html), drop),
            raised.height() + gap + lowered.height() - drop,
            drop}
}

// A fence spans what it encloses, which a taller glyph approximates.
private func stretched(fence: string, reach: EquationBox)->String
{
    if not fence.count or reach.height() < 1.5
    {
        return escaped(fence)
    }

    let scale = Math.min(reach.height(), 12)
    return atom(Format.toString("<span style=\"font-size:%{f2}em;line-height:1;font-weight:lighter\">%</span>", scale, escaped(fence)), reach.below)
}

// The usual number sets are ordinary characters; other double-struck letters have their own block.
private func doubleStruck(letter: rune)->rune
{
    switch letter
    {
    case 'C': return 'ℂ'
    case 'H': return 'ℍ'
    case 'N': return 'ℕ'
    case 'P': return 'ℙ'
    case 'Q': return 'ℚ'
    case 'R': return 'ℝ'
    case 'Z': return 'ℤ'
    }

    return letter >= 'A' and letter <= 'Z' ? cast(rune, letter - 'A'_rune + 0x1D538) : letter
}

// Whether a token opens a formula that has content.
func opensEquation(token: *const Package.Token)->bool
{
    return token.kind == .Start and
           not token.empty and
           (token.isElement("oMath") or token.isElement("oMathPara"))
}

impl EquationReader
{
    mtd const active()->bool => not .open.isEmpty()

    // Whether the next token stands in visible content, outside property lists and skipped elements.
    mtd const inContent()->bool => .active() and not .skip and not .inner

    // Whether the next token is a property of the formula or of its runs.
    mtd const inProperties()->bool => .active() and not .skip and .inner

    // Whether the next text is letters of the formula.
    mtd const inText()->bool
    {
        if not .inContent()
        {
            return false
        }

        let name = .nodes[.open.back()].name
        return name == "t" or name == "delText"
    }

    // Starts a formula at the element that opens it.
    mtd begin(token: *const Package.Token)
        where ends .nodes
        where ends .open
    {
        .nodes.clear()
        .open.clear()
        .skip    = 0
        .inner   = 0
        .limited = false
        .colored = false
        .enter(token)
    }

    // The open element that shows a child named `name`. An object shows only its own parts, so anything else, such as
    // the text past a limit, reads after the object.
    private mtd holder(name: string)->u32
    {
        for part in EquationParts where part == name
        {
            return .open.back()
        }

        for back in .open.count
        {
            let index = .open[.open.count - 1 - back]
            var shown = .nodes[index].name != "mr"
            for object in EquationObjects where .nodes[index].name == object
            {
                shown = false
            }

            if shown
            {
                return index
            }

            .limited = true
        }

        return .open.front()
    }

    private mtd enter(token: *const Package.Token)
    {
        let name  = token.name
        let colon = Utf8.indexOf(name, ':'_rune)
        let index = cast(u32, .nodes.count)
        let local = colon == Swag.U64.Max ? name : name[colon + 1 to]
        let text  = local == "t" or local == "delText"
        if .open.count and
           not text and
           (.nodes.count >= EquationNodeLimit or .open.count >= EquationDepthLimit)
        {
            .limited = true
            if not token.empty
            {
                .open.add(.open.back())
            }

            return
        }

        .nodes.add(EquationNode{name: String.from(local)})
        if .open.count
        {
            .nodes[.holder(local)].children.add(index)
        }

        if not token.empty
        {
            .open.add(index)
        }
    }

    // Gives the element that was just opened the markup of a revision.
    mtd mark(css: string)
    {
        // Past the nesting limit the element has no node of its own.
        let count = .open.count
        if count < 2 or .open[count - 1] != .open[count - 2]
        {
            .nodes[.open.back()].css = css
        }
    }

    // Leaves out the element that was just opened, as an accepted reading does with a deletion.
    mtd leaveOut()
    {
        .open.removeBack()
        .skip = 1
    }

    // Reads one token inside the formula, and returns whether it closed it.
    mtd read(token: *const Package.Token)->bool
        where ends .nodes
        where ends .open
    {
        if token.kind == .Text
        {
            if .inText()
            {
                .nodes[.open.back()].text += token.text
            }

            return false
        }

        if token.kind == .End
        {
            if .skip
            {
                .skip -= 1
            }
            else if .inner
            {
                .inner -= 1
            }
            else
            {
                .open.removeBack()
            }

            return .open.isEmpty()
        }

        let deeper = token.empty ? 0_u32 : 1_u32
        if .skip
        {
            .skip += deeper
            return false
        }

        // The properties of the control characters, and the record of old properties, do not shape the formula.
        if token.isElement("ctrlPr") or token.isElement("rPrChange")
        {
            .skip = deeper
            return false
        }

        if .inner
        {
            let name  = token.name
            let colon = Utf8.indexOf(name, ':'_rune)
            let owner = ref .nodes[.open.back()]
            if owner.settings.count < 64
            {
                owner.settings.add(EquationSetting{String.from(colon == Swag.U64.Max ? name : name[colon + 1 to]),
                                                   String.from(token.attribute("val") orelse (token.attributes.isEmpty() ? "1" : ""))})
            }

            .inner += deeper
            return false
        }

        if Utf8.endsWith(token.name, "Pr")
        {
            .inner = deeper
            return false
        }

        for name in EquationMarkers where token.isElement(name)
        {
            .skip = deeper
            return false
        }

        var known = false
        for name in EquationObjects where token.isElement(name)
        {
            known = true
        }

        for name in EquationContainers where token.isElement(name)
        {
            known = true
        }

        .limited = .limited or not known
        .enter(token)
        return false
    }

    // The markup of the formula that was read. Formulas set apart from the text stand on lines of their own.
    mtd html()->String
    {
        if .nodes.isEmpty()
        {
            return {}
        }

        if .nodes[0].name != "oMathPara"
        {
            return .row(0, true).html
        }

        var align = .nodes[0].setting("jc") orelse "center"
        if align != "left" and align != "right"
        {
            align = "center"
        }

        var result: String
        for at in .nodes[0].children.count
        {
            let line = .project(.nodes[0].children[at], true)
            if not line.html.isEmpty()
            {
                result += Format.toString("<span style=\"display:block;text-align:%\">%</span>", align, line.html)
            }
        }

        return result
    }
}
