#global internal

using Core, Pixel

// Turns a styled document into a tree of positioned boxes.
//
// Building and laying out are separate passes on purpose: text is measured once when the boxes
// are built, and a resize only breaks the lines again. That is what makes a window resize cost
// line breaking rather than a full re-shaping of every word in the document.
struct HtmlLayout
{
    late
    {
        #[Swag.View]
        document: *HtmlDocument
        #[Swag.View]
        pool: *HtmlValuePool
        #[Swag.View]
        theme: *Theme
    }

    #[Swag.View]
    images: maybe *HtmlImageCache

    defaults:     HtmlStyleDefaults
    rootFontSize: f32
    styles:       Array!{HtmlComputedStyle}
    nodeStyles:   Array!{u32}
    boxes:        Array!{HtmlBox}
    pseudoStyles: HashTable!{u64, u32}
    nodeBox:      HashTable!{u32, u32}
    root = HtmlNoNode

    viewport:       Math.Point
    documentWidth:  f32
    documentHeight: f32
    pages:          Array!{HtmlPageSlice}
    deviceScale:    f32 = 1

    // Measured run widths, keyed by text and by what the measurement really depends on — the
    // resolved face, the tracking and the device grid — so entries survive the repeated rebuilds
    // of a streaming load instead of re-shaping every word of the document each time.
    widthCache: HashTable!{u64, f32}

    // All inline text of one box build shares this reusable arena. Items keep offsets, so
    // growing the arena never invalidates text already emitted during the build.
    textPool: String

    // The face each style resolves to, filled lazily; painting asks once per drawn run and the
    // theme lookup is not free at that rate.
    fontCache: Array!{maybe *Font}

    // The next ordinal of each list being built, so a ten-thousand-item list does not walk its
    // siblings once per item.
    listOrdinals: HashTable!{u32, u32}

    // The floats currently narrowing the flow, in document coordinates. A box that establishes
    // its own formatting context truncates the list back on exit, so a float never reaches
    // outside the context that owns it.
    floats: Array!{HtmlFloatBand}

    // The first of them that the formatting context being laid out owns: those before it belong to the contexts around it.
    floatBase: u64

    // Set when a box turned out to clear a float after its margins had moved the boxes around it.
    clearanceMissed: bool

    // The boxes the flow stepped over, in the order it met them. They are placed once the
    // in-flow pass is over, because an absolute box resolves against the padding box of its
    // nearest positioned ancestor, and that ancestor's own height is not settled while it is
    // still stacking its children.
    outOfFlow: Array!{u32}

    // Work running on a worker looks for a cancellation request between boxes. A stopped layout
    // is incomplete, and only its release remains meaningful.
    cancellable: bool
    stopped:     bool
    work:        u32
}

// The size a box resolves its percentages against.
struct HtmlContainingBlock
{
    width:     f32
    height:    f32
    hasHeight: bool
}

// Adjoining vertical margins, which are one margin: the greatest positive one and the least negative one.
struct HtmlMargins
{
    greatest: f32
    least:    f32
}

impl HtmlMargins
{
    mtd add(margin: f32)
    {
        .greatest = Math.max(.greatest, margin)
        .least    = Math.min(.least, margin)
    }

    mtd const size()->f32 => .greatest + .least
}

// The two widths a box needs before it can be shrink-wrapped or put in a table column.
struct HtmlIntrinsicWidths
{
    min: f32
    max: f32
}

// One vertical source interval displayed as one horizontal page.
struct HtmlPageSlice
{
    top:    f32
    bottom: f32

    // The header rows of a table that continues on this page, as a source interval and the
    // horizontal extent of the table. A print page draws them above the slice. Empty when the
    // page starts outside a table that has header rows.
    headerTop:    f32
    headerBottom: f32
    headerLeft:   f32
    headerWidth:  f32
}

// The most slots a cell spans. Rows also end with their table, so a tall merge stays bounded by its content.
private const HtmlTableColumnLimit  = 256_u64
private const HtmlTableRowSpanLimit = 65534_u64

struct HtmlTableCellPlacement
{
    box:        u32
    row:        u64
    column:     u64
    columnSpan: u64
    rowSpan:    u64
    overflowed: bool
    overflowColumnOffset: u64
}

// One item of a flex container. Sizes are border-box ones, along the main or the cross axis of the container.
struct HtmlFlexItem
{
    box:      u32
    base:     f32     // The size it asks for, before the free space of its line is shared.
    least:    f32
    most:     f32
    size:     f32     // The size it gets.
    settled:  bool
    extra:    f32     // Its padding and its border along the main axis.
    margins:  f32     // Its margins along the main axis, an automatic one counting for nothing.
    cross:    f32
    baseline: f32     // How far its first baseline is below the top of its margin box, when it is aligned on it.
}

// A run of items that share one line of a flex container.
struct HtmlFlexLine
{
    first:    u64
    last:     u64
    cross:    f32
    baseline: f32
}

// The margin box one float occupies, and the side it is tucked against.
struct HtmlFloatBand
{
    left: bool
    rect: Math.Rectangle
}

impl HtmlLayout
{
    // Reports whether the work was asked to stop, looking at the request once in a while.
    private mtd shouldStop()->bool
    {
        if .cancellable and not .stopped
        {
            .work += 1
            if .work & 255 == 0
            {
                .stopped = Swag.isCancelled()
            }
        }

        return .stopped
    }

    // Copies the built boxes of another layout, to place them in another width while it is still
    // being painted. The caches it fills when it paints stay its own.
    mtd copyBoxes(other: *const HtmlLayout)
    {
        .document       = other.document
        .pool           = other.pool
        .defaults       = other.defaults
        .rootFontSize   = other.rootFontSize
        .styles         = other.styles
        .nodeStyles     = other.nodeStyles
        .boxes          = other.boxes
        .pseudoStyles   = other.pseudoStyles
        .nodeBox        = other.nodeBox
        .root           = other.root
        .documentWidth  = other.documentWidth
        .documentHeight = other.documentHeight
        .textPool       = other.textPool
    }

    // Drops the fonts and the measures of the theme this layout was built with.
    mtd forgetFonts()
    {
        .fontCache.clear()
        .widthCache.clear()
        .cancellable = false
    }

    mtd box(index: u32)->*HtmlBox => ref .boxes[index]

    mtd const constBox(index: u32)->*const HtmlBox => ref .boxes[index]

    mtd style(index: u32)->*HtmlComputedStyle => ref .styles[index]

    mtd const constStyle(index: u32)->*const HtmlComputedStyle => ref .styles[index]

    mtd const inlineText(item: *const HtmlInlineItem)->string => .textPool.toString()[item.textStart until item.textStart + item.textCount]

    // Reports whether a box is drawn in the coordinates of a viewport-fixed ancestor.
    mtd const isViewportFixed(box: u32)->bool
    {
        var walk = box
        while walk != HtmlNoNode
        {
            let target = .constBox(walk)
            if target.viewportFixed
            {
                return true
            }

            walk = target.parent
        }

        return false
    }

    // Breaks ordinary flow at laid-out line boundaries; complex or oversized content stays in flow.
    mtd paginate(pageWidth, pageHeight: f32)->bool
        where ends .pages
    {
        .pages.clear()
        if pageWidth <= 0 or pageHeight <= 0
        {
            return false
        }

        var breaks: Array!{f32}
        for box, index in .boxes
        {
            let style = .constStyle(box.style)
            if box.kind == .Flex or
               box.kind == .Grid or
               box.kind == .Table or
               box.kind == .TableRow or
               box.kind == .TableCell or
               style.position != .Static or
               style.floatLeft or
               style.floatRight or
               box.scrollable
            {
                return false
            }

            if box.kind == .Replaced
            {
                if box.rect.width > pageWidth or box.rect.height > pageHeight
                {
                    return false
                }

                var inline = false
                if box.parent != HtmlNoNode
                {
                    for item in .boxes[box.parent].items where item.kind == .Atomic and item.box == cast(u32, index)
                    {
                        inline = true
                        break
                    }
                }

                if not inline
                {
                    breaks.add(box.rect.y)
                    breaks.add(box.rect.bottom())
                }
            }

            for line in box.lines
            {
                if line.height > pageHeight or line.width > pageWidth
                {
                    return false
                }

                breaks.add(line.top + line.height)
            }
        }

        breaks.add(.documentHeight)

        if .documentHeight <= pageHeight
        {
            .pages.add(HtmlPageSlice{0, .documentHeight})
            return true
        }

        breaks.sort(func(a, b) => a <=> b)
        var unique: Array!{f32}
        for boundary in breaks where unique.isEmpty() or Math.abs(unique.back() - boundary) > 0.5
        {
            unique.add(boundary)
        }

        var top  = 0.0_f32
        var next = 0_u64
        while next < unique.count
        {
            while next < unique.count and unique[next] <= top + 0.5
            {
                next += 1
            }

            let limit  = top + pageHeight
            var bottom = top
            while next < unique.count and unique[next] <= limit + 0.5
            {
                bottom = unique[next]
                next   += 1
            }

            if bottom <= top + 0.5
            {
                .pages.clear()
                return false
            }

            .pages.add(HtmlPageSlice{top, bottom})
            if .pages.count > 65536
            {
                .pages.clear()
                return false
            }

            top = bottom
        }

        return not .pages.isEmpty()
    }

    // Finds the page whose source interval contains `y`.
    mtd const pageAt(y: f32)->u64
    {
        for page, index in .pages where y < page.bottom
        {
            return index
        }

        return .pages.isEmpty() ? 0 : .pages.count - 1
    }

    // Returns the style that governs a node, which for text is the style of the element that
    // contains it.
    mtd const styleOfNode(node: u32)->*const HtmlComputedStyle
    {
        var walk = node
        while walk != HtmlNoNode and .document.constNode(walk).kind != .Element
        {
            walk = .document.constNode(walk).parent
        }

        return ref .styles[walk == HtmlNoNode ? 0 : .nodeStyles[walk]]
    }

    // Returns the font a style asks for, mapped onto the faces the theme actually carries.
    mtd font(styleIndex: u32)->*Font
    {
        if styleIndex < .fontCache.count and .fontCache[styleIndex] != null
        {
            return unwrap .fontCache[styleIndex]
        }

        let style = ref .styles[styleIndex]
        let size  = cast(u32, Math.clamp(Math.round(style.fontSize), 6, 300))
        let bold  = style.fontWeight >= 600
        var face  = FontFamilyStyle.Regular
        if bold and style.italic
        {
            face = .BoldItalic
        }
        else if bold
        {
            face = .Bold
        }
        else if style.italic
        {
            face = .Italic
        }

        var result: maybe *Font = null
        if let authorFace = style.authorFace.typeFace
        {
            result = .theme.fonts.createFont(authorFace, size, forceBold: style.authorFace.bold, forceItalic: style.authorFace.italic)
        }

        if result == null and style.fontFamily == .Serif and FontFamily.hasSystemFontAccess()
        {
            // HTML's generic serif face should use an installed serif when the host permits
            // system-font access. Tests keep this access disabled and retain a deterministic
            // themed fallback.
            if not style.fontFace.isEmpty()
            {
                let installed = FontFamily.findSystemFont(style.fontFace.toString())
                if let typeFace = catch FontFamily.createTypeFace(installed, face) orelse null
                {
                    result = .theme.createFont(typeFace, size)
                }
            }

            for candidate in ["Times New Roman", "Liberation Serif", "DejaVu Serif", "Noto Serif"]
            {
                if result != null
                {
                    break
                }

                let installed = FontFamily.findSystemFont(candidate)
                if let typeFace = catch FontFamily.createTypeFace(installed, face) orelse null
                {
                    result = .theme.createFont(typeFace, size)
                    break
                }
            }
        }

        if result == null
        {
            result = style.fontFamily == .Mono ? .theme.createDefaultFontFs(size, face) :
                     style.fontFamily == .Serif ? .theme.createDefaultSerifFont(size, face) :
                     style.fontFamily == .Cjk ? .theme.createCjkFont(size, face) :
                     .theme.createDefaultFont(size, face)
        }

        if .fontCache.count < .styles.count
        {
            .fontCache.resize(.styles.count)
        }

        if styleIndex < .fontCache.count
        {
            .fontCache[styleIndex] = result
        }

        return result
    }

    // Measures one text run, remembering the answer because a document repeats its words.
    //
    // The measurement is the snapped one: glyphs are drawn on the device pixel grid, and a run
    // measured with its unsnapped advances drifts from what is painted. Over a line of separately
    // placed words the drift eats the spaces between them, so the two must agree.
    //
    // The style index stands for the font: two styles that resolve to the same face simply keep
    // two entries, which costs a little memory and never a wrong width.
    mtd measure(styleIndex: u32, text: string)->f32
    {
        if not text.count or .styles[styleIndex].fontSize <= 0
        {
            return 0
        }

        // The key carries the face, the tracking and the device grid rather than the style
        // index: a style index means something else after each streaming rebuild, while the
        // measurement below only ever reads these three.
        let font    = .font(styleIndex)
        var spacing = .styles[styleIndex].letterSpacing
        var scale   = .deviceScale
        let salt    = cast(u64, font) ^
                      (cast(u64, deref cast(*const u32, ref spacing)) << 32) ^
                      cast(u64, deref cast(*const u32, ref scale))
        let key   = Hash.murmur3(Hash.hash64(text), salt)
        let found = .widthCache.tryFind(key)
        if found
        {
            return found.value
        }

        // CSS puts the tracking after every character, the shaper only between two of them, so
        // one more gap closes the run. Without it every word of a tracked line is a gap short and
        // the spaces between them disappear.
        let width = Painter.measureStringSnapped(text, font, Swag.U64.Max, DefaultTextTabSize, spacing, .deviceScale) + spacing
        .widthCache.add(key, width)
        return width
    }

    // Resolves the containing-block context one length needs.
    mtd const lengthContext(styleIndex: u32, basis: f32, hasBasis: bool)->HtmlLengthContext
    {
        var result: #returntype
        result.fontSize       = .styles[styleIndex].fontSize
        result.rootFontSize   = .rootFontSize
        result.chRatio        = .defaults.chFor(.styles[styleIndex].fontFamily)
        result.viewportWidth  = .viewport.x
        result.viewportHeight = .viewport.y
        result.basis          = basis
        result.hasBasis       = hasBasis
        return result
    }

    mtd const resolveLength(length: HtmlLength, styleIndex: u32, basis: f32, fallback = 0.0_f32)->f32 => length.resolve(.pool, .lengthContext(styleIndex, basis, true), fallback)
}

// Box tree construction.
impl HtmlLayout
{
    private mtd newBox(node: u32, styleIndex: u32, kind: HtmlBoxKind)->u32
    {
        var box: HtmlBox
        box.node  = node
        box.style = styleIndex
        box.kind  = kind

        let index = cast(u32, .boxes.count)
        .boxes.add(#move box)
        if node != HtmlNoNode
        {
            .nodeBox.add(node, index)
        }

        return index
    }

    // Adds a style that no element owns, for an anonymous or generated box.
    private mtd addStyle(style: HtmlComputedStyle)->u32
    {
        let index = cast(u32, .styles.count)
        .styles.add(style)
        return index
    }

    private func kindFor(display: HtmlDisplay)->HtmlBoxKind
    {
        switch display
        {
        case .Flex, .InlineFlex: return .Flex
        case .Grid, .InlineGrid: return .Grid
        case .Table:             return .Table
        case .TableRow:          return .TableRow
        case .TableCell:         return .TableCell
        default:                 return .Block
        }
    }

    // Builds the whole box tree from a styled document.
    mtd build(document: *HtmlDocument, resolver: *HtmlStyleResolver, theme: *Theme, images: maybe *HtmlImageCache)
    {
        .document     = document
        .theme        = theme
        .images       = images
        .defaults     = resolver.defaults
        .rootFontSize = resolver.rootFontSize
        .pool         = resolver.pool
        resolver.styles.reserve(resolver.styles.count + resolver.pseudos.count + 1)
        .styles     = #move resolver.styles
        .nodeStyles = #move resolver.nodeStyles
        .boxes.clear()
        .fontCache.clear()
        .listOrdinals.clear()
        .pseudoStyles.clear()
        .nodeBox.clear()
        .textPool.clear()

        // Generated styles join the element ones so a box only ever indexes a single table.
        for value in resolver.pseudos
        {
            .pseudoStyles.add(HtmlStyleResolver.pseudoKey(value.element, value.which), cast(u32, .styles.count))
            .styles.add(value.style)
        }

        var rootStyle = HtmlComputedStyle.fromDefaults(.defaults)
        rootStyle.display = .Block
        .root = .newBox(HtmlNoNode, .addStyle(rootStyle), .Block)

        var pending: Array!{HtmlInlineItem}
        for child in document.children(0)
        {
            .buildChild(.root, child, ref pending)
        }

        .flushInline(.root, ref pending, true)

        // Positioned stacking levels are rare. Recording which boxes actually have one lets the
        // painter and the hit tests walk children once instead of scanning them per level.
        for ref box in .boxes
        {
            for child in box.children
            {
                let style = ref .styles[.boxes[child].style]
                if style.position != .Static and style.zIndex != 0
                {
                    box.hasStacked = true
                    break
                }
            }
        }
    }

    // Emits one DOM child into the box that contains it.
    private mtd buildChild(parentBox: u32, node: u32, pending: *Array!{HtmlInlineItem})
    {
        if .shouldStop()
        {
            return
        }

        let child = .document.constNode(node)
        if child.kind == .Text
        {
            if not .document.hidesDisclosureText(node)
            {
                .appendText(pending, node, .styleIndexOf(node), .document.textOf(node))
            }

            return
        }

        if child.kind != .Element
        {
            return
        }

        let styleIndex = .styleIndexOf(node)
        let style      = ref .styles[styleIndex]
        if style.display == .None or
           (style.display == .TableColumnGroup and .boxes[parentBox].kind == .Table)
        {
            return
        }

        if style.display == .Contents
        {
            if child.tag != .Svg
            {
                .buildInlineChildren(parentBox, node, pending)
            }

            return
        }

        if child.tag == .Br
        {
            var item: HtmlInlineItem
            item.kind  = .Break
            item.style = styleIndex
            item.node  = node
            pending.add(#move item)
            return
        }

        if child.tag == .Wbr
        {
            if pending.count
            {
                pending.backPtr().breakAfter = true
            }

            return
        }

        let container = .boxes[parentBox].kind
        if style.isOutOfFlow()
        {
            // A positioned box leaves the flow entirely; it is still a child of this box so the
            // painter finds it, and it is laid out against the box it is positioned in.
            .buildOutOfLine(parentBox, node, pending)
            return
        }

        // Every element child of a flex or grid container is one of its items, whatever display it
        // asked for. Only a run of raw text becomes an anonymous item.
        if container == .Flex or container == .Grid
        {
            .flushInline(parentBox, pending, false)
            let item = .buildBox(parentBox, node)
            .boxes[parentBox].children.add(item)
            return
        }

        // A floated element is block-level whatever display it asked for, and the block flow is
        // what takes it out of the stack.
        if style.floatLeft or style.floatRight
        {
            .buildOutOfLine(parentBox, node, pending)
            return
        }

        if style.isInlineLevel()
        {
            if style.display == .Inline and child.tag != .Svg
            {
                .buildInlineBox(parentBox, node, pending)
                return
            }

            // An atomic inline is a real box that occupies one item of the line.
            let box = .buildBox(parentBox, node)
            var item: HtmlInlineItem
            item.kind  = .Atomic
            item.style = styleIndex
            item.node  = node
            item.box   = box
            pending.add(#move item)
            return
        }

        .flushInline(parentBox, pending, false)
        let box = .buildBox(parentBox, node)
        .boxes[parentBox].children.add(box)
    }

    // Emits a float or a positioned box, which does not end the line it stands on: the line keeps its place among its items.
    private mtd buildOutOfLine(parentBox: u32, node: u32, pending: *Array!{HtmlInlineItem})
    {
        let kind   = .boxes[parentBox].kind
        var onLine = kind == .Block or kind == .TableCell
        if onLine
        {
            onLine = false
            for item in pending where item.kind != .Space
            {
                onLine = true
                break
            }
        }

        if not onLine
        {
            .flushInline(parentBox, pending, false)
        }

        let box = .buildBox(parentBox, node)
        .boxes[parentBox].children.add(box)
        if onLine
        {
            var item: HtmlInlineItem
            item.kind  = .OutOfLine
            item.style = .styleIndexOf(node)
            item.node  = node
            item.box   = box
            pending.add(#move item)
            .boxes[box].onLine = true
        }
    }

    // Emits an inline element as a run of items framed by its open and close markers.
    private mtd buildInlineBox(parentBox: u32, node: u32, pending: *Array!{HtmlInlineItem})
    {
        let style = .styleIndexOf(node)
        let start = pending.count
        pending.add(.inlineEdge(.OpenInline, node, style))
        .emitPseudo(parentBox, node, .Before, pending)
        .buildInlineChildren(parentBox, node, pending)
        .emitPseudo(parentBox, node, .After, pending)
        pending.add(.inlineEdge(.CloseInline, node, style))

        let parent = .document.constNode(node).parent
        .raiseInline(pending, start, parent == HtmlNoNode ? style : .styleIndexOf(parent))
    }

    // The item that starts or ends an inline element. It carries the extent of the face of the element.
    private mtd inlineEdge(kind: HtmlInlineKind, node, style: u32)->HtmlInlineItem
    {
        var item: HtmlInlineItem
        item.kind  = kind
        item.style = style
        item.node  = node
        .setExtent(ref item)
        .measureInlineEdge(ref item, 0)
        return item
    }

    // Gives the edge of an inline element the width of its margin, border and padding.
    private mtd measureInlineEdge(item: *HtmlInlineItem, basis: f32)
    {
        let style   = ref .styles[item.style]
        let opens   = item.kind == .OpenInline
        let margin  = .resolveLength(opens ? style.margin.left : style.margin.right, item.style, basis)
        let padding = .resolveLength(opens ? style.padding.left : style.padding.right, item.style, basis)
        item.margin = margin
        item.width  = margin + (opens ? style.borderLeft.width : style.borderRight.width) + padding
    }

    // Moves the items of the inline element that starts at `start` and has just ended by the shift of its own baseline.
    private mtd raiseInline(pending: *Array!{HtmlInlineItem}, start: u64, parentStyle: u32)
    {
        let last  = pending.backPtr()
        let align = .styles[last.style].verticalAlign
        if align == .Top or align == .Bottom
        {
            let node = last.node
            for index in start until pending.count where pending[index].aligned == HtmlNoNode
            {
                pending[index].aligned  = node
                pending[index].atBottom = align == .Bottom
            }

            return
        }

        let raise = .baselineRaise(last.style, parentStyle, last)
        if raise
        {
            for index in start until pending.count where pending[index].aligned == HtmlNoNode
            {
                pending[index].raise += raise
            }
        }
    }

    // Gives an item the extent of the face its style names.
    private mtd setExtent(item: *HtmlInlineItem)
    {
        let font = .font(item.style)
        let some = .styles[item.style].fontSize > 0
        item.ascent  = some ? font.ascent : 0
        item.descent = some ? -font.descent : 0
    }

    // Returns how far `vertical-align` lifts something of the given extent above the baseline of its parent. The top and
    // bottom of the line are not known here, so they lift nothing.
    private mtd baselineRaise(styleIndex, parentIndex: u32, extent: *const HtmlInlineItem)->f32
    {
        let style      = ref .styles[styleIndex]
        let parent     = ref .styles[parentIndex]
        let parentFont = .font(parentIndex)
        let visible    = parent.fontSize > 0 ? 1.0_f32 : 0.0_f32
        switch style.verticalAlign
        {
        case .Super:      return parent.fontSize / 3 + visible
        case .Sub:        return -parent.fontSize / 5 - visible
        case .Middle:     return (parentFont.xHeight * visible - extent.ascent + extent.descent) * 0.5
        case .TextTop:    return parentFont.ascent * visible - extent.ascent
        case .TextBottom: return parentFont.descent * visible + extent.descent
        case .Offset:     return .resolveLength(style.verticalOffset, styleIndex, style.resolvedLineHeight(.pool, .font(styleIndex).height))
        case .Baseline, .Top, .Bottom: return 0
        }
    }

    private mtd buildInlineChildren(parentBox: u32, node: u32, pending: *Array!{HtmlInlineItem})
    {
        for child in .document.children(node)
        {
            .buildChild(parentBox, child, pending)
        }
    }

    // Emits the text a `::before` or `::after` rule generates.
    private mtd emitPseudo(parentBox: u32, node: u32, which: HtmlPseudoElement, pending: *Array!{HtmlInlineItem})
    {
        let style = .pseudoStyleIndex(node, which)
        if style == HtmlNoNode
        {
            return
        }

        if .styles[style].isOutOfFlow()
        {
            let item = .newBox(HtmlNoNode, style, HtmlLayout.kindFor(.styles[style].display))
            .boxes[item].parent = parentBox
            .boxes[parentBox].children.add(item)
            return
        }

        // A generated box inside a flex or grid container is one of its items, and is therefore
        // block-level whatever it asked for. That is what makes a decorative rule with a width
        // and a height draw its bar instead of collapsing into an empty inline box.
        let container = .boxes[parentBox].kind
        let blockify  = container == .Flex or container == .Grid
        let display   = .styles[style].display
        if display != .Inline or blockify
        {
            if blockify
            {
                .flushInline(parentBox, pending, false)
                let item = .newBox(HtmlNoNode, style, display == .Inline ? HtmlBoxKind.Block : HtmlLayout.kindFor(display))
                .boxes[item].parent = parentBox
                .boxes[parentBox].children.add(item)
                return
            }

            let box = .newBox(HtmlNoNode, style, HtmlLayout.kindFor(display))
            .boxes[box].parent = parentBox

            var item: HtmlInlineItem
            item.kind  = .Atomic
            item.style = style
            item.node  = node
            item.box   = box
            pending.add(#move item)
            return
        }

        if .styles[style].hasContent
        {
            let start = pending.count
            pending.add(.inlineEdge(.OpenInline, node, style))
            .appendText(pending, node, style, .pool.text(.styles[style].content))
            pending.add(.inlineEdge(.CloseInline, node, style))
            .raiseInline(pending, start, .styleIndexOf(node))
        }
    }

    // Records the style a pseudo-element selector produced, copying it into the layout's own
    // table so a box only ever refers to one array.
    private mtd pseudoStyleIndex(node: u32, which: HtmlPseudoElement)->u32
    {
        let key   = HtmlStyleResolver.pseudoKey(node, which)
        let found = .pseudoStyles.tryFind(key)
        return found ? found.value : HtmlNoNode
    }

    // Builds one box and everything it contains.
    private mtd buildBox(parentBox: u32, node: u32)->u32
    {
        let style   = .styleIndexOf(node)
        let display = .styles[style].display
        let box     = .newBox(node, style, HtmlLayout.kindFor(display))
        .boxes[box].parent = parentBox

        let tag = .document.constNode(node).tag
        if tag == .Img or tag == .Embed or tag == .Svg
        {
            .boxes[box].kind = .Replaced
            return box
        }

        var pending: Array!{HtmlInlineItem}
        .emitPseudo(box, node, .Before, ref pending)

        for child in .document.children(node)
        {
            .buildChild(box, child, ref pending)
        }

        // A text field shows its value; a button made from an input shows its label.
        if .document.constNode(node).tag == .Input
        {
            let kind  = .document.attribute(node, "type")
            var shown = .document.attribute(node, "value")
            if kind == "submit" and not shown.count
            {
                shown = "Submit"
            }
            else if kind == "reset" and not shown.count
            {
                shown = "Reset"
            }

            if shown.count and
               kind != "checkbox" and
               kind != "radio" and
               kind != "hidden" and
               kind != "image"
            {
                .appendText(ref pending, node, style, shown)
            }
        }

        .emitPseudo(box, node, .After, ref pending)
        .flushInline(box, ref pending, true)

        if display == .ListItem
        {
            .buildMarker(box, node)
        }

        if .document.constNode(node).tag == .Summary
        {
            .buildDisclosureMarker(box, node)
        }

        // A ticked box is drawn inside its own border rather than beside it, so it takes no
        // marker width.
        if .document.constNode(node).tag == .Input and .document.hasAttribute(node, "checked")
        {
            .boxes[box].markerKind = .Checked
        }

        if .boxes[box].kind == .Table
        {
            .flattenTable(box)
        }

        return box
    }

    // Gives a box the accumulated items in a buffer of their size, and keeps the growing one for the
    // next paragraph.
    private mtd takeItems(box: u32, pending: *Array!{HtmlInlineItem})
    {
        .boxes[box].items.reserve(pending.count)
        .boxes[box].items.add(pending.toSlice())
        pending.clear()
    }

    // Moves the accumulated inline items into the box, wrapping them in an anonymous block when
    // the box already holds block children and the two would otherwise fight over the same flow.
    private mtd flushInline(box: u32, pending: *Array!{HtmlInlineItem}, final: bool)
    {
        if pending.isEmpty()
        {
            return
        }

        // What remains of a line without content is the floats and the positioned boxes, which the block already has.
        if not HtmlLayout.hasVisibleItem(pending)
        {
            pending.clear()
            return
        }

        // A flex, grid or table container has no inline formatting context of its own: every run
        // of inline content becomes an anonymous item, which is what makes text written directly
        // inside a flex row take part in that row.
        let ownsInline = .boxes[box].kind == .Block
        var outOfLine  = 0_u64
        for item in pending where item.kind == .OutOfLine
        {
            outOfLine += 1
        }

        if final and ownsInline and .boxes[box].children.count == outOfLine
        {
            .takeItems(box, pending)
            return
        }

        var anonymous = HtmlComputedStyle.inherited(.styles[.boxes[box].style])
        anonymous.display = .Block

        let wrapper = .newBox(HtmlNoNode, .addStyle(anonymous), .Block)
        .boxes[wrapper].parent = box
        .takeItems(wrapper, pending)
        .boxes[box].children.add(wrapper)
    }

    // Reports whether a run of items would draw anything, so a document's indentation whitespace
    // never becomes an empty anonymous line.
    private func hasVisibleItem(pending: *const Array!{HtmlInlineItem})->bool
    {
        for item in pending
        {
            switch item.kind
            {
            case .Text, .Atomic, .Break, .Tab:
                return true

            case .Space, .OutOfLine:
                break

            case .OpenInline, .CloseInline:
                if item.width
                {
                    return true
                }
            }
        }

        return false
    }

    // Gives a list item the marker its list asks for.
    private mtd buildMarker(box: u32, node: u32)
    {
        // Items of one list reach here in document order, so each list only needs its running
        // count; walking every sibling per item made a long list quadratic. An item whose marker
        // is suppressed still takes its ordinal, exactly as the sibling walk counted it.
        var ordinal = 1_u32
        let parent  = .document.constNode(node).parent
        if parent != HtmlNoNode
        {
            let entry = .listOrdinals.findOrAdd(parent)
            entry.value += 1
            ordinal     = entry.value

            // `start` renumbers an ordered list; a malformed value counts as none.
            let start = .document.attribute(parent, "start")
            if start.count and .document.constNode(parent).tag == .Ol
            {
                let number = htmlParseNumber(start)
                if number.eat
                {
                    ordinal = cast(u32, cast(s32, ordinal) + cast(s32, number.value) - 1)
                }
            }
        }

        let style = ref .styles[.styleIndexOf(node)]
        if style.listStyleType == .None
        {
            return
        }

        .boxes[box].marker      = HtmlLayout.markerText(style.listStyleType, ordinal)
        .boxes[box].markerKind  = .Text
        .boxes[box].markerWidth = .measure(.boxes[box].style, .boxes[box].marker.toString())
    }

    // Gives a disclosure summary the triangle that says whether its details are open.
    private mtd buildDisclosureMarker(box: u32, node: u32)
    {
        let parent = .document.constNode(node).parent
        if parent == HtmlNoNode or
           .document.constNode(parent).tag != .Details or
           .document.disclosureSummary(parent) != node
        {
            return
        }

        // `list-style: none` is how a document says it draws the disclosure arrow itself.
        if .styles[.boxes[box].style].listStyleType == .None
        {
            return
        }

        // The triangle is drawn rather than set in text: a theme typeface carries no guarantee
        // about the geometric shapes, and a missing glyph would put a box where the arrow goes.
        .boxes[box].markerKind  = .document.hasAttribute(parent, "open") ? HtmlMarkerKind.DisclosureOpen : HtmlMarkerKind.DisclosureClosed
        .boxes[box].markerWidth = Math.round(.styles[.boxes[box].style].fontSize * 0.75)
    }

    // Renders one list marker.
    func markerText(kind: HtmlListStyleType, ordinal: u32)->String
    {
        switch kind
        {
        case .Disc:
            return "•"

        case .Circle:
            return "◦"

        case .Square:
            return "▪"

        case .Decimal:
            return Format.toString("%.", ordinal)

        case .LowerAlpha, .UpperAlpha:
            var result: String
            var value = ordinal
            while value
            {
                let digit = cast(u8, ((value - 1) % 26))
                var piece = Format.toString("%", cast(rune, ((kind == .LowerAlpha ? 'a'_u8 : 'A'_u8) + digit)))
                piece  += result.toString()
                result = #move piece
                value  = (value - 1) / 26
            }

            result += "."
            return result

        case .LowerRoman, .UpperRoman:
            var result = HtmlLayout.romanNumeral(ordinal)
            if kind == .LowerRoman
            {
                result = result.toLower()
            }

            result += "."
            return result

        case .None:
            return ""
        }
    }

    private func romanNumeral(value: u32)->String
    {
        const Values = [1000_u32, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1]
        const Signs  = ["M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I"]

        var result: #returntype
        var left = value
        for index in Values.count
        {
            while left >= Values[index]
            {
                result += Signs[index]
                left   -= Values[index]
            }
        }

        return result
    }

    // Replaces the row groups of a table by the rows they hold, so the layout only ever sees
    // rows and cells.
    private mtd flattenTable(box: u32)
    {
        var rows: Array!{u32}
        let children = .boxes[box].children
        for child in children
        {
            if .styles[.boxes[child].style].display == .TableRowGroup
            {
                let inner = .boxes[child].children
                for row in inner
                {
                    .boxes[row].parent = box
                    rows.add(row)
                }

                continue
            }

            rows.add(child)
        }

        .boxes[box].children = #move rows
    }

    mtd styleIndexOf(node: u32)->u32
    {
        var walk = node
        while walk != HtmlNoNode and .document.constNode(walk).kind != .Element
        {
            walk = .document.constNode(walk).parent
        }

        return walk == HtmlNoNode ? 0 : .nodeStyles[walk]
    }
}

// Inline item generation.
private impl HtmlLayout
{
    // Stores one rendered run in the build arena with its `text-transform` applied.
    //
    // `remapped` reports that a letter changed its length, so an offset inside the stored text no
    // longer is the offset of the same character in the source.
    mtd storeText(text: string, kind = HtmlTextTransform.None)->struct { start: u64, count: u64, remapped: bool }
    {
        var result: #returntype
        result.start = .textPool.length
        if kind == .None
        {
            .textPool    += text
            result.count = text.count
            return result
        }

        var index: u64
        var pending = kind == .Capitalize
        while index < text.count
        {
            let {c, eat} = Utf8.decodeRune(text[index to])
            var shown    = c
            switch kind
            {
            case .Uppercase:
                shown = Unicode.toUpper(c)

            case .Lowercase:
                shown = Unicode.toLower(c)

            // The first letter of the word, past an opening quote or bracket.
            case .Capitalize:
                if pending and Unicode.isLetterOrDigit(c)
                {
                    shown   = Unicode.toTitle(c)
                    pending = false
                }

            case .None:
                break
            }

            if shown == c
            {
                .textPool += text[index until index + eat]
            }
            else
            {
                var bytes: [4] u8
                let count = Utf8.encodeRune(bytes, shown)
                .textPool       += cast(string, bytes[until count])
                result.remapped = result.remapped or count != eat
            }

            index += eat
        }

        result.count = .textPool.length - result.start
        return result
    }

    // Native byte reads can be widened to one machine word. Keep the final bytes in padded
    // local storage so a text slice ending on a guard-page boundary remains safe to scan.
    #[Swag.Optimize(false)]
    func wordEnd(text: string, start: u64)->u64
    {
        let length    = text.count
        let directEnd = length > 7 ? length - 7 : 0
        var result    = start
        while result < directEnd
        {
            if isHtmlSpace(text[result])
            {
                return result
            }

            result += 1
        }

        if result >= length
        {
            return result
        }

        var tail: [16] u8
        let tailCount = length - result
        Swag.memcpy(ref tail[0], text.buffer + result, tailCount)
        for index in tailCount
        {
            if isHtmlSpace(tail[index])
            {
                return result + index
            }
        }

        return length
    }

    // Splits a text node into the items an inline formatting context lays out.
    //
    // White space is where the two rendering modes differ: normal text collapses every run of
    // spaces into one break opportunity, while preformatted text keeps what the source wrote and
    // turns each newline into a forced break.
    mtd appendText(pending: *Array!{HtmlInlineItem}, node: u32, styleIndex: u32, text: string)
    {
        let style      = ref .styles[styleIndex]
        let keepBreaks = style.whiteSpace == .Pre or style.whiteSpace == .PreWrap or style.whiteSpace == .PreLine
        let keepSpaces = style.whiteSpace == .Pre or style.whiteSpace == .PreWrap

        var index = 0_u64
        while index < text.count
        {
            let character = text[index]
            if character == '\n' or character == '\r' or character == 0x0C
            {
                var eat = 1_u64
                if character == '\r' and index + 1 < text.count and text[index + 1] == '\n'
                {
                    eat = 2
                }

                if keepBreaks
                {
                    var item: HtmlInlineItem
                    item.kind        = .Break
                    item.style       = styleIndex
                    item.node        = node
                    item.sourceStart = cast(u32, index)
                    item.sourceEnd   = cast(u32, index + eat)
                    pending.add(#move item)
                }
                else
                {
                    .appendSpace(pending, node, styleIndex, index, index + eat)
                }

                index += eat
                continue
            }

            // A tab keeps its place when the block carries a tab ruler: its width depends on where the line
            // has reached, so it is measured while the line is laid out.
            if character == '\t' and (style.tabStopCount or style.tabSize > 0)
            {
                var item: HtmlInlineItem
                let stored = .storeText("\t")
                item.kind        = .Tab
                item.style       = styleIndex
                item.node        = node
                item.textStart   = cast(u32, stored.start)
                item.textCount   = cast(u32, stored.count)
                item.sourceStart = cast(u32, index)
                item.sourceEnd   = cast(u32, index + 1)
                item.width       = style.tabSize > 0 ? style.tabSize : .measure(styleIndex, "    ")
                .setExtent(ref item)
                pending.add(#move item)
                index += 1
                continue
            }

            if isHtmlSpace(character)
            {
                if not keepSpaces
                {
                    .appendSpace(pending, node, styleIndex, index, index + 1)
                    index += 1
                    continue
                }

                var end    = index
                var spaces = 0_u32
                while end < text.count and (text[end] == ' ' or text[end] == '\t')
                {
                    if text[end] == ' '
                    {
                        spaces += 1
                    }

                    end += 1
                }

                var item: HtmlInlineItem
                let stored = .storeText(text[index until end])
                item.kind        = .Space
                item.style       = styleIndex
                item.node        = node
                item.textStart   = cast(u32, stored.start)
                item.textCount   = cast(u32, stored.count)
                item.sourceStart = cast(u32, index)
                item.sourceEnd   = cast(u32, end)
                item.width       = .measure(styleIndex, .inlineText(ref item)) + style.wordSpacing * cast(f32, spaces)
                .setExtent(ref item)
                pending.add(#move item)
                index = end
                continue
            }

            let end = HtmlLayout.wordEnd(text, index)

            // The word splits further where a line may break inside it: after each CJK
            // character, which is its own break opportunity in scripts written without spaces,
            // and at each soft hyphen, which leaves the run and is remembered on the item
            // before it so the hyphen only draws where a break is taken.
            var fragStart = index
            while fragStart < end
            {
                var fragEnd = fragStart
                var shyEat  = 0_u64
                while fragEnd < end
                {
                    let character = text[fragEnd]
                    if character < 0x80
                    {
                        fragEnd += 1
                        continue
                    }

                    // A soft hyphen is U+00AD, the two bytes 0xC2 0xAD.
                    if character == 0xC2 and fragEnd + 1 < end and text[fragEnd + 1] == 0xAD
                    {
                        if fragEnd == fragStart
                        {
                            fragStart += 2
                            fragEnd   = fragStart
                            continue
                        }

                        shyEat = 2
                        break
                    }

                    let {c, eat} = Utf8.decodeRune(text[fragEnd until end])
                    if style.wordBreak != .KeepAll and HtmlLayout.isCjkBreakable(c)
                    {
                        if fragEnd == fragStart
                        {
                            fragEnd += eat
                        }

                        break
                    }

                    fragEnd += eat
                }

                if fragEnd <= fragStart
                {
                    break
                }

                var item: HtmlInlineItem

                // A word is capitalized once, however many fragments its break opportunities make.
                let transform = style.textTransform == .Capitalize and fragStart != index ? HtmlTextTransform.None : style.textTransform
                let stored    = .storeText(text[fragStart until fragEnd], transform)
                item.kind        = .Text
                item.style       = styleIndex
                item.node        = node
                item.textStart   = cast(u32, stored.start)
                item.textCount   = cast(u32, stored.count)
                item.sourceStart = cast(u32, fragStart)
                item.sourceEnd   = cast(u32, fragEnd + shyEat)
                item.width       = .measure(styleIndex, .inlineText(ref item))
                .setExtent(ref item)
                item.softHyphen = shyEat != 0
                item.remapped   = stored.remapped
                pending.add(#move item)
                fragStart = fragEnd + shyEat
            }

            index = end
        }
    }

    // Reports whether a code point belongs to the CJK scripts, whose text carries no spaces and
    // where every character is therefore a break opportunity.
    func isCjkBreakable(value: rune)->bool
    {
        if value >= 0x2E80 and value <= 0x9FFF
        {
            return true
        }

        if value >= 0xAC00 and value <= 0xD7A3
        {
            return true
        }

        if value >= 0xF900 and value <= 0xFAFF
        {
            return true
        }

        if value >= 0xFE30 and value <= 0xFE4F
        {
            return true
        }

        if value >= 0xFF00 and value <= 0xFFEF
        {
            return true
        }

        return value >= 0x20000 and value <= 0x3FFFD
    }

    // Adds one collapsible space, unless one stands before it, even in another element, or it starts a line.
    mtd appendSpace(pending: *Array!{HtmlInlineItem}, node: u32, styleIndex: u32, sourceStart, sourceEnd: u64)
    {
        var at = pending.count
        while at and
              (pending[at - 1].kind == .OpenInline or
               pending[at - 1].kind == .CloseInline or
               pending[at - 1].kind == .OutOfLine)
        {
            at -= 1
        }

        if not at
        {
            return
        }

        let previous = ref pending[at - 1]
        let mode     = .styles[previous.style].whiteSpace
        if previous.kind == .Break or previous.kind == .Space and mode != .Pre and mode != .PreWrap
        {
            if previous.node == node
            {
                previous.sourceEnd = cast(u32, sourceEnd)
            }

            return
        }

        var item: HtmlInlineItem
        let stored = .storeText(" ")
        item.kind        = .Space
        item.style       = styleIndex
        item.node        = node
        item.textStart   = cast(u32, stored.start)
        item.textCount   = cast(u32, stored.count)
        item.sourceStart = cast(u32, sourceStart)
        item.sourceEnd   = cast(u32, sourceEnd)
        item.width       = .measure(styleIndex, " ") + .styles[styleIndex].wordSpacing
        .setExtent(ref item)
        pending.add(#move item)
    }
}

// Box geometry.
impl HtmlLayout
{
    // Returns the space a box adds around its content on the horizontal axis.
    private mtd const horizontalExtra(box: u32, containingWidth: f32)->f32
    {
        let style  = ref .styles[.boxes[box].style]
        var result = style.borderWidthX()
        result += .resolveLength(style.padding.left, .boxes[box].style, containingWidth)
        result += .resolveLength(style.padding.right, .boxes[box].style, containingWidth)
        return result
    }

    // Returns the horizontal margins of a box as one length, an automatic one counting for nothing.
    private mtd const horizontalMargins(box: u32, containingWidth: f32)->f32
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        return .resolveLength(style.margin.left, styleIndex, containingWidth) + .resolveLength(style.margin.right, styleIndex, containingWidth)
    }

    // Returns the shrink-to-fit width a box asks of its container: what its content takes on one line, kept within
    // `available` but never under what the content needs, plus borders, padding and margins.
    //
    // Intrinsic widths are border-box measures, while `layoutBlockBox` takes the width of the
    // container and takes the margins out of it. Without the margins here, a box that has some
    // ends up narrower than its content and wraps text that fits.
    private mtd shrinkToFit(box: u32, available: f32)->f32
    {
        let intrinsic = .intrinsicWidths(box)
        let margins   = .horizontalMargins(box, available)
        return Math.min(Math.max(intrinsic.min + margins, available), intrinsic.max + margins)
    }

    // Returns the border width of a float or of a box on a line, which takes no more room than its content asks for.
    private mtd looseBorderWidth(box: u32, contentWidth: f32, containing: HtmlContainingBlock)->f32
    {
        let style = ref .styles[.boxes[box].style]
        let auto  = style.width.isAuto() or style.width.isNone()
        let room  = auto and .boxes[box].kind != .Replaced ? .shrinkToFit(box, contentWidth) : contentWidth
        .boxes[box].heightBasis = containing.hasHeight ? containing.height : -1
        return .blockBorderWidth(box, room - .horizontalMargins(box, contentWidth), contentWidth)
    }

    private mtd const verticalExtra(box: u32, containingWidth: f32)->f32
    {
        let style  = ref .styles[.boxes[box].style]
        var result = style.borderWidthY()
        result += .resolveLength(style.padding.top, .boxes[box].style, containingWidth)
        result += .resolveLength(style.padding.bottom, .boxes[box].style, containingWidth)
        return result
    }

    // Reports whether a box starts a block formatting context: no margin crosses its edges, and it owns its floats.
    private mtd const isFormattingContext(box: u32)->bool
    {
        let target = ref .boxes[box]
        let style  = ref .styles[target.style]
        if target.kind != .Block or
           style.display == .InlineBlock or
           style.flowRoot or
           style.overflowX != .Visible or
           style.overflowY != .Visible or
           style.position == .Absolute or
           style.position == .Fixed or
           style.floatLeft or
           style.floatRight
        {
            return true
        }

        // The root element, and the items of the containers that place their children themselves.
        let parent = target.parent
        return parent == HtmlNoNode or
               parent == .root or
               .boxes[parent].kind == .Flex or
               .boxes[parent].kind == .Grid
    }

    // Reports whether a box keeps its children's margins inside itself, which is what stops a
    // margin from collapsing through its edge.
    private mtd const sealsTopMargin(box: u32, containingWidth: f32)->bool
    {
        let style = ref .styles[.boxes[box].style]
        return style.borderTop.width > 0 or
               .resolveLength(style.padding.top, .boxes[box].style, containingWidth) > 0 or
               not .boxes[box].items.isEmpty() or
               .isFormattingContext(box)
    }

    // The height is not looked at here: a box that does not end where its content does also stops the margins, which
    // `layoutBlockBox` notes in `endsApart`.
    private mtd const sealsBottomMargin(box: u32, containingWidth: f32)->bool
    {
        let style = ref .styles[.boxes[box].style]
        return style.borderBottom.width > 0 or
               .resolveLength(style.padding.bottom, .boxes[box].style, containingWidth) > 0 or
               not .boxes[box].items.isEmpty() or
               .isFormattingContext(box)
    }

    // Reports whether nothing separates the top margin of a box from its bottom one, so that all the margins around and
    // inside it are one margin.
    private mtd const collapsesThrough(box: u32, containingWidth: f32)->bool
    {
        let style      = ref .styles[.boxes[box].style]
        let styleIndex = .boxes[box].style
        if .sealsTopMargin(box, containingWidth) or
           style.borderBottom.width > 0 or
           .resolveLength(style.padding.bottom, styleIndex, containingWidth) > 0 or
           (not style.height.isAuto() and (style.height.kind != .Pixels or style.height.value > 0)) or
           (not style.minHeight.isAuto() and
            not style.minHeight.isNone() and
            .resolveLength(style.minHeight, styleIndex, 0) > 0)
        {
            return false
        }

        let inner = Math.max(containingWidth - .horizontalExtra(box, containingWidth), 0)
        for child in .boxes[box].children where .styles[.boxes[child].style].isInFlow()
        {
            if not .collapsesThrough(child, inner)
            {
                return false
            }
        }

        return true
    }

    // Adds to `margins` the top margin of a box, and those inside it that collapse with it. Returns whether they reach its
    // bottom margin, which the caller then adds: a box is placed by the margins above that one.
    private mtd const addTopMargins(box: u32, containingWidth: f32, margins: *HtmlMargins)->bool
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        margins.add(.resolveLength(style.margin.top, styleIndex, containingWidth))
        if .sealsTopMargin(box, containingWidth)
        {
            return false
        }

        let inner = Math.max(containingWidth - .horizontalExtra(box, containingWidth), 0)
        for child in .boxes[box].children where .styles[.boxes[child].style].isInFlow()
        {
            if .boxes[child].clears or not .addTopMargins(child, inner, margins)
            {
                return false
            }

            margins.add(.bottomMargin(child, inner))
        }

        return .collapsesThrough(box, containingWidth)
    }

    private mtd const bottomMargin(box: u32, containingWidth: f32)->f32 => .resolveLength(.styles[.boxes[box].style].margin.bottom, .boxes[box].style, containingWidth)

    // Adds to `margins` the bottom margin of a box, and those that collapse with it.
    private mtd const addBottomMargins(box: u32, containingWidth: f32, margins: *HtmlMargins)
    {
        margins.add(.bottomMargin(box, containingWidth))
        if .boxes[box].endsApart or .sealsBottomMargin(box, containingWidth)
        {
            return
        }

        let inner    = Math.max(containingWidth - .horizontalExtra(box, containingWidth), 0)
        let children = ref .boxes[box].children
        for at in reversed(children.count) where .styles[.boxes[children[at]].style].isInFlow()
        {
            let child = children[at]
            if not .collapsesThrough(child, inner)
            {
                .addBottomMargins(child, inner, margins)
                return
            }

            discard .addTopMargins(child, inner, margins)
            margins.add(.bottomMargin(child, inner))
        }
    }

    // Measures what a box would take on one line, and what it needs at its narrowest, borders and padding included.
    // A percentage counts for nothing here, since the width it is a share of is what is being looked for.
    mtd intrinsicWidths(box: u32)->HtmlIntrinsicWidths
    {
        if .boxes[box].hasIntrinsic
        {
            return HtmlIntrinsicWidths{.boxes[box].minContent, .boxes[box].maxContent}
        }

        var result: HtmlIntrinsicWidths
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        let kind       = .boxes[box].kind
        let extra      = .horizontalExtra(box, 0) + .boxes[box].markerWidth
        if style.width.kind == .Pixels and kind != .Replaced
        {
            // A definite width overrides what the content would ask for.
            let width = style.boxSizing == .BorderBox ? style.width.value : style.width.value + extra
            result = {width, width}
        }
        else
        {
            result = .contentWidths(box)
        }

        if style.maxWidth.kind == .Pixels
        {
            let limit = Math.max(style.boxSizing == .BorderBox ? style.maxWidth.value : style.maxWidth.value + extra, extra)
            result.min = Math.min(result.min, limit)
            result.max = Math.min(result.max, limit)
        }

        let floor = style.minWidth.kind == .Pixels ? style.minWidth.value + (style.boxSizing == .BorderBox ? 0 : extra) : 0
        result.min = Math.max(result.min, Math.max(floor, extra))
        result.max = Math.max(result.max, result.min)

        .boxes[box].minContent   = result.min
        .boxes[box].maxContent   = result.max
        .boxes[box].hasIntrinsic = true
        return result
    }

    // Measures the content of a box, borders and padding included, whatever width its style gives it.
    private mtd contentWidths(box: u32)->HtmlIntrinsicWidths
    {
        var result: HtmlIntrinsicWidths
        let kind  = .boxes[box].kind
        let style = ref .styles[.boxes[box].style]
        if kind == .Replaced
        {
            // A share of a width that is not known counts for nothing, and lets the element shrink as far as needed.
            let size = .replacedSize(box, -1)
            result = {style.width.isShare(.pool) or style.maxWidth.isShare(.pool) ? 0 : size.x, size.x}
        }
        else if .boxes[box].items.count
        {
            result = .inlineIntrinsicWidths(box)
        }
        else if kind == .Flex and (style.flexDirection == .Row or style.flexDirection == .RowReverse)
        {
            result = .flexIntrinsicWidths(box)
        }
        else
        {
            result = .blockIntrinsicWidths(box)
        }

        let extra = .horizontalExtra(box, 0) + .boxes[box].markerWidth
        result.min += extra
        result.max += extra
        return result
    }

    // Measures the content of a block of lines.
    private mtd inlineIntrinsicWidths(box: u32)->HtmlIntrinsicWidths
    {
        var result: HtmlIntrinsicWidths

        // What stands on the current line, the spaces that would end it, and what no break separates.
        var line   = 0.0_f32
        var spaces = 0.0_f32
        var word   = 0.0_f32
        for index in .boxes[box].items.count
        {
            let item  = .boxes[box].items[index]
            var width = item.width
            var least = width
            if item.kind == .OutOfLine and .styles[item.style].isOutOfFlow()
            {
                continue
            }

            if item.kind == .OutOfLine
            {
                // A float stands beside the line, and can go below it.
                let inner   = .intrinsicWidths(item.box)
                let margins = .horizontalMargins(item.box, 0)
                line       += inner.max + margins
                result.min = Math.max(result.min, inner.min + margins)
                result.max = Math.max(result.max, line)
                continue
            }

            if item.kind == .Atomic and item.box != HtmlNoNode
            {
                let inner   = .intrinsicWidths(item.box)
                let margins = .horizontalMargins(item.box, 0)
                width = inner.max + margins
                least = inner.min + margins
            }

            switch item.kind
            {
            case .Break:
                line   = 0
                spaces = 0
                word   = 0

            case .Space:
                let mode = .styles[item.style].whiteSpace
                if mode == .Pre or mode == .PreWrap
                {
                    line       += spaces + width
                    spaces     = 0
                    result.max = Math.max(result.max, line)
                }
                else if line > 0
                {
                    spaces += width
                }

                word += least

            default:
                if .canBreakBefore(box, index)
                {
                    word = 0
                }

                word       += least
                line       += spaces + width
                spaces     = 0
                result.min = Math.max(result.min, word)
                result.max = Math.max(result.max, line)
            }
        }

        return result
    }

    // Measures the content of a row of flex items.
    private mtd flexIntrinsicWidths(box: u32)->HtmlIntrinsicWidths
    {
        var result: HtmlIntrinsicWidths
        let style = ref .styles[.boxes[box].style]
        var sum   = 0.0_f32
        var count = 0_u32
        for child in .boxes[box].children where not .styles[.boxes[child].style].isOutOfFlow()
        {
            let inner   = .intrinsicWidths(child)
            let margins = .horizontalMargins(child, 0)
            var least   = inner.min
            var most    = inner.max

            // The base size bounds an item that does not grow past it, or does not shrink under it.
            let itemStyle = ref .styles[.boxes[child].style]
            let extra     = .horizontalExtra(child, 0)
            let base      = .writtenSize(itemStyle.flexBasis, child, extra, 0, false)
            if base >= 0 and itemStyle.flexGrow <= 0
            {
                let floor = .leastItemWidth(child, .contentWidths(child).min, extra, 0)
                least = Math.max(Math.min(least, base), floor)
                most  = Math.max(Math.min(most, base), floor)
            }

            if base >= 0 and itemStyle.flexShrink <= 0
            {
                least = Math.max(least, base)
                most  = Math.max(most, base)
            }

            result.min = Math.max(result.min, inner.min + margins)
            result.max += most + margins
            sum        += least + margins
            count      += 1
        }

        if count > 1
        {
            let gap = .resolveLength(style.columnGap, .boxes[box].style, 0) * cast(f32, count - 1)
            result.max += gap
            sum        += gap
        }

        // Items that can wrap ask for no less than the widest of them.
        if style.flexWrap == .NoWrap
        {
            result.min = sum
        }
        else
        {
            result.max = Math.max(result.max, result.min)
        }

        return result
    }

    // Measures the content of a box that stacks its children. Floats stand beside each other, up to the block that
    // follows them.
    private mtd blockIntrinsicWidths(box: u32)->HtmlIntrinsicWidths
    {
        var result: HtmlIntrinsicWidths
        var floatLeft  = 0.0_f32
        var floatRight = 0.0_f32
        for child in .boxes[box].children where not .boxes[child].onLine and not .styles[.boxes[child].style].isOutOfFlow()
        {
            let style = ref .styles[.boxes[child].style]
            if style.clearLeft or style.clearRight
            {
                result.max = Math.max(result.max, floatLeft + floatRight)
                floatLeft  = style.clearLeft ? 0 : floatLeft
                floatRight = style.clearRight ? 0 : floatRight
            }

            let inner   = .intrinsicWidths(child)
            let margins = .horizontalMargins(child, 0)
            result.min = Math.max(result.min, inner.min + margins)
            if style.floatLeft
            {
                floatLeft += inner.max + margins
                continue
            }

            if style.floatRight
            {
                floatRight += inner.max + margins
                continue
            }

            // A block that starts a formatting context stands beside the floats, which its margins may overlap.
            var width = inner.max + margins
            if .isFormattingContext(child)
            {
                let left  = .resolveLength(style.margin.left, .boxes[child].style, 0)
                let right = .resolveLength(style.margin.right, .boxes[child].style, 0)
                width = inner.max + (floatLeft > 0 ? Math.max(left, floatLeft) : left) + (floatRight > 0 ? Math.max(right, floatRight) : right)
            }
            else if .boxes[child].node == HtmlNoNode
            {
                // So do the lines of the block itself.
                width += floatLeft + floatRight
            }
            else
            {
                width = Math.max(width, floatLeft + floatRight)
            }

            result.max = Math.max(result.max, width)
            floatLeft  = 0
            floatRight = 0
        }

        result.max = Math.max(result.max, floatLeft + floatRight)
        return result
    }

    // Returns the size a replaced element draws at. `containingWidth` is negative when it is not known. Without `ownWidth`,
    // that is the size it would have if its style gave it no width.
    private mtd replacedSize(box: u32, containingWidth: f32, ownWidth = true)->Math.Point
    {
        var result: #returntype
        let node  = .boxes[box].node
        let style = ref .styles[.boxes[box].style]

        let entry   = .images and node != HtmlNoNode ? .images.fetchReplaced(.document, node, style.color) : null
        var natural = Math.Point{0, 0}
        if entry
        {
            natural = cast(Math.Point, entry.naturalSize)
        }

        if node != HtmlNoNode and not natural.x
        {
            let width  = htmlParseNumber(.document.attribute(node, "width"))
            let height = htmlParseNumber(.document.attribute(node, "height"))
            if width.eat
            {
                natural.x = width.value
            }

            if height.eat
            {
                natural.y = height.value
            }
        }

        // An image the engine could not read still occupies the room a document reserved for it,
        // so the text around it keeps the shape the author intended.
        if not natural.x
        {
            natural.x = 20
        }

        if not natural.y
        {
            natural.y = 20
        }

        result = natural
        if entry and .images and .images.fitPackagedSvg and .document.constNode(node).tag == .Svg
        {
            // Leave room for the body margins and the line's baseline. The cover's view box
            // keeps its own aspect ratio and the containing block still owns its width.
            let height = Math.max(.viewport.y - style.fontSize - 16, 1)
            let scale  = Math.min((containingWidth >= 0 ? containingWidth : .viewport.x) / natural.x, height / natural.y)
            result = {natural.x * scale, natural.y * scale}
        }

        // The other side follows the one that the style gives.
        let ratio    = result.x / Math.max(result.y, 0.01)
        let extraX   = .horizontalExtra(box, Math.max(containingWidth, 0))
        let extraY   = .verticalExtra(box, Math.max(containingWidth, 0))
        let basisY   = .boxes[box].heightBasis
        let width    = .writtenSize(style.width, box, extraX, containingWidth, containingWidth >= 0) - extraX
        let height   = .writtenSize(style.height, box, extraY, basisY, basisY >= 0) - extraY
        let writtenX = width >= 0 and ownWidth
        let writtenY = height >= 0
        if writtenX
        {
            result.x = width
            result.y = width / ratio
        }

        if writtenY
        {
            result.y = height
            result.x = writtenX ? width : height * ratio
        }

        let mostX  = .writtenSize(style.maxWidth, box, extraX, containingWidth, containingWidth >= 0) - extraX
        let mostY  = .writtenSize(style.maxHeight, box, extraY, basisY, basisY >= 0) - extraY
        let leastX = Math.max(.writtenSize(style.minWidth, box, extraX, containingWidth, containingWidth >= 0) - extraX, 0)
        let leastY = Math.max(.writtenSize(style.minHeight, box, extraY, basisY, basisY >= 0) - extraY, 0)
        let boundX = Math.max(mostX >= 0 ? mostX : Swag.F32.Max, leastX)
        let boundY = Math.max(mostY >= 0 ? mostY : Swag.F32.Max, leastY)
        if not writtenX and not writtenY and result.x > 0 and result.y > 0
        {
            // Both sides keep their proportion as long as the limits allow it.
            var scale = Math.min(boundX / result.x, boundY / result.y, 1)
            scale  = Math.max(scale, leastX / result.x, leastY / result.y)
            result = {result.x * scale, result.y * scale}
        }
        else if not writtenY
        {
            result.y = Math.clamp(result.x, leastX, boundX) / ratio
        }
        else if not writtenX
        {
            result.x = Math.clamp(result.y, leastY, boundY) * ratio
        }

        result = {Math.clamp(result.x, leastX, boundX), Math.clamp(result.y, leastY, boundY)}

        if entry and entry.isVector
        {
            entry.rasterSize.x = Math.max(entry.rasterSize.x, result.x * .deviceScale)
            entry.rasterSize.y = Math.max(entry.rasterSize.y, result.y * .deviceScale)
        }

        return result
    }

    // Moves a box and everything it contains, which is what relative positioning does once the
    // normal flow has already placed the subtree.
    private mtd translate(box: u32, dx, dy: f32)
    {
        if not dx and not dy
        {
            return
        }

        .boxes[box].rect.offset(dx, dy)
        .boxes[box].content.offset(dx, dy)

        // A box still waiting for placement carries the flow position it would have had, and that
        // position belongs to the subtree that is moving.
        if .boxes[box].outOfFlowQueued
        {
            .boxes[box].staticPos.x += dx
            .boxes[box].staticPos.y += dy
        }

        .translateContents(box, dx, dy)
    }

    // Moves what a box contains while leaving its own border and content rectangles in place.
    // Table-cell alignment uses this after the row has established a taller shared cell height.
    private mtd translateContents(box: u32, dx, dy: f32)
    {
        if not dx and not dy
        {
            return
        }

        for ref line in .boxes[box].lines
        {
            line.top      += dy
            line.baseline += dy
            line.left     += dx
        }

        for ref fragment in .boxes[box].fragments
        {
            fragment.rect.offset(dx, dy)
        }

        for ref item in .boxes[box].items
        {
            item.x += dx
            item.y += dy
        }

        let children = .boxes[box].children
        for child in children
        {
            .translate(child, dx, dy)
        }

        for index in .boxes[box].items.count where .boxes[box].items[index].kind == .Atomic and .boxes[box].items[index].box != HtmlNoNode
        {
            .translate(.boxes[box].items[index].box, dx, dy)
        }
    }
}

// Flow layout.
impl HtmlLayout
{
    // Lays the whole document out inside a viewport.
    mtd layout(width, height: f32, anchorFixed = false)
    {
        if .root == HtmlNoNode
        {
            return
        }

        .viewport = Math.Point{Math.max(width, 1), Math.max(height, 1)}

        .outOfFlow.clear()

        // Intrinsic widths must be measured on the items the build produced, so the fragments a
        // previous narrower layout split are re-joined before anything reads them.
        for boxIndex in .boxes.count
        {
            .boxes[boxIndex].hasIntrinsic    = false
            .boxes[boxIndex].hasMeasured     = false
            .boxes[boxIndex].heightBasis     = -1
            .boxes[boxIndex].outOfFlowQueued = false
            .boxes[boxIndex].clears          = false
            .mergeContinuations(cast(u32, boxIndex))
        }

        var containing: HtmlContainingBlock
        containing.width     = .viewport.x
        containing.height    = .viewport.y
        containing.hasHeight = true

        .boxes[.root].rect    = Math.Rectangle{0, 0, .viewport.x, 0}
        .boxes[.root].content = Math.Rectangle{0, 0, .viewport.x, 0}
        .floats.clear()

        // A document whose root carries only inline content — bare text, or a lone image — has
        // its items on the root box itself, with no block child to lay them out through.
        var contentHeight = 0.0_f32
        const MaxClearanceRounds = 8_u32
        for _ in MaxClearanceRounds
        {
            .clearanceMissed = false
            contentHeight    = .boxes[.root].items.count ?
                               .layoutInline(.root, 0, 0, .viewport.x, {.viewport.x, .viewport.y, true}) :
                               .layoutBlockChildren(.root, 0, 0, .viewport.x, containing)
            if not .clearanceMissed or .shouldStop()
            {
                break
            }

            .floats.clear()
            for ref measured in .boxes
            {
                measured.hasMeasured = false
            }
        }

        // The document is the root formatting context, so it closes past its own floats.
        for band in .floats
        {
            contentHeight = Math.max(contentHeight, band.rect.bottom())
        }

        .floats.clear()

        .boxes[.root].rect.height    = contentHeight
        .boxes[.root].content.height = contentHeight

        // Everything that left the flow is placed here, against boxes whose rectangles are final.
        .placeOutOfFlow()

        let paintBounds = .computePaintBounds(.root, anchorFixed)
        .documentWidth  = Math.max(.viewport.x, Math.ceil(paintBounds.right()))
        .documentHeight = Math.max(contentHeight, paintBounds.bottom())
    }

    // Records the complete visible extent of every subtree. A parent with visible overflow can
    // leave the viewport before a tall image or positioned descendant that escapes it does.
    private mtd computePaintBounds(box: u32, anchorFixed: bool)->Math.Rectangle
    {
        let target  = ref .boxes[box]
        var result  = target.rect
        let style   = ref .styles[target.style]
        let expands = style.overflowX == .Visible and style.overflowY == .Visible
        var ink: Math.Rectangle
        if style.boxShadow != HtmlNoNode and not style.masked and style.clipPath == HtmlNoNode
        {
            ink = .pool.boxShadows[style.boxShadow].inkBounds(target.rect)
        }

        target.paintTransform = style.transform == HtmlNoNode ?
                                Math.Transform2.Identity :
                                htmlBoxTransform(.pool.text(style.transform), .pool.text(style.transformOrigin), target.rect)
        target.viewportFixed      = anchorFixed and style.position == .Fixed
        target.hasFixedDescendant = false

        // A fixed box can reset the coordinates through unclipped ancestors. Escaping an
        // ancestor's clip needs a separate painting pass and is kept outside this path.
        let anchorChildren = anchorFixed and expands
        for child in target.children
        {
            let childBounds = .computePaintBounds(child, anchorChildren)
            let placed      = ref .boxes[child]
            target.hasFixedDescendant = target.hasFixedDescendant or placed.viewportFixed or placed.hasFixedDescendant
            if expands and not placed.viewportFixed
            {
                result.combine(childBounds)
                if not placed.inkBounds.isEmpty()
                {
                    let childInk = placed.paintTransform.isIdentity() ? placed.inkBounds : placed.paintTransform.transformBounds(placed.inkBounds)
                    ink = ink.isEmpty() ? childInk : Math.Rectangle.combined(ink, childInk)
                }
            }
        }

        var inlineRight = result.right()
        for ref item in target.items
        {
            if item.kind == .Atomic and item.box != HtmlNoNode
            {
                let childBounds = .computePaintBounds(item.box, anchorChildren)
                let placed      = ref .boxes[item.box]
                target.hasFixedDescendant = target.hasFixedDescendant or placed.viewportFixed or placed.hasFixedDescendant
                if expands and not placed.viewportFixed
                {
                    result.combine(childBounds)
                    if not placed.inkBounds.isEmpty()
                    {
                        let childInk = placed.paintTransform.isIdentity() ? placed.inkBounds : placed.paintTransform.transformBounds(placed.inkBounds)
                        ink = ink.isEmpty() ? childInk : Math.Rectangle.combined(ink, childInk)
                    }
                }
            }
            else if expands and item.visible
            {
                inlineRight = Math.max(inlineRight, item.x + item.width)
            }
        }

        for fragment in target.fragments
        {
            let shadow = .styles[fragment.style].boxShadow
            let area   = shadow == HtmlNoNode ? fragment.rect : .pool.boxShadows[shadow].inkBounds(fragment.rect)
            ink = ink.isEmpty() ? area : Math.Rectangle.combined(ink, area)
        }

        // An unwrapped run can extend past its own border box without moving nearby boxes.
        // Include its painted right edge independently of the box's used CSS width.
        result.width       = Math.max(result.width, inlineRight - result.x)
        target.paintBounds = result
        target.inkBounds   = ink
        return target.paintTransform.isIdentity() ? result : target.paintTransform.transformBounds(result)
    }

    // Stacks the in-flow children of a block container, collapsing the margins between them.
    private mtd layoutBlockChildren(box: u32, contentX, contentY, contentWidth: f32, containing: HtmlContainingBlock)->f32
    {
        // The children resolve their percentages against this box's content box, so its height
        // travels with its width rather than being dropped here.
        var inner = containing
        inner.width = contentWidth

        // The margins that follow the last placed child, or the top of the box. At a top that lets them through, they already
        // moved the box itself.
        var y    = contentY
        var gap: HtmlMargins
        var open = not .sealsTopMargin(box, containing.width)

        // Whether the last box in the flow is an empty one below the floats that it clears.
        var endsByClearance: bool

        let children = .boxes[box].children
        for child in children where not .boxes[child].onLine
        {
            if .styles[.boxes[child].style].isOutOfFlow()
            {
                // One that would have been on a line would have started it beside the floats.
                let top = y + gap.size()
                .queueOutOfFlow(child, .styles[.boxes[child].style].isInlineLevel() ? .lineBand(contentX, contentWidth, top).left : contentX, top)
                continue
            }

            // A float leaves the stack: it is placed beside the flow position and the position
            // does not advance past it.
            let childStyle = ref .styles[.boxes[child].style]
            if .shouldStop()
            {
                break
            }

            if childStyle.floatLeft or childStyle.floatRight
            {
                .placeFloat(child, contentX, y + gap.size(), contentWidth, inner)
                continue
            }

            var top     = gap
            let through = .addTopMargins(child, contentWidth, ref top)
            var childY  = open ? y : y + top.size()

            // Clearance puts the box below the floats its `clear` names, whatever the margin
            // collapsing would have produced. Its margins are then its own: when they had already moved the boxes around it,
            // the layout is wrong and starts again knowing it.
            var clears = false
            if childStyle.clearLeft or childStyle.clearRight or .boxes[child].clears
            {
                let cleared = .clearY(childY, childStyle.clearLeft, childStyle.clearRight)
                clears = cleared > childY or .boxes[child].clears
                if clears
                {
                    .clearanceMissed     = .clearanceMissed or (open and not .boxes[child].clears)
                    .boxes[child].clears = true
                    childY               = Math.max(cleared, y)
                    open                 = false
                }
            }

            if .floats.count > .floatBase and .isFormattingContext(child)
            {
                // Going below the floats is clearance too.
                .layoutBesideFloats(child, contentX, childY, contentWidth, inner)
                if open and .boxes[child].rect.y - .boxes[child].relative.y > childY
                {
                    .clearanceMissed     = true
                    .boxes[child].clears = true
                }
            }
            else
            {
                .layoutBlockBox(child, contentX, childY, contentWidth, inner)
            }

            if through
            {
                // The box stands at the end of its own top margins, which go on into those that follow.
                if clears
                {
                    top = {}
                    discard .addTopMargins(child, contentWidth, ref top)
                    y = childY - top.size()
                    endsByClearance = true
                }

                if not open
                {
                    gap = top
                    gap.add(.bottomMargin(child, contentWidth))
                }

                continue
            }

            endsByClearance = false
            open = false
            y    = .boxes[child].rect.bottom() - .boxes[child].relative.y
            gap  = {}
            .addBottomMargins(child, contentWidth, ref gap)
        }

        // The last margins only count inside this box when the box keeps them; a box that lets them through already reported
        // them as its own.
        var height = y - contentY
        if endsByClearance
        {
            .boxes[box].endsApart = true
        }

        if endsByClearance or containing.hasHeight or .sealsBottomMargin(box, containing.width)
        {
            height += gap.size()
        }

        return Math.max(height, 0)
    }

    // Returns the border width of a block that fills `room`, unless its style says otherwise. Percentages are shares of
    // `containingWidth`.
    private mtd blockBorderWidth(box: u32, room, containingWidth: f32)->f32
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        let extraX     = .horizontalExtra(box, containingWidth)
        var result     = Math.max(room, 0)
        if .boxes[box].kind == .Replaced
        {
            return .replacedSize(box, containingWidth).x + extraX
        }

        if style.width.isIntrinsic()
        {
            let intrinsic = .intrinsicWidths(box)
            result = Math.min(result, style.width.kind == .MinContent ? intrinsic.min : intrinsic.max)
        }
        else if not style.width.isAuto() and not style.width.isNone()
        {
            result = .resolveLength(style.width, styleIndex, containingWidth) + (style.boxSizing == .BorderBox ? 0 : extraX)
        }

        return .clampWidth(result, style, styleIndex, containingWidth, extraX)
    }

    // Places a box that starts a formatting context, whose border box stays clear of the floats: it takes the room that
    // they leave, or goes below them when it does not fit there.
    private mtd layoutBesideFloats(box: u32, contentX, startY, contentWidth: f32, containing: HtmlContainingBlock)
    {
        let styleIndex  = .boxes[box].style
        let style       = ref .styles[styleIndex]
        let marginLeft  = .resolveLength(style.margin.left, styleIndex, contentWidth)
        let marginRight = .resolveLength(style.margin.right, styleIndex, contentWidth)
        let left        = contentX + marginLeft
        let width       = Math.max(contentWidth - marginLeft - marginRight, 0)

        var y = startY
        for
        {
            // The height decides which floats stand beside the box, and the width it gets there decides the height.
            var band = .floatBandRange(left, width, y, y + 1)
            for
            {
                let room   = band.right - band.left
                let border = .blockBorderWidth(box, room, contentWidth)
                var x      = band.left
                if style.margin.left.isAuto()
                {
                    x += Math.max(room - border, 0) * (style.margin.right.isAuto() ? 0.5_f32 : 1.0_f32)
                }

                .layoutBlockBox(box, x, y, contentWidth, containing, flexBorderWidth: border)
                let whole = .floatBandRange(left, width, y, y + Math.max(.boxes[box].rect.height, 1))
                if whole.left <= band.left and whole.right >= band.right
                {
                    break
                }

                band = whole
            }

            let room     = band.right - band.left
            let drop     = .nextFloatBottom(y)
            let narrowed = band.left > left or band.right < left + width
            if not narrowed or drop <= y or .boxes[box].rect.width <= room + 0.5
            {
                break
            }

            y = drop
        }
    }

    // Places one block-level box, given the position its collapsed top margin already produced.
    mtd layoutBlockBox(box: u32, originX, originY, containingWidth: f32, containing: HtmlContainingBlock, flexBorderWidth = -1.0_f32, usedBorderHeight = -1.0_f32)
        where ends .floats
        where ends .outOfFlow
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]

        let borderX   = style.borderWidthX()
        let borderY   = style.borderWidthY()
        let padLeft   = .resolveLength(style.padding.left, styleIndex, containingWidth)
        let padRight  = .resolveLength(style.padding.right, styleIndex, containingWidth)
        let padTop    = .resolveLength(style.padding.top, styleIndex, containingWidth)
        let padBottom = .resolveLength(style.padding.bottom, styleIndex, containingWidth)
        let extraX    = borderX + padLeft + padRight
        let extraY    = borderY + padTop + padBottom

        .boxes[box].heightBasis = containing.hasHeight ? containing.height : -1

        // What sizes a flex item or a positioned box supplies the used border width, and has already placed the margins.
        // Percentage sizes and padding still use the container, not the assigned width. It can supply the height too.
        var marginLeft  = 0.0_f32
        var borderWidth = flexBorderWidth
        if flexBorderWidth < 0
        {
            marginLeft = style.margin.left.isAuto() ? 0 : .resolveLength(style.margin.left, styleIndex, containingWidth)
            let marginRight = style.margin.right.isAuto() ? 0 : .resolveLength(style.margin.right, styleIndex, containingWidth)

            borderWidth = .blockBorderWidth(box, containingWidth - marginLeft - marginRight, containingWidth)

            // An automatic left margin takes the room that is left, or shares it with an automatic right one, which centers
            // the box.
            if style.margin.left.isAuto()
            {
                let room = Math.max(containingWidth - borderWidth - marginRight, 0)
                marginLeft = style.margin.right.isAuto() ? room * 0.5 : room
            }
        }

        let x            = originX + marginLeft
        let contentWidth = Math.max(borderWidth - extraX, 0)
        let contentX     = x + style.borderLeft.width + padLeft
        let contentY     = originY + style.borderTop.width + padTop

        .boxes[box].rect      = Math.Rectangle{x, originY, borderWidth, extraY}
        .boxes[box].content   = Math.Rectangle{contentX, contentY, contentWidth, 0}
        .boxes[box].relative  = {}
        .boxes[box].endsApart = false

        // A child resolves a percentage height only against a parent whose height is already
        // known, so this box settles its own first. That is what makes the classic
        // `html, body, .app { height: 100% }` chain mean anything.
        var definite = .definiteContentHeight(style, styleIndex, containing, extraY)
        if usedBorderHeight >= 0
        {
            definite = {Math.max(usedBorderHeight - extraY, 0), true}
        }
        else if definite.has
        {
            definite.value = .clampHeight(definite.value, style, styleIndex, containing, extraY)
        }

        var inner: HtmlContainingBlock
        inner.width     = contentWidth
        inner.height    = definite.has ? definite.value : 0
        inner.hasHeight = definite.has

        // The lines that stand between blocks belong to the element that holds them.
        if .boxes[box].node == HtmlNoNode and .boxes[box].kind == .Block and not definite.has
        {
            inner.height    = containing.height
            inner.hasHeight = containing.hasHeight
        }

        // A box that establishes its own block formatting context owns its floats: they never
        // narrow a line outside it, and its height closes past them. This is also what makes
        // `overflow: hidden` the classic float container.
        let ownFormattingContext = .isFormattingContext(box)
        let floatMark = .floats.count
        let outerBase = .floatBase
        if ownFormattingContext
        {
            .floatBase = floatMark
        }

        var contentHeight: f32
        switch .boxes[box].kind
        {
        case .Replaced:
            let size = .replacedSize(box, containingWidth)
            contentHeight = size.y
            if size.x > 0 and style.height.isAuto()
            {
                contentHeight *= contentWidth / size.x
            }

        case .Flex:
            contentHeight = .layoutFlex(box, contentX, contentY, contentWidth, inner, -1)

        case .Grid:
            contentHeight = .layoutGrid(box, contentX, contentY, contentWidth, inner)

        case .Table:
            contentHeight = .layoutTable(box, contentX, contentY, contentWidth, inner)

        case .TableRow, .TableCell:
            contentHeight = .layoutBlockChildren(box, contentX, contentY, contentWidth, inner)

        default:
            if .boxes[box].items.count
            {
                contentHeight = .layoutInline(box, contentX, contentY, contentWidth, inner)
            }
            else
            {
                contentHeight = .layoutBlockChildren(box, contentX, contentY, contentWidth, inner)
            }
        }

        if ownFormattingContext
        {
            while .floats.count > floatMark
            {
                contentHeight = Math.max(contentHeight, .floats.back().rect.bottom() - contentY)
                .floats.removeBack()
            }

            .floatBase = outerBase
        }

        var usedHeight = definite.has ? definite.value : contentHeight
        if usedBorderHeight < 0
        {
            usedHeight = .clampHeight(usedHeight, style, styleIndex, containing, extraY)
        }

        // A minimum or a maximum height that the content did not take gives the items another room to share.
        if .boxes[box].kind == .Flex and not definite.has and usedHeight != contentHeight
        {
            discard .layoutFlex(box, contentX, contentY, contentWidth, inner, usedHeight)
        }

        // A region that limits its height and admits overflow scrolls on its own.
        .boxes[box].scrollable   = false
        .boxes[box].scrollHeight = contentHeight
        if contentHeight > usedHeight + 0.5 and (style.overflowY == .Auto or style.overflowY == .Scroll)
        {
            .boxes[box].scrollable = true
        }

        .boxes[box].endsApart      = .boxes[box].endsApart or definite.has or usedHeight != contentHeight
        .boxes[box].rect.height    = usedHeight + extraY
        .boxes[box].content.height = usedHeight

        if style.position == .Sticky
        {
            .boxes[box].sticky    = true
            .boxes[box].stickyTop = .resolveLength(style.inset.top, styleIndex, containing.height)
        }

        if style.position == .Relative
        {
            let dx = style.inset.left.isAuto() ? -.resolveLength(style.inset.right, styleIndex, containingWidth) : .resolveLength(style.inset.left, styleIndex, containingWidth)
            let dy = style.inset.top.isAuto() ? -.resolveLength(style.inset.bottom, styleIndex, containing.height) : .resolveLength(style.inset.top, styleIndex, containing.height)
            .translate(box, dx, dy)
            .boxes[box].relative = Math.Point{dx, dy}
        }
    }

    // Returns this box's used content height when it is known without measuring its content.
    //
    // Only a written `height` counts. A minimum or a maximum bounds what the content produces; it
    // does not tell a child what a percentage of its parent is.
    private mtd const definiteContentHeight(style: *const HtmlComputedStyle, styleIndex: u32, containing: HtmlContainingBlock, extraY: f32)->struct { value: f32, has: bool }
    {
        var result: #returntype
        if style.height.isAuto() or
           style.height.isNone() or
           not style.height.isDefinite(.pool, containing.hasHeight)
        {
            return result
        }

        let value = style.height.resolve(.pool, .lengthContext(styleIndex, containing.height, containing.hasHeight), 0)
        result.value = style.boxSizing == .BorderBox ? Math.max(value - extraY, 0) : value
        result.has   = true
        return result
    }

    private mtd const clampWidth(width: f32, style: *const HtmlComputedStyle, styleIndex: u32, containingWidth, extraX: f32)->f32
    {
        var result = width
        if not style.maxWidth.isAuto() and not style.maxWidth.isNone()
        {
            let value = .resolveLength(style.maxWidth, styleIndex, containingWidth, result)
            result = Math.min(result, style.boxSizing == .BorderBox ? value : value + extraX)
        }

        if not style.minWidth.isAuto() and not style.minWidth.isNone()
        {
            let value = .resolveLength(style.minWidth, styleIndex, containingWidth, 0)
            result = Math.max(result, style.boxSizing == .BorderBox ? value : value + extraX)
        }

        return Math.max(result, extraX)
    }

    private mtd const clampHeight(height: f32, style: *const HtmlComputedStyle, styleIndex: u32, containing: HtmlContainingBlock, extraY: f32)->f32
    {
        var result = height
        if not style.maxHeight.isAuto() and
           not style.maxHeight.isNone() and
           style.maxHeight.isDefinite(.pool, containing.hasHeight)
        {
            let value = style.maxHeight.resolve(.pool, .lengthContext(styleIndex, containing.height, containing.hasHeight), result)
            result = Math.min(result, style.boxSizing == .BorderBox ? Math.max(value - extraY, 0) : value)
        }

        if not style.minHeight.isAuto() and
           not style.minHeight.isNone() and
           style.minHeight.isDefinite(.pool, containing.hasHeight)
        {
            let value = style.minHeight.resolve(.pool, .lengthContext(styleIndex, containing.height, containing.hasHeight), 0)
            result = Math.max(result, style.boxSizing == .BorderBox ? Math.max(value - extraY, 0) : value)
        }

        return Math.max(result, 0)
    }

    // Records a box the flow stepped over, with the position the flow would have given it.
    //
    // Placing it now would resolve it against a container whose height is still being built, so
    // the queue is drained once every in-flow rectangle is final.
    private mtd queueOutOfFlow(box: u32, staticX, staticY: f32)
    {
        // A container laid out again gives the box a new place.
        .boxes[box].staticPos = Math.Point{staticX, staticY}
        if not .boxes[box].outOfFlowQueued
        {
            .boxes[box].outOfFlowQueued = true
            .outOfFlow.add(box)
        }
    }

    // Places every box that left the flow. One of them can contain another, so the queue is
    // walked by index: a nested positioned box is appended while its own container is being laid
    // out, and the same pass reaches it after the container it resolves against is final.
    private mtd placeOutOfFlow()
    {
        var index = 0_u64
        while index < .outOfFlow.count
        {
            .layoutOutOfFlow(.outOfFlow[index])
            index += 1
        }

        .outOfFlow.clear()
    }

    // Returns the box whose padding box an out-of-flow box resolves against, or `HtmlNoNode` for
    // the initial containing block.
    //
    // An absolute box walks up to the nearest ancestor that is itself positioned — the `relative`
    // card a badge two levels down is pinned to. A fixed box answers to the viewport, whatever
    // stands between it and the root.
    private mtd const containingBlockOf(box: u32)->u32
    {
        if .styles[.boxes[box].style].position == .Fixed
        {
            return HtmlNoNode
        }

        var ancestor = .boxes[box].parent
        while ancestor != HtmlNoNode and ancestor != .root
        {
            if .styles[.boxes[ancestor].style].position != .Static
            {
                return ancestor
            }

            ancestor = .boxes[ancestor].parent
        }

        return HtmlNoNode
    }

    // Places a box that left the normal flow against the padding box of what really contains it.
    private mtd layoutOutOfFlow(box: u32)
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        let container  = .containingBlockOf(box)

        var frame = Math.Rectangle{0, 0, .viewport.x, .viewport.y}
        if container != HtmlNoNode
        {
            let containerStyle = ref .styles[.boxes[container].style]
            let containerRect  = .boxes[container].rect
            frame = Math.Rectangle{containerRect.x + containerStyle.borderLeft.width, containerRect.y + containerStyle.borderTop.width, Math.max(containerRect.width - containerStyle.borderWidthX(), 0), Math.max(containerRect.height - containerStyle.borderWidthY(), 0)}
        }

        var inner: HtmlContainingBlock
        inner.width     = frame.width
        inner.height    = frame.height
        inner.hasHeight = true

        let inset     = ref style.inset
        let margin    = ref style.margin
        let hasLeft   = not inset.left.isAuto()
        let hasRight  = not inset.right.isAuto()
        let hasTop    = not inset.top.isAuto()
        let hasBottom = not inset.bottom.isAuto()
        let left      = .resolveLength(inset.left, styleIndex, frame.width)
        let right     = .resolveLength(inset.right, styleIndex, frame.width)
        let top       = .resolveLength(inset.top, styleIndex, frame.height)
        let bottom    = .resolveLength(inset.bottom, styleIndex, frame.height)
        let extraX    = .horizontalExtra(box, frame.width)
        let extraY    = .verticalExtra(box, frame.width)

        // An automatic margin counts for nothing until the size is known.
        var marginLeft   = .resolveLength(margin.left, styleIndex, frame.width)
        var marginRight  = .resolveLength(margin.right, styleIndex, frame.width)
        var marginTop    = .resolveLength(margin.top, styleIndex, frame.width)
        let marginBottom = .resolveLength(margin.bottom, styleIndex, frame.width)

        // A box without a width fills what lies between two written insets, and otherwise takes what its content asks for
        // in the room it has: up to the edge of its container from where it stands.
        let kind         = .boxes[box].kind
        let ownSize      = kind == .Replaced or kind == .Table
        let staticPos    = .boxes[box].staticPos
        let staticInset  = hasLeft or hasRight ? 0 : staticPos.x - frame.x
        let innerWidth   = Math.max(frame.width - left - right - staticInset, 0)
        let innerHeight  = Math.max(frame.height - top - bottom, 0)
        let room         = Math.max(innerWidth - marginLeft - marginRight, 0)
        let writtenWidth = not style.width.isAuto() and not style.width.isNone() and not style.width.isIntrinsic()
        var width: f32
        .boxes[box].heightBasis = frame.height
        if kind == .Replaced
        {
            width = .replacedSize(box, frame.width).x + extraX
        }
        else if writtenWidth
        {
            width = .resolveLength(style.width, styleIndex, frame.width) + (style.boxSizing == .BorderBox ? 0 : extraX)
        }
        else if hasLeft and hasRight and not ownSize and not style.width.isIntrinsic()
        {
            width = room
        }
        else
        {
            let intrinsic = .intrinsicWidths(box)
            width = style.width.kind == .MinContent ? intrinsic.min : Math.min(Math.max(intrinsic.min, room), intrinsic.max)
        }

        // Automatic margins share what a box that does not fill the room between two written insets leaves there.
        let wanted = width
        width = .clampWidth(width, style, styleIndex, frame.width, extraX)
        if hasLeft and hasRight and (writtenWidth or ownSize or width != wanted)
        {
            let free = innerWidth - width - marginLeft - marginRight
            if margin.left.isAuto() and margin.right.isAuto()
            {
                marginLeft = Math.max(free * 0.5, 0)
            }
            else if margin.left.isAuto()
            {
                marginLeft = free
            }
        }

        var x = staticPos.x + marginLeft
        if hasLeft
        {
            x = frame.x + left + marginLeft
        }
        else if hasRight
        {
            x = frame.right() - right - marginRight - width
        }

        // Two written insets also give their height to a box that has none.
        var height      = -1.0_f32
        var fillsHeight = false
        let aligned     = style.hasAlignSelf and style.alignSelf != .Stretch
        if hasTop and hasBottom and style.height.isAuto() and not ownSize and not aligned
        {
            let content = Math.max(innerHeight - marginTop - marginBottom - extraY, 0)
            height      = .clampHeight(content, style, styleIndex, inner, extraY) + extraY
            fillsHeight = height == content + extraY
        }

        let y = hasTop ? frame.y + top : staticPos.y
        .layoutBlockBox(box, x, y + marginTop, frame.width, inner, flexBorderWidth: width, usedBorderHeight: height)
        .alignInFlex(box, not hasLeft and not hasRight, not hasTop and not hasBottom, marginLeft + marginRight, marginTop + marginBottom)

        if hasTop and hasBottom and not fillsHeight
        {
            let free = innerHeight - .boxes[box].rect.height - marginTop - marginBottom
            if margin.top.isAuto() and margin.bottom.isAuto()
            {
                marginTop = free * 0.5
            }
            else if margin.top.isAuto()
            {
                marginTop = free
            }
            else if aligned and not margin.bottom.isAuto()
            {
                marginTop += style.alignSelf == .End ? free : style.alignSelf == .Center ? free * 0.5 : 0
            }

            .translate(box, 0, y + marginTop - .boxes[box].rect.y)
        }
        else if hasBottom and not hasTop
        {
            .translate(box, 0, frame.bottom() - bottom - marginBottom - .boxes[box].rect.bottom())
        }
    }

    // Aligns a positioned box without an inset as the only item of the flex container that holds it.
    private mtd alignInFlex(box: u32, alongX, alongY: bool, marginsX, marginsY: f32)
    {
        let parent = .boxes[box].parent
        if parent == HtmlNoNode or .boxes[parent].kind != .Flex
        {
            return
        }

        let style   = ref .styles[.boxes[parent].style]
        let row     = style.flexDirection == .Row or style.flexDirection == .RowReverse
        let reverse = style.flexDirection == .RowReverse or style.flexDirection == .ColumnReverse
        let content = .boxes[parent].content
        let freeX   = content.width - .boxes[box].rect.width - marginsX
        let freeY   = content.height - .boxes[box].rect.height - marginsY

        var kind = style.justifyContent
        if reverse and (kind == .Start or kind == .End or kind == .Stretch or kind == .SpaceBetween)
        {
            kind = kind == .End ? .Start : .End
        }
        else if kind == .SpaceAround or kind == .SpaceEvenly
        {
            kind = .Center
        }

        var align = HtmlJustify.Start
        switch .flexAlign(parent, box)
        {
        case .Center: align = .Center
        case .End:    align = style.flexWrap == .WrapReverse ? .Start : .End
        case .Start, .Stretch, .Baseline: align = style.flexWrap == .WrapReverse ? .End : .Start
        }

        let shiftX = HtmlLayout.distribute(row ? kind : align, freeX, 1).offset
        let shiftY = HtmlLayout.distribute(row ? align : kind, freeY, 1).offset
        .translate(box, alongX ? shiftX : 0, alongY ? shiftY : 0)
    }

    // Returns the horizontal room the active floats leave over a vertical range.
    private mtd const floatBandRange(contentX, contentWidth, top, bottom: f32)->struct { left: f32, right: f32 }
    {
        var result: #returntype
        result.left  = contentX
        result.right = contentX + contentWidth
        for band in .floats.toSlice()[.floatBase to]
        {
            // A float without a width takes no room.
            if band.rect.bottom() <= top or band.rect.y >= bottom or band.rect.width <= 0
            {
                continue
            }

            if band.left
            {
                result.left = Math.max(result.left, band.rect.right())
            }
            else
            {
                result.right = Math.min(result.right, band.rect.x)
            }
        }

        return result
    }

    // Returns the room a line box starting at `y` has between the floats.
    private mtd const lineBand(contentX, contentWidth, y: f32)->struct { left: f32, right: f32 } => .floatBandRange(contentX, contentWidth, y, y + 1)

    // Returns the position just below the floats a `clear` names.
    private mtd const clearY(y: f32, clearLeft, clearRight: bool)->f32
    {
        var result = y
        for band in .floats.toSlice()[.floatBase to] where (band.left and clearLeft) or (not band.left and clearRight)
        {
            result = Math.max(result, band.rect.bottom())
        }

        return result
    }

    // Returns the nearest float bottom below `y`, where the flow next widens, or `y` itself
    // when no float reaches below it.
    private mtd const nextFloatBottom(y: f32)->f32
    {
        var result = Swag.F32.Max
        for band in .floats.toSlice()[.floatBase to] where band.rect.bottom() > y + 0.5
        {
            result = Math.min(result, band.rect.bottom())
        }

        return result == Swag.F32.Max ? y : result
    }

    // Takes a floated child out of the stack: it is laid out at shrink-to-fit width, tucked
    // against the edge its float names among the floats already there, and registered so the
    // following lines shorten around it.
    private mtd placeFloat(child: u32, contentX, flowY, contentWidth: f32, containing: HtmlContainingBlock)
    {
        let styleIndex = .boxes[child].style
        let style      = ref .styles[styleIndex]

        let width = .looseBorderWidth(child, contentWidth, containing)
        .layoutBlockBox(child, 0, 0, contentWidth, containing, flexBorderWidth: width)

        // The band is the margin box: what it occupies is what nothing else may use.
        let marginLeft   = style.margin.left.isAuto() ? 0 : .resolveLength(style.margin.left, styleIndex, contentWidth)
        let marginRight  = style.margin.right.isAuto() ? 0 : .resolveLength(style.margin.right, styleIndex, contentWidth)
        let marginTop    = .resolveLength(style.margin.top, styleIndex, contentWidth)
        let marginBottom = .resolveLength(style.margin.bottom, styleIndex, contentWidth)
        let bandWidth    = .boxes[child].rect.width + marginLeft + marginRight
        let bandHeight   = .boxes[child].rect.height + marginTop + marginBottom

        // The float clears its own way first, then slides down until a band is wide enough —
        // or until no float narrows the flow any more, where overflow is the only option left.
        // A float never stands above one that comes before it.
        var y = .clearY(flowY, style.clearLeft, style.clearRight)
        for band in .floats.toSlice()[.floatBase to]
        {
            y = Math.max(y, band.rect.y)
        }

        var x = contentX
        for
        {
            let band = .floatBandRange(contentX, contentWidth, y, y + Math.max(bandHeight, 1))
            let room = Math.max(band.right - band.left, 0)
            if bandWidth <= room + 0.5 or (band.left <= contentX and band.right >= contentX + contentWidth)
            {
                x = style.floatRight ? band.right - bandWidth : band.left
                break
            }

            let drop = .nextFloatBottom(y)
            if drop <= y
            {
                x = style.floatRight ? contentX + contentWidth - bandWidth : contentX
                break
            }

            y = drop
        }

        .translate(child, x + marginLeft + .boxes[child].relative.x - .boxes[child].rect.x, y + marginTop + .boxes[child].relative.y - .boxes[child].rect.y)

        var band: HtmlFloatBand
        band.left = style.floatLeft
        band.rect = Math.Rectangle{x, y, bandWidth, bandHeight}
        .floats.add(#move band)
    }
}

// Inline formatting.
private impl HtmlLayout
{
    // Returns the margins of an atomic inline box, resolved against the width of the block that
    // holds the line. An automatic margin counts as zero on an inline box.
    mtd const atomicMargins(box: u32, child: u32)->struct { left: f32, top: f32, right: f32, bottom: f32 }
    {
        var result: #returntype
        let styleIndex = .boxes[child].style
        let style      = ref .styles[styleIndex]
        let basis      = .boxes[box].content.width
        result.left   = style.margin.left.isAuto() ? 0 : .resolveLength(style.margin.left, styleIndex, basis)
        result.right  = style.margin.right.isAuto() ? 0 : .resolveLength(style.margin.right, styleIndex, basis)
        result.top    = style.margin.top.isAuto() ? 0 : .resolveLength(style.margin.top, styleIndex, basis)
        result.bottom = style.margin.bottom.isAuto() ? 0 : .resolveLength(style.margin.bottom, styleIndex, basis)
        return result
    }

    // How far the first baseline of a box is below its top border edge. `has` is not set for a box without a line.
    mtd const firstBaseline(box: u32)->struct { value: f32, has: bool }
    {
        let top = .boxes[box].rect.y
        if .boxes[box].kind == .Block and .boxes[box].lines.count
        {
            return {.boxes[box].lines[0].baseline - top, true}
        }

        if .boxes[box].kind != .Block and .boxes[box].kind != .Flex
        {
            return {0, false}
        }

        if .boxes[box].kind == .Flex
        {
            // A flex container has the baseline of its first item, whose bottom edge stands in for the one it lacks.
            let first = .baselineItem(box)
            if first == HtmlNoNode
            {
                return {0, false}
            }

            let inner = .firstBaseline(first)
            let shift = .boxes[first].rect.y - .boxes[first].relative.y - top
            return {shift + (inner.has ? inner.value : .boxes[first].rect.height), true}
        }

        for child in .boxes[box].children where .styles[.boxes[child].style].isInFlow()
        {
            let inner = .firstBaseline(child)
            if inner.has
            {
                return {.boxes[child].rect.y - .boxes[child].relative.y - top + inner.value, true}
            }
        }

        return {0, false}
    }

    // Returns the item whose baseline is the one of a flex container: the topmost item of a column, and the first item
    // aligned on its baseline in a row, or else its first item.
    mtd const baselineItem(box: u32)->u32
    {
        let style  = ref .styles[.boxes[box].style]
        let row    = style.flexDirection == .Row or style.flexDirection == .RowReverse
        var result = HtmlNoNode
        for child in .boxes[box].children where .styles[.boxes[child].style].isInFlow()
        {
            if result == HtmlNoNode
            {
                result = child
                continue
            }

            let childOrder = .styles[.boxes[child].style].order
            let firstOrder = .styles[.boxes[result].style].order
            let aligned    = row and .flexAlign(box, child) == .Baseline
            let wasAligned = row and .flexAlign(box, result) == .Baseline
            if aligned != wasAligned ? aligned : style.flexDirection == .ColumnReverse ? childOrder >= firstOrder : childOrder < firstOrder
            {
                result = child
            }
        }

        return result
    }

    // How far the baseline of a box stands above its bottom border edge: the one of its last line. `has` is not set for a box
    // without a line of its own to align.
    mtd const lastBaseline(box: u32)->struct { value: f32, has: bool }
    {
        let style  = ref .styles[.boxes[box].style]
        let bottom = .boxes[box].rect.bottom()
        if .boxes[box].kind == .Flex
        {
            let first = .firstBaseline(box)
            return {.boxes[box].rect.height - first.value, first.has}
        }

        if .boxes[box].kind != .Block or style.overflowX != .Visible or style.overflowY != .Visible
        {
            return {0, false}
        }

        if .boxes[box].lines.count
        {
            return {bottom - .boxes[box].lines.back().baseline, true}
        }

        let children = ref .boxes[box].children
        for at in reversed(children.count) where .styles[.boxes[children[at]].style].isInFlow()
        {
            // A region that scrolls stands on the bottom of its margin, whatever it holds.
            let child      = children[at]
            let childStyle = ref .styles[.boxes[child].style]
            if .boxes[child].kind == .Block and (childStyle.overflowX != .Visible or childStyle.overflowY != .Visible)
            {
                let margin = .resolveLength(childStyle.margin.bottom, .boxes[child].style, .boxes[box].content.width)
                return {bottom - .boxes[child].rect.bottom() + .boxes[child].relative.y - margin, true}
            }

            let inner = .lastBaseline(child)
            if inner.has
            {
                return {bottom - .boxes[children[at]].rect.bottom() + .boxes[children[at]].relative.y + inner.value, true}
            }
        }

        return {0, false}
    }

    // Returns how far above and below its baseline one item reaches, leading included, for an atomic inline of the
    // margins `margins`. An inline block stands on the baseline of its last line, and any other atomic inline on
    // the bottom edge of its margin box.
    mtd const itemExtent(box: u32, index: u64)->struct { ascent: f32, descent: f32 }
    {
        let item = ref .boxes[box].items[index]
        if item.kind == .Atomic and item.box != HtmlNoNode
        {
            let margins  = .atomicMargins(box, item.box)
            let height   = .boxes[item.box].rect.height + margins.top + margins.bottom
            let display  = .styles[.boxes[item.box].style].display
            let baseline = display == .InlineBlock or display == .InlineFlex ? .lastBaseline(item.box) : {0, false}
            let descent  = baseline.has ? baseline.value + margins.bottom : 0
            return {height - descent, descent}
        }

        let natural = item.ascent + item.descent
        let leading = (.styles[item.style].resolvedLineHeight(.pool, natural) - natural) * 0.5
        return {item.ascent + leading, item.descent + leading}
    }

    // Returns how far the baseline of an item stands above the one of its line.
    mtd itemRaise(box: u32, index: u64, ascent, descent: f32)->f32
    {
        let item = ref .boxes[box].items[index]
        if item.kind != .Atomic or item.box == HtmlNoNode
        {
            return item.raise
        }

        // What is not text is aligned with its own size, in the element that holds it.
        var parent = .boxes[box].style
        if item.node != HtmlNoNode
        {
            let outer = item.style == .styleIndexOf(item.node) ? .document.constNode(item.node).parent : item.node
            if outer != HtmlNoNode
            {
                parent = .styleIndexOf(outer)
            }
        }

        var extent: HtmlInlineItem
        extent.ascent  = ascent
        extent.descent = descent
        return item.raise + .baselineRaise(item.style, parent, ref extent)
    }

    // Reports whether a line holds something that gives it a height, other than a break.
    mtd const holdsMoreThanBreak(box: u32, first, last: u64)->bool
    {
        for index in first until last
        {
            let item = ref .boxes[box].items[index]
            switch item.kind
            {
            case .Text, .Atomic, .Tab, .Space:
                if item.visible
                {
                    return true
                }

            case .OpenInline, .CloseInline:
                if item.width
                {
                    return true
                }

            case .Break, .OutOfLine:
                break
            }
        }

        return false
    }

    // Places one finished line and returns the height it took.
    //
    // `open` holds the inline elements that the lines before leave open, and then those that this one does.
    mtd finishLine(box: u32, first, last: u64, top, left, available: f32, open: *Array!{HtmlOpenInline})->f32
    {
        let styleIndex = .boxes[box].style
        let blockStyle = ref .styles[styleIndex]

        // Every line is at least as high as an empty run of the block's own face.
        var strut: HtmlInlineItem
        strut.style = styleIndex
        .setExtent(ref strut)
        let strutNatural = strut.ascent + strut.descent
        let leading      = (blockStyle.resolvedLineHeight(.pool, strutNatural) - strutNatural) * 0.5
        var ascent       = strut.ascent + leading
        var descent      = strut.descent + leading

        if first >= last
        {
            var empty: HtmlLineBox
            empty.top      = top
            empty.height   = ascent + descent
            empty.baseline = top + ascent
            empty.left     = left
            empty.first    = cast(u32, first)
            empty.last     = cast(u32, last)
            .boxes[box].lines.add(#move empty)
            return ascent + descent
        }

        // A space that ends a line is not drawn and does not count for alignment, even inside the elements that end there.
        var end      = last
        var trailing = last
        while trailing > first
        {
            let item = ref .boxes[box].items[trailing - 1]
            if item.kind == .Space
            {
                item.visible = false
                end = trailing == end ? end - 1 : end
            }
            else if item.kind != .OpenInline and item.kind != .CloseInline and item.kind != .OutOfLine
            {
                break
            }

            trailing -= 1
        }

        // The edges of the elements that end after such a space come back over it.
        var dropped = 0.0_f32
        for index in trailing until end
        {
            let item = ref .boxes[box].items[index]
            if item.kind == .Space
            {
                dropped += item.width
            }
            else
            {
                item.x -= dropped
            }
        }

        // A document of the old kind has lines that hold only what stands on them, and an element without a padding is
        // not one of these things. The mark of a list item is one, and a break counts on an otherwise empty line.
        let tight = .document.tightLines and not .boxes[box].markerWidth and .holdsMoreThanBreak(box, first, end)
        if tight
        {
            ascent  = -Swag.F32.Max
            descent = -Swag.F32.Max
        }

        // What hangs from the top or stands on the bottom of the line comes after the rest, whose extent decides where they are.
        var groups: Array!{HtmlAlignedGroup}
        for index in first until end
        {
            let item = ref .boxes[box].items[index]
            if not item.visible and item.kind != .OpenInline or (tight and (item.kind == .Break or (item.kind == .OpenInline and not item.width)))
            {
                continue
            }

            let extent = .itemExtent(box, index)
            let raise  = .itemRaise(box, index, extent.ascent, extent.descent)
            let key    = .alignedKey(box, index)
            if key == HtmlNoNode
            {
                ascent  = Math.max(ascent, extent.ascent + raise)
                descent = Math.max(descent, extent.descent - raise)
                continue
            }

            var at = 0_u64
            while at < groups.count and groups[at].key != key
            {
                at += 1
            }

            if at == groups.count
            {
                let own = item.aligned == HtmlNoNode
                groups.add(HtmlAlignedGroup{key, own ? .styles[item.style].verticalAlign == .Bottom : item.atBottom, -Swag.F32.Max, -Swag.F32.Max, 0})
            }

            groups[at].ascent  = Math.max(groups[at].ascent, extent.ascent + raise)
            groups[at].descent = Math.max(groups[at].descent, extent.descent - raise)
        }

        var tallestTop    = 0.0_f32
        var tallestBottom = 0.0_f32
        for group in groups
        {
            let tall = group.ascent + group.descent
            tallestTop    = Math.max(tallestTop, group.atBottom ? 0.0 : tall)
            tallestBottom = Math.max(tallestBottom, group.atBottom ? tall : 0.0)
        }

        // A line without anything on the baseline stands on it.
        if ascent == -Swag.F32.Max
        {
            ascent  = 0
            descent = 0
        }

        descent = Math.max(descent, tallestTop - ascent)
        ascent  = Math.max(ascent, tallestBottom - descent)
        let height   = ascent + descent
        let baseline = top + ascent
        for ref group in groups
        {
            group.baseline = group.atBottom ? top + height - group.descent : top + group.ascent
        }

        // The line ends with its last item, which a negative margin can bring back.
        var lineWidth = 0.0_f32
        for back in reversed(end - first)
        {
            let item = ref .boxes[box].items[first + back]
            if item.visible or item.kind == .OpenInline or item.kind == .CloseInline
            {
                lineWidth = Math.max(item.x + item.width - left, 0)
                break
            }
        }

        var shift = 0.0_f32
        let extra = Math.max(available - lineWidth, 0)
        switch blockStyle.textAlign
        {
        case .Center: shift = extra * 0.5
        case .Right:  shift = extra
        case .Start, .Left, .Justify: break
        }

        // Justification stretches the spaces of every line but the one that ends the paragraph.
        var spaceExtra = 0.0_f32
        if blockStyle.textAlign == .Justify and not .endsParagraph(box, first, end)
        {
            var spaces = 0_u32
            for index in first until end where .boxes[box].items[index].visible and .boxes[box].items[index].kind == .Space
            {
                spaces += 1
            }

            if spaces
            {
                spaceExtra = extra / cast(f32, spaces)
            }
        }

        var slide = 0.0_f32
        for index in first until end
        {
            let item = ref .boxes[box].items[index]

            // A run starts on a whole pixel, which is where the painter would snap it anyway;
            // measuring and drawing then agree on where the next run begins.
            item.x = item.kind == .Atomic ? item.x + shift + slide : Math.round(item.x + shift + slide)
            if spaceExtra > 0 and item.kind == .Space and item.visible
            {
                slide += spaceExtra
            }

            let extent   = .itemExtent(box, index)
            let raise    = .itemRaise(box, index, extent.ascent, extent.descent)
            let itemBase = HtmlLayout.groupBaseline(groups.toSlice(), .alignedKey(box, index), baseline) - raise
            item.y = itemBase - item.ascent
            if item.kind == .Atomic and item.box != HtmlNoNode
            {
                let target  = ref .boxes[item.box]
                let margins = .atomicMargins(box, item.box)
                item.y = itemBase - extent.ascent + margins.top
                .translate(item.box, item.x + margins.left + target.relative.x - target.rect.x, item.y + target.relative.y - target.rect.y)
            }
        }

        var line: HtmlLineBox
        line.top      = top
        line.height   = height
        line.baseline = baseline
        line.left     = left
        line.width    = lineWidth + shift
        line.first    = cast(u32, first)
        line.last     = cast(u32, end)
        .placeFragments(box, first, end, ref line, groups.toSlice(), open)
        .boxes[box].lines.add(#move line)
        return height
    }

    // Reports whether nothing continues the text of a line, which a forced break or the end of its block stops.
    mtd const endsParagraph(box: u32, first, end: u64)->bool
    {
        if end > first and .boxes[box].items[end - 1].kind == .Break
        {
            return true
        }

        for index in end until .boxes[box].items.count
        {
            switch .boxes[box].items[index].kind
            {
            case .Space, .OpenInline, .CloseInline, .OutOfLine: break
            case .Break: return true
            case .Text, .Atomic, .Tab: return false
            }
        }

        return true
    }

    // Names the group of what hangs from the top of its line or stands on its bottom with an item, if any.
    mtd const alignedKey(box: u32, index: u64)->u32
    {
        const OwnGroup = 0x8000_0000_u32
        let item  = ref .boxes[box].items[index]
        let align = .styles[item.style].verticalAlign
        if item.aligned != HtmlNoNode or item.kind != .Atomic or (align != .Top and align != .Bottom)
        {
            return item.aligned
        }

        return cast(u32, index) | OwnGroup
    }

    // Returns the baseline that an item without a shift of its own stands on.
    func groupBaseline(groups: [..] const HtmlAlignedGroup, key: u32, baseline: f32)->f32
    {
        for group in groups where group.key == key
        {
            return group.baseline
        }

        return baseline
    }

    // Reports whether an inline element has something to paint around what it holds.
    mtd const paintsAround(styleIndex: u32)->bool
    {
        let style = ref .styles[styleIndex]
        return style.background.a or
               style.backgroundImage != HtmlNoNode or
               style.gradient != HtmlNoNode or
               style.boxShadow != HtmlNoNode or
               style.borderTop.width > 0 or
               style.borderRight.width > 0 or
               style.borderBottom.width > 0 or
               style.borderLeft.width > 0
    }

    // Collects the inline elements that start before the first item of a box: a block inside an element cuts its content
    // into several boxes, and only the first one holds its start.
    mtd collectOpenInlines(box: u32)->Array!{HtmlOpenInline}
    {
        var result: Array!{HtmlOpenInline}
        if .boxes[box].items.isEmpty()
        {
            return result
        }

        // The start of an element and what is not text belong to its parent, unless the element generates them.
        let first = ref .boxes[box].items[0]
        var node  = first.node
        if node != HtmlNoNode and (first.style == .styleIndexOf(node) and first.kind != .CloseInline or .document.constNode(node).kind != .Element)
        {
            node = .document.constNode(node).parent
        }

        while node != HtmlNoNode and
              .document.constNode(node).kind == .Element and
              not .nodeBox.tryFind(node)
        {
            let style = .styleIndexOf(node)
            if .styles[style].display == .Inline and .paintsAround(style)
            {
                result.insertAt(0, HtmlOpenInline{node: node, style: style})
            }

            node = .document.constNode(node).parent
        }

        return result
    }

    // Adds the fragment of an inline element on a line, whose border starts at `x`. The content around it stands on `baseline`.
    mtd addFragment(box: u32, element: *HtmlOpenInline, item: u64, x, baseline: f32, opens: bool)
    {
        let style = ref .styles[element.style]
        let basis = .boxes[box].content.width
        var face: HtmlInlineItem
        face.style = element.style
        .setExtent(ref face)

        let above = face.ascent + .resolveLength(style.padding.top, element.style, basis) + style.borderTop.width
        let below = face.descent + .resolveLength(style.padding.bottom, element.style, basis) + style.borderBottom.width
        element.fragment = cast(u32, .boxes[box].fragments.count)
        .boxes[box].fragments.add(HtmlInlineFragment{
            rect: {x, baseline - element.raise - above, 0, above + below},
            node: element.node,
            style: element.style,
            item: cast(u32, item),
            opens: opens})
    }

    // Finds what a placed line shows of the inline elements that have something to paint around their content.
    mtd placeFragments(box: u32, first, end: u64, line: *const HtmlLineBox, groups: [..] const HtmlAlignedGroup, open: *Array!{HtmlOpenInline})
    {
        for ref element in open
        {
            .addFragment(box, element, first, .boxes[box].items[first].x, HtmlLayout.groupBaseline(groups, element.aligned, line.baseline), false)
        }

        var right = -Swag.F32.Max
        for index in first until end
        {
            let item = ref .boxes[box].items[index]
            let edge = item.kind == .OpenInline or item.kind == .CloseInline
            if item.visible or edge
            {
                right = Math.max(right, item.x + item.width)
            }

            if not edge or not .paintsAround(item.style)
            {
                continue
            }

            if item.kind == .OpenInline
            {
                var element = HtmlOpenInline{node: item.node, style: item.style, raise: item.raise, aligned: item.aligned}
                .addFragment(box, ref element, index, item.x + item.margin, HtmlLayout.groupBaseline(groups, element.aligned, line.baseline), true)
                open.add(element)
            }
            else if not open.isEmpty()
            {
                let fragment = ref .boxes[box].fragments[open.back().fragment]
                fragment.closes     = true
                fragment.rect.width = Math.max(item.x + item.width - item.margin - fragment.rect.x, 0)
                open.removeBack()
            }
        }

        for element in open
        {
            let fragment = ref .boxes[box].fragments[element.fragment]
            fragment.rect.width = Math.max(right - fragment.rect.x, 0)
        }
    }

    // Reports whether the items from `first` to `end` put something on their line.
    mtd const hasLineContent(box: u32, first, end: u64)->bool
    {
        for index in first until end
        {
            let item = ref .boxes[box].items[index]
            switch item.kind
            {
            case .Text, .Space, .Tab, .Atomic:
                return true

            case .OutOfLine:
                break

            case .OpenInline, .CloseInline:
                if item.width
                {
                    return true
                }

            case .Break:
                break
            }
        }

        return false
    }

    // Places the floats and the positioned boxes that a line left for what comes below it.
    mtd placeBelowLine(waiting: *Array!{u32}, contentX, y, contentWidth: f32, containing: HtmlContainingBlock)
    {
        for child in waiting
        {
            if .styles[.boxes[child].style].isOutOfFlow()
            {
                .queueOutOfFlow(child, contentX, y)
            }
            else
            {
                .placeFloat(child, contentX, y, contentWidth, containing)
            }
        }

        waiting.clear()
    }

    // Breaks the inline items of a block into lines and returns the height they took.
    mtd layoutInline(box: u32, contentX, contentY, contentWidth: f32, containing: HtmlContainingBlock)->f32
    {
        .boxes[box].lines.clear()
        .boxes[box].fragments.clear()
        .mergeContinuations(box)

        // The inline elements that a line leaves open for the next one.
        var open = .collectOpenInlines(box)

        let styleIndex = .boxes[box].style
        let blockStyle = ref .styles[styleIndex]
        var indent     = .resolveLength(blockStyle.textIndent, styleIndex, contentWidth)

        // A disclosure triangle stands inside the summary, ahead of its first line.
        if .boxes[box].markerKind == .DisclosureOpen or .boxes[box].markerKind == .DisclosureClosed
        {
            indent += .boxes[box].markerWidth + blockStyle.fontSize * 0.4
        }

        var y         = contentY
        var lineStart = 0_u64

        // The floats and the positioned boxes that wait for the end of the line.
        var below: Array!{u32}

        // Each line lives between the floats that overlap it, so its left edge and its width
        // are the band's rather than the box's.
        var band = .lineBand(contentX, contentWidth, y)

        // The first line starts further in when the block is indented; the room it loses is the
        // indent itself, so the break test needs no separate limit.
        var pen = band.left + indent

        // Splitting an overlong run inserts its tail after the current item, so the loop reads
        // the count as it goes.
        var index = 0_u64
        while index < .boxes[box].items.count
        {
            .boxes[box].items[index].visible       = false
            .boxes[box].items[index].hyphenAtBreak = false
            let kind = .boxes[box].items[index].kind
            if kind == .Break
            {
                y += .finishLine(box, lineStart, index, y, band.left, band.right - band.left, ref open)
                .placeBelowLine(ref below, contentX, y, contentWidth, containing)
                lineStart = index + 1
                band      = .lineBand(contentX, contentWidth, y)
                pen       = band.left
                index     += 1
                continue
            }

            if kind == .OutOfLine
            {
                let child    = .boxes[box].items[index].box
                let style    = ref .styles[.boxes[child].style]
                let hasWords = .hasLineContent(box, lineStart, index)
                index += 1
                if style.isOutOfFlow()
                {
                    // Where the box would have been: on the line, or below it for a block.
                    if hasWords and not style.isInlineLevel()
                    {
                        below.add(child)
                    }
                    else
                    {
                        .queueOutOfFlow(child, style.isInlineLevel() ? pen : contentX, y)
                    }

                    continue
                }

                // A float stands beside the line when what the line already holds leaves it the room.
                let taken = .looseBorderWidth(child, contentWidth, containing) + .horizontalMargins(child, contentWidth)

                // One that is below the line keeps there those that follow it.
                var waits = false
                for other in below where not .styles[.boxes[other].style].isOutOfFlow()
                {
                    waits = true
                }

                if waits or hasWords and (pen + taken > band.right + 0.5 or .clearY(y, style.clearLeft, style.clearRight) > y)
                {
                    below.add(child)
                    continue
                }

                .placeFloat(child, contentX, y, contentWidth, containing)
                let narrowed = .lineBand(contentX, contentWidth, y)
                let shift    = narrowed.left - band.left
                for at in lineStart until index
                {
                    .boxes[box].items[at].x += shift
                }

                pen  += shift
                band = narrowed
                continue
            }

            if kind == .Atomic and .boxes[box].items[index].box != HtmlNoNode
            {
                let child = .boxes[box].items[index].box
                .layoutBlockBox(child, 0, 0, contentWidth, containing, flexBorderWidth: .looseBorderWidth(child, contentWidth, containing))
                let margins = .atomicMargins(box, child)
                .boxes[box].items[index].width = .boxes[child].rect.width + margins.left + margins.right
            }

            if kind == .OpenInline or kind == .CloseInline
            {
                .measureInlineEdge(ref .boxes[box].items[index], contentWidth)
            }

            if kind == .Tab
            {
                .boxes[box].items[index].width = .tabWidth(box, index, pen - band.left, band.right - pen)
            }

            var width      = .boxes[box].items[index].width
            let itemStyle  = ref .styles[.boxes[box].items[index].style]
            let breakable  = itemStyle.whiteSpace != .NoWrap and itemStyle.whiteSpace != .Pre
            let atLineHead = index == lineStart or not .hasLineContent(box, lineStart, index)

            // A collapsible space that opens a line is dropped rather than indenting it. A
            // preserved one stays: it is the indentation every line of a code block starts with.
            let keepsHeadSpace = itemStyle.whiteSpace == .Pre or itemStyle.whiteSpace == .PreWrap
            if kind == .Space and atLineHead and not keepsHeadSpace
            {
                // What opens before it stays on the line.
                if index == lineStart
                {
                    lineStart = index + 1
                }

                index += 1
                continue
            }

            // `break-all` fills the line to its edge: the run splits at the last character that
            // fits instead of wrapping whole.
            if kind == .Text and
               breakable and
               not atLineHead and
               itemStyle.wordBreak == .BreakAll and
               pen + width > band.right + 0.5
            {
                if .splitInlineItem(box, index, band.right + 0.5 - pen)
                {
                    width = .boxes[box].items[index].width
                }
            }

            // The start of an element waits for what it holds, and an empty element stays where it is.
            let edge = kind == .OpenInline or kind == .CloseInline and .endsEmptyInline(box, index)
            if kind != .Space and not edge and not atLineHead and pen + width > band.right + 0.5
            {
                // Text glued to what precedes it, like the period after a `code` run, has no
                // break between them: the line breaks at the last opportunity before it. With
                // none on the line, the content overflows rather than splitting a word.
                var breakAt = index
                while breakAt > lineStart and not .canBreakBefore(box, breakAt, lineStart)
                {
                    breakAt -= 1
                }

                // When the start of an element is already past the edge, the line breaks before it rather than after the
                // space that follows it.
                var opening = breakAt
                while opening > lineStart and .boxes[box].items[opening - 1].kind == .Space
                {
                    opening -= 1
                }

                while opening > lineStart and .boxes[box].items[opening - 1].kind == .OpenInline
                {
                    opening -= 1
                }

                var held = opening
                while held > lineStart and .boxes[box].items[held - 1].kind == .CloseInline
                {
                    held -= 1
                }

                if held > lineStart and
                   .boxes[box].items[opening].kind == .OpenInline and
                   .boxes[box].items[opening].x + .boxes[box].items[opening].width > band.right + 0.5 and
                   .boxes[box].items[held - 1].kind == .Atomic
                {
                    breakAt = opening
                }

                if breakAt > lineStart
                {
                    // A break taken at a soft hyphen is where its hyphen becomes visible.
                    index = breakAt
                    if index > lineStart and
                       .boxes[box].items[index - 1].kind == .Text and
                       .boxes[box].items[index - 1].softHyphen
                    {
                        .boxes[box].items[index - 1].hyphenAtBreak = true
                    }

                    y += .finishLine(box, lineStart, index, y, band.left, band.right - band.left, ref open)
                    .placeBelowLine(ref below, contentX, y, contentWidth, containing)
                    lineStart = index
                    band      = .lineBand(contentX, contentWidth, y)
                    pen       = band.left
                    continue
                }
            }

            // A tall line head meets the floats that start beside it, and not only those of the top of its line.
            var headHeight = 1.0_f32
            if kind == .Atomic and index == lineStart and .floats.count > .floatBase
            {
                let extent = .itemExtent(box, index)
                headHeight = Math.max(extent.ascent + extent.descent, 1)
                let first = band.left
                band = .floatBandRange(contentX, contentWidth, y, y + headHeight)
                pen  += band.left - first
            }

            // A line head that cannot fit beside the floats narrowing it slides below them; a
            // head too wide for the full box overflows there like it always has.
            if kind != .Space and index == lineStart and pen + width > band.right + 0.5
            {
                while pen + width > band.right + 0.5 and Math.max(band.right - band.left, 0) < contentWidth - 0.5
                {
                    let drop = .nextFloatBottom(y)
                    if drop <= y
                    {
                        break
                    }

                    y    = drop
                    band = .floatBandRange(contentX, contentWidth, y, y + headHeight)
                    pen  = band.left
                }
            }

            // An unbreakable head wider than the whole line splits at a character boundary when
            // the document allows breaking within words; the tail restarts the fitting on the
            // next line.
            if kind == .Text and
               breakable and
               index == lineStart and
               pen + width > band.right + 0.5 and
               (itemStyle.overflowWrap or itemStyle.wordBreak == .BreakAll)
            {
                if .splitInlineItem(box, index, band.right + 0.5 - pen)
                {
                    width = .boxes[box].items[index].width
                }
            }

            .boxes[box].items[index].x       = pen
            .boxes[box].items[index].visible = kind != .OpenInline and kind != .CloseInline and kind != .OutOfLine
            pen                              += width
            index                            += 1
        }

        if .hasLineContent(box, lineStart, .boxes[box].items.count)
        {
            y += .finishLine(box, lineStart, .boxes[box].items.count, y, band.left, band.right - band.left, ref open)
        }

        .placeBelowLine(ref below, contentX, y, contentWidth, containing)

        return Math.max(y - contentY, 0)
    }

    // Measures what follows the tab at `index`, up to the next tab or forced break: its whole width, or
    // only the part before its first decimal separator when `decimal` is set and one occurs.
    mtd tabFollowWidth(box: u32, index: u64, decimal: bool)->f32
    {
        var width = 0.0_f32
        var next  = index + 1
        while next < .boxes[box].items.count
        {
            let item = ref .boxes[box].items[next]
            if item.kind == .Tab or item.kind == .Break
            {
                break
            }

            if decimal and item.kind == .Text
            {
                let text = .inlineText(item)
                for at in text.count where text[at] == '.' or text[at] == ','
                {
                    return width + .measure(item.style, text[0 until at])
                }
            }

            width += item.width
            next  += 1
        }

        return width
    }

    // The width of the tab at `index` when its line has reached `offset` from the content edge, and `room`
    // is what is left of the line. A tab goes to the first stop of the block's ruler past the pen, or, past the
    // last stop, to the next position of the default grid; the text after it then ends, centers on or aligns on
    // the decimal separator at that stop.
    mtd tabWidth(box: u32, index: u64, offset, room: f32)->f32
    {
        let style    = ref .styles[.boxes[box].style]
        let position = offset - style.tabOrigin
        var stop     = -1.0_f32
        var kind     = HtmlTabKind.Left
        var leader   = HtmlTabLeader.None
        var last     = 0.0_f32
        for at in style.tabStopCount
        {
            let candidate = style.tabStops[at]
            if candidate.kind == .Bar
            {
                continue
            }

            last = Math.max(last, candidate.position)
            if candidate.position > position + 0.01 and (stop < 0 or candidate.position < stop)
            {
                stop   = candidate.position
                kind   = candidate.kind
                leader = candidate.leader
            }
        }

        .boxes[box].items[index].leader = leader

        if stop < 0
        {
            if style.tabSize <= 0
            {
                return 0
            }

            stop = Math.floor(Math.max(position, last) / style.tabSize + 0.0001) * style.tabSize + style.tabSize
            kind = .Left
        }

        var width = stop - position
        switch kind
        {
        case .Right:      width -= .tabFollowWidth(box, index, false)
        case .Center:     width -= .tabFollowWidth(box, index, false) * 0.5
        case .Decimal:    width -= .tabFollowWidth(box, index, true)
        case .Left, .Bar: break
        }

        return Math.clamp(width, 0, Math.max(room, 0))
    }

    // Reports whether the item before `index`, element boundaries aside, is a space or a forced
    // break whose own element lets lines wrap.
    mtd const spaceAllowsBreak(box: u32, index: u64)->bool
    {
        var previous = index
        while previous > 0
        {
            previous -= 1
            let item = ref .boxes[box].items[previous]
            if item.kind == .OpenInline or item.kind == .CloseInline or item.kind == .OutOfLine
            {
                continue
            }

            if item.kind != .Space and item.kind != .Break
            {
                return false
            }

            let style = ref .styles[item.style]
            return style.whiteSpace != .NoWrap and style.whiteSpace != .Pre
        }

        return false
    }

    // Reports whether the element that ends at `index` holds nothing but the edges of other elements and spaces.
    mtd const endsEmptyInline(box: u32, index: u64)->bool
    {
        for back in index
        {
            switch .boxes[box].items[index - 1 - back].kind
            {
            case .OpenInline: return true
            case .Space, .CloseInline, .OutOfLine: break
            case .Text, .Atomic, .Break, .Tab:     return false
            }
        }

        return false
    }

    // Reports whether a line may break just before inline item `index`.
    //
    // A break needs an opportunity: after a space, around an atomic box, inside a word where a
    // soft hyphen or a CJK character offers one. Two runs of different elements that touch, such
    // as a `code` run followed by a period, stay on one line. The line starts at item `lineStart`.
    mtd canBreakBefore(box: u32, index: u64, lineStart = 0_u64)->bool
    {
        // The start of an element goes with what follows it: the line breaks before both.
        var before = index
        while before > lineStart and .boxes[box].items[before - 1].kind == .OutOfLine
        {
            before -= 1
        }

        if before > lineStart and .boxes[box].items[before - 1].kind == .OpenInline
        {
            return false
        }

        // The start of an element is not content: the break opportunity is the one of what follows it. Its end stays
        // with what it holds.
        var next = index
        while next < .boxes[box].items.count and
              (.boxes[box].items[next].kind == .OpenInline or .boxes[box].items[next].kind == .OutOfLine)
        {
            next += 1
        }

        if next >= .boxes[box].items.count
        {
            return false
        }

        let current = ref .boxes[box].items[next]
        if current.kind == .Space or
           current.kind == .Break or
           current.kind == .Tab or
           current.kind == .CloseInline
        {
            return false
        }

        // A space breaks by the rule of the element that holds it, so a `nowrap` run still starts
        // on a new line after an ordinary space; inside the run nothing breaks.
        let currentStyle = ref .styles[current.style]
        if (currentStyle.whiteSpace == .NoWrap or currentStyle.whiteSpace == .Pre) and not .spaceAllowsBreak(box, next)
        {
            return false
        }

        var previous   = index
        var afterSpace = false
        while previous > lineStart
        {
            previous -= 1
            let item = ref .boxes[box].items[previous]
            if item.breakAfter
            {
                return true
            }

            if item.kind == .OpenInline or item.kind == .CloseInline or item.kind == .OutOfLine
            {
                continue
            }

            // A space that would collapse at the start of a line is nothing to break after.
            if item.kind == .Space
            {
                let mode = .styles[item.style].whiteSpace
                if mode == .Pre or mode == .PreWrap
                {
                    return true
                }

                afterSpace = true
                continue
            }

            if afterSpace or
               item.kind == .Tab or
               item.kind == .Break or
               item.kind == .Atomic or
               current.kind == .Atomic
            {
                return true
            }

            // Two text runs of one element are the fragments of a split word.
            if item.node == current.node
            {
                return true
            }

            // Touching runs of different elements break only where a CJK character allows it.
            let last  = .inlineText(item)
            let first = .inlineText(current)
            if not last.count or not first.count
            {
                return true
            }

            let {c: head, eat: _} = Utf8.decodeRune(first)
            var tail = last.count - 1
            while tail > 0 and (last[tail] & 0xC0) == 0x80
            {
                tail -= 1
            }

            let {c: rear, eat: _} = Utf8.decodeRune(last[tail to])
            return HtmlLayout.isCjkBreakable(head) or HtmlLayout.isCjkBreakable(rear)
        }

        // Only element boundaries and spaces precede it: breaking here would leave an empty line.
        return false
    }

    // Re-joins the fragments a previous, narrower layout split, so every layout of this box
    // starts from the items the build produced.
    mtd mergeContinuations(box: u32)
    {
        var hasSplit: bool
        for item in .boxes[box].items where item.continuation
        {
            hasSplit = true
            break
        }

        if not hasSplit
        {
            return
        }

        var write = 0_u64
        for read in .boxes[box].items.count
        {
            if .boxes[box].items[read].continuation and write > 0
            {
                let head = ref .boxes[box].items[write - 1]
                if head.kind == .Text and
                   head.node == .boxes[box].items[read].node and
                   head.style == .boxes[box].items[read].style
                {
                    head.textCount  += .boxes[box].items[read].textCount
                    head.sourceEnd  = .boxes[box].items[read].sourceEnd
                    head.softHyphen = .boxes[box].items[read].softHyphen
                    head.width      = .measure(head.style, .inlineText(head))
                    continue
                }
            }

            if write != read
            {
                .boxes[box].items[write] = .boxes[box].items[read]
            }

            write += 1
        }

        .boxes[box].items.resize(write)
    }

    // Splits one text run so its head fits `room`, inserting the tail right after it as a
    // continuation. Returns false when not even one character fits, where wrapping the whole
    // run is the better answer.
    mtd splitInlineItem(box: u32, index: u64, room: f32)->bool
    {
        if room <= 0
        {
            return false
        }

        let item       = ref .boxes[box].items[index]
        let styleIndex = item.style
        let text       = .inlineText(item)
        if text.count < 2
        {
            return false
        }

        // The longest prefix that fits, keeping at least one character on each side.
        var fit  = 0_u64
        var scan = 0_u64
        while scan < text.count
        {
            let {c: _, eat} = Utf8.decodeRune(text[scan to])
            let next        = scan + eat
            if next >= text.count
            {
                break
            }

            if .measure(styleIndex, text[0 until next]) > room
            {
                break
            }

            fit  = next
            scan = next
        }

        if not fit
        {
            return false
        }

        var tail: HtmlInlineItem = .boxes[box].items[index]
        tail.textStart    += cast(u32, fit)
        tail.textCount    -= cast(u32, fit)
        tail.width        = .measure(styleIndex, .inlineText(ref tail))
        tail.sourceStart  = Math.min(tail.sourceStart + cast(u32, fit), tail.sourceEnd)
        tail.continuation = true

        .boxes[box].items[index].textCount  = cast(u32, fit)
        .boxes[box].items[index].width      = .measure(styleIndex, text[0 until fit])
        .boxes[box].items[index].sourceEnd  = tail.sourceStart
        .boxes[box].items[index].softHyphen = false
        .boxes[box].items.insertAt(index + 1, tail)
        return true
    }
}

// Flexible box, grid, and table layout.
private impl HtmlLayout
{
    // Returns the children that take part in a container's own layout, and queues the ones that
    // do not.
    //
    // A flex, grid or table container has no flow position to offer a box that left it, so its
    // content origin stands in for the static position.
    mtd flowChildren(box: u32, contentX, contentY: f32)->Array!{u32}
    {
        var result: #returntype
        for child in .boxes[box].children
        {
            if .styles[.boxes[child].style].isOutOfFlow()
            {
                .queueOutOfFlow(child, contentX, contentY)
            }
            else
            {
                result.add(child)
            }
        }

        return result
    }

    // Returns where the first of `count` parts of a line starts, and the room to add between them, for `free` room to share.
    // `reverse` says that the line is laid out from its far edge.
    func distribute(kind: HtmlJustify, free: f32, count: u64, reverse = false)->struct { offset: f32, between: f32 }
    {
        let parts = cast(f32, count)
        switch kind
        {
        case .Start, .Stretch: return {0, 0}
        case .End:    return {free, 0}
        case .Center: return {free * 0.5, 0}
        default:      break
        }

        // Parts that overflow have no room between them, and those that would be centered stand at the near edge.
        if free <= 0 or not count
        {
            return {reverse and kind != .SpaceBetween ? free : 0, 0}
        }

        switch kind
        {
        case .SpaceBetween: return {0, count > 1 ? free / (parts - 1) : 0}
        case .SpaceAround:  return {free / parts * 0.5, free / parts}
        default: return {free / (parts + 1), free / (parts + 1)}
        }
    }

    // Returns a length of the style as a border-box size along one axis, or -1 when it says nothing.
    mtd const writtenSize(length: HtmlLength, box: u32, extra, basis: f32, hasBasis: bool)->f32
    {
        if length.isAuto() or
           length.isNone() or
           length.isIntrinsic() or
           not length.isDefinite(.pool, hasBasis)
        {
            return -1
        }

        let index = .boxes[box].style
        let value = length.resolve(.pool, .lengthContext(index, basis, hasBasis), 0)
        return Math.max(.styles[index].boxSizing == .BorderBox ? value : value + extra, extra)
    }

    // Lays a flex item out at a border width with the height its own style gives it, unless that is already known.
    mtd measureFlexItem(box: u32, width, contentWidth: f32, containing: HtmlContainingBlock)
    {
        let basis = HtmlContainingBlock{contentWidth, containing.height, containing.hasHeight}
        let known = ref .boxes[box]
        if known.hasMeasured and known.measuredWidth == width and known.measuredBasis == basis
        {
            return
        }

        .layoutBlockBox(box, 0, 0, contentWidth, containing, flexBorderWidth: width)
        let target = ref .boxes[box]
        target.hasMeasured     = true
        target.measuredWidth   = width
        target.measuredBasis   = basis
        target.measuredHeight  = target.rect.height
        target.measuredContent = target.scrollHeight + target.rect.height - target.content.height
    }

    // Returns how a flex item is aligned across its line. An automatic margin takes the free room before any alignment.
    mtd const flexAlign(box, child: u32)->HtmlAlign
    {
        let style = ref .styles[.boxes[child].style]
        return style.hasAlignSelf ? style.alignSelf : .styles[.boxes[box].style].alignItems
    }

    // Reports whether an item takes the whole cross size of its line.
    mtd const stretches(box, child: u32, row: bool)->bool
    {
        let style = ref .styles[.boxes[child].style]
        return .flexAlign(box, child) == .Stretch and
               (row ? style.height : style.width).isAuto() and
               not (row ? style.margin.top : style.margin.left).isAuto() and
               not (row ? style.margin.bottom : style.margin.right).isAuto()
    }

    // Returns the width under which an item of a row does not shrink: the one its style says, or else its content, unless it
    // can clip it.
    mtd const leastItemWidth(child: u32, content, extra, basis: f32)->f32
    {
        let style = ref .styles[.boxes[child].style]
        let least = .writtenSize(style.minWidth, child, extra, basis, true)
        if least >= 0
        {
            return least
        }

        if style.overflowX != .Visible
        {
            return extra
        }

        var result = content
        for length in [style.width, style.maxWidth]
        {
            let bound = .writtenSize(length, child, extra, basis, true)
            result = bound >= 0 ? Math.min(result, bound) : result
        }

        return result
    }

    // Measures the content of an item of a row. An image that takes the whole height of its line keeps its proportions.
    mtd itemContentWidths(box, child: u32, extra, contentWidth: f32, containing: HtmlContainingBlock)->HtmlIntrinsicWidths
    {
        if .boxes[child].kind != .Replaced
        {
            // The content is measured with percentages that count for nothing, and drawn with their real value.
            let measured = .contentWidths(child)
            let drift    = extra - .horizontalExtra(child, 0)
            return {measured.min + drift, measured.max + drift}
        }

        let index = .boxes[child].style
        let style = ref .styles[index]
        .boxes[child].heightBasis = containing.hasHeight ? containing.height : -1
        let size  = .replacedSize(child, contentWidth)
        var width = size.x
        if containing.hasHeight and
           size.y > 0 and
           style.width.isAuto() and
           .styles[.boxes[box].style].flexWrap == .NoWrap and
           .stretches(box, child, true)
        {
            let margins = .resolveLength(style.margin.top, index, contentWidth) + .resolveLength(style.margin.bottom, index, contentWidth)
            let extraY  = .verticalExtra(child, contentWidth)
            width = .clampHeight(Math.max(containing.height - margins - extraY, 0), style, index, containing, extraY) * size.x / size.y
            return {width + extra, width + extra}
        }

        return {.replacedSize(child, contentWidth, ownWidth: false).x + extra, width + extra}
    }

    // Reads what one item of a flex container asks for along the main axis. In a column, that also settles its width.
    mtd flexItem(box, child: u32, contentWidth: f32, containing: HtmlContainingBlock, row: bool)->HtmlFlexItem
    {
        var item: HtmlFlexItem
        let index = .boxes[child].style
        let style = ref .styles[index]
        item.box   = child
        item.extra = row ? .horizontalExtra(child, contentWidth) : .verticalExtra(child, contentWidth)

        var written, content, least, most: f32
        let basis    = row ? contentWidth : containing.height
        let hasBasis = row or containing.hasHeight
        if row
        {
            let measured = .itemContentWidths(box, child, item.extra, contentWidth, containing)
            item.margins = .horizontalMargins(child, contentWidth)
            written      = .writtenSize(style.width, child, item.extra, basis, true)
            least        = .leastItemWidth(child, measured.min, item.extra, contentWidth)
            most         = .writtenSize(style.maxWidth, child, item.extra, basis, true)
            content      = measured.max
            if style.width.isIntrinsic()
            {
                written = style.width.kind == .MinContent ? measured.min : content
            }
        }
        else
        {
            // An item of a container that wraps does not know the width of its line yet.
            let fills   = .styles[.boxes[box].style].flexWrap == .NoWrap and .stretches(box, child, false)
            let margins = .horizontalMargins(child, contentWidth)
            let auto    = style.width.isAuto() or style.width.isNone()
            let room    = auto and not fills ? .shrinkToFit(child, contentWidth) : contentWidth
            item.cross = fills ?
                         .clampWidth(Math.max(room - margins, 0), style, index, contentWidth, .horizontalExtra(child, contentWidth)) :
                         .blockBorderWidth(child, room - margins, contentWidth)
            .measureFlexItem(child, item.cross, contentWidth, containing)
            content      = .boxes[child].measuredContent
            item.margins = .resolveLength(style.margin.top, index, contentWidth) + .resolveLength(style.margin.bottom, index, contentWidth)
            written      = .writtenSize(style.height, child, item.extra, basis, hasBasis)
            least        = .writtenSize(style.minHeight, child, item.extra, basis, hasBasis)
            most         = .writtenSize(style.maxHeight, child, item.extra, basis, hasBasis)
            if least < 0
            {
                least = style.overflowY != .Visible ? item.extra : written >= 0 ? Math.min(written, content) : content
                least = most >= 0 ? Math.min(least, most) : least
            }
        }

        // A basis that is a share of an unknown height is the one of the content.
        item.base = .writtenSize(style.flexBasis, child, item.extra, basis, hasBasis)
        if item.base < 0
        {
            item.base = written >= 0 and style.flexBasis.isAuto() ? written : content
        }

        item.least = least
        item.most  = Math.max(most >= 0 ? most : Swag.F32.Max, least)
        item.size  = Math.clamp(item.base, item.least, item.most)
        return item
    }

    // Shares the free space of one line between its items, by their grow or shrink factors and within their limits.
    mtd const resolveFlexLine(items: [..] HtmlFlexItem, mainSize, gaps: f32)
    {
        var taken = gaps
        for item in items
        {
            taken += item.size + item.margins
        }

        // An item without a factor, or one that its limits already push the other way, keeps its size.
        let grows = taken < mainSize
        for ref item in items
        {
            let style  = ref .styles[.boxes[item.box].style]
            let factor = grows ? style.flexGrow : style.flexShrink
            item.settled = factor <= 0 or (grows ? item.base > item.size : item.base < item.size)
        }

        var initial    = 0.0_f32
        var hasInitial = false
        for
        {
            var free    = mainSize - gaps
            var factors = 0.0_f32
            var weights = 0.0_f32
            for item in items
            {
                free -= (item.settled ? item.size : item.base) + item.margins
                if not item.settled
                {
                    let style = ref .styles[.boxes[item.box].style]
                    factors += grows ? style.flexGrow : style.flexShrink
                    weights += style.flexShrink * (item.base - item.extra)
                }
            }

            if not hasInitial
            {
                initial    = free
                hasInitial = true
            }

            if factors <= 0
            {
                return
            }

            // Factors that do not reach one leave a part of the space alone.
            if factors < 1 and Math.abs(initial * factors) < Math.abs(free)
            {
                free = initial * factors
            }

            var violation = 0.0_f32
            for ref item in items where not item.settled
            {
                let style  = ref .styles[.boxes[item.box].style]
                var wanted = item.base
                if grows
                {
                    wanted += free * style.flexGrow / factors
                }
                else if weights > 0
                {
                    wanted += free * style.flexShrink * (item.base - item.extra) / weights
                }

                item.size = Math.clamp(Math.max(wanted, item.extra), item.least, item.most)
                violation += item.size - wanted
            }

            // The items whose limit won keep it, and the others share again.
            for ref item in items where not item.settled
            {
                let style  = ref .styles[.boxes[item.box].style]
                let wanted = grows ?
                             item.base + free * style.flexGrow / factors :
                             item.base + (weights > 0 ? free * style.flexShrink * (item.base - item.extra) / weights : 0)
                item.settled = violation == 0 or (violation > 0 ? item.size > wanted : item.size < wanted)
            }
        }
    }

    // Lays a flex container out, and returns the height of its content. `usedHeight` is the one that a minimum or a maximum
    // gave to a container without a height of its own, or -1.
    mtd layoutFlex(box: u32, contentX, contentY, contentWidth: f32, containing: HtmlContainingBlock, usedHeight: f32)->f32
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        let children   = .flowChildren(box, contentX, contentY)
        if children.isEmpty()
        {
            return 0
        }

        let height      = containing.hasHeight ? containing.height : usedHeight
        let row         = style.flexDirection == .Row or style.flexDirection == .RowReverse
        let mainReverse = style.flexDirection == .ColumnReverse or (row and (style.flexDirection == .RowReverse) != style.rightToLeft)
        let columnGap   = .resolveLength(style.columnGap, styleIndex, contentWidth)
        let rowGap      = .resolveLength(style.rowGap, styleIndex, Math.max(height, 0))
        let mainGap     = row ? columnGap : rowGap
        let crossGap    = row ? rowGap : columnGap
        let mainSize    = row ? contentWidth : height

        var items:   Array!{HtmlFlexItem}
        var ordered: bool
        for child in children
        {
            items.add(.flexItem(box, child, contentWidth, containing, row))
            ordered = ordered or .styles[.boxes[child].style].order != 0
        }

        // Items of one order keep the order of the document.
        if ordered
        {
            for at in 1 until items.count
            {
                var place = at
                while place > 0 and .styles[.boxes[items[place - 1].box].style].order > .styles[.boxes[items[place].box].style].order
                {
                    swap(ref items[place - 1], ref items[place])
                    place -= 1
                }
            }
        }

        var lines: Array!{HtmlFlexLine}
        var longest = -Swag.F32.Max
        var start   = 0_u64
        while start < items.count
        {
            var end   = start
            var total = 0.0_f32
            while end < items.count
            {
                let next = total + items[end].size + items[end].margins + (end > start ? mainGap : 0)
                if style.flexWrap != .NoWrap and
                   end > start and
                   mainSize >= 0 and
                   next > mainSize + 0.01
                {
                    break
                }

                total = next
                end   += 1
            }

            longest = Math.max(longest, total)
            lines.add({start, end, 0, 0})
            start = end
        }

        for ref line in lines
        {
            let own = items.toSlice()[line.first until line.last]
            if mainSize >= 0
            {
                .resolveFlexLine(own, mainSize, mainGap * cast(f32, own.count - 1))
            }

            .measureFlexLine(box, line, own, contentWidth, containing, row)
        }

        // The content takes what its lines ask for, whatever the container gives them.
        var natural = crossGap * cast(f32, lines.count - 1)
        for line in lines
        {
            natural += line.cross
        }

        // A container that does not wrap gives its whole cross size to its only line.
        let crossSize = row ? height : contentWidth
        if style.flexWrap == .NoWrap and crossSize >= 0
        {
            lines[0].cross = crossSize
        }

        var crossTotal = crossGap * cast(f32, lines.count - 1)
        for line in lines
        {
            crossTotal += line.cross
        }

        let crossRoom = crossSize >= 0 ? crossSize : crossTotal
        let crossFree = crossRoom - crossTotal
        if style.alignContent == .Stretch and crossFree > 0
        {
            for ref line in lines
            {
                line.cross += crossFree / cast(f32, lines.count)
            }
        }

        let spread   = HtmlLayout.distribute(style.alignContent, crossFree, lines.count, style.flexWrap == .WrapReverse)
        let mainRoom = mainSize >= 0 ? mainSize : longest
        var crossPen = spread.offset
        for ref line in lines
        {
            let crossStart = style.flexWrap == .WrapReverse ? crossRoom - crossPen - line.cross : crossPen
            let own        = items.toSlice()[line.first until line.last]
            .placeFlexLine(box, line, own, contentX, contentY, crossStart, contentWidth, mainRoom, mainGap, mainReverse, containing)
            crossPen += line.cross + spread.between + crossGap
        }

        return row ? natural : longest
    }

    // Gives the items of one line their cross size, and the line the one that holds them all.
    mtd measureFlexLine(box: u32, line: *HtmlFlexLine, items: [..] HtmlFlexItem, contentWidth: f32, containing: HtmlContainingBlock, row: bool)
    {
        var above   = 0.0_f32
        var below   = 0.0_f32
        var aligned = false
        for ref item in items
        {
            let index = .boxes[item.box].style
            let style = ref .styles[index]
            if not row
            {
                line.cross = Math.max(line.cross, item.cross + .horizontalMargins(item.box, contentWidth))
                continue
            }

            .measureFlexItem(item.box, item.size, contentWidth, containing)
            item.cross = .boxes[item.box].measuredHeight
            let top    = .resolveLength(style.margin.top, index, contentWidth)
            let bottom = .resolveLength(style.margin.bottom, index, contentWidth)
            if .flexAlign(box, item.box) == .Baseline and
               not style.margin.top.isAuto() and
               not style.margin.bottom.isAuto()
            {
                .layoutBlockBox(item.box, 0, 0, contentWidth, containing, flexBorderWidth: item.size)
                let baseline = .firstBaseline(item.box)
                item.baseline = baseline.has ? baseline.value : item.cross

                // What scrolls out of an item does not align it.
                if style.overflowY != .Visible
                {
                    item.baseline = Math.clamp(item.baseline, 0, item.cross)
                }

                item.baseline += top
                let under = top + item.cross + bottom - item.baseline
                above   = aligned ? Math.max(above, item.baseline) : item.baseline
                below   = aligned ? Math.max(below, under) : under
                aligned = true
            }
            else
            {
                line.cross = Math.max(line.cross, top + item.cross + bottom)
            }
        }

        line.baseline = above
        line.cross    = Math.max(line.cross, above + below)
    }

    // Lays the items of one line out where the free room of both axes puts them.
    mtd placeFlexLine(box: u32, line: *const HtmlFlexLine, items: [..] const HtmlFlexItem, contentX, contentY, crossStart, contentWidth, mainRoom, mainGap: f32, reverse: bool, containing: HtmlContainingBlock)
    {
        let style = ref .styles[.boxes[box].style]
        let row   = style.flexDirection == .Row or style.flexDirection == .RowReverse
        var free  = mainRoom - mainGap * cast(f32, items.count - 1)
        var autos = 0_u32
        for item in items
        {
            let margin = ref .styles[.boxes[item.box].style].margin
            free  -= item.size + item.margins
            autos += (row ? margin.left : margin.top).isAuto() ? 1 : 0
            autos += (row ? margin.right : margin.bottom).isAuto() ? 1 : 0
        }

        // The automatic margins of a line take its free room before any distribution does, which is how
        // `margin-left: auto` pushes an item against the far edge.
        var share = 0.0_f32
        if autos and free > 0
        {
            share = free / cast(f32, autos)
            free  = 0
        }

        let spread = HtmlLayout.distribute(style.justifyContent, free, items.count, reverse)
        var pen    = spread.offset
        for item in items
        {
            let child  = item.box
            let index  = .boxes[child].style
            let margin = ref .styles[index].margin
            let left   = margin.left.isAuto() and row ? share : .resolveLength(margin.left, index, contentWidth)
            let right  = margin.right.isAuto() and row ? share : .resolveLength(margin.right, index, contentWidth)
            let top    = margin.top.isAuto() and not row ? share : .resolveLength(margin.top, index, contentWidth)
            let bottom = margin.bottom.isAuto() and not row ? share : .resolveLength(margin.bottom, index, contentWidth)

            let before   = row ? left : top
            let outer    = item.size + (row ? left + right : top + bottom)
            let mainPos  = (reverse ? mainRoom - pen - outer : pen) + before
            let crossOwn = row ? top + bottom : left + right
            let align    = .flexAlign(box, child)
            let autoA    = (row ? margin.top : margin.left).isAuto()
            let autoB    = (row ? margin.bottom : margin.right).isAuto()

            // A stretched item takes the size of its line, within its own limits.
            var cross     = item.cross
            let stretched = .stretches(box, child, row)
            if stretched and row
            {
                let extra = .verticalExtra(child, contentWidth)
                cross = .clampHeight(Math.max(line.cross - crossOwn - extra, 0), ref .styles[index], index, containing, extra) + extra
            }
            else if stretched
            {
                cross = .clampWidth(Math.max(line.cross - crossOwn, 0), ref .styles[index], index, contentWidth, .horizontalExtra(child, contentWidth))
            }

            let room     = line.cross - cross - crossOwn
            let fromEnd  = style.flexWrap == .WrapReverse
            var crossPos = row ? top : left
            if autoA or autoB
            {
                if room > 0
                {
                    crossPos += autoA and autoB ? room * 0.5 : autoA ? room : 0
                }
            }
            else
            {
                switch align
                {
                case .Center:          crossPos += room * 0.5
                case .End:             crossPos += fromEnd ? 0 : room
                case .Start, .Stretch: crossPos += fromEnd ? room : 0
                case .Baseline:        crossPos += row ? line.baseline - item.baseline : 0
                }
            }

            let x = contentX + (row ? mainPos : crossStart + crossPos)
            let y = contentY + (row ? crossStart + crossPos : mainPos)
            if row
            {
                .layoutBlockBox(child, x, y, contentWidth, containing, flexBorderWidth: item.size, usedBorderHeight: stretched ? cross : -1)
            }
            else
            {
                // The height is known to the content of an item when the container has one, or when it is not the natural one.
                let given = containing.hasHeight or
                            cross != item.cross or
                            item.size != .boxes[child].measuredHeight
                .layoutBlockBox(child, x, y, contentWidth, containing, flexBorderWidth: cross, usedBorderHeight: given ? item.size : -1)
            }

            pen += outer + spread.between + mainGap
        }
    }

    // Lays a grid container out over the columns its template declares.
    mtd layoutGrid(box: u32, contentX, contentY, contentWidth: f32, containing: HtmlContainingBlock)->f32
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        let items      = .flowChildren(box, contentX, contentY)
        if items.isEmpty() and style.gridTemplate == HtmlNoNode
        {
            return 0
        }

        let columnGap = .resolveLength(style.columnGap, styleIndex, contentWidth)
        let rowGap    = .resolveLength(style.rowGap, styleIndex, contentWidth)
        if style.gridTemplate != HtmlNoNode
        {
            return .layoutNamedGrid(box, items.toSlice(), contentX, contentY, contentWidth, columnGap, rowGap, containing)
        }

        var widths:    Array!{f32}
        var fractions: Array!{f32}
        var fixed = 0.0_f32
        var flex  = 0.0_f32
        for index in style.gridColumnCount
        {
            let track = ref .pool.gridTracks[style.gridColumnFirst + index]
            if track.maximum.kind == .Fraction and track.maximum.value > 0
            {
                widths.add(0)
                fractions.add(track.maximum.value)
                flex += track.maximum.value
            }
            else
            {
                widths.add(track.legacyWidth)
                fractions.add(0)
                fixed += track.legacyWidth
            }
        }

        if widths.isEmpty()
        {
            widths.add(contentWidth)
            fractions.add(0)
        }

        let gaps = columnGap * cast(f32, (not widths.isEmpty() ? widths.count - 1 : 0))
        let free = Math.max(contentWidth - fixed - gaps, 0)
        if flex > 0
        {
            for index in widths.count where fractions[index] > 0
            {
                widths[index] = free * fractions[index] / flex
            }
        }

        var y     = contentY
        var index = 0_u64
        while index < items.count
        {
            var x      = contentX
            var height = 0.0_f32
            var column = 0_u64
            while column < widths.count and index < items.count
            {
                .layoutBlockBox(items[index], x, y, widths[column], containing)
                height = Math.max(height, .boxes[items[index]].rect.height)
                x      += widths[column] + columnGap
                column += 1
                index  += 1
            }

            y += height
            if index < items.count
            {
                y += rowGap
            }
        }

        return Math.max(y - contentY, 0)
    }

    // Reserves explicitly placed areas before filling unoccupied cells in row order.
    mtd namedGridPlacements(items: [..] const u32, template: *const HtmlGridTemplate, columns: u64)->Array!{HtmlGridPlacement}
    {
        var result:   #returntype
        var occupied: Array!{bool}
        occupied.resize(template.rows * columns)
        var names: HashTable!{u32, u64}
        for area, index in template.areas
        {
            names.add(area.name, index)
        }

        for child in items
        {
            let style = ref .styles[.boxes[child].style]
            let entry = names.tryFind(style.gridArea)
            if not entry
            {
                result.add(HtmlGridPlacement{box: child})
                continue
            }

            let area = ref template.areas[entry.value]
            result.add(HtmlGridPlacement{child, area.top, area.left, area.bottom, area.right})
            for row in area.top until area.bottom
            {
                for column in area.left until area.right
                {
                    occupied[row * columns + column] = true
                }
            }
        }

        var cursor = 0_u64
        for ref place in result where not place.bottom
        {
            while cursor < occupied.count and occupied[cursor]
            {
                cursor += 1
            }

            place.top    = cursor / columns
            place.left   = cursor % columns
            place.bottom = place.top + 1
            place.right  = place.left + 1
            cursor       += 1
        }

        return result
    }

    // Resolves fixed, content-sized, and fractional tracks for area placement.
    mtd namedGridWidths(placements: [..] const HtmlGridPlacement, columns: u64, styleIndex: u32, basis, gap: f32)->Array!{f32}
    {
        let style = ref .styles[styleIndex]
        var minContent: Array!{f32}
        var maxContent: Array!{f32}
        minContent.resize(columns)
        maxContent.resize(columns)
        for place in placements where place.right == place.left + 1
        {
            let measure = .intrinsicWidths(place.box)
            minContent[place.left] = Math.max(minContent[place.left], measure.min)
            maxContent[place.left] = Math.max(maxContent[place.left], measure.max)
        }

        var widths:    #returntype
        var limits:    Array!{f32}
        var fractions: Array!{f32}
        var stretch:   Array!{u64}
        var free      = basis - gap * cast(f32, columns - 1)
        var flex      = 0.0_f32
        var flexFloor = 0.0_f32
        for column in columns
        {
            var track: HtmlGridTrack
            if column < style.gridColumnCount
            {
                track = .pool.gridTracks[style.gridColumnFirst + column]
            }

            let min   = namedGridBreadth(track.minimum, minContent[column], maxContent[column], intrinsicAutoMin: true)
            let max   = namedGridBreadth(track.maximum, minContent[column], maxContent[column], intrinsicAutoMin: false)
            let floor = Math.max(.resolveLength(track.minimum, styleIndex, basis, min), 0)
            if track.maximum.kind == .Fraction and track.maximum.value > 0
            {
                widths.add(floor)
                limits.add(floor)
                fractions.add(track.maximum.value)
                flex      += track.maximum.value
                flexFloor += floor
                continue
            }

            widths.add(floor)
            limits.add(Math.max(.resolveLength(track.maximum, styleIndex, basis, max), floor))
            fractions.add(0)
            free -= floor
            if track.maximum.isAuto()
            {
                stretch.add(column)
            }
        }

        // Grow bounded tracks toward their preferred size while preserving flexible minima.
        while free > flexFloor
        {
            var growing = 0_u64
            for limit, index in limits where limit > widths[index]
            {
                growing += 1
            }

            if not growing
            {
                break
            }

            let share  = (free - flexFloor) / cast(f32, growing)
            var growth = 0.0_f32
            for limit, index in limits where limit > widths[index]
            {
                let width = Math.min(widths[index] + share, limit)
                growth        += width - widths[index]
                widths[index] = width
            }

            if not growth or free - growth == free
            {
                break
            }

            free -= growth
        }

        while flex > 0
        {
            let unit   = Math.max(free, 0) / Math.max(flex, 1)
            var frozen = false
            for fraction, index in fractions where fraction > 0 and widths[index] > fraction * unit
            {
                free   -= widths[index]
                flex   -= fraction
                fractions[index] = 0
                frozen = true
            }

            if not frozen
            {
                for fraction, index in fractions where fraction > 0
                {
                    widths[index] = fraction * unit
                }

                break
            }
        }

        if stretch.count
        {
            var extra = basis - gap * cast(f32, columns - 1)
            for width in widths
            {
                extra -= width
            }

            if extra > 0
            {
                for column in stretch
                {
                    widths[column] += extra / cast(f32, stretch.count)
                }
            }
        }

        return widths
    }

    mtd layoutNamedGrid(box: u32, items: [..] const u32, contentX, contentY, contentWidth, columnGap, rowGap: f32, containing: HtmlContainingBlock)->f32
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        let template   = ref .pool.gridTemplates[style.gridTemplate]
        let columns    = Math.max(template.columns, cast(u64, style.gridColumnCount))
        let placements = .namedGridPlacements(items, template, columns)
        let widths     = .namedGridWidths(placements.toSlice(), columns, styleIndex, contentWidth, columnGap)
        let x          = namedGridOffsets(widths.toSlice(), columnGap)

        var rowCount = Math.max(template.rows, cast(u64, style.gridRowCount))
        for place in placements
        {
            rowCount = Math.max(place.bottom, rowCount)
        }

        var heights: Array!{f32}
        var fixed:   Array!{bool}
        heights.resize(rowCount)
        fixed.resize(rowCount)
        let length = .lengthContext(styleIndex, 0, false)
        for row in style.gridRowCount
        {
            let track = ref .pool.gridTracks[style.gridRowFirst + row]
            fixed[row] = track.maximum.isDefinite(.pool, false)
            let floor = track.minimum.resolve(.pool, length)
            heights[row] = Math.max(track.maximum.resolve(.pool, length), floor)
        }

        for place in placements
        {
            let width = x[place.right] - x[place.left] - columnGap
            let left  = style.rightToLeft ? contentWidth - x[place.right] + columnGap : x[place.left]
            .layoutBlockBox(place.box, contentX + left, contentY, width, containing)
            if place.bottom == place.top + 1 and not fixed[place.top]
            {
                heights[place.top] = Math.max(heights[place.top], .boxes[place.box].rect.height)
            }
        }

        for place in placements where place.bottom > place.top + 1
        {
            var extra = .boxes[place.box].rect.height - cast(f32, place.bottom - place.top - 1) * rowGap
            var grow  = 0_u64
            for row in place.top until place.bottom
            {
                extra -= heights[row]
                grow  += fixed[row] ? 0 : 1
            }

            if extra > 0 and grow
            {
                for row in place.top until place.bottom where not fixed[row]
                {
                    heights[row] += extra / cast(f32, grow)
                }
            }
        }

        let y = namedGridOffsets(heights.toSlice(), rowGap)
        for place in placements
        {
            .translate(place.box, 0, y[place.top])
        }

        return Math.max(y[rowCount] - rowGap, 0)
    }

    mtd const tableColumnSpan(cell: u32)->u64
    {
        let node = .boxes[cell].node
        if node == HtmlNoNode
        {
            return 1
        }

        let value = catch StrConv.toU64(.document.attribute(node, "colspan")) { return 1 }
        return Math.clamp(value, 1_u64, HtmlTableColumnLimit)
    }

    // The rows a cell asks to span. Zero asks for the rest of its row group, which the caller bounds.
    mtd const tableRowSpan(cell: u32)->u64
    {
        let node = .boxes[cell].node
        if node == HtmlNoNode
        {
            return 1
        }

        let value = catch StrConv.toU64(.document.attribute(node, "rowspan")) { return 1 }
        return value ? Math.min(value, HtmlTableRowSpanLimit) : HtmlTableRowSpanLimit
    }

    // For each row of a table, the index following the last row of its group. Flattening keeps the
    // document parents, so neighbouring rows share a group exactly when they share a parent.
    mtd const tableRowGroupEnds(rows: [..] const u32)->Array!{u64}
    {
        var parents: Array!{u32}
        for row in rows where .boxes[row].kind == .TableRow
        {
            let node = .boxes[row].node
            parents.add(node == HtmlNoNode ? HtmlNoNode : .document.constNode(node).parent)
        }

        var result: #returntype
        result.resize(parents.count)
        var end   = parents.count
        var index = parents.count
        while index
        {
            index -= 1
            if index + 1 < parents.count and parents[index] != parents[index + 1]
            {
                end = index + 1
            }

            result[index] = end
        }

        return result
    }

    mtd appendTableColumn(hints: *Array!{HtmlLength}, node: u32, width: HtmlLength, count: u64)
    {
        let parsed = catch StrConv.toU64(.document.attribute(node, "span")) orelse 1_u64
        let span   = Math.min(Math.max(parsed, 1), count - hints.count)
        let hint   = Math.isFinite(width.value) ? width : HtmlLength{}
        for _ in span
        {
            hints.add(hint)
        }
    }

    // Columns contribute sizing metadata in document order. A group can supply its own
    // span or a default width for the columns it contains.
    mtd tableColumnHints(box: u32, count: u64)->Array!{HtmlLength}
    {
        var result: #returntype
        let table = .boxes[box].node
        if table != HtmlNoNode
        {
            for node in .document.children(table)
            {
                let tag = .document.constNode(node).tag
                if result.count >= count or (tag != .Col and tag != .ColGroup)
                {
                    continue
                }

                let style = ref .styles[.styleIndexOf(node)]
                if style.display != .TableColumnGroup
                {
                    continue
                }

                if tag == .Col
                {
                    .appendTableColumn(ref result, node, style.width, count)
                    continue
                }

                var hasColumns = false
                for child in .document.children(node) where .document.constNode(child).tag == .Col
                {
                    hasColumns = true
                    let column = ref .styles[.styleIndexOf(child)]
                    if column.display == .TableColumnGroup
                    {
                        let width = column.width.isAuto() or column.width.isNone() ? style.width : column.width
                        .appendTableColumn(ref result, child, width, count)
                    }
                }

                if not hasColumns
                {
                    .appendTableColumn(ref result, node, style.width, count)
                }
            }
        }

        result.resize(count)
        return result
    }

    // Lays a table out using its column hints and the intrinsic sizes of its cells.
    mtd layoutTable(box: u32, contentX, contentY, contentWidth: f32, containing: HtmlContainingBlock)->f32
    {
        let rows = .flowChildren(box, contentX, contentY)
        if rows.isEmpty()
        {
            return 0
        }

        var columns   = 0_u64
        let groupEnds = .tableRowGroupEnds(rows.toSlice())

        var placements:   Array!{HtmlTableCellPlacement}
        var occupiedRows: Array!{u64}
        occupiedRows.resize(HtmlTableColumnLimit)
        var rowIndex = 0_u64
        for row in rows where .boxes[row].kind == .TableRow
        {
            var overflowColumnCount = 0_u64
            for cell in .boxes[row].children
            {
                let columnSpan = .tableColumnSpan(cell)
                var column     = 0_u64
                var found      = false
                var overflowed = false
                var overflowColumnOffset = 0_u64
                while column + columnSpan <= HtmlTableColumnLimit and not found
                {
                    var overlaps = false
                    for offset in 0 until columnSpan
                    {
                        if occupiedRows[column + offset]
                        {
                            overlaps = true
                        }
                    }

                    if overlaps
                    {
                        column += 1
                    }
                    else
                    {
                        found = true
                    }
                }

                if not found
                {
                    column               = HtmlTableColumnLimit - columnSpan
                    overflowed           = true
                    overflowColumnOffset = overflowColumnCount
                    overflowColumnCount  += columnSpan
                }

                // Cells without a free slot overlap each other, so only a short span of theirs stays bounded.
                let span    = Math.min(columnSpan, HtmlTableColumnLimit - column)
                let rowSpan = Math.min(.tableRowSpan(cell), Math.min(overflowed ? 64 : HtmlTableRowSpanLimit, groupEnds[rowIndex] - rowIndex))
                placements.add(HtmlTableCellPlacement{cell, rowIndex, column, span, rowSpan, overflowed, overflowColumnOffset})
                for offset in 0 until span
                {
                    occupiedRows[column + offset] = Math.max(occupiedRows[column + offset], rowSpan)
                }

                columns = Math.max(columns, column + span)
            }

            for index in HtmlTableColumnLimit where occupiedRows[index] > 0
            {
                occupiedRows[index] -= 1
            }

            rowIndex += 1
        }

        if not columns
        {
            return .layoutBlockChildren(box, contentX, contentY, contentWidth, containing)
        }

        var minimums: Array!{f32}
        var maximums: Array!{f32}
        minimums.resize(columns)
        maximums.resize(columns)

        let hints      = .tableColumnHints(box, columns)
        let tableStyle = ref .styles[.boxes[box].style]
        let fixed      = tableStyle.tableFixed and not tableStyle.width.isAuto() and not tableStyle.width.isNone()
        for index in columns where hints[index].kind == .Pixels
        {
            minimums[index] = Math.max(hints[index].value, 0)
            maximums[index] = minimums[index]
        }

        if fixed
        {
            // The columns without a width share what the others leave.
            var free  = contentWidth
            var autos = 0_u64
            for index in columns
            {
                switch hints[index].kind
                {
                case .Pixels:  free -= minimums[index]
                case .Percent: free -= contentWidth * Math.max(hints[index].value, 0)
                default:       autos += 1
                }
            }

            for index in columns where hints[index].kind != .Pixels and hints[index].kind != .Percent
            {
                minimums[index] = Math.max(free, 0) / cast(f32, autos)
                maximums[index] = minimums[index]
            }
        }

        var placementIndex = 0_u64
        for row in rows where .boxes[row].kind == .TableRow
        {
            for cell in .boxes[row].children
            {
                let placement      = placements[placementIndex]
                let column         = placement.column
                let span           = placement.columnSpan
                let intrinsic      = fixed ? HtmlIntrinsicWidths{} : .intrinsicWidths(cell)
                var currentMinimum = 0.0_f32
                var currentMaximum = 0.0_f32
                for offset in 0 until span
                {
                    currentMinimum += minimums[column + offset]
                    currentMaximum += maximums[column + offset]
                }

                let minimumShare = Math.max(intrinsic.min - currentMinimum, 0) / cast(f32, span)
                let maximumShare = Math.max(intrinsic.max - currentMaximum, 0) / cast(f32, span)
                for offset in 0 until span
                {
                    minimums[column + offset] += minimumShare
                    maximums[column + offset] += maximumShare
                    maximums[column + offset] = Math.max(maximums[column + offset], minimums[column + offset])
                }

                placementIndex += 1
            }
        }

        let available    = cast(f64, contentWidth)
        var floor        = 0.0_f32
        var percentCount = 0_u64
        var percentNeed  = 0.0_f64
        for index in columns
        {
            floor += minimums[index]
            if hints[index].kind == .Percent and hints[index].value > 0
            {
                percentCount += 1
                percentNeed  += Math.max(cast(f64, hints[index].value) * available - cast(f64, minimums[index]), 0)
            }
        }

        // Percentage hints draw from the space above all the columns' intrinsic floors.
        // Oversubscribed percentages share that space instead of forcing an avoidable overflow.
        if percentCount
        {
            let scale = percentNeed > 0 ? Math.min(Math.max(available - cast(f64, floor), 0) / percentNeed, 1) : 0
            for index in columns where hints[index].kind == .Percent and hints[index].value > 0
            {
                let need = Math.max(cast(f64, hints[index].value) * available - cast(f64, minimums[index]), 0)
                minimums[index] += cast(f32, need * scale)
                maximums[index] = minimums[index]
            }
        }

        var wanted     = 0.0_f32
        var autoWanted = 0.0_f32
        floor = 0
        for index in columns
        {
            wanted += maximums[index]
            floor  += minimums[index]
            if hints[index].kind != .Percent or hints[index].value <= 0
            {
                autoWanted += maximums[index]
            }
        }

        var widths: Array!{f32}
        widths.resize(columns)
        if wanted <= contentWidth or wanted <= floor
        {
            // Distribute spare width to columns without a percentage. When every column
            // has a percentage, their resolved widths determine the surplus shares.
            let surplus = Math.max(contentWidth - wanted, 0)
            let autos   = columns - percentCount
            let weight  = autos ? autoWanted : wanted
            let shared  = autos ? autos : columns
            for index in columns
            {
                widths[index] = maximums[index]
                if not autos or hints[index].kind != .Percent or hints[index].value <= 0
                {
                    widths[index] += weight > 0 ? surplus * maximums[index] / weight : surplus / cast(f32, shared)
                }
            }
        }
        else
        {
            let range = wanted - floor
            let room  = Math.max(contentWidth - floor, 0)
            for index in columns
            {
                widths[index] = minimums[index] + (range > 0 ? room * (maximums[index] - minimums[index]) / range : 0)
            }
        }

        var rowHeights: Array!{f32}
        rowHeights.resize(rowIndex)
        placementIndex = 0
        for row in rows where .boxes[row].kind == .TableRow
        {
            for _ in .boxes[row].children
            {
                let placement = placements[placementIndex]
                var cellWidth = 0.0_f32
                for offset in 0 until placement.columnSpan
                {
                    cellWidth += widths[placement.column + offset]
                }

                var cellX = contentX
                if placement.overflowed
                {
                    for column in columns
                    {
                        cellX += widths[column]
                    }

                    cellX += widths[columns - 1] * cast(f32, placement.overflowColumnOffset)
                }
                else
                {
                    for column in placement.column
                    {
                        cellX += widths[column]
                    }
                }

                .layoutBlockBox(placement.box, cellX, contentY, cellWidth, containing)
                if placement.rowSpan == 1
                {
                    rowHeights[placement.row] = Math.max(rowHeights[placement.row], .boxes[placement.box].rect.height)
                }

                placementIndex += 1
            }
        }

        for placement in placements where placement.rowSpan > 1
        {
            var height = 0.0_f32
            for offset in 0 until placement.rowSpan
            {
                height += rowHeights[placement.row + offset]
            }

            let naturalHeight = .boxes[placement.box].rect.height
            let extra         = Math.max(naturalHeight - height, 0) / cast(f32, placement.rowSpan)
            for offset in 0 until placement.rowSpan
            {
                rowHeights[placement.row + offset] += extra
            }
        }

        var y = contentY
        var tableRowIndex = 0_u64
        placementIndex = 0
        for row in rows
        {
            if .boxes[row].kind != .TableRow
            {
                .layoutBlockBox(row, contentX, y, contentWidth, containing)
                y = .boxes[row].rect.bottom()
                continue
            }

            let height = rowHeights[tableRowIndex]
            let cells  = .boxes[row].children
            for cell in cells
            {
                let placement = placements[placementIndex]
                var cellWidth = 0.0_f32
                for offset in 0 until placement.columnSpan
                {
                    cellWidth += widths[placement.column + offset]
                }

                var cellX = contentX
                if placement.overflowed
                {
                    for column in columns
                    {
                        cellX += widths[column]
                    }

                    cellX += widths[columns - 1] * cast(f32, placement.overflowColumnOffset)
                }
                else
                {
                    for column in placement.column
                    {
                        cellX += widths[column]
                    }
                }

                .layoutBlockBox(cell, cellX, y, cellWidth, containing)
                var naturalHeight = .boxes[cell].rect.height
                let cellStyle     = ref .styles[.boxes[cell].style]
                let written       = not (cellStyle.minHeight.isAuto() or cellStyle.minHeight.isNone()) or
                                    not (cellStyle.height.isAuto() or cellStyle.height.isNone())
                if written and
                   (cellStyle.verticalAlign == .Middle or
                    cellStyle.verticalAlign == .Bottom or
                    cellStyle.verticalAlign == .TextBottom)
                {
                    // A written height is not content: align what the cell holds inside it.
                    var bottom = .boxes[cell].content.y
                    for child in .boxes[cell].children
                    {
                        bottom = Math.max(bottom, .boxes[child].rect.bottom())
                    }

                    naturalHeight = .verticalExtra(cell, contentWidth) + bottom - .boxes[cell].content.y
                }

                var cellHeight = height
                if placement.rowSpan > 1
                {
                    cellHeight = 0
                    for offset in 0 until placement.rowSpan
                    {
                        cellHeight += rowHeights[placement.row + offset]
                    }
                }

                .boxes[cell].rect.height    = cellHeight
                .boxes[cell].content.height = Math.max(cellHeight - .verticalExtra(cell, contentWidth), 0)

                let extra = Math.max(cellHeight - naturalHeight, 0)
                let align = .styles[.boxes[cell].style].verticalAlign
                if align == .Middle
                {
                    .translateContents(cell, 0, extra * 0.5)
                }
                else if align == .Bottom or align == .TextBottom
                {
                    .translateContents(cell, 0, extra)
                }

                placementIndex += 1
            }

            .boxes[row].rect    = Math.Rectangle{contentX, y, contentWidth, height}
            .boxes[row].content = .boxes[row].rect
            y += height
            tableRowIndex       += 1
        }

        return Math.max(y - contentY, 0)
    }
}
