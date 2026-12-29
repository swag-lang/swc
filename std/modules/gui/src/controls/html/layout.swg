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
        pool:     *HtmlValuePool
        #[Swag.View]
        theme:    *Theme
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

struct HtmlFlexLineItem
{
    box:         u32
    basis:       f32
    leftMargin:  f32
    rightMargin: f32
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
        if not text.count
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

        if style.isOutOfFlow()
        {
            // A positioned box leaves the flow entirely; it is still a child of this box so the
            // painter finds it, and it is laid out against the box it is positioned in.
            .flushInline(parentBox, pending, false)
            let box = .buildBox(parentBox, node)
            .boxes[parentBox].children.add(box)
            return
        }

        // Every element child of a flex or grid container is one of its items, whatever display it
        // asked for. Only a run of raw text becomes an anonymous item.
        let container = .boxes[parentBox].kind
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
            .flushInline(parentBox, pending, false)
            let box = .buildBox(parentBox, node)
            .boxes[parentBox].children.add(box)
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

    // Emits an inline element as a run of items framed by its open and close markers.
    private mtd buildInlineBox(parentBox: u32, node: u32, pending: *Array!{HtmlInlineItem})
    {
        // The two edge widths are read before anything else runs, because building the content of
        // this element can append generated styles and move the table they were read from.
        let style     = .styleIndexOf(node)
        let basis     = .viewport.x
        let leftEdge  = .resolveLength(.styles[style].padding.left, style, basis) + .styles[style].borderLeft.width
        let rightEdge = .resolveLength(.styles[style].padding.right, style, basis) + .styles[style].borderRight.width

        // The edges carry the face's extent so the element's background can cover its padding.
        let face = .font(style)

        var open: HtmlInlineItem
        open.kind    = .OpenInline
        open.style   = style
        open.node    = node
        open.width   = leftEdge
        open.ascent  = face.ascent
        open.descent = -face.descent
        pending.add(#move open)

        .emitPseudo(parentBox, node, .Before, pending)
        .buildInlineChildren(parentBox, node, pending)
        .emitPseudo(parentBox, node, .After, pending)

        var close: HtmlInlineItem
        close.kind    = .CloseInline
        close.style   = style
        close.node    = node
        close.width   = rightEdge
        close.ascent  = face.ascent
        close.descent = -face.descent
        pending.add(#move close)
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
            .appendText(pending, node, style, .pool.text(.styles[style].content))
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

        if not HtmlLayout.hasVisibleItem(pending)
        {
            pending.clear()
            return
        }

        // A flex, grid or table container has no inline formatting context of its own: every run
        // of inline content becomes an anonymous item, which is what makes text written directly
        // inside a flex row take part in that row.
        let ownsInline = .boxes[box].kind == .Block
        if final and ownsInline and .boxes[box].children.isEmpty()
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
            case .Text, .Atomic, .Break, .Tab:      return true
            case .Space, .OpenInline, .CloseInline: break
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

    // HTML/CSS collapses ASCII whitespace. Latin-1 space bytes can occur inside UTF-8 runes.
    func isTextSpace(character: u8)->bool => character == ' ' or
                                             character == '\t' or
                                             character == '\n' or
                                             character == '\r' or
                                             character == 0x0C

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
            if HtmlLayout.isTextSpace(text[result])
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
            if HtmlLayout.isTextSpace(tail[index])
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
        let font       = .font(styleIndex)
        let collapse   = style.whiteSpace == .Normal or style.whiteSpace == .NoWrap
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
                    .appendSpace(pending, node, styleIndex, font, collapse, index, index + eat)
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
                item.ascent      = font.ascent
                item.descent     = -font.descent
                pending.add(#move item)
                index += 1
                continue
            }

            if HtmlLayout.isTextSpace(character)
            {
                if not keepSpaces
                {
                    .appendSpace(pending, node, styleIndex, font, collapse, index, index + 1)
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
                item.ascent      = font.ascent
                item.descent     = -font.descent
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
                item.ascent      = font.ascent
                item.descent     = -font.descent
                item.softHyphen  = shyEat != 0
                item.remapped    = stored.remapped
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

    // Adds one collapsible space, unless the previous item already opened one.
    mtd appendSpace(pending: *Array!{HtmlInlineItem}, node: u32, styleIndex: u32, font: *Font, collapse: bool, sourceStart, sourceEnd: u64)
    {
        if collapse and pending.count
        {
            let previous = pending.backPtr()
            if previous.kind == .Space or previous.kind == .Break
            {
                if previous.node == node
                {
                    previous.sourceEnd = cast(u32, sourceEnd)
                }

                return
            }
        }

        if collapse and pending.isEmpty()
        {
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
        item.ascent      = font.ascent
        item.descent     = -font.descent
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

    // Returns the shrink-to-fit width a box asks of its container: its content width plus
    // borders, padding and margins, kept within `available`.
    //
    // Intrinsic widths are border-box measures, while `layoutBlockBox` takes the width of the
    // container and takes the margins out of it. Without the margins here, a box that has some
    // ends up narrower than its content and wraps text that fits.
    private mtd const shrinkToFit(box: u32, intrinsicMax, available: f32)->f32
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        var margins    = 0.0_f32
        if not style.margin.left.isAuto()
        {
            margins += .resolveLength(style.margin.left, styleIndex, available)
        }

        if not style.margin.right.isAuto()
        {
            margins += .resolveLength(style.margin.right, styleIndex, available)
        }

        return Math.clamp(intrinsicMax + margins, 0, available)
    }

    private mtd const verticalExtra(box: u32, containingWidth: f32)->f32
    {
        let style  = ref .styles[.boxes[box].style]
        var result = style.borderWidthY()
        result += .resolveLength(style.padding.top, .boxes[box].style, containingWidth)
        result += .resolveLength(style.padding.bottom, .boxes[box].style, containingWidth)
        return result
    }

    // Reports whether a box keeps its children's margins inside itself, which is what stops a
    // margin from collapsing through its edge.
    private mtd const sealsTopMargin(box: u32, containingWidth: f32)->bool
    {
        let style = ref .styles[.boxes[box].style]
        if style.borderTop.width > 0
        {
            return true
        }

        if .resolveLength(style.padding.top, .boxes[box].style, containingWidth) > 0
        {
            return true
        }

        if .boxes[box].kind != .Block
        {
            return true
        }

        if style.overflowY != .Visible or style.position == .Absolute or style.position == .Fixed
        {
            return true
        }

        return not .boxes[box].items.isEmpty()
    }

    private mtd const sealsBottomMargin(box: u32, containingWidth: f32)->bool
    {
        let style = ref .styles[.boxes[box].style]
        if style.borderBottom.width > 0
        {
            return true
        }

        if .resolveLength(style.padding.bottom, .boxes[box].style, containingWidth) > 0
        {
            return true
        }

        if .boxes[box].kind != .Block
        {
            return true
        }

        if style.overflowY != .Visible or style.position == .Absolute or style.position == .Fixed
        {
            return true
        }

        if not style.height.isAuto()
        {
            return true
        }

        return not .boxes[box].items.isEmpty()
    }

    // Returns the top margin a box exposes, after the margins of its first children have
    // collapsed into it.
    private mtd const collapsedTop(box: u32, containingWidth: f32)->f32
    {
        let style  = ref .styles[.boxes[box].style]
        var result = .resolveLength(style.margin.top, .boxes[box].style, containingWidth)
        if .sealsTopMargin(box, containingWidth)
        {
            return result
        }

        let inner = Math.max(containingWidth - .horizontalExtra(box, containingWidth), 0)
        for child in .boxes[box].children
        {
            if .styles[.boxes[child].style].isOutOfFlow()
            {
                continue
            }

            result = Math.max(result, .collapsedTop(child, inner))
            break
        }

        return result
    }

    private mtd const collapsedBottom(box: u32, containingWidth: f32)->f32
    {
        let style  = ref .styles[.boxes[box].style]
        var result = .resolveLength(style.margin.bottom, .boxes[box].style, containingWidth)
        if .sealsBottomMargin(box, containingWidth)
        {
            return result
        }

        let inner = Math.max(containingWidth - .horizontalExtra(box, containingWidth), 0)
        var last  = HtmlNoNode
        for child in .boxes[box].children where not .styles[.boxes[child].style].isOutOfFlow()
        {
            last = child
        }

        if last != HtmlNoNode
        {
            result = Math.max(result, .collapsedBottom(last, inner))
        }

        return result
    }

    // Measures what a box would take on one line, and what it needs at its narrowest.
    mtd intrinsicWidths(box: u32)->HtmlIntrinsicWidths
    {
        if .boxes[box].hasIntrinsic
        {
            return HtmlIntrinsicWidths{.boxes[box].minContent, .boxes[box].maxContent}
        }

        var result: #returntype
        let style = ref .styles[.boxes[box].style]

        if .boxes[box].kind == .Replaced
        {
            let size = .replacedSize(box, .viewport.x)
            result.min = size.x
            result.max = size.x
        }
        else if .boxes[box].items.count
        {
            var line = 0.0_f32
            for item in .boxes[box].items
            {
                var width = item.width
                if item.kind == .Atomic and item.box != HtmlNoNode
                {
                    let inner = .intrinsicWidths(item.box)
                    width      = inner.max
                    result.min = Math.max(result.min, inner.min)
                }
                else if item.kind == .Text
                {
                    result.min = Math.max(result.min, width)
                }

                if item.kind == .Break
                {
                    line = 0
                    continue
                }

                line       += width
                result.max = Math.max(result.max, line)
            }
        }
        else if .boxes[box].kind == .Flex and .styles[.boxes[box].style].flexDirection == .Row
        {
            var minimum = 0.0_f32
            var count   = 0_u32
            for child in .boxes[box].children
            {
                let inner = .intrinsicWidths(child)
                result.min = Math.max(result.min, inner.min)
                result.max += inner.max
                minimum    += inner.min
                count      += 1
            }

            if count > 1
            {
                let gap = .resolveLength(style.columnGap, .boxes[box].style, .viewport.x) * cast(f32, (count - 1))
                result.max += gap
                if style.flexWrap == .NoWrap
                {
                    result.min = minimum + gap
                }
            }
        }
        else
        {
            for child in .boxes[box].children where not .styles[.boxes[child].style].isOutOfFlow()
            {
                let inner = .intrinsicWidths(child)
                result.min = Math.max(result.min, inner.min)
                result.max = Math.max(result.max, inner.max)
            }
        }

        // A definite width overrides what the content would ask for.
        if style.width.kind == .Pixels
        {
            result.min = style.width.value
            result.max = style.width.value
        }

        let extra = .horizontalExtra(box, .viewport.x)
        result.min += extra + .boxes[box].markerWidth
        result.max += extra + .boxes[box].markerWidth

        .boxes[box].minContent   = result.min
        .boxes[box].maxContent   = result.max
        .boxes[box].hasIntrinsic = true
        return result
    }

    // Returns the size a replaced element draws at.
    private mtd replacedSize(box: u32, containingWidth: f32)->Math.Point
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
            let scale  = Math.min(containingWidth / natural.x, height / natural.y)
            result = {natural.x * scale, natural.y * scale}
        }

        if not style.width.isAuto() and not style.width.isNone()
        {
            result.x = .resolveLength(style.width, .boxes[box].style, containingWidth, natural.x)
        }

        if not style.maxWidth.isAuto() and not style.maxWidth.isNone()
        {
            result.x = Math.min(result.x, .resolveLength(style.maxWidth, .boxes[box].style, containingWidth, result.x))
        }

        if not style.height.isAuto() and not style.height.isNone()
        {
            result.y = .resolveLength(style.height, .boxes[box].style, containingWidth, natural.y)
        }
        else if natural.x > 0
        {
            result.y = natural.y * result.x / natural.x
        }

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

        for index in .boxes[box].items.count where .boxes[box].items[index].box != HtmlNoNode
        {
            .translate(.boxes[box].items[index].box, dx, dy)
        }
    }

    // Moves what a box contains while leaving its own border and content rectangles in place.
    // Table-cell alignment uses this after the row has established a taller shared cell height.
    private mtd translateContents(box: u32, dx, dy: f32)
    {
        if not dx and not dy
        {
            return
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

        for index in .boxes[box].items.count where .boxes[box].items[index].box != HtmlNoNode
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
            .boxes[boxIndex].outOfFlowQueued = false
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
        var contentHeight = .boxes[.root].items.count ? .layoutInline(.root, 0, 0, .viewport.x) : .layoutBlockChildren(.root, 0, 0, .viewport.x, containing)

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
            if item.box != HtmlNoNode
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

        var y            = contentY
        var previousEdge = 0.0_f32
        var first        = true
        let sealsTop     = .sealsTopMargin(box, containing.width)
        let sealsBottom  = .sealsBottomMargin(box, containing.width)

        let children = .boxes[box].children
        for child in children
        {
            if .styles[.boxes[child].style].isOutOfFlow()
            {
                .queueOutOfFlow(child, contentX, y)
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
                .placeFloat(child, contentX, y, contentWidth, inner)
                continue
            }

            let childTop = .collapsedTop(child, contentWidth)
            var gap      = 0.0_f32
            if first
            {
                if sealsTop
                {
                    gap = childTop
                }
            }
            else
            {
                gap = Math.max(previousEdge, childTop)
            }

            // Clearance puts the box below the floats its `clear` names, whatever the margin
            // collapsing would have produced.
            var top = y + gap
            if childStyle.clearLeft or childStyle.clearRight
            {
                top = Math.max(top, .clearY(top, childStyle.clearLeft, childStyle.clearRight))
            }

            .layoutBlockBox(child, contentX, top, contentWidth, inner)
            y            = .boxes[child].rect.bottom()
            previousEdge = .collapsedBottom(child, contentWidth)
            first        = false
        }

        // The last child's bottom margin only counts inside this box when the box keeps it; a box
        // that lets it through already reported it as its own collapsed bottom margin.
        var height = y - contentY
        if sealsBottom and not first
        {
            height += previousEdge
        }

        return Math.max(height, 0)
    }

    // Places one block-level box, given the position its collapsed top margin already produced.
    mtd layoutBlockBox(box: u32, originX, originY, containingWidth: f32, containing: HtmlContainingBlock, flexBorderWidth = -1.0_f32)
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

        // A flex line supplies the used border width and has already placed the margins.
        // Percentage sizes and padding still use the container, not the assigned width.
        var marginLeft  = 0.0_f32
        var borderWidth = flexBorderWidth
        if flexBorderWidth < 0
        {
            marginLeft = style.margin.left.isAuto() ? 0 : .resolveLength(style.margin.left, styleIndex, containingWidth)
            let marginRight = style.margin.right.isAuto() ? 0 : .resolveLength(style.margin.right, styleIndex, containingWidth)

            if style.width.isAuto() or style.width.isNone() or style.width.isIntrinsic()
            {
                borderWidth = Math.max(containingWidth - marginLeft - marginRight, 0)
                if style.width.isIntrinsic()
                {
                    let intrinsic = .intrinsicWidths(box)
                    let wanted    = style.width.kind == .MinContent ? intrinsic.min : intrinsic.max
                    borderWidth = Math.min(borderWidth, wanted)
                }
            }
            else
            {
                let value = .resolveLength(style.width, styleIndex, containingWidth)
                borderWidth = style.boxSizing == .BorderBox ? value : value + extraX
            }

            borderWidth = .clampWidth(borderWidth, style, styleIndex, containingWidth, extraX)

            // Two automatic side margins center the box in what contains it.
            if style.margin.left.isAuto() and
               style.margin.right.isAuto() and
               borderWidth < containingWidth
            {
                marginLeft = (containingWidth - borderWidth) * 0.5
            }
            else if style.margin.left.isAuto() and borderWidth < containingWidth
            {
                marginLeft = containingWidth - borderWidth - marginRight
            }
        }

        let x            = originX + marginLeft
        let contentWidth = Math.max(borderWidth - extraX, 0)
        let contentX     = x + style.borderLeft.width + padLeft
        let contentY     = originY + style.borderTop.width + padTop

        .boxes[box].rect    = Math.Rectangle{x, originY, borderWidth, extraY}
        .boxes[box].content = Math.Rectangle{contentX, contentY, contentWidth, 0}

        // A child resolves a percentage height only against a parent whose height is already
        // known, so this box settles its own first. That is what makes the classic
        // `html, body, .app { height: 100% }` chain mean anything.
        let definite = .definiteContentHeight(style, styleIndex, containing, extraY)

        var inner: HtmlContainingBlock
        inner.width     = contentWidth
        inner.height    = definite.has ? definite.value : 0
        inner.hasHeight = definite.has

        // A box that establishes its own block formatting context owns its floats: they never
        // narrow a line outside it, and its height closes past them. This is also what makes
        // `overflow: hidden` the classic float container.
        let ownFormattingContext = .boxes[box].kind != .Block or
                                   style.display == .InlineBlock or
                                   style.overflowX != .Visible or
                                   style.overflowY != .Visible or
                                   style.position == .Absolute or
                                   style.position == .Fixed or
                                   style.floatLeft or
                                   style.floatRight
        let floatMark = .floats.count

        var contentHeight: f32
        switch .boxes[box].kind
        {
        case .Replaced:
            let size = .replacedSize(box, containingWidth)
            contentHeight = size.y
            if flexBorderWidth >= 0 and size.x > 0
            {
                contentHeight *= contentWidth / size.x
            }
            else if style.width.isAuto() or style.width.isNone()
            {
                borderWidth = size.x + extraX
                .boxes[box].rect.width    = borderWidth
                .boxes[box].content.width = size.x
            }

        case .Flex:
            contentHeight = .layoutFlex(box, contentX, contentY, contentWidth, inner)

        case .Grid:
            contentHeight = .layoutGrid(box, contentX, contentY, contentWidth, inner)

        case .Table:
            contentHeight = .layoutTable(box, contentX, contentY, contentWidth, inner)

        case .TableRow, .TableCell:
            contentHeight = .layoutBlockChildren(box, contentX, contentY, contentWidth, inner)

        default:
            if .boxes[box].items.count
            {
                contentHeight = .layoutInline(box, contentX, contentY, contentWidth)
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
        }

        var usedHeight = definite.has ? definite.value : contentHeight
        usedHeight = .clampHeight(usedHeight, style, styleIndex, containing, extraY)

        // A single flex line consumes a definite or minimum cross size. Aligning it only inside
        // its natural text height pins a min-height navigation bar to the top of its own band.
        if .boxes[box].kind == .Flex and usedHeight > contentHeight
        {
            if style.display == .Flex and style.flexDirection == .Column
            {
                .expandFlexColumn(box, usedHeight - contentHeight)
            }
            else
            {
                .expandSingleFlexLine(box, usedHeight - contentHeight, contentWidth)
            }
        }

        // A region that limits its height and admits overflow scrolls on its own.
        .boxes[box].scrollable   = false
        .boxes[box].scrollHeight = contentHeight
        if contentHeight > usedHeight + 0.5 and (style.overflowY == .Auto or style.overflowY == .Scroll)
        {
            .boxes[box].scrollable = true
        }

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

        return Math.max(result, 0)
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
        if .boxes[box].outOfFlowQueued
        {
            return
        }

        .boxes[box].outOfFlowQueued = true
        .boxes[box].staticPos       = Math.Point{staticX, staticY}
        .outOfFlow.add(box)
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

        // An automatic inset keeps the box where the flow would have put it; only a written inset
        // measures from the containing block's edge.
        var x = .boxes[box].staticPos.x
        var y = .boxes[box].staticPos.y
        if not style.inset.left.isAuto()
        {
            x = frame.x + .resolveLength(style.inset.left, styleIndex, frame.width)
        }

        if not style.inset.top.isAuto()
        {
            y = frame.y + .resolveLength(style.inset.top, styleIndex, frame.height)
        }

        var available = frame.width
        if style.width.isAuto() or style.width.isNone()
        {
            let intrinsic = .intrinsicWidths(box)
            available = .shrinkToFit(box, intrinsic.max, frame.width)
        }

        .layoutBlockBox(box, x, y, available, inner)

        if style.inset.left.isAuto() and not style.inset.right.isAuto()
        {
            let right = .resolveLength(style.inset.right, styleIndex, frame.width)
            .translate(box, frame.right() - right - .boxes[box].rect.right(), 0)
        }

        if style.inset.top.isAuto() and not style.inset.bottom.isAuto()
        {
            let bottom = .resolveLength(style.inset.bottom, styleIndex, frame.height)
            .translate(box, 0, frame.bottom() - bottom - .boxes[box].rect.bottom())
        }
    }

    // Returns the horizontal room the active floats leave over a vertical range.
    private mtd const floatBandRange(contentX, contentWidth, top, bottom: f32)->struct { left: f32, right: f32 }
    {
        var result: #returntype
        result.left  = contentX
        result.right = contentX + contentWidth
        for band in .floats
        {
            if band.rect.bottom() <= top or band.rect.y >= bottom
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
        for band in .floats where (band.left and clearLeft) or (not band.left and clearRight)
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
        for band in .floats where band.rect.bottom() > y + 0.5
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

        let intrinsic = .intrinsicWidths(child)
        let target    = style.width.isAuto() or style.width.isNone() ? .shrinkToFit(child, intrinsic.max, contentWidth) : contentWidth
        .layoutBlockBox(child, 0, 0, target, containing)

        // The band is the margin box: what it occupies is what nothing else may use.
        let marginLeft   = style.margin.left.isAuto() ? 0 : .resolveLength(style.margin.left, styleIndex, contentWidth)
        let marginRight  = style.margin.right.isAuto() ? 0 : .resolveLength(style.margin.right, styleIndex, contentWidth)
        let marginTop    = .resolveLength(style.margin.top, styleIndex, contentWidth)
        let marginBottom = .resolveLength(style.margin.bottom, styleIndex, contentWidth)
        let bandWidth    = .boxes[child].rect.width + marginLeft + marginRight
        let bandHeight   = .boxes[child].rect.height + marginTop + marginBottom

        // The float clears its own way first, then slides down until a band is wide enough —
        // or until no float narrows the flow any more, where overflow is the only option left.
        var y = .clearY(flowY, style.clearLeft, style.clearRight)
        var x = contentX
        for
        {
            let band = .floatBandRange(contentX, contentWidth, y, y + Math.max(bandHeight, 1))
            if bandWidth <= band.right - band.left + 0.5 or (band.left <= contentX and band.right >= contentX + contentWidth)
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

        .translate(child, x + marginLeft - .boxes[child].rect.x, y + marginTop - .boxes[child].rect.y)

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

    // How far the baseline of a box stands above its bottom border edge: the one of its last line, or 0 for a box
    // without a line of its own to align.
    mtd const lastBaseline(box: u32)->f32
    {
        let index = .boxes[box].style
        let style = ref .styles[index]
        if .boxes[box].kind != .Block or style.overflowX != .Visible or style.overflowY != .Visible
        {
            return 0
        }

        let bottom = .boxes[box].rect.y + .boxes[box].rect.height
        for back in .boxes[box].lines.count
        {
            let line = .boxes[box].lines[.boxes[box].lines.count - 1 - back]
            for at in line.first until line.last
            {
                let item = ref .boxes[box].items[at]
                if not item.visible or .styles[item.style].verticalAlign != .Baseline
                {
                    continue
                }

                if item.kind == .Text
                {
                    return bottom - item.y - item.ascent
                }

                if item.kind == .Atomic and item.box != HtmlNoNode
                {
                    let inner = .boxes[item.box].rect
                    let below = .atomicDescent(item.box)
                    return bottom - inner.y - inner.height + (below ? below : -.atomicMargins(box, item.box).bottom)
                }
            }
        }

        let children = ref .boxes[box].children
        for back in children.count
        {
            let child = children[children.count - 1 - back]
            if .styles[.boxes[child].style].isOutOfFlow()
            {
                continue
            }

            let inner  = .lastBaseline(child)
            let bounds = .boxes[child].rect
            if inner != 0
            {
                return bottom - bounds.y - bounds.height + inner
            }
        }

        return 0
    }

    // How far an atomic inline reaches below the baseline of its line, apart from its margin. An inline block stands
    // on the baseline of its last line, and any other atomic inline on its bottom edge.
    mtd const atomicDescent(child: u32)->f32
    {
        return .styles[.boxes[child].style].display == .InlineBlock ? .lastBaseline(child) : 0
    }

    // Returns how far above and below its baseline one item reaches, leading included.
    mtd const itemExtent(box: u32, index: u64)->struct { ascent: f32, descent: f32 }
    {
        var result: #returntype
        let item = ref .boxes[box].items[index]
        if item.kind == .Atomic and item.box != HtmlNoNode
        {
            let margins = .atomicMargins(box, item.box)
            let below   = .atomicDescent(item.box)
            result.ascent  = .boxes[item.box].rect.height + margins.top + (below ? -below : margins.bottom)
            result.descent = below ? below + margins.bottom : 0
            return result
        }

        let style   = ref .styles[item.style]
        let natural = item.ascent + item.descent
        let line    = style.resolvedLineHeight(.pool, natural)
        let leading = (line - natural) * 0.5
        result.ascent  = item.ascent + leading
        result.descent = item.descent + leading
        return result
    }

    // Places one finished line and returns the height it took.
    mtd finishLine(box: u32, first, last: u64, top, left, available: f32)->f32
    {
        let styleIndex  = .boxes[box].style
        let blockStyle  = ref .styles[styleIndex]
        let strut       = .font(styleIndex)
        let strutHeight = blockStyle.resolvedLineHeight(.pool, strut.height)

        if first >= last
        {
            var empty: HtmlLineBox
            empty.top    = top
            empty.height = strutHeight
            empty.left   = left
            empty.first  = cast(u32, first)
            empty.last   = cast(u32, last)
            .boxes[box].lines.add(#move empty)
            return strutHeight
        }

        // A space that ends a line is not drawn and does not count for alignment.
        var end = last
        while end > first and .boxes[box].items[end - 1].kind == .Space
        {
            .boxes[box].items[end - 1].visible = false
            end -= 1
        }

        var ascent  = 0.0_f32
        var descent = 0.0_f32
        for index in first until end where .boxes[box].items[index].visible
        {
            let extent = .itemExtent(box, index)
            ascent  = Math.max(ascent, extent.ascent)
            descent = Math.max(descent, extent.descent)
        }

        let natural  = ascent + descent
        let height   = Math.max(natural, strutHeight)
        let baseline = top + ascent + Math.max(height - natural, 0) * 0.5

        var lineWidth = 0.0_f32
        for index in first until end where .boxes[box].items[index].visible
        {
            lineWidth = Math.max(lineWidth, .boxes[box].items[index].x + .boxes[box].items[index].width - left)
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
        if blockStyle.textAlign == .Justify and end < .boxes[box].items.count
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
            item.x = Math.round(item.x + shift + slide)
            if spaceExtra > 0 and item.kind == .Space and item.visible
            {
                slide += spaceExtra
            }

            item.y = baseline - item.ascent
            if item.kind == .Atomic and item.box != HtmlNoNode
            {
                let margins = .atomicMargins(box, item.box)
                let below   = .atomicDescent(item.box)
                item.y = baseline - .boxes[item.box].rect.height + (below ? below : -margins.bottom)
            }

            // An atomic inline occupies its margin box, which the item's own metrics do not hold.
            var own   = item.ascent + item.descent
            var inset = 0.0_f32
            if item.kind == .Atomic and item.box != HtmlNoNode
            {
                let extent = .itemExtent(box, index)
                own   = extent.ascent + extent.descent
                inset = .atomicMargins(box, item.box).top
            }

            let style = ref .styles[item.style]
            switch style.verticalAlign
            {
            case .Super:  item.y -= item.ascent * 0.32
            case .Sub:    item.y += item.descent * 0.6
            case .Top:    item.y = top
            case .Bottom: item.y = top + height - own + inset
            case .Middle: item.y = top + (height - own) * 0.5 + inset
            case .Baseline, .TextTop, .TextBottom: break
            }

            if item.kind == .Atomic and item.box != HtmlNoNode
            {
                let target  = ref .boxes[item.box]
                let margins = .atomicMargins(box, item.box)
                .translate(item.box, item.x + margins.left - target.rect.x, item.y - target.rect.y)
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
        .boxes[box].lines.add(#move line)
        return height
    }

    // Breaks the inline items of a block into lines and returns the height they took.
    mtd const hasLineContent(box: u32, first, end: u64)->bool
    {
        for index in first until end
        {
            let item = ref .boxes[box].items[index]
            switch item.kind
            {
            case .Text, .Space, .Tab, .Atomic:
                return true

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

    mtd layoutInline(box: u32, contentX, contentY, contentWidth: f32)->f32
    {
        .boxes[box].lines.clear()
        .mergeContinuations(box)

        let styleIndex = .boxes[box].style
        let blockStyle = ref .styles[styleIndex]
        var indent     = .resolveLength(blockStyle.textIndent, styleIndex, contentWidth)

        // A disclosure triangle stands inside the summary, ahead of its first line.
        if .boxes[box].markerKind == .DisclosureOpen or .boxes[box].markerKind == .DisclosureClosed
        {
            indent += .boxes[box].markerWidth + blockStyle.fontSize * 0.4
        }

        var containing: HtmlContainingBlock
        containing.width = contentWidth

        var y         = contentY
        var lineStart = 0_u64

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
                y         += .finishLine(box, lineStart, index, y, band.left, band.right - band.left)
                lineStart = index + 1
                band      = .lineBand(contentX, contentWidth, y)
                pen       = band.left
                index     += 1
                continue
            }

            if kind == .Atomic and .boxes[box].items[index].box != HtmlNoNode
            {
                let child     = .boxes[box].items[index].box
                let intrinsic = .intrinsicWidths(child)
                let target    = .styles[.boxes[child].style].width.isAuto() ? .shrinkToFit(child, intrinsic.max, contentWidth) : contentWidth
                .layoutBlockBox(child, 0, 0, target, containing)
                let margins = .atomicMargins(box, child)
                .boxes[box].items[index].width = .boxes[child].rect.width + margins.left + margins.right
            }

            if kind == .Tab
            {
                .boxes[box].items[index].width = .tabWidth(box, index, pen - band.left, band.right - pen)
            }

            var width      = .boxes[box].items[index].width
            let itemStyle  = ref .styles[.boxes[box].items[index].style]
            let breakable  = itemStyle.whiteSpace != .NoWrap and itemStyle.whiteSpace != .Pre
            let atLineHead = index == lineStart

            // A collapsible space that opens a line is dropped rather than indenting it. A
            // preserved one stays: it is the indentation every line of a code block starts with.
            let keepsHeadSpace = itemStyle.whiteSpace == .Pre or itemStyle.whiteSpace == .PreWrap
            if kind == .Space and atLineHead and not keepsHeadSpace
            {
                lineStart = index + 1
                index     += 1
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

            if kind != .Space and not atLineHead and pen + width > band.right + 0.5
            {
                // Text glued to what precedes it, like the period after a `code` run, has no
                // break between them: the line breaks at the last opportunity before it. With
                // none on the line, the content overflows rather than splitting a word.
                var breakAt = index
                while breakAt > lineStart and not .canBreakBefore(box, breakAt)
                {
                    breakAt -= 1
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

                    y         += .finishLine(box, lineStart, index, y, band.left, band.right - band.left)
                    lineStart = index
                    band      = .lineBand(contentX, contentWidth, y)
                    pen       = band.left
                    continue
                }
            }

            // A line head that cannot fit beside the floats narrowing it slides below them; a
            // head too wide for the full box overflows there like it always has.
            if kind != .Space and index == lineStart and pen + width > band.right + 0.5
            {
                while pen + width > band.right + 0.5 and (band.left > contentX + 0.5 or band.right < contentX + contentWidth - 0.5)
                {
                    let drop = .nextFloatBottom(y)
                    if drop <= y
                    {
                        break
                    }

                    y    = drop
                    band = .lineBand(contentX, contentWidth, y)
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
            .boxes[box].items[index].visible = kind != .OpenInline and kind != .CloseInline
            pen                              += width
            index                            += 1
        }

        if .hasLineContent(box, lineStart, .boxes[box].items.count)
        {
            y += .finishLine(box, lineStart, .boxes[box].items.count, y, band.left, band.right - band.left)
        }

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
            if item.kind == .OpenInline or item.kind == .CloseInline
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

    // Reports whether a line may break just before inline item `index`.
    //
    // A break needs an opportunity: after a space, around an atomic box, inside a word where a
    // soft hyphen or a CJK character offers one. Two runs of different elements that touch, such
    // as a `code` run followed by a period, stay on one line.
    mtd canBreakBefore(box: u32, index: u64)->bool
    {
        // An element boundary is not content: the break opportunity is the one of what follows it.
        var next = index
        while next < .boxes[box].items.count and
              (.boxes[box].items[next].kind == .OpenInline or .boxes[box].items[next].kind == .CloseInline)
        {
            next += 1
        }

        if next >= .boxes[box].items.count
        {
            return false
        }

        let current = ref .boxes[box].items[next]
        if current.kind == .Space or current.kind == .Break or current.kind == .Tab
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

        var previous = index
        while previous > 0
        {
            previous -= 1
            let item = ref .boxes[box].items[previous]
            if item.breakAfter
            {
                return true
            }

            if item.kind == .OpenInline or item.kind == .CloseInline
            {
                continue
            }

            if item.kind == .Space or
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

        // Only element boundaries precede it: breaking here would leave an empty line.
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

    // Lays a flex container out, one line at a time.
    mtd layoutFlex(box: u32, contentX, contentY, contentWidth: f32, containing: HtmlContainingBlock)->f32
    {
        let styleIndex = .boxes[box].style
        let style      = ref .styles[styleIndex]
        let items      = .flowChildren(box, contentX, contentY)
        if items.isEmpty()
        {
            return 0
        }

        let columnGap = .resolveLength(style.columnGap, styleIndex, contentWidth)
        let rowGap    = .resolveLength(style.rowGap, styleIndex, contentWidth)
        let column    = style.flexDirection == .Column or style.flexDirection == .ColumnReverse

        if column
        {
            return .layoutFlexColumn(box, items.toSlice(), contentX, contentY, contentWidth, rowGap, containing)
        }

        // The base size of an item is what it asks for before any free space is shared.
        var lineItems: Array!{HtmlFlexLineItem}
        for child in items
        {
            let index      = .boxes[child].style
            let childStyle = ref .styles[index]
            let extraWidth = .horizontalExtra(child, contentWidth)
            var base: f32
            if not childStyle.flexBasis.isAuto() and not childStyle.flexBasis.isNone()
            {
                base = .resolveLength(childStyle.flexBasis, index, contentWidth) + (childStyle.boxSizing == .BorderBox ? 0 : extraWidth)
            }
            else if not childStyle.width.isAuto() and not childStyle.width.isNone()
            {
                base = .resolveLength(childStyle.width, index, contentWidth) + (childStyle.boxSizing == .BorderBox ? 0 : extraWidth)
            }
            else
            {
                base = .intrinsicWidths(child).max
            }

            let left  = .resolveLength(childStyle.margin.left, index, contentWidth)
            let right = .resolveLength(childStyle.margin.right, index, contentWidth)
            let basis = Math.max(.clampWidth(base, childStyle, index, contentWidth, extraWidth), extraWidth)
            lineItems.add(HtmlFlexLineItem{child, basis, left, right})
        }

        var y     = contentY
        var start = 0_u64
        while start < items.count
        {
            var end   = start
            var total = 0.0_f32
            while end < items.count
            {
                let item = ref lineItems[end]
                let next = total + item.basis + item.leftMargin + item.rightMargin + (end > start ? columnGap : 0)
                if style.flexWrap != .NoWrap and end > start and next > contentWidth
                {
                    break
                }

                total = next
                end   += 1
            }

            y += .layoutFlexLine(box, lineItems.toSlice()[start until end], contentX, y, contentWidth, total, columnGap, containing)
            if end < items.count
            {
                y += rowGap
            }

            start = end
        }

        return Math.max(y - contentY, 0)
    }

    // Expands the cross axis of a non-wrapping row flex container after min/explicit height has
    // settled the content box. Multi-line and column containers distribute that room differently.
    mtd expandSingleFlexLine(box: u32, extra, contentWidth: f32)
    {
        if extra <= 0
        {
            return
        }

        let style = ref .styles[.boxes[box].style]
        if style.flexWrap != .NoWrap or
           style.flexDirection == .Column or
           style.flexDirection == .ColumnReverse
        {
            return
        }

        for child in .boxes[box].children where not .styles[.boxes[child].style].isOutOfFlow()
        {
            let childStyle = ref .styles[.boxes[child].style]
            let align      = childStyle.hasAlignSelf ? childStyle.alignSelf : style.alignItems
            switch align
            {
            case .Center:
                .translate(child, 0, extra * 0.5)

            case .End:
                .translate(child, 0, extra)

            case .Stretch:
                if childStyle.height.isAuto()
                {
                    .boxes[child].rect.height    += extra
                    .boxes[child].content.height = Math.max(.boxes[child].rect.height - .verticalExtra(child, contentWidth), 0)
                }

            case .Start, .Baseline:
                break
            }
        }
    }

    // Sizes and places one flex line, then aligns it on both axes.
    mtd layoutFlexLine(box: u32, items: [..] const HtmlFlexLineItem, contentX, lineTop, contentWidth, total, gap: f32, containing: HtmlContainingBlock)->f32
    {
        let style     = ref .styles[.boxes[box].style]
        let itemCount = items.count
        let free      = contentWidth - total

        var sizes: Array!{f32}
        for item in items
        {
            sizes.add(item.basis)
        }

        if free > 0
        {
            var grow = 0.0_f32
            for item in items
            {
                grow += .styles[.boxes[item.box].style].flexGrow
            }

            if grow > 0
            {
                for item, index in items
                {
                    sizes[index] += free * .styles[.boxes[item.box].style].flexGrow / grow
                }
            }
        }
        else if free < 0
        {
            var weight = 0.0_f32
            for item in items
            {
                weight += .styles[.boxes[item.box].style].flexShrink * item.basis
            }

            if weight > 0
            {
                for item, index in items
                {
                    sizes[index] = Math.max(sizes[index] + free * .styles[.boxes[item.box].style].flexShrink * item.basis / weight, 0)
                }
            }
        }

        var used = 0.0_f32
        for item, index in items
        {
            let styleIndex = .boxes[item.box].style
            let extraWidth = .horizontalExtra(item.box, contentWidth)
            sizes[index] = Math.max(.clampWidth(sizes[index], ref .styles[styleIndex], styleIndex, contentWidth, extraWidth), extraWidth)
            used         += sizes[index] + item.leftMargin + item.rightMargin
        }

        used += gap * cast(f32, (itemCount > 0 ? itemCount - 1 : 0))

        var extra = Math.max(contentWidth - used, 0)

        // An automatic side margin on a flex item claims what is left before any distribution
        // does, which is how `margin-left: auto` pushes one item against the far edge.
        var autoMargins = 0_u32
        for item in items
        {
            let itemStyle = ref .styles[.boxes[item.box].style]
            if itemStyle.margin.left.isAuto()
            {
                autoMargins += 1
            }

            if itemStyle.margin.right.isAuto()
            {
                autoMargins += 1
            }
        }

        var autoShare = 0.0_f32
        if autoMargins and extra > 0
        {
            autoShare = extra / cast(f32, autoMargins)
            extra     = 0
        }

        var pen     = contentX
        var between = gap
        switch style.justifyContent
        {
        case .End:
            pen += extra

        case .Center:
            pen += extra * 0.5

        case .SpaceBetween:
            if itemCount > 1
            {
                between = gap + extra / cast(f32, (itemCount - 1))
            }

        case .SpaceAround:
            let slot = extra / cast(f32, itemCount)
            pen     += slot * 0.5
            between = gap + slot

        case .SpaceEvenly:
            let slot = extra / cast(f32, (itemCount + 1))
            pen     += slot
            between = gap + slot

        case .Start:
            break
        }

        var height = 0.0_f32
        for item, index in items
        {
            let itemStyle = ref .styles[.boxes[item.box].style]
            let left      = itemStyle.margin.left.isAuto() ? autoShare : item.leftMargin
            let right     = itemStyle.margin.right.isAuto() ? autoShare : item.rightMargin

            .layoutBlockBox(item.box, pen + left, lineTop, contentWidth, containing, flexBorderWidth: sizes[index])
            height = Math.max(height, .boxes[item.box].rect.height)
            pen    += left + sizes[index] + right + between
        }

        for item in items
        {
            let child      = item.box
            let childStyle = ref .styles[.boxes[child].style]
            let align      = childStyle.hasAlignSelf ? childStyle.alignSelf : style.alignItems
            switch align
            {
            case .Center:
                .translate(child, 0, (height - .boxes[child].rect.height) * 0.5)

            case .End:
                .translate(child, 0, height - .boxes[child].rect.height)

            case .Stretch:
                if childStyle.height.isAuto() and .boxes[child].rect.height < height
                {
                    .boxes[child].rect.height    = height
                    .boxes[child].content.height = Math.max(height - .verticalExtra(child, contentWidth), 0)
                }

            case .Start, .Baseline:
                break
            }
        }

        return height
    }

    // Stacks the children of a column flex container and aligns them across the container.
    mtd layoutFlexColumn(box: u32, items: [..] const u32, contentX, contentY, contentWidth, gap: f32, containing: HtmlContainingBlock)->f32
    {
        let style     = ref .styles[.boxes[box].style]
        let itemCount = items.count
        var y         = contentY
        for index in itemCount
        {
            let child      = items[index]
            let childStyle = ref .styles[.boxes[child].style]
            let align      = childStyle.hasAlignSelf ? childStyle.alignSelf : style.alignItems

            var width = contentWidth
            if align != .Stretch and (childStyle.width.isAuto() or childStyle.width.isNone())
            {
                width = .shrinkToFit(child, .intrinsicWidths(child).max, contentWidth)
            }

            .layoutBlockBox(child, contentX, y, width, containing)
            switch align
            {
            case .Center: .translate(child, (contentWidth - .boxes[child].rect.width) * 0.5, 0)
            case .End:    .translate(child, contentWidth - .boxes[child].rect.width, 0)
            case .Stretch, .Start, .Baseline: break
            }

            y = .boxes[child].rect.bottom()
            if index + 1 < itemCount
            {
                y += gap
            }
        }

        return Math.max(y - contentY, 0)
    }

    // Shares a column's extra height with growing items and moves later items down. Without a
    // growing item the column's main axis keeps its items packed as `justify-content` asks, which is
    // how a shape anchors its text at the middle or the bottom of its box.
    mtd expandFlexColumn(box: u32, extra: f32)
    {
        if extra <= 0
        {
            return
        }

        var grow  = 0.0_f32
        var count = 0_u32
        for child in .boxes[box].children where not .styles[.boxes[child].style].isOutOfFlow()
        {
            grow  += .styles[.boxes[child].style].flexGrow
            count += 1
        }

        if grow <= 0
        {
            .justifyFlexColumn(box, extra, count)
            return
        }

        var shift = 0.0_f32
        for child in .boxes[box].children where not .styles[.boxes[child].style].isOutOfFlow()
        {
            if shift > 0
            {
                .translate(child, 0, shift)
            }

            let childGrow = .styles[.boxes[child].style].flexGrow
            if childGrow > 0
            {
                let addition = extra * childGrow / grow
                .boxes[child].rect.height    += addition
                .boxes[child].content.height += addition
                shift += addition
            }
        }
    }

    // Packs the items of a column that has room to spare along its main axis.
    mtd justifyFlexColumn(box: u32, extra: f32, count: u32)
    {
        var shift   = 0.0_f32
        var between = 0.0_f32
        switch .styles[.boxes[box].style].justifyContent
        {
        case .End:
            shift = extra

        case .Center:
            shift = extra * 0.5

        case .SpaceBetween:
            if count > 1
            {
                between = extra / cast(f32, count - 1)
            }

        case .SpaceAround:
            between = extra / cast(f32, count)
            shift   = between * 0.5

        case .SpaceEvenly:
            between = extra / cast(f32, count + 1)
            shift   = between

        case .Start:
            break
        }

        var offset = shift
        for child in .boxes[box].children where not .styles[.boxes[child].style].isOutOfFlow()
        {
            if offset > 0
            {
                .translate(child, 0, offset)
            }

            offset += between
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

    mtd const tableRowSpan(cell: u32)->u64
    {
        let node = .boxes[cell].node
        if node == HtmlNoNode
        {
            return 1
        }

        let value = catch StrConv.toU64(.document.attribute(node, "rowspan")) { return 1 }
        return Math.clamp(value, 1_u64, HtmlTableRowSpanLimit)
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

        var columns       = 0_u64
        var tableRowCount = 0_u64
        for row in rows where .boxes[row].kind == .TableRow
        {
            tableRowCount += 1
        }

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
                let rowSpan = Math.min(.tableRowSpan(cell), Math.min(overflowed ? 64 : HtmlTableRowSpanLimit, tableRowCount - rowIndex))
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
