#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private const NoMathNode = Swag.U32.Max

private enum MathNodeKind
{
    Row
    Text
    Fraction
    Scripts
}

private struct WorksheetMathNode
{
    kind:  MathNodeKind
    text:  String
    first: u32 = NoMathNode
    last:  u32 = NoMathNode
    next:  u32 = NoMathNode
    base:  u32 = NoMathNode
    upper: u32 = NoMathNode
    lower: u32 = NoMathNode
}

private struct WorksheetMathSize
{
    width:      f32
    above:      f32
    below:      f32
    font:       maybe *Font
    substitute: String
    upperY:     f32
    lowerY:     f32
    ruleY:      f32
}

private struct WorksheetMathFonts
{
    face:  maybe *TypeFace
    theme: *Theme
    cache: *FontCache
    scale: f32
}

impl WorksheetMathFonts
{
    mtd const resolve(size: f32)->*Font
    {
        let pixels = cast(u32, Math.max(Math.round(size), 1))
        if let face = .face
        {
            return .cache.createFont(face, pixels)
        }

        return .theme.createDefaultFont(pixels)
    }
}

private func ordinaryMathItalic(letter: rune)->rune
{
    if letter >= 0x1D434 and letter <= 0x1D44D
    {
        return cast(rune, letter - 0x1D434 + 'A'_rune)
    }

    if letter >= 0x1D44E and letter <= 0x1D467
    {
        return cast(rune, letter - 0x1D44E + 'a'_rune)
    }

    return letter == 0x210E ? 'h'_rune : letter
}

private func shapeMathText(text: string, font: *Font)->String
{
    var substitute: String
    var offset = 0_u64
    while offset < text.count
    {
        let {c, eat}  = Utf8.decodeRune(text[offset to])
        let character = c
        let bytes     = eat
        let basic     = ordinaryMathItalic(character)
        if basic != character and not font.glyphIndex(character)
        {
            if substitute.isEmpty()
            {
                substitute = text[until offset]
            }

            substitute += cast(u8, basic)
        }
        else if not substitute.isEmpty()
        {
            substitute += text[offset until offset + bytes]
        }

        offset += bytes
    }

    return substitute
}

struct WorksheetMath
{
    private nodes: Array!{WorksheetMathNode}
    private root:  u32 = NoMathNode
}

impl WorksheetMath
{
    private mtd newNode(kind: MathNodeKind)->u32
    {
        let index = cast(u32, .nodes.count)
        .nodes.add(WorksheetMathNode{kind})
        return index
    }

    private mtd append(parent, child: u32)
    {
        if .nodes[parent].last != NoMathNode
        {
            .nodes[.nodes[parent].last].next = child
        }
        else
        {
            .nodes[parent].first = child
        }

        .nodes[parent].last = child
    }

    private mtd readText(scan: *Package.Scanner)->u32
    {
        let index = .newNode(.Text)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .End and token.isElement("t")
            {
                break
            }

            if token.kind == .Text
            {
                .nodes[index].text += token.text
            }
        }

        return index
    }

    private mtd readComposite(scan: *Package.Scanner, kind: MathNodeKind, endName: string)->u32
    {
        let index = .newNode(kind)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .End and token.isElement(endName)
            {
                break
            }

            if token.kind != .Start or token.empty
            {
                continue
            }

            if token.isElement("e")
            {
                let child = .readRow(scan, "e")
                .nodes[index].base = child
            }
            else if token.isElement("num") or token.isElement("sup")
            {
                let child = .readRow(scan, token.isElement("num") ? "num" : "sup")
                .nodes[index].upper = child
            }
            else if token.isElement("den") or token.isElement("sub")
            {
                let child = .readRow(scan, token.isElement("den") ? "den" : "sub")
                .nodes[index].lower = child
            }
        }

        return index
    }

    private mtd readRow(scan: *Package.Scanner, endName: string)->u32
    {
        let index = .newNode(.Row)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .End and token.isElement(endName)
            {
                break
            }

            if token.kind != .Start or token.empty
            {
                continue
            }

            var child = NoMathNode
            if token.isElement("t")
            {
                child = .readText(scan)
            }
            else if token.isElement("f")
            {
                child = .readComposite(scan, .Fraction, "f")
            }
            else if token.isElement("sSup")
            {
                child = .readComposite(scan, .Scripts, "sSup")
            }
            else if token.isElement("sSub")
            {
                child = .readComposite(scan, .Scripts, "sSub")
            }
            else if token.isElement("sSubSup")
            {
                child = .readComposite(scan, .Scripts, "sSubSup")
            }

            if child != NoMathNode
            {
                .append(index, child)
            }
        }

        return index
    }

    mtd read(scan: *Package.Scanner)
    {
        if .root == NoMathNode
        {
            .root = .newNode(.Row)
        }

        let child = .readRow(scan, "oMath")
        .append(.root, child)
    }

    mtd const isEmpty()->bool => .root == NoMathNode

    mtd const retainedBytes()->u64
    {
        var bytes = .nodes.count * #sizeof(WorksheetMathNode)
        for ref node in .nodes
        {
            bytes += node.text.count
        }

        return bytes
    }

    private mtd const measure(index: u32, size: f32, fonts: *const WorksheetMathFonts, layout: [..] WorksheetMathSize)->WorksheetMathSize
    {
        if index == NoMathNode
        {
            return {}
        }

        var metrics: WorksheetMathSize
        let node = ref .nodes[index]
        switch node.kind
        {
        case .Text:
            var font = fonts.resolve(size)
            metrics.substitute = shapeMathText(node.text, font)
            if not metrics.substitute.isEmpty()
            {
                font = fonts.theme.createDefaultFont(cast(u32, Math.max(Math.round(size), 1)), .Italic)
            }

            metrics.font = font
            let text = metrics.substitute.isEmpty() ? node.text.toString() : metrics.substitute.toString()
            metrics.width = Painter.measureStringSnapped(text, font, deviceScale: fonts.scale)
            metrics.above = font.ascent
            metrics.below = -font.descent

        case .Row:
            var child = node.first
            while child != NoMathNode
            {
                let measured = .measure(child, size, fonts, layout)
                metrics.width += measured.width
                metrics.above = Math.max(metrics.above, measured.above)
                metrics.below = Math.max(metrics.below, measured.below)
                child         = .nodes[child].next
            }

        case .Fraction:
            let upper = .measure(node.upper, size * 0.79, fonts, layout)
            let lower = .measure(node.lower, size * 0.79, fonts, layout)
            let gap   = Math.max(size * 0.12, 1)
            metrics.ruleY  = -size * 0.16
            metrics.upperY = metrics.ruleY - gap - upper.below
            metrics.lowerY = metrics.ruleY + gap + lower.above
            metrics.width  = Math.max(upper.width, lower.width) + gap * 2
            metrics.above  = upper.above - metrics.upperY
            metrics.below  = metrics.lowerY + lower.below

        case .Scripts:
            let base  = .measure(node.base, size, fonts, layout)
            let upper = .measure(node.upper, size * 0.68, fonts, layout)
            let lower = .measure(node.lower, size * 0.68, fonts, layout)
            metrics.upperY = -Math.max(base.above * 0.47, size * 0.36)
            metrics.lowerY = Math.max(base.below * 0.66, size * 0.23)
            metrics.width  = base.width + Math.max(upper.width, lower.width)
            metrics.above  = node.upper == NoMathNode ? base.above : Math.max(base.above, upper.above - metrics.upperY)
            metrics.below  = node.lower == NoMathNode ? base.below : Math.max(base.below, lower.below + metrics.lowerY)
        }

        layout[index] = metrics
        return metrics
    }

    private mtd const paintNode(painter: *Painter, index: u32, x, baseline: f32, ink: Color, layout: [..] const WorksheetMathSize)
    {
        if index == NoMathNode
        {
            return
        }

        let node = ref .nodes[index]
        let box  = ref layout[index]
        switch node.kind
        {
        case .Text:
            if let font = box.font
            {
                let text = box.substitute.isEmpty() ? node.text.toString() : box.substitute.toString()
                painter.drawString(x, baseline - box.above, text, font, ink)
            }

        case .Row:
            var cursor = x
            var child  = node.first
            while child != NoMathNode
            {
                .paintNode(painter, child, cursor, baseline, ink, layout)
                cursor += layout[child].width
                child  = .nodes[child].next
            }

        case .Fraction:
            if node.upper != NoMathNode
            {
                .paintNode(painter, node.upper, x + (box.width - layout[node.upper].width) * 0.5, baseline + box.upperY, ink, layout)
            }

            if node.lower != NoMathNode
            {
                .paintNode(painter, node.lower, x + (box.width - layout[node.lower].width) * 0.5, baseline + box.lowerY, ink, layout)
            }

            painter.drawLine(x, baseline + box.ruleY, x + box.width, baseline + box.ruleY, ink)

        case .Scripts:
            let scriptX = node.base == NoMathNode ? x : x + layout[node.base].width
            .paintNode(painter, node.base, x, baseline, ink, layout)
            .paintNode(painter, node.upper, scriptX, baseline + box.upperY, ink, layout)
            .paintNode(painter, node.lower, scriptX, baseline + box.lowerY, ink, layout)
        }
    }

    mtd const paint(painter: *Painter, box: Math.Rectangle, theme: *Theme, size: f32, ink: Color, clip = true)
    {
        if .isEmpty() or box.isEmpty()
        {
            return
        }

        let cache = painter.renderer().fontCache()
        var face: maybe *TypeFace
        for family in ["Cambria Math", "Latin Modern Math", "DejaVu Math TeX Gyre"]
        {
            let candidate = catch FontFamily.createTypeFace(family, .Regular) orelse null
            if candidate and cache.createFont(candidate, 13).glyphIndex(0x1D465)
            {
                face = candidate
                break
            }
        }

        let fonts = WorksheetMathFonts{face, theme, cache, painter.textTransformScale()}
        var layout: Array!{WorksheetMathSize}
        layout.resize(.nodes.count)
        let metrics  = .measure(.root, size, ref fonts, layout.toSlice())
        let x        = box.x + Math.max((box.width - metrics.width) * 0.5, 0)
        let baseline = box.y + Math.max((box.height - metrics.above - metrics.below) * 0.5, 0) + metrics.above
        if clip
        {
            painter.pushClippingRect(box)
        }

        .paintNode(painter, .root, x, baseline, ink, layout.toSlice())
        if clip
        {
            painter.popClippingRect()
        }
    }
}
