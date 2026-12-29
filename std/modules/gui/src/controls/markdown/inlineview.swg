#global internal
#global namespace Markdown

using Core, Pixel

// How far a justified space may grow, in line heights. It is the bound Pixel's own justified text
// uses, so a line one engine leaves ragged is left ragged by the other for the same reason.
private const JustifyLimit = 2.0

// A malformed or unusually long block must not pin an oversized retained texture.
private const MaxRenderCacheDim = 4096

#[Swag.EnumFlags]
private enum InlineFlags
{
    None = 0
    Bold
    Italic
    Strikeout
    Code
    Highlight
    Link
    Subscript
    Superscript
    ListMarker
    ListBullet
    ListUnchecked
    ListChecked
}

private struct InlineAtom
{
    text:          String
    target:        String
    imageSource:   String
    expression:    MathExpression
    position:      Math.Rectangle
    textStart:     u64     // Byte offset of this atom in the view's text, which is what a search and a selection address.
    ascent:        f32
    descent:       f32
    colorIndex:    u32
    flags:         InlineFlags
    isMath:        bool
    isImage:       bool
    imageLoaded:   bool
    isSpace:       bool
    isBreak:       bool
    emergencyWrap: bool     // A bounded fragment of an overlong word; markup boundaries never create wraps.
    visible:       bool
    searchHit:     bool
    textBatch:     u32 = Swag.U32.Max
}

// One line and font can be submitted together while retaining each atom's laid-out position.
private struct InlineTextBatch
{
    shaped:    ShapedRun
    #[Swag.View]
    late font: *Font
    firstAtom: u64
    origin:    Math.Point
    color:     Color
}

// Returns how many bytes one atom contributes to the view's text.
//
// A run of whitespace and a line ending are each rendered, searched, and copied as one character
// whatever the author wrote, so both count as one; every other atom counts its own text, which is
// the mathematical source for a formula.
private func atomTextLength(atom: *const InlineAtom)->u64
{
    if atom.isBreak or atom.isSpace
    {
        return 1
    }

    return atom.text.count
}

// Returns the text one atom contributes to the view's text.
private func atomText(atom: *const InlineAtom)->string
{
    if atom.isBreak
    {
        return "\n"
    }

    if atom.isSpace
    {
        return " "
    }

    return atom.text.toString()
}

// One laid-out line of the view, and the run of atoms it holds.
//
// The layout produces these on its way through the atoms. A selection is drawn from them rather
// than from the atoms themselves: a band that follows each glyph's own box breaks at every word,
// every space and every change of size, which reads as hatching rather than as one selection.
private struct InlineLine
{
    top:    f32     // Top of the line box, in the view's coordinates.
    height: f32     // Full height of the line box, so consecutive lines abut exactly.
    first:  u64     // First atom of the line.
    last:   u64     // One past the last atom of the line.
}

private struct InlineState
{
    bold:          u32
    italic:        u32
    strikeout:     u32
    code:          u32
    highlight:     u32
    link:          u32
    subscript:     u32
    superscript:   u32
    listMarker:    u32
    listBullet:    u32
    listUnchecked: u32
    listChecked:   u32
    colorIndex:    u32
}

private impl InlineState
{
    mtd const flags()->InlineFlags
    {
        var result = InlineFlags.None
        if .bold
        {
            result.add(.Bold)
        }

        if .italic
        {
            result.add(.Italic)
        }

        if .strikeout
        {
            result.add(.Strikeout)
        }

        if .code
        {
            result.add(.Code)
        }

        if .highlight
        {
            result.add(.Highlight)
        }

        if .link
        {
            result.add(.Link)
        }

        if .subscript
        {
            result.add(.Subscript)
        }

        if .superscript
        {
            result.add(.Superscript)
        }

        if .listMarker
        {
            result.add(.ListMarker)
        }

        if .listBullet
        {
            result.add(.ListBullet)
        }

        if .listUnchecked
        {
            result.add(.ListUnchecked)
        }

        if .listChecked
        {
            result.add(.ListChecked)
        }

        return result
    }
}

// Displays the text of one block of a [[Gui.Markdown.View]], which creates and owns it.
#[Swag.Opaque]
public struct InlineView
{
    using wnd: Wnd

    #[Swag.View]
    late owner:       *View
    kind:             BlockKind
    atoms:            Array!{InlineAtom}
    lines:            Array!{InlineLine}
    images:           HtmlImageCache
    textBatches:      Array!{InlineTextBatch}
    syntax:           Array!{FenceHighlight}
    textBatchScale:   f32
    renderLayer:      Layer
    renderCachePhase: Math.Point

    // Where this view sits in the reading order of every text view the document owns, which is
    // the coordinate a document-wide selection is expressed in. Assigned once, at creation.
    orderIndex:      u64
    textLength:      u64     // Total bytes of the view's text, the upper bound of every offset into it.
    layoutWidth:     f32
    layoutHeight:    f32
    #[Swag.View]
    hotAtom:         maybe *InlineAtom
    standaloneImage: bool
    horizontalAlignment = StringHorzAlignment.Left
    searchEmphasis:  f32
    searchStart         = Swag.U64.Max
    searchEnd:       u64
}

impl InlineView
{
    // Releases the retained rendering outside a paint recording scope.
    mtd releaseRenderCache()
        where ends any Painter
    {
        .renderLayer.releaseImmediate()
    }

    // Repaints this view after retiring the raster that represented its previous visual state.
    mtd invalidateRenderCache()
        where ends any Painter
    {
        .releaseRenderCache()
        .invalidate()
    }

    // Composites a retained block without changing the surface alpha built by its owner.
    mtd drawRenderCache(painter: *Painter, rect: Math.Rectangle)
        where ends painter
    {
        with var info: LayerDrawInfo
        {
            .dstRect = {
                x: rect.x - me.renderCachePhase.x,
                y: rect.y - me.renderCachePhase.y,
                width: cast(f32, me.renderLayer.width),
                height: cast(f32, me.renderLayer.height)}
            .interpolationMode = .Pixel
            .blendingMode      = .Copy
            .writeAlpha        = false
            .releaseAfterDraw  = false
        }

        painter.pushClippingRect(rect)
        .renderLayer.draw(info)
        painter.popClippingRect()
    }

    mtd clearSearchHighlight()
        where ends any Painter
    {
        var changed = .searchStart != Swag.U64.Max
        .searchStart = Swag.U64.Max
        .searchEnd   = 0
        for ref atom in .atoms where atom.searchHit
        {
            atom.searchHit = false
            changed        = true
        }

        if changed
        {
            .invalidateRenderCache()
        }
    }

    // Returns the whole text of the view: what a search matches against, and what a selection
    // spanning it copies.
    mtd text()->String
    {
        var result: #returntype
        for ref atom in .atoms
        {
            result += atomText(atom)
        }

        return result
    }

    // Returns the part of the view's text between two byte offsets.
    mtd textSlice(start, end: u64)->String
    {
        var result: #returntype
        for ref atom in .atoms
        {
            let atomEnd = atom.textStart + atomTextLength(atom)
            if atomEnd <= start
            {
                continue
            }

            if atom.textStart >= end
            {
                break
            }

            let source = atomText(atom)
            let low    = Math.max(start, atom.textStart) - atom.textStart
            let high   = Math.min(end, atomEnd) - atom.textStart
            if low == 0 and high >= source.count
            {
                result += source
            }
            else if low < source.count
            {
                result += source[low until Math.min(high, source.count)]
            }
        }

        return result
    }

    mtd searchMatchCount(text: string)->u64
    {
        if not text.count
        {
            return 0
        }

        let source = .text()
        var count: u64
        var from:  u64
        for
        {
            let match = Utf8.indexOf(source.toString(), text, from, .Latin1NoCase)
            if match == Swag.U64.Max
            {
                return count
            }

            count += 1
            from  = match + text.count
        }
    }

    // Highlights the exact rendered range of one case-insensitive match.
    mtd highlightText(text: string, occurrence: u64 = 0)->bool
        where ends any Painter
    {
        .clearSearchHighlight()
        if not text.count
        {
            return false
        }

        let source = .text()
        var match: u64
        var from:  u64
        for _ in occurrence + 1
        {
            match = Utf8.indexOf(source.toString(), text, from, .Latin1NoCase)
            if match == Swag.U64.Max
            {
                return false
            }

            from = match + text.count
        }

        return .highlightRange(match, match + text.count)
    }

    // Highlights one range of the view's text.
    mtd highlightRange(start, end: u64)->bool
    {
        .clearSearchHighlight()
        if start >= end or end > .textLength
        {
            return false
        }

        .searchStart = start
        .searchEnd   = end
        for ref atom in .atoms where atom.textStart < .searchEnd and atom.textStart + atomTextLength(atom) > .searchStart
        {
            atom.searchHit = true
        }

        if .isVisible() and not .app().isReducedMotion()
        {
            var options: AnimationOptions
            options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_PanelSeconds)
            options.easing   = .EaseOut
            discard .app().animator.animateF32(me, AnimationChannel.from("Gui.Markdown.Match"), 1, 0, func(view, value)
            {
                view.searchEmphasis = value
                view.invalidateRenderCache()
            }, options)
        }

        .invalidateRenderCache()
        return true
    }

    mtd appendTextAtom(text: string, state: InlineState, isSpace = false, isBreak = false)
        where ends .atoms
    {
        var atom: InlineAtom
        atom.text       = text
        atom.flags      = state.flags()
        atom.colorIndex = state.colorIndex
        atom.isSpace    = isSpace
        atom.isBreak    = isBreak
        .atoms.add(#move atom)
    }

    mtd appendWord(text: string, state: InlineState)
        where ends .atoms
    {
        var start = 0_u64
        var index = 0_u64
        var runes = 0_u32
        while index < text.count
        {
            let {c: _, eat} = Utf8.decodeRune(text[index to])
            index += eat
            runes += 1
            if runes < 24
            {
                continue
            }

            // Keep a closing mark attached even at an emergency word split.
            if index < text.count
            {
                let {c: _, eat: nextSize} = Utf8.decodeRune(text[index to])
                if Utf8.indexOf(".,;:!?)]}»”’…、。，；：！？）】》", text[index until index + nextSize]) != Swag.U64.Max
                {
                    continue
                }
            }

            .appendTextAtom(text[start until index], state)
            .atoms[.atoms.count - 1].emergencyWrap = start != 0
            start = index
            runes = 0
        }

        if start < text.count
        {
            .appendTextAtom(text[start to], state)
            .atoms[.atoms.count - 1].emergencyWrap = start != 0
        }
    }

    mtd appendText(text: string, state: InlineState)
        where ends .atoms
    {
        var start = 0_u64
        var index = 0_u64
        while index <= text.count
        {
            let atEnd = index == text.count
            let split = not atEnd and (text[index] == ' ' or text[index] == '\t' or text[index] == '\n' or text[index] == '\r')
            if not atEnd and not split
            {
                index += 1
                continue
            }

            if index > start
            {
                .appendWord(text[start until index], state)
            }

            if atEnd
            {
                break
            }

            var whitespaceEnd = index + 1
            if text[index] == '\r' and whitespaceEnd < text.count and text[whitespaceEnd] == '\n'
            {
                whitespaceEnd += 1
            }

            let isBreak = text[index] == '\n' or text[index] == '\r'
            .appendTextAtom(text[index until whitespaceEnd], state, not isBreak, isBreak)
            index = whitespaceEnd
            start = index
        }
    }

    mtd appendMath(source: string, state: InlineState)
        where ends .atoms
    {
        let expression = catch MathExpression.parse(source)
        {
            .appendText(source, state)
            return
        }

        // The formula keeps its source beside its parsed form: it is what a search matches and
        // what a selection crossing it copies, since nothing else can stand for a rendered
        // formula in plain text.
        var atom: InlineAtom
        atom.text       = source
        atom.expression = #move expression
        atom.flags      = state.flags()
        atom.colorIndex = state.colorIndex
        atom.isMath     = true
        .atoms.add(#move atom)
    }

    mtd assignLinkTarget(first: u64, target: string)
    {
        for index in first until .atoms.count
        {
            .atoms[index].flags.add(.Link)
            .atoms[index].target = target
        }
    }

    mtd appendImage(alt, source: string, state: InlineState)
        where ends .atoms
    {
        with var atom: InlineAtom
        {
            .text = alt
            .text.replace("<<", "<")
            .imageSource = source
            .imageSource.replace("<<", "<")
            .target     = .imageSource
            .flags      = state.flags() | .Link
            .colorIndex = state.colorIndex
            .isImage    = true
        }

        .atoms.add(#move atom)
    }

    mtd parse(text: string)
    {
        .releaseRenderCache()
        .atoms.clear()
        var state: InlineState
        var index     = 0_u64
        var textStart = 0_u64
        var linkStart = Swag.U64.Max

        while index < text.count
        {
            if text[index] != '<'
            {
                index += 1
                continue
            }

            if index > textStart
            {
                .appendText(text[textStart until index], state)
            }

            let remaining = text[index to]
            var eaten     = 0_u64
            switch
            {
            // The protocol escape for a literal '<' in document text.
            case Utf8.startsWith(remaining, "<<"):
                .appendText("<", state)
                eaten = 2

            case Utf8.startsWith(remaining, "<b>"):
                state.bold += 1
                eaten      = 3

            case Utf8.startsWith(remaining, "</b>"):
                state.bold = state.bold ? state.bold - 1 : 0
                eaten      = 4

            case Utf8.startsWith(remaining, "<i>"):
                state.italic += 1
                eaten        = 3

            case Utf8.startsWith(remaining, "</i>"):
                state.italic = state.italic ? state.italic - 1 : 0
                eaten        = 4

            case Utf8.startsWith(remaining, "<s>"):
                state.strikeout += 1
                eaten = 3

            case Utf8.startsWith(remaining, "</s>"):
                state.strikeout = state.strikeout ? state.strikeout - 1 : 0
                eaten = 4

            case Utf8.startsWith(remaining, "<c>"):
                state.code += 1
                eaten      = 3

            case Utf8.startsWith(remaining, "</c>"):
                state.code = state.code ? state.code - 1 : 0
                eaten      = 4

            case Utf8.startsWith(remaining, "<h>"):
                state.highlight += 1
                eaten = 3

            case Utf8.startsWith(remaining, "</h>"):
                state.highlight = state.highlight ? state.highlight - 1 : 0
                eaten = 4

            case Utf8.startsWith(remaining, "<sub>"):
                state.subscript += 1
                eaten = 5

            case Utf8.startsWith(remaining, "</sub>"):
                state.subscript = state.subscript ? state.subscript - 1 : 0
                eaten = 6

            case Utf8.startsWith(remaining, "<sup>"):
                state.superscript += 1
                eaten = 5

            case Utf8.startsWith(remaining, "</sup>"):
                state.superscript = state.superscript ? state.superscript - 1 : 0
                eaten = 6

            case Utf8.startsWith(remaining, "<lm>"):
                state.listMarker += 1
                eaten = 4

            case Utf8.startsWith(remaining, "</lm>"):
                state.listMarker = state.listMarker ? state.listMarker - 1 : 0
                eaten = 5

            case Utf8.startsWith(remaining, "<lb>"):
                state.listMarker += 1
                state.listBullet += 1
                eaten = 4

            case Utf8.startsWith(remaining, "</lb>"):
                state.listMarker = state.listMarker ? state.listMarker - 1 : 0
                state.listBullet = state.listBullet ? state.listBullet - 1 : 0
                eaten = 5

            case Utf8.startsWith(remaining, "<lu>"):
                state.listMarker    += 1
                state.listUnchecked += 1
                eaten = 4

            case Utf8.startsWith(remaining, "</lu>"):
                state.listMarker    = state.listMarker ? state.listMarker - 1 : 0
                state.listUnchecked = state.listUnchecked ? state.listUnchecked - 1 : 0
                eaten = 5

            case Utf8.startsWith(remaining, "<lc>"):
                state.listMarker  += 1
                state.listChecked += 1
                eaten = 4

            case Utf8.startsWith(remaining, "</lc>"):
                state.listMarker  = state.listMarker ? state.listMarker - 1 : 0
                state.listChecked = state.listChecked ? state.listChecked - 1 : 0
                eaten = 5

            case Utf8.startsWith(remaining, "<p1>"):
                state.colorIndex = 1
                eaten = 4

            case Utf8.startsWith(remaining, "<p2>"):
                state.colorIndex = 2
                eaten = 4

            case Utf8.startsWith(remaining, "<p3>"):
                state.colorIndex = 3
                eaten = 4

            case Utf8.startsWith(remaining, "</p>"):
                state.colorIndex = 0
                eaten = 4

            case Utf8.startsWith(remaining, "<a>"):
                state.link += 1
                linkStart  = .atoms.count
                eaten      = 3

            case Utf8.startsWith(remaining, "</a>"):
                state.link = state.link ? state.link - 1 : 0
                eaten      = 4

            case Utf8.startsWith(remaining, "<t>"):
                let end = Utf8.indexOf(text, "</t>", index + 3)
                if end != Swag.U64.Max
                {
                    if linkStart != Swag.U64.Max
                    {
                        .assignLinkTarget(linkStart, text[index + 3 until end])
                    }

                    linkStart = Swag.U64.Max
                    eaten     = end - index + 4
                }

            case Utf8.startsWith(remaining, "<m>"):
                let end = Utf8.indexOf(text, "</m>", index + 3)
                if end != Swag.U64.Max
                {
                    .appendMath(text[index + 3 until end], state)
                    eaten = end - index + 4
                }

            case Utf8.startsWith(remaining, "<img>"):
                let image = parseImageTag(remaining)
                if image.eat
                {
                    .appendImage(image.alt, image.source, state)
                    eaten = image.eat
                }
            }

            if not eaten
            {
                .appendText(text[index until index + 1], state)
                eaten = 1
            }

            index     += eaten
            textStart = index
        }

        if textStart < text.count
        {
            .appendText(text[textStart to], state)
        }

        // Every atom takes its place in the view's text now, once, so a search, a hit test, a
        // selection and a copy all address the same coordinate without walking the atoms again.
        .textLength = 0
        var imageCount = 0_u32
        var hasText: bool
        for ref atom in .atoms
        {
            atom.textStart = .textLength
            .textLength    += atomTextLength(atom)
            if atom.isImage
            {
                imageCount += 1
            }
            else if not atom.isSpace and not atom.isBreak
            {
                hasText = true
            }
        }

        .standaloneImage = .kind == .Paragraph and imageCount == 1 and not hasText
        .layoutWidth     = 0
    }

    mtd padding()->Math.Vector4
    {
        switch .kind
        {
        case .Heading1, .Heading2, .Heading3, .Heading4, .Heading5, .Heading6:
            let index = cast(u32, .kind) - cast(u32, BlockKind.Heading1)
            if .owner.documentStyle.blockMargins.x >= 0 and .owner.documentStyle.blockMargins.y >= 0
            {
                return Math.Vector4{0, 0, 0, .owner.documentStyle.headingRulePadding[index]}
            }

            return Math.Vector4{0, .owner.documentStyle.headingTopSpacing[index], 0, .owner.documentStyle.headingBottomSpacing[index]}

        case .Code:
            return {18, 14, 18, 14}

        case .Table:
            return {16, 12, 16, 12}

        case .Quote:
            var result = .owner.documentStyle.quotePadding
            result.x += .owner.documentStyle.quoteIndent
            return result

        case .AlertNote, .AlertTip, .AlertImportant,
             .AlertWarning, .AlertCaution:
            return {18, 10, 10, 10}

        case .Metadata:
            return {12, 8, 12, 8}

        case .TableOfContents:
            return {18, 12, 18, 12}

        case .Footnote:
            return {0, 4, 0, 4}

        default:
            if .owner.documentStyle.blockMargins.x >= 0 and .owner.documentStyle.blockMargins.y >= 0
            {
                return {}
            }

            return {0, 2, 0, 2}
        }
    }

    mtd fontSize()->u32
    {
        switch .kind
        {
        case .Heading1: return .owner.documentStyle.heading1FontSize
        case .Heading2: return .owner.documentStyle.heading2FontSize
        case .Heading3: return .owner.documentStyle.heading3FontSize
        case .Heading4: return .owner.documentStyle.heading4FontSize
        case .Heading5: return .owner.documentStyle.heading5FontSize
        case .Heading6: return .owner.documentStyle.heading6FontSize
        case .Code:     return .owner.documentStyle.codeFontSize
        case .Metadata: return Math.max(.owner.documentStyle.codeFontSize - 1, 8)
        case .Footnote: return Math.max(.owner.documentStyle.bodyFontSize - 2, 8)
        default:        return .owner.documentStyle.bodyFontSize
        }
    }

    mtd fontStyle(flags: InlineFlags)->FontFamilyStyle
    {
        var base = .kind == .Quote ? .owner.documentStyle.quoteFontStyle : FontFamilyStyle.Regular
        if .kind >= .Heading1 and .kind <= .Heading6
        {
            base = .owner.documentStyle.headingFontStyles[cast(u32, .kind) - cast(u32, BlockKind.Heading1)]
        }

        let bold   = flags.has(.Bold) or base == .Bold or base == .BoldItalic
        let italic = flags.has(.Italic) or base == .Italic or base == .BoldItalic
        if bold and italic
        {
            return .BoldItalic
        }

        if bold
        {
            return .Bold
        }

        if italic
        {
            return .Italic
        }

        return .Regular
    }

    mtd font(atom: *const InlineAtom)->*Font
    {
        let style = .fontStyle(atom.flags)
        let size  = atom.flags.has(.Subscript) or atom.flags.has(.Superscript) ? Math.max(.fontSize() * 3 / 4, 8) : .fontSize()
        if atom.flags.has(.Code) or .kind == .Code or .kind == .Metadata
        {
            return .owner.documentFont(.Code, size, style)
        }

        return .owner.documentFont(.kind, size, style)
    }

    mtd measureAtom(atom: *InlineAtom, availableWidth = 0_f32)
    {
        if atom.isImage
        {
            let entry = .images.fetch(atom.imageSource.toString())
            atom.imageLoaded = entry != null
            if entry
            {
                let width = entry.naturalSize.x
                let scale = availableWidth > 0 ? Math.min(availableWidth / width, 1) : 1
                atom.position.width  = width * scale
                atom.position.height = entry.naturalSize.y * scale
                atom.ascent          = atom.position.height
                atom.descent         = 0
                return
            }
        }

        if atom.isMath
        {
            var options: MathLayoutOptions
            options.style = .Text
            let metrics = atom.expression.measure(.owner.documentFont(.kind, .fontSize()), options)
            atom.position.width  = metrics.width
            atom.position.height = metrics.height()
            atom.ascent          = metrics.ascent
            atom.descent         = metrics.descent
            return
        }

        let font = .font(atom)
        if atom.flags.has(.ListBullet)
        {
            atom.position.width  = font.height * 0.55
            atom.position.height = font.height
            atom.ascent          = font.ascent
            atom.descent         = -font.descent
            return
        }

        if atom.flags.has(.ListUnchecked) or atom.flags.has(.ListChecked)
        {
            atom.position.width  = font.height * 0.8
            atom.position.height = font.height
            atom.ascent          = font.ascent
            atom.descent         = -font.descent
            return
        }

        let text    = atom.isSpace ? " " : atom.text.toString()
        let shaped  = Painter.shapeRun(text, font)
        let metrics = shaped.lineMetrics()
        atom.position.width  = Painter.measureStringSnapped(ref shaped, deviceScale: .deviceScale())
        atom.position.height = metrics.height
        atom.ascent          = metrics.ascent
        atom.descent         = metrics.descent
    }

    // Atom bounds include taller fallback faces; Painter draws against the primary baseline.
    private mtd textTop(atom: *const InlineAtom, font: *Font)->f32 => atom.ascent == font.ascent ? atom.position.y : atom.position.y + (atom.ascent - font.ascent)

    // Resolves explicit document line boxes before falling back to font-relative leading.
    mtd lineHeight()->f32
    {
        let style  = ref .owner.documentStyle
        var height = style.bodyLineHeight
        if .kind >= .Heading1 and .kind <= .Heading6
        {
            height = style.headingLineHeights[cast(u32, .kind) - cast(u32, BlockKind.Heading1)]
        }
        else if .kind == .Code or .kind == .Metadata
        {
            height = style.codeLineHeight
        }

        if height > 0
        {
            return height
        }

        return .owner.documentFont(.kind, .fontSize()).height * style.lineHeight
    }

    mtd headingAlignment()->StringHorzAlignment
    {
        let level = cast(u32, .kind) - cast(u32, BlockKind.Heading1)
        return level < .owner.documentStyle.headingAlignmentLevels ? .owner.documentStyle.headingAlignment : .Left
    }

    mtd ruleColor(role: RuleColor)->Color
    {
        switch #complete role
        {
        case .Border:   return .themeColors().edit_Border
        case .Text:     return .themeColors().label_Text
        case .RichText: return .themeColors().richColor1
        }
    }

    // Places one finished line of atoms and returns the height it takes.
    //
    // `wrapped` says the line ended because the next word did not fit, which is the only line a
    // justified paragraph stretches: a line the author ended and the last line of a block keep
    // their natural width.
    mtd finishLine(first, last: u64, top, left, right: f32, wrapped: bool)->f32
        where ends .lines
    {
        if first >= last
        {
            return .lineHeight()
        }

        var ascent:  f32
        var descent: f32
        for index in first until last where .atoms[index].visible
        {
            ascent  = Math.max(ascent, .atoms[index].ascent)
            descent = Math.max(descent, .atoms[index].descent)
        }

        let natural   = ascent + descent
        let line      = Math.max(natural, .lineHeight())
        let offset    = (line - natural) * 0.5
        var lineRight = left
        for index in first until last where .atoms[index].visible
        {
            lineRight = Math.max(lineRight, .atoms[index].position.right())
        }

        var shift: f32
        let alignment = .standaloneImage ? .owner.documentStyle.imageAlignment : .horizontalAlignment
        if alignment == .Center
        {
            shift = Math.max(right - lineRight, 0) * 0.5
        }
        else if alignment == .Right
        {
            shift = Math.max(right - lineRight, 0)
        }

        let stretch = .measureJustification(first, last, right, line, wrapped)
        var advance = shift
        for index in first until last where .atoms[index].visible
        {
            .atoms[index].position.x += advance
            .atoms[index].position.y = top + offset + ascent - .atoms[index].ascent
            if .atoms[index].flags.has(.Superscript)
            {
                .atoms[index].position.y -= ascent * 0.28
            }
            else if .atoms[index].flags.has(.Subscript)
            {
                .atoms[index].position.y += descent * 0.55
            }

            if .atoms[index].isSpace and index > stretch.firstInk and index < stretch.lastInk
            {
                advance += stretch.step
            }
        }

        .lines.add(InlineLine{top, line, first, last})
        return line
    }

    // Returns how much every interior space of one wrapped line has to grow to reach `right`.
    //
    // A space is interior when ink stands on both sides of it: the space a wrap leaves at the end
    // of a line is what would otherwise absorb the whole stretch and leave the last word short of
    // the edge. The bound is the one Pixel's own justified text uses, so a line the two engines
    // both refuse to stretch is refused for the same reason.
    private mtd measureJustification(first, last: u64, right, line: f32, wrapped: bool)->struct { step: f32, firstInk: u64, lastInk: u64 }
    {
        var result: #returntype
        result.firstInk = Swag.U64.Max
        if not wrapped or .horizontalAlignment != .Justify
        {
            return result
        }

        var gaps     = 0_u64
        var gapWidth = 0_f32
        var inkEnd   = 0_f32
        var spaceAt  = Swag.U64.Max

        for index in first until last where .atoms[index].visible
        {
            if .atoms[index].isSpace
            {
                if result.firstInk != Swag.U64.Max and spaceAt == Swag.U64.Max
                {
                    spaceAt = index
                }

                continue
            }

            if result.firstInk == Swag.U64.Max
            {
                result.firstInk = index
            }
            else if spaceAt != Swag.U64.Max
            {
                gaps     += 1
                gapWidth = Math.max(gapWidth, .atoms[spaceAt].position.width)
            }

            spaceAt        = Swag.U64.Max
            result.lastInk = index
            inkEnd         = .atoms[index].position.right()
        }

        if not gaps
        {
            return result
        }

        let step = Math.max(right - inkEnd, 0) / cast(f32, gaps)
        if gapWidth + step < line * JustifyLimit
        {
            result.step = step
        }

        return result
    }

    mtd layout(width: f32)->f32
        where ends .lines
    {
        if width <= 0
        {
            return 0
        }

        if .layoutWidth == width
        {
            return .layoutHeight
        }

        if .kind == .Rule
        {
            .layoutWidth  = width
            .layoutHeight = .owner.documentStyle.blockMargins.x >= 0 and .owner.documentStyle.blockMargins.y >= 0 ? 1 : 24
            return .layoutHeight
        }

        .lines.clear()

        let inset            = .padding()
        let left             = inset.x
        let right            = Math.max(width - inset.z, left + 1)
        var x                = left
        var y                = inset.y
        var first            = 0_u64
        var lineLeft         = left
        var continuationLeft = left
        var explicitStart    = true
        var afterMarker: bool
        var groupEnd         = 0_u64
        var groupWidth       = 0_f32

        for ref atom, index in .atoms
        {
            atom.visible = false

            // A word can contain several styled runs. Measure through their boundaries so a
            // comma after bold, code, a link or a formula moves with the preceding word.
            let groupStart = index >= groupEnd
            if groupStart
            {
                groupEnd   = index
                groupWidth = 0
                while groupEnd < .atoms.count
                {
                    let next = ref .atoms[groupEnd]
                    if groupEnd > index and
                       (atom.isSpace or
                        atom.isBreak or
                        next.isSpace or
                        next.isBreak or
                        next.emergencyWrap)
                    {
                        break
                    }

                    .measureAtom(next, right - continuationLeft)
                    groupWidth += next.position.width
                    groupEnd   += 1
                }
            }

            if atom.isBreak
            {
                y                += .finishLine(first, index, y, lineLeft, right, wrapped: false)
                x                = left
                first            = index + 1
                lineLeft         = left
                continuationLeft = left
                explicitStart    = true
                afterMarker      = false
                continue
            }

            // Whitespace the author wrote at the start of a line — code indentation, a nested
            // list level — is layout, so it renders; only the space a wrap left behind is dropped.
            if atom.isSpace and x == lineLeft and not explicitStart
            {
                continue
            }

            if groupStart and not atom.isSpace and x > lineLeft and x + groupWidth > right
            {
                y        += .finishLine(first, index, y, lineLeft, right, wrapped: true)
                x        = continuationLeft
                first    = index
                lineLeft = continuationLeft
            }

            atom.visible    = true
            atom.position.x = x
            x += atom.position.width
            groupWidth      -= atom.position.width
            if not atom.isSpace
            {
                explicitStart = false
            }

            if atom.flags.has(.ListMarker)
            {
                afterMarker = true
            }
            else if afterMarker and atom.isSpace
            {
                continuationLeft = x
            }
            else if not atom.isSpace
            {
                afterMarker = false
            }
        }

        if first < .atoms.count or .atoms.isEmpty()
        {
            y += .finishLine(first, .atoms.count, y, lineLeft, right, wrapped: false)
        }

        .layoutWidth    = width
        .layoutHeight   = y + inset.w
        .textBatchScale = 0
        return .layoutHeight
    }

    // Collects source-relative syntax colors without changing the layout or selectable text.
    internal mtd highlightFence(info: string, highlighter: FenceHighlighter)
        where ends .syntax
    {
        // Large streamed fences remain readable without doing additional tokenization work
        // on the UI thread. The limit is measured in the displayed code's UTF-8 bytes.
        const MaxHighlightBytes = 64 * 1024
        if .textLength > MaxHighlightBytes
        {
            return
        }

        let separator = Utf8.indexOfAny(info, " \t")
        let language  = info[until Math.min(separator, info.count)]
        let body      = .text()
        let newline   = Utf8.indexOf(body, "\n")
        if newline == Swag.U64.Max
        {
            return
        }

        let start = newline + 1
        var end   = start
        for span in highlighter(language, body.toString()[start to])
        {
            if span.start >= span.end or span.end > body.length - start or span.start + start < end
            {
                continue
            }

            end = span.end + start
            .syntax.add({span.start + start, end, span.color})
        }
    }

    // Reuses each atom's layout and its shaped glyphs, splitting submissions on paint color.
    private mtd prepareCodeBatches(scale: f32)
    {
        var scratch:       ShapedRun
        var right:         f32
        var firstSpan:     u64
        var adjustedSpan = Swag.U64.Max
        var adjustedColor: Color
        var current      = Swag.U32.Max
        let ground       = .themeColors().edit_Bk
        for ref atom in .atoms where atom.visible
        {
            let font     = .font(atom)
            let fallback = .color(atom)
            let top      = .textTop(atom, font)
            let info     = Painter.computeTextDrawInfo(font, 1, scale)
            Painter.shapeRunInto(ref scratch, atomText(atom), info.drawFont)
            while firstSpan < .syntax.count and .syntax[firstSpan].end <= atom.textStart
            {
                firstSpan += 1
            }

            var spanIndex = firstSpan
            var previousCluster: u64
            var x         = atom.position.x
            for ref glyph in scratch.glyphs
            {
                // Clusters are byte offsets within this atom. If shaping reverses their order,
                // find the preceding span again instead of carrying color from a later span.
                if glyph.cluster < previousCluster
                {
                    spanIndex = firstSpan
                }

                previousCluster = glyph.cluster
                let offset = atom.textStart + glyph.cluster
                while spanIndex < .syntax.count and .syntax[spanIndex].end <= offset
                {
                    spanIndex += 1
                }

                var color = fallback
                if spanIndex < .syntax.count and .syntax[spanIndex].start <= offset
                {
                    if adjustedSpan != spanIndex
                    {
                        adjustedColor = .syntax[spanIndex].color
                        adjustedColor.ensureContrast(ground, 4.5)
                        adjustedSpan = spanIndex
                    }

                    color = adjustedColor
                }

                if current == Swag.U32.Max or
                   .textBatches[current].font != font or
                   .textBatches[current].origin.y != top or
                   .textBatches[current].color != color
                {
                    var batch: InlineTextBatch
                    batch.font        = font
                    batch.shaped.font = info.drawFont
                    batch.origin      = Math.Point{x, top}
                    batch.color       = color
                    current           = cast(u32, .textBatches.count)
                    .textBatches.add(#move batch)
                    right = x
                }

                let step   = Painter.advanceTextX(x, glyph.offsetX, glyph.advanceX, info)
                var placed = deref glyph
                placed.offsetX = (step.glyphX - right) / info.scale
                .textBatches[current].shaped.glyphs.add(placed)
                right = step.rightX
                x     = right
            }
        }
    }

    // Shaping belongs to layout, not scrolling. Batch neighboring words without reshaping their
    // boundaries or changing justified spacing; selection and hit testing still use the atoms.
    //
    // Glyph positions are exact and reach the device grid only when they are drawn, so a batch
    // depends on the scale that resolves its draw font and never on where the view is scrolled.
    mtd prepareTextBatches(painter: *Painter)
    {
        let scale = painter.textTransformScale()
        if .textBatchScale == scale
        {
            return
        }

        .textBatchScale = scale
        .textBatches.clear()
        if .syntax.count
        {
            .prepareCodeBatches(scale)
            return
        }

        var scratch: ShapedRun
        var right:   f32
        var current = Swag.U32.Max
        for ref atom, index in .atoms
        {
            atom.textBatch = Swag.U32.Max
            if not atom.visible
            {
                continue
            }

            if atom.isMath or
               atom.isImage or
               atom.flags.has(.Link | .Strikeout | .ListBullet | .ListUnchecked | .ListChecked)
            {
                current = Swag.U32.Max
                continue
            }

            let font  = .font(atom)
            let color = .color(atom)
            let top   = .textTop(atom, font)
            let info  = Painter.computeTextDrawInfo(font, 1, scale)
            if current == Swag.U32.Max or
               .textBatches[current].font != font or
               .textBatches[current].origin.y != top or
               .textBatches[current].color != color
            {
                var batch: InlineTextBatch
                batch.font        = font
                batch.shaped.font = info.drawFont
                batch.firstAtom   = index
                batch.origin      = Math.Point{atom.position.x, top}
                batch.color       = color
                current           = cast(u32, .textBatches.count)
                .textBatches.add(#move batch)
                right = atom.position.x
            }

            Painter.shapeRunInto(ref scratch, atom.isSpace ? " " : atom.text.toString(), info.drawFont)
            let batch = ref .textBatches[current]
            var x     = atom.position.x
            for glyph in scratch.glyphs
            {
                let step   = Painter.advanceTextX(x, glyph.offsetX, glyph.advanceX, info)
                var placed = deref glyph
                placed.offsetX = (step.glyphX - right) / info.scale
                batch.shaped.glyphs.add(placed)
                right = step.rightX
                x     = right
            }

            atom.textBatch = current
        }
    }

    mtd color(atom: *const InlineAtom)->Color
    {
        let colors = .themeColors()
        if atom.flags.has(.Link)
        {
            return atom == .hotAtom ? colors.url_HotText : colors.url_Text
        }

        if atom.colorIndex == 1 and .kind >= .AlertNote and .kind <= .AlertCaution
        {
            if .kind == .AlertWarning
            {
                return colors.embInfo_MessageText
            }

            if .kind == .AlertCaution
            {
                return colors.embInfo_CriticalText
            }

            return colors.embInfo_InformationText
        }

        switch atom.colorIndex
        {
        case 1:  return colors.richColor1
        case 2:  return colors.richColor2
        case 3:  return colors.richColor3
        default: return .kind == .Metadata ? colors.label_TextFaint : colors.label_Text
        }
    }

    mtd atomAt(point: Math.Point)->maybe *InlineAtom
    {
        for ref atom in .atoms where atom.visible and atom.flags.has(.Link) and atom.position.contains(point)
        {
            return atom
        }

        return null
    }

    // Reports whether an atom is drawn as a shape rather than as its own glyphs.
    //
    // A bullet, a task box and a formula all stand for their text without being it, so a point
    // inside one names its start or its end and never a position between two of its bytes.
    private func isAtomOpaque(atom: *const InlineAtom)->bool => atom.isMath or
                                                                atom.imageLoaded or
                                                                atom.flags.has(.ListBullet) or
                                                                atom.flags.has(.ListUnchecked) or
                                                                atom.flags.has(.ListChecked)

    // Returns how wide the first `bytes` of one atom are drawn.
    private mtd prefixWidth(atom: *const InlineAtom, bytes: u64)->f32
    {
        let length = atomTextLength(atom)
        if bytes >= length
        {
            return atom.position.width
        }

        if not bytes
        {
            return 0
        }

        if atom.isBreak or atom.isSpace or isAtomOpaque(atom)
        {
            return atom.position.width
        }

        return Painter.measureStringSnapped(atom.text.toString()[0 until bytes], .font(atom), deviceScale: .deviceScale())
    }

    // Returns the byte offset inside one atom nearest to `x`, measured from the atom's left edge.
    private mtd byteAtWidth(atom: *const InlineAtom, x: f32)->u64
    {
        let length = atomTextLength(atom)
        if atom.isBreak or atom.isSpace or isAtomOpaque(atom)
        {
            return x < atom.position.width * 0.5 ? 0 : length
        }

        // The boundary the pointer is closest to wins, so a click on the left half of a glyph
        // puts the caret before it and one on the right half puts it after.
        let source = atom.text.toString()
        let font   = .font(atom)
        var scan   = 0_u64
        var before = 0_f32
        while scan < source.count
        {
            let {c: _, eat} = Utf8.decodeRune(source[scan to])
            let after       = Painter.measureStringSnapped(source[0 until scan + eat], font, deviceScale: .deviceScale())
            if x < (before + after) * 0.5
            {
                return scan
            }

            before = after
            scan   += eat
        }

        return length
    }

    // Fills the reader's selection, one band per line of the view.
    //
    // A line is filled once, from the first selected glyph to the last, at the full height of the
    // line box: the band then runs unbroken through the spaces between words and through a change
    // of size or family inside a sentence, and the band of one line meets the band of the next
    // exactly, because consecutive line boxes abut.
    private mtd paintSelection(painter: *Painter)
    {
        let selection = .owner.selectionInInline(.orderIndex)
        if not selection.has
        {
            return
        }

        for ref line in .lines
        {
            var left  = Swag.F32.Max
            var right = -Swag.F32.Max

            for index in line.first until line.last where .atoms[index].visible
            {
                let atom    = ref .atoms[index]
                let atomEnd = atom.textStart + atomTextLength(atom)
                if selection.end <= atom.textStart or selection.start >= atomEnd
                {
                    continue
                }

                left  = Math.min(left, atom.position.x + .prefixWidth(atom, Math.max(selection.start, atom.textStart) - atom.textStart))
                right = Math.max(right, atom.position.x + .prefixWidth(atom, Math.min(selection.end, atomEnd) - atom.textStart))
            }

            if right > left
            {
                painter.fillRect(Math.Rectangle{left, line.top, right - left, line.height}, .themeColors().edit_SelectedBk)
            }
        }
    }

    // Fills one exact search band and optionally reports its geometry in local coordinates.
    private mtd searchMatchRectLocal(result: *Math.Rectangle)->bool
    {
        if .searchStart == Swag.U64.Max or .searchEnd <= .searchStart
        {
            return false
        }

        var found: bool
        for ref line in .lines
        {
            var left  = Swag.F32.Max
            var right = -Swag.F32.Max
            for index in line.first until line.last where .atoms[index].visible
            {
                let atom    = ref .atoms[index]
                let atomEnd = atom.textStart + atomTextLength(atom)
                if .searchEnd <= atom.textStart or .searchStart >= atomEnd
                {
                    continue
                }

                left  = Math.min(left, atom.position.x + .prefixWidth(atom, Math.max(.searchStart, atom.textStart) - atom.textStart))
                right = Math.max(right, atom.position.x + .prefixWidth(atom, Math.min(.searchEnd, atomEnd) - atom.textStart))
            }

            if right <= left
            {
                continue
            }

            let rect = Math.Rectangle{left, line.top, right - left, line.height}
            if not found
            {
                deref result = rect
                found        = true
                continue
            }

            let unionRight = Math.max(result.right(), rect.right())
            let unionDown  = Math.max(result.bottom(), rect.bottom())
            result.x      = Math.min(result.x, rect.x)
            result.y      = Math.min(result.y, rect.y)
            result.width  = unionRight - result.x
            result.height = unionDown - result.y
        }

        return found
    }

    mtd searchMatchRect(result: *Math.Rectangle)->bool
    {
        var local: Math.Rectangle
        if not .searchMatchRectLocal(ref local)
        {
            return false
        }

        deref result = .localToSurface(local)
        return true
    }

    private mtd paintSearchHighlight(painter: *Painter)
    {
        var rect: Math.Rectangle
        if .searchMatchRectLocal(ref rect)
        {
            painter.fillRect(rect, .themeColors().edit_SelectedBk)
            if .searchEmphasis > 0
            {
                painter.drawRect(rect, .themeColors().arc.withAlphaF32(.searchEmphasis), .themeMetrics().wnd_BorderSize)
            }
        }
    }

    // Returns the text offset nearest to a point in this view's coordinates.
    //
    // `distance` is zero when the point landed inside a rendered atom. A point beside a line
    // answers with that line's nearest atom, so a drag leaving the text keeps selecting the line
    // it travels along rather than jumping to another block.
    mtd textPositionAt(point: Math.Point)->struct { offset: u64, distance: f32 }
    {
        var result: #returntype
        result.distance = Swag.F32.Max

        for ref atom in .atoms where atom.visible
        {
            let frame = atom.position
            if frame.contains(point)
            {
                result.offset   = atom.textStart + .byteAtWidth(atom, point.x - frame.x)
                result.distance = 0
                return result
            }

            var dx = 0_f32
            if point.x < frame.x
            {
                dx = frame.x - point.x
            }
            else if point.x > frame.right()
            {
                dx = point.x - frame.right()
            }

            var dy = 0_f32
            if point.y < frame.y
            {
                dy = frame.y - point.y
            }
            else if point.y > frame.bottom()
            {
                dy = point.y - frame.bottom()
            }

            // An atom on the pointed line beats every atom of another line, however close.
            let score = dy * 4096 + dx
            if score >= result.distance
            {
                continue
            }

            result.distance = score
            result.offset   = point.x <= frame.x ? atom.textStart : atom.textStart + atomTextLength(atom)
        }

        if result.distance == Swag.F32.Max
        {
            result.distance = 0
        }

        return result
    }

    // Returns the run of the view's text one word around `offset` covers.
    mtd wordRangeAt(offset: u64)->struct { start: u64, end: u64 }
    {
        var result: #returntype
        let source = .text()
        let length = source.length
        if not length
        {
            return result
        }

        // One pass records where each rune starts and whether it belongs to a word; the word is
        // then the run of word runes around the rune holding the offset, or that rune alone.
        var starts: Array!{u64}
        var words:  Array!{bool}
        var scan = 0_u64
        while scan < length
        {
            let {c: value, eat} = Utf8.decodeRune(source.toString()[scan to])
            starts.add(scan)
            words.add(Unicode.isLetterOrDigit(value) or value == '_'_rune)
            scan += eat
        }

        starts.add(scan)
        let position  = Math.min(offset, length - 1)
        var runeIndex = 0_u64
        for i in words.count where starts[i] <= position
        {
            runeIndex = i
        }

        var lo = runeIndex
        var hi = runeIndex
        if words[runeIndex]
        {
            while lo and words[lo - 1]
            {
                lo -= 1
            }

            while hi + 1 < words.count and words[hi + 1]
            {
                hi += 1
            }
        }

        result.start = starts[lo]
        result.end   = starts[hi + 1]
        return result
    }

    mtd preferredHeight(width: f32)->f32
        where ends .lines => .layout(width)

    // Width of the longest line when nothing wraps, used by tables to size columns from content.
    mtd naturalWidth()->f32
    {
        var widest = 0_f32
        var x      = 0_f32
        for ref atom in .atoms
        {
            if atom.isBreak
            {
                widest = Math.max(widest, x)
                x      = 0
                continue
            }

            .measureAtom(atom)
            x += atom.position.width
        }

        return Math.max(widest, x)
    }

    func create(owner: *View, parent: *Wnd, source: string, kind: BlockKind)->*InlineView
        where result keeps owner
        where result keeps parent
        where ends owner.inlineOrder
        where ends parent.children
    {
        let result = Wnd.create!{InlineView}(parent, "gui.markdown.inline")
        result.owner               = owner
        result.images.basePath     = owner.fileName.isEmpty() ? "" : (Path.directoryName(owner.fileName.toString()) orelse "")
        result.images.asynchronous = not owner.app().deterministicStreaming
        result.kind                = kind
        result.backgroundStyle     = .View

        // Views are created in reading order — a block after the block before it, a table cell
        // after the cell to its left — so registering here is what puts the document in order.
        result.orderIndex = owner.registerInline(result)

        if kind >= .Heading1 and kind <= .Heading6
        {
            result.horizontalAlignment = result.headingAlignment()
        }
        else if kind == .Paragraph
        {
            result.horizontalAlignment = owner.documentStyle.paragraphAlignment
        }

        result.parse(source)
        return result
    }
}

impl IWnd for InlineView
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .releaseRenderCache()
        .images.clear()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let rect    = .clientRect()
        let painter = evt.paintContext.painter
        .images.loadingPhase = Math.fract(.images.loadingPhase + .paintDeltaSeconds() * .themeMetrics().spinner_Speed)
        discard .layout(rect.width)

        // Lists, headings and code stay unchanged during scrolling just as prose does. Image
        // blocks keep painting so asynchronous loading and its spinner can advance.
        let transform   = painter.transform()
        let width       = cast(s32, Math.ceil(rect.width))
        let height      = cast(s32, Math.ceil(rect.height))
        let scale       = painter.contentScale()
        let padding     = cast(s32, Math.ceil(1 / scale))
        let layerWidth  = width + padding
        let layerHeight = height + padding
        let canCache    = .kind != .Rule and
                          .images.entries.isEmpty() and
                          width > 0 and
                          height > 0 and
                          transform.isTranslationOnly() and
                          cast(f32, layerWidth) * scale <= MaxRenderCacheDim and
                          cast(f32, layerHeight) * scale <= MaxRenderCacheDim
        let cacheReady = canCache and
                         .renderLayer.contentTarget != null and
                         .renderLayer.width == layerWidth and
                         .renderLayer.height == layerHeight and
                         .renderLayer.deviceScale == scale
        if cacheReady
        {
            .drawRenderCache(painter, rect)
            return
        }

        .prepareTextBatches(painter)
        .releaseRenderCache()
        var caching: bool
        if canCache
        {
            .renderCachePhase = {
                x: transform.tx - Math.floor(transform.tx * scale) / scale,
                y: transform.ty - Math.floor(transform.ty * scale) / scale}
            .renderLayer.begin(painter, {
                width: layerWidth,
                height: layerHeight,
                paintAlpha: false,
                clearColor: .themeColors().view_Bk})
            painter.translateTransform(.renderCachePhase.x, .renderCachePhase.y)
            caching = true
        }

        defer
        {
            if caching
            {
                .renderLayer.end()
                .drawRenderCache(painter, rect)
            }
        }

        if .kind == .Code
        {
            painter.fillRect(rect, .themeColors().edit_Bk)
            painter.drawRect(rect, .themeColors().edit_Border, 1)
        }
        else if .kind == .Metadata or .kind == .TableOfContents
        {
            painter.fillRect(rect, .themeColors().edit_Bk)
        }

        if .kind == .Quote or .kind >= .AlertNote and .kind <= .AlertCaution
        {
            var accent = .kind == .Quote ? .ruleColor(.owner.documentStyle.quoteRuleColor) : .themeColors().richColor1
            if .kind >= .AlertNote and .kind <= .AlertImportant
            {
                accent = .themeColors().embInfo_InformationText
                painter.fillRect(rect, .themeColors().embInfo_InformationBk)
            }
            else if .kind == .AlertWarning
            {
                accent = .themeColors().embInfo_MessageText
                painter.fillRect(rect, .themeColors().embInfo_MessageBk)
            }
            else if .kind == .AlertCaution
            {
                accent = .themeColors().embInfo_CriticalText
                painter.fillRect(rect, .themeColors().embInfo_CriticalBk)
            }

            let width = .kind == .Quote ? .owner.documentStyle.quoteRuleWidth : 3
            let inset = .kind == .Quote ? .owner.documentStyle.quoteRuleInset : 8
            let x     = .kind == .Quote ? .owner.documentStyle.quoteIndent : 0
            painter.fillRect(Math.Rectangle{x, inset, width, Math.max(rect.height - 2 * inset, 0)}, accent)
        }

        if .kind == .Rule
        {
            painter.fillRect(Math.Rectangle{0, Math.floor(rect.vertCenter()), rect.width, 1}, .themeColors().edit_Border)
            return
        }

        if .kind >= .Heading1 and .kind <= .Heading6
        {
            let index   = cast(u32, .kind) - cast(u32, BlockKind.Heading1)
            let measure = .owner.documentStyle.headingRuleWidths[index]
            if measure != 0
            {
                let width = measure < 0 ? rect.width : Math.min(measure, rect.width)
                painter.fillRect(Math.Rectangle{(rect.width - width) * 0.5, rect.height - 1, width, 1}, .ruleColor(.owner.documentStyle.headingRuleColor))
            }
        }

        // What a word carries under it comes first, then the reader's selection over all of it,
        // then the glyphs. Painting the selection per atom instead would break it at every word,
        // every space and every change of size, which reads as hatching rather than as a selection.
        for ref atom in .atoms where atom.visible and (atom.flags.has(.Code) or atom.flags.has(.Highlight))
        {
            let ground     = atom.flags.has(.Highlight) ? .themeColors().edit_SelectedBk : .themeColors().edit_Bk
            var background = atom.position
            background.x      -= 2
            background.width  += 4
            background.y      -= 1
            background.height += 2
            painter.fillRect(background, ground)
        }

        .paintSearchHighlight(painter)

        .paintSelection(painter)

        if .syntax.count
        {
            for ref batch in .textBatches
            {
                painter.drawShapedRun(batch.origin.x, batch.origin.y, ref batch.shaped, batch.font, Brush.createSolid(batch.color))
            }

            return
        }

        for ref atom, index in .atoms where atom.visible
        {
            let color = .color(atom)
            if atom.textBatch != Swag.U32.Max
            {
                let batch = ref .textBatches[atom.textBatch]
                if batch.firstAtom == index
                {
                    painter.drawShapedRun(batch.origin.x, batch.origin.y, ref batch.shaped, batch.font, Brush.createSolid(color))
                }

                continue
            }

            if atom.imageLoaded
            {
                let scale  = .surface != null ? .surface.dpiScale : 1
                let source = atom.imageSource.toString()
                if .images.paintImage(painter, source, atom.position, scale, Color.fromArgb(Argb.White))
                {
                    continue
                }

                if .images.asynchronous and .images.fetch(source) != null
                {
                    .images.paintLoading(me, painter, atom.position)
                }
                else
                {
                    painter.drawRect(atom.position, .themeColors().edit_Border, 1)
                }
            }
            else if atom.isMath
            {
                var options: MathLayoutOptions
                options.style = .Text
                painter.drawMath(atom.position.x, atom.position.y, ref atom.expression, .owner.documentFont(.kind, .fontSize()), color, options)
            }
            else
            {
                if atom.flags.has(.ListBullet)
                {
                    let font = .font(atom)
                    let size = Math.max(Math.round(font.height * 0.3), 4)
                    painter.fillRect(Math.Rectangle{atom.position.x + (atom.position.width - size) * 0.5, atom.position.y + (font.height - size) * 0.5, size, size}, color)
                    continue
                }

                if atom.flags.has(.ListUnchecked) or atom.flags.has(.ListChecked)
                {
                    let font = .font(atom)
                    let size = Math.max(Math.round(font.height * 0.62), 8)
                    let x    = atom.position.x + (atom.position.width - size) * 0.5
                    let y    = atom.position.y + (font.height - size) * 0.5
                    painter.drawRect(Math.Rectangle{x, y, size, size}, color, 1)
                    if atom.flags.has(.ListChecked)
                    {
                        let stroke = Math.max(Math.round(size * 0.14), 1)
                        painter.drawLine(x + size * 0.2, y + size * 0.52, x + size * 0.42, y + size * 0.74, color, stroke)
                        painter.drawLine(x + size * 0.42, y + size * 0.74, x + size * 0.82, y + size * 0.24, color, stroke)
                    }

                    continue
                }

                let decoration = atom.flags.has(.Strikeout) ? UnderlineStyle.Strikeout : (atom.flags.has(.Link) ? UnderlineStyle.Underline : UnderlineStyle.None)
                let font       = .font(atom)
                painter.drawString(atom.position.x, .textTop(atom, font), atom.isSpace ? " " : atom.text.toString(), font, color, decoration)
            }
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        switch evt.kind
        {
        case .Move:

            // A drag owns the pointer wherever it has travelled to, so the document resolves the
            // position rather than this view: the run under the pointer usually belongs to
            // another block by now.
            if .owner.isSelecting()
            {
                .owner.extendSelection(evt.surfacePos)
                .app().setFrameCursor(Cursor.from(.IBeam))
                return
            }

            let atom = .atomAt(.surfaceToLocal(evt.surfacePos))
            if atom != .hotAtom
            {
                .hotAtom = atom
                .invalidateRenderCache()
            }

            if atom
            {
                .app().setFrameCursor(Cursor.from(.Hand))
            }
            else
            {
                .app().setFrameCursor(Cursor.from(.IBeam))
            }

        case .Leave:
            if .hotAtom
            {
                .hotAtom = null
                .invalidateRenderCache()
            }

        case .Pressed where evt.button == .Left:
            let local = .surfaceToLocal(evt.surfacePos)
            let atom  = .atomAt(local)
            if atom and not atom.target.isEmpty()
            {
                .owner.sigLinkActivated.call(.owner, atom.target.toString())
                return
            }

            .owner.beginSelection(me, .textPositionAt(local).offset)
            .captureMouse()

        case .Released where evt.button == .Left:
            if not .owner.isSelecting()
            {
                evt.accepted = false
                return
            }

            .owner.endSelection()
            if .mouseCapture() == cast(*Wnd, me)
            {
                .releaseMouse()
            }

        case .DoubleClick where evt.button == .Left:
            .owner.selectWordAt(me, .textPositionAt(.surfaceToLocal(evt.surfacePos)).offset)

        case .Pressed where evt.button == .Right:
            .owner.showContextMenu(evt.surfacePos)

        default:
            evt.accepted = false
        }
    }
}
