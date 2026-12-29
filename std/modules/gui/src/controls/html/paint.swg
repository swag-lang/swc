#global internal

using Core, Pixel

// Draws a laid-out document.
//
// The traversal is the paint order CSS defines — a box's own background and borders, then the
// boxes it contains, then its text — and it prunes any subtree whose rectangle falls outside the
// visible area, which is what lets a document of a hundred thousand boxes draw one screen in the
// time one screen costs.
struct HtmlPainter
{
    #[Swag.View]
    late layout:  *HtmlLayout
    #[Swag.View]
    late painter: *Painter
    #[Swag.View]
    images:       maybe *HtmlImageCache
    renderer:     maybe IRenderer
    #[Swag.View]
    loadingWnd:   maybe *Wnd
    #[Swag.View]
    hoverStyle:   maybe *const HtmlStyleResolver

    visible:                Math.Rectangle
    canvasVisible:          Math.Rectangle
    documentTransform:      Math.Transform2
    hasDocumentTransform:   bool
    transformOverflowClips: bool
    scrollY:                f32
    offsetX:                f32
    pageBottom:             f32

    // The link under the pointer and the theme colour it takes when painted.
    hoverLink   = HtmlNoNode
    focusedLink = HtmlNoNode
    hotLink: Color

    // The box whose background the canvas already carries, which it therefore does not paint.
    canvasBox = HtmlNoNode

    searchNode    = HtmlNoNode
    searchEndNode = HtmlNoNode
    searchStart: u64
    searchEnd:   u64
    selection:   Color

    // The reader's selection, normalized to document order. Both bounds are a text node plus a
    // byte offset into that node's source text, the same coordinates the search hit uses.
    selStartNode = HtmlNoNode
    selEndNode   = HtmlNoNode
    selStartOffset: u64
    selEndOffset:   u64

    scrollTrack:        Color
    scrollThumb:        Color
    scrollBarSize:      f32
    scrollBarHitSize:   f32
    scrollBarHoverSize: f32
    scrollBarExpansion: f32
    scrollThumbMin:     f32
    scrollRest:         f32     // Presence of a bar at rest, as the GUI scroll bars keep it.
    scrollBoxPadding:   f32
    scrollHotThumb:     Color
    scrollPressedThumb: Color
    barHot:             bool     // The pointer is on the bar of `barRegion`.
    barPressed:         bool     // The thumb of `barRegion` is being dragged.

    // The region whose overlay is under the pointer or fading out.
    barRegion = HtmlNoNode
}

// Geometry of one independently scrolling region's vertical bar in canvas coordinates.
struct HtmlRegionScrollBar
{
    box = HtmlNoNode
    hit:   Math.Rectangle
    track: Math.Rectangle
    thumb: Math.Rectangle
}

// Returns the inline items carried by the lines nearest a vertical band.
//
// Lines are ordered by their laid-out top edge. Keeping one neighbour on either side covers the
// small visual escape of superscript and subscript runs while a code listing with hundreds of
// thousands of items still visits only the few lines a viewport can show.
func htmlLineItemRange(box: *const HtmlBox, top, bottom: f32)->struct { first: u64, last: u64 }
{
    var result: #returntype
    if box.lines.isEmpty()
    {
        result.last = box.items.count
        return result
    }

    var low  = 0_u64
    var high = box.lines.count
    while low < high
    {
        let middle = low + (high - low) / 2
        let line   = ref box.lines[middle]
        if line.top + line.height <= top
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    let firstLine = low > 0 ? low - 1 : 0
    low  = 0
    high = box.lines.count
    while low < high
    {
        let middle = low + (high - low) / 2
        if box.lines[middle].top <= bottom
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    var lastLine = low
    if lastLine < box.lines.count
    {
        lastLine += 1
    }

    result.first = box.lines[firstLine].first
    result.last  = box.lines[lastLine - 1].last
    return result
}

impl HtmlPainter
{
    private func withAlpha(color: Color, alpha: f32)->Color
    {
        if alpha >= 1
        {
            return color
        }

        var result = color
        result.a = cast(u8, Math.clamp(cast(f32, color.a) * alpha, 0, 255))
        return result
    }

    // Returns the extra offset a box is drawn at, which is what makes a sticky box hold its
    // place while the reader scrolls past its container.
    private mtd const stickyOffset(box: u32, offset: Math.Point)->f32
    {
        let target = .layout.constBox(box)
        if not target.sticky
        {
            return 0
        }

        // `offset` carries the scroll translation and whatever sticky offsets the ancestors added,
        // so removing the first recovers where this box currently sits in the document.
        let documentY = target.rect.y + offset.y + .scrollY
        let parent    = target.parent
        let limit     = parent == HtmlNoNode ? target.rect.bottom() : .layout.constBox(parent).content.bottom()
        let wanted    = .scrollY + target.stickyTop - documentY
        return Math.clamp(wanted, 0, Math.max(limit - target.rect.bottom(), 0))
    }

    // Fixed content shares viewport coordinates across painting and hit testing.
    private mtd const boxOffset(box: u32, parentOffset: Math.Point)->Math.Point
    {
        if .layout.constBox(box).viewportFixed
        {
            return {}
        }

        return Math.Point{parentOffset.x, parentOffset.y + .stickyOffset(box, parentOffset)}
    }

    // The box's matrix is in layout coordinates, before the scroll and sticky offsets.
    private mtd const paintTransform(box: u32, offset: Math.Point)->Math.Transform2
    {
        var transform = .layout.constBox(box).paintTransform
        if not transform.isIdentity() and (offset.x or offset.y)
        {
            let moved = transform.transformVector(cast(Math.Vector2, offset))
            transform.tx += offset.x - moved.x
            transform.ty += offset.y - moved.y
        }

        return transform
    }

    private mtd const untransformedPoint(box: u32, point, offset: Math.Point)->Math.Point
    {
        let transform = .paintTransform(box, offset)
        return transform.isIdentity() ? point : cast(Math.Point, transform.inverse().transformPoint(cast(Math.Vector2, point)))
    }

    // Returns the stacking level a child contributes to its parent's paint order. CSS ignores
    // `z-index` on statically positioned boxes, so they stay in the ordinary level-zero flow.
    private mtd const stackingLevel(box: u32)->s32
    {
        let style = .layout.constStyle(.layout.constBox(box).style)
        return style.position == .Static ? 0 : style.zIndex
    }

    // Finds the adjacent non-zero stacking level on one side of normal flow.
    private mtd const nextStackingLevel(box: u32, previous: s32, hasPrevious: bool, positive: bool, ascending: bool)->struct { value: s32, found: bool }
    {
        var result: #returntype
        for child in .layout.constBox(box).children
        {
            let level = .stackingLevel(child)
            if level == 0 or (level > 0) != positive
            {
                continue
            }

            if hasPrevious and (ascending ? level <= previous : level >= previous)
            {
                continue
            }

            if result.found and (ascending ? level >= result.value : level <= result.value)
            {
                continue
            }

            result.value = level
            result.found = true
        }

        return result
    }

    // Returns the band geometry is allowed to reach.
    //
    // A document is tens of thousands of pixels tall and its outermost boxes are that tall too.
    // Handing such a shape to the rasterizer asks it to walk a quarter of a million scanlines for
    // the thousand that are visible, and the coordinates leave the range its edge arithmetic is
    // accurate over. Everything is therefore clamped to the visible area first, which changes
    // nothing about what is seen.
    private mtd const band()->Math.Rectangle
    {
        var result = .visible
        result.x      -= result.width
        result.y      -= result.height
        result.width  *= 3
        result.height *= 3
        return result
    }

    // Fills the background through the alpha of a mask picture, centered and contained in the box
    // the way `mask: url(...) center/contain no-repeat` asks.
    private mtd paintMaskedBackground(rect: Math.Rectangle, style: *const HtmlComputedStyle, alpha: f32)
    {
        if not .images or not .renderer
        {
            return
        }

        let source = .layout.pool.text(style.maskImage)
        let entry  = .images.fetch(source)
        if not entry or entry.naturalSize.x <= 0 or entry.naturalSize.y <= 0
        {
            return
        }

        let scale  = Math.min(rect.width / entry.naturalSize.x, rect.height / entry.naturalSize.y)
        var fitted = rect
        fitted.width  = entry.naturalSize.x * scale
        fitted.height = entry.naturalSize.y * scale
        fitted.x      = rect.x + (rect.width - fitted.width) * 0.5
        fitted.y      = rect.y + (rect.height - fitted.height) * 0.5
        discard .images.paintImage(.painter, source, fitted, .layout.deviceScale, HtmlPainter.withAlpha(style.background, alpha))
    }

    // Draws the local CSS background picture over the border box, placed and sized against the
    // padding box. The canvas of the page places it against the whole document instead.
    private mtd paintBackgroundImage(rect: Math.Rectangle, style: *const HtmlComputedStyle, alpha: f32, canvas = false)
    {
        if style.backgroundImage == HtmlNoNode or not .images or not .renderer
        {
            return
        }

        let source = .layout.pool.text(style.backgroundImage)
        let entry  = .images.fetch(source)
        if not entry or entry.naturalSize.x <= 0 or entry.naturalSize.y <= 0
        {
            return
        }

        var area = Math.Rectangle{rect.x + style.borderLeft.width, rect.y + style.borderTop.width,
                                  rect.width - style.borderWidthX(), rect.height - style.borderWidthY()}
        if canvas
        {
            area = {.offsetX, -.scrollY, .layout.viewport.x, Math.max(.layout.documentHeight, .layout.viewport.y)}
        }

        let size = .backgroundTile(style, entry.naturalSize, area)
        if area.width <= 0 or area.height <= 0 or size.x <= 0 or size.y <= 0
        {
            return
        }

        let tile = Math.Rectangle{area.x + .backgroundOffset(style, style.backgroundX, area.width - size.x),
                                  area.y + .backgroundOffset(style, style.backgroundY, area.height - size.y),
                                  size.x, size.y}

        let tint   = HtmlPainter.withAlpha(Color.fromArgb(Argb.White), alpha)
        let across = style.backgroundRepeat == .Both or style.backgroundRepeat == .Horizontal
        let down   = style.backgroundRepeat == .Both or style.backgroundRepeat == .Vertical
        var frame  = rect
        if not across
        {
            frame.intersect({tile.x, frame.y, tile.width, frame.height})
        }

        if not down
        {
            frame.intersect({frame.x, tile.y, frame.width, tile.height})
        }

        if frame.isEmpty()
        {
            return
        }

        // One copy that reaches every side of the box is a plain picture, tiled or not.
        if frame.x >= tile.x and
           frame.y >= tile.y and
           frame.right() <= tile.right() and
           frame.bottom() <= tile.bottom()
        {
            let clipped = frame.width < tile.width or frame.height < tile.height
            if clipped
            {
                .painter.pushClippingRect(frame)
            }

            discard .images.paintEntry(.painter, entry, tile, .layout.deviceScale, tint)
            if clipped
            {
                .painter.popClippingRect()
            }

            return
        }

        .images.paintRepeated(.painter, entry, frame, tile, .layout.deviceScale, tint)
    }

    // Returns where a background picture starts along one axis, given the room left beside it.
    private mtd const backgroundOffset(style: *const HtmlComputedStyle, position: HtmlBackgroundOffset, room: f32)->f32
    {
        var context: HtmlLengthContext
        context.fontSize       = style.fontSize
        context.viewportWidth  = .layout.viewport.x
        context.viewportHeight = .layout.viewport.y
        context.hasBasis       = true
        context.basis          = room
        let distance = position.offset.resolve(.layout.pool, context)
        return position.fromEnd ? room - distance : distance
    }

    // Returns the drawn size of one copy of a background picture. An axis left automatic follows
    // the other one, so the picture keeps its proportions.
    private mtd const backgroundTile(style: *const HtmlComputedStyle, natural: Math.Vector2, area: Math.Rectangle)->Math.Vector2
    {
        let scaleX = area.width / natural.x
        let scaleY = area.height / natural.y
        switch style.backgroundFit
        {
        case .Cover:
            let scale = Math.max(scaleX, scaleY)
            return {natural.x * scale, natural.y * scale}

        case .Contain:
            let scale = Math.min(scaleX, scaleY)
            return {natural.x * scale, natural.y * scale}

        case .Lengths:
            break
        }

        let autoWidth  = style.backgroundWidth.isAuto()
        let autoHeight = style.backgroundHeight.isAuto()
        if autoWidth and autoHeight
        {
            return natural
        }

        var context: HtmlLengthContext
        context.fontSize       = style.fontSize
        context.viewportWidth  = .layout.viewport.x
        context.viewportHeight = .layout.viewport.y
        context.hasBasis       = true
        context.basis          = area.width
        let width = style.backgroundWidth.resolve(.layout.pool, context)
        context.basis = area.height
        let height = style.backgroundHeight.resolve(.layout.pool, context)
        return {autoWidth ? height * natural.x / natural.y : width, autoHeight ? width * natural.y / natural.x : height}
    }

    // Draws only the shadow ink outside the caster, including when its background is transparent.
    private mtd paintBoxShadow(rect: Math.Rectangle, style: *const HtmlComputedStyle, alpha: f32)
    {
        if style.boxShadow == HtmlNoNode or style.masked or style.clipPath != HtmlNoNode
        {
            return
        }

        let shadow = ref .layout.pool.boxShadows[style.boxShadow]
        let color  = HtmlPainter.withAlpha(shadow.hasColor ? shadow.color : style.color, alpha)
        let bounds = shadow.inkBounds(rect)
        if not color.a or bounds.isEmpty() or not bounds.intersects(.visible)
        {
            return
        }

        let tl = style.radiusTopLeft
        let tr = style.radiusTopRight
        let br = style.radiusBottomRight
        let bl = style.radiusBottomLeft
        .painter.startClippingRegion()
        .painter.fillRect(bounds, Argb.White)
        .painter.setClippingRegionMode(.Clear)
        .painter.fillRoundRect(rect, tl, tr, br, bl, Argb.White)
        .painter.endClippingRegion()
        defer .painter.resetClippingRegion()

        var shape    = shadow.shape(rect)
        let distance = shadow.fringe()
        if not distance
        {
            .painter.fillRoundRect(shape, shadow.spreadRadius(tl), shadow.spreadRadius(tr), shadow.spreadRadius(br), shadow.spreadRadius(bl), color)
            return
        }

        let inset  = Math.min(distance, Math.min(shape.width, shape.height) * 0.5)
        let radius = Math.max(shadow.spreadRadius(Math.min(Math.min(tl, tr), Math.min(br, bl))) - inset, 0)
        shape.inflate(-inset)
        .painter.fillShadow(shape, radius, distance + inset, HtmlPainter.withAlpha(color, inset / distance))
    }

    // Fills the background and strokes the borders of one box.
    private mtd paintDecorations(rect: Math.Rectangle, style: *const HtmlComputedStyle, alpha: f32, skipBackground = false)
    {
        if style.masked and style.maskImage != HtmlNoNode and style.background.a and not skipBackground
        {
            .paintMaskedBackground(rect, style, alpha)
        }

        if style.clipPath != HtmlNoNode
        {
            .paintClippedDecorations(rect, style, alpha)
            return
        }

        // Each corner keeps its own radius. A box is rounded as soon as one of them is.
        let tl      = style.radiusTopLeft
        let tr      = style.radiusTopRight
        let br      = style.radiusBottomRight
        let bl      = style.radiusBottomLeft
        let rounded = tl > 0 or tr > 0 or br > 0 or bl > 0

        if style.background.a and not style.masked and not skipBackground
        {
            let ground = HtmlPainter.withAlpha(style.background, alpha)
            let area   = Math.Rectangle.intersect(rect, .band())
            if rounded
            {
                .painter.fillRoundRect(rect.height < .band().height ? rect : area, tl, tr, br, bl, ground)
            }
            else
            {
                .painter.fillRect(area, ground)
            }
        }

        if not skipBackground
        {
            if not style.gradientBehind
            {
                .paintBackgroundImage(rect, style, alpha)
            }

            if style.gradient != HtmlNoNode
            {
                .paintGradient(rect, style, alpha, tl)
            }

            if style.gradientBehind
            {
                .paintBackgroundImage(rect, style, alpha)
            }
        }

        // One stroke can trace a rounded ring only while the four sides agree on what to draw.
        // Where they do not, the box falls back to the mitred sides below: its corners are then
        // square, which is the one approximation this painter makes.
        if rounded and .hasUniformBorder(style)
        {
            // A border belongs inside the box it frames. Centred on the outline, half of it would
            // hang outside the element and paint over whatever sits beside it, which is also what
            // the mitred sides below never do.
            var pen = Pen.createSolid(HtmlPainter.withAlpha(style.borderTop.color, alpha), style.borderTop.width)
            if style.borderTop.style == .Dashed
            {
                pen = Pen.createDash(.Dash, HtmlPainter.withAlpha(style.borderTop.color, alpha), style.borderTop.width)
            }
            else if style.borderTop.style == .Dotted
            {
                pen = Pen.createDash(.Dot, HtmlPainter.withAlpha(style.borderTop.color, alpha), style.borderTop.width)
            }

            // A double border is two thin rings, one against each edge of the border area.
            if style.borderTop.style == .Double and style.borderTop.width >= 3
            {
                let ring  = HtmlPainter.doubleStroke(style.borderTop.width)
                let inset = style.borderTop.width - ring
                var inner = rect
                inner.x      += inset
                inner.y      += inset
                inner.width  -= inset * 2
                inner.height -= inset * 2
                var outerPen = Pen.createSolid(HtmlPainter.withAlpha(style.borderTop.color, alpha), ring)
                outerPen.borderPos = .Inside
                .painter.drawRoundRect(rect, tl, tr, br, bl, outerPen)
                var innerPen = Pen.createSolid(HtmlPainter.withAlpha(style.borderTop.color, alpha), ring)
                innerPen.borderPos = .Inside
                .painter.drawRoundRect(inner, Math.max(tl - inset, 0), Math.max(tr - inset, 0), Math.max(br - inset, 0), Math.max(bl - inset, 0), innerPen)
                return
            }

            pen.borderPos = .Inside
            .painter.drawRoundRect(rect, tl, tr, br, bl, pen)
            return
        }

        // Border sides meet on the diagonal of the corner they share. Drawing each as a rectangle
        // instead is invisible while the four are the same color, and wrong the moment they are
        // not — including the widespread idiom that makes a triangle out of a zero-sized box and
        // three borders, only one of which is opaque.
        let left     = rect.x
        let top      = rect.y
        let right    = rect.right()
        let bottom   = rect.bottom()
        let inLeft   = left + style.borderLeft.width
        let inTop    = top + style.borderTop.width
        let inRight  = right - style.borderRight.width
        let inBottom = bottom - style.borderBottom.width

        // A side is a trapezoid when its neighbours differ in colour, and a rectangle otherwise.
        // A dashed, dotted or double side repeats marks along its length, which a trapezoid cannot
        // carry: it stays a rectangle and overlaps its neighbours at the corner.
        let mitred = .hasDistinctSides(style)
        if style.borderTop.width > 0 and style.borderTop.style != .None
        {
            let color = HtmlPainter.withAlpha(style.borderTop.color, alpha)
            if mitred and style.borderTop.style == .Solid
            {
                .fillQuad(left, top, right, top, inRight, inTop, inLeft, inTop, color)
            }
            else
            {
                .fillSide(left, top, right - left, style.borderTop.width, color, style.borderTop.style)
            }
        }

        if style.borderBottom.width > 0 and style.borderBottom.style != .None
        {
            let color = HtmlPainter.withAlpha(style.borderBottom.color, alpha)
            if mitred and style.borderBottom.style == .Solid
            {
                .fillQuad(inLeft, inBottom, inRight, inBottom, right, bottom, left, bottom, color)
            }
            else
            {
                .fillSide(left, inBottom, right - left, style.borderBottom.width, color, style.borderBottom.style)
            }
        }

        if style.borderLeft.width > 0 and style.borderLeft.style != .None
        {
            let color = HtmlPainter.withAlpha(style.borderLeft.color, alpha)
            if mitred and style.borderLeft.style == .Solid
            {
                .fillQuad(left, top, inLeft, inTop, inLeft, inBottom, left, bottom, color)
            }
            else
            {
                .fillSide(left, top, style.borderLeft.width, bottom - top, color, style.borderLeft.style)
            }
        }

        if style.borderRight.width > 0 and style.borderRight.style != .None
        {
            let color = HtmlPainter.withAlpha(style.borderRight.color, alpha)
            if mitred and style.borderRight.style == .Solid
            {
                .fillQuad(inRight, inTop, right, top, right, bottom, inRight, inBottom, color)
            }
            else
            {
                .fillSide(inRight, top, style.borderRight.width, bottom - top, color, style.borderRight.style)
            }
        }
    }

    // Resolves `polygon()` pairs against the painted border box. This covers the generated
    // documentation's cut cards, tags, and outline buttons while retaining the same percentage
    // and `calc()` rules as the rest of the style engine.
    private mtd clipPolygon(rect: Math.Rectangle, style: *const HtmlComputedStyle)->Array!{Math.Vector2}
    {
        var result: #returntype
        let parsed = htmlFunctionArguments(.layout.pool.text(style.clipPath), "polygon")
        if not parsed.matched or parsed.arguments.count < 3
        {
            return result
        }

        var values:  HtmlValuePool
        var context: HtmlLengthContext
        context.fontSize       = style.fontSize
        context.rootFontSize   = .layout.rootFontSize
        context.viewportWidth  = .layout.viewport.x
        context.viewportHeight = .layout.viewport.y
        context.hasBasis       = true

        for argument in parsed.arguments
        {
            let coordinates = htmlSplitValue(argument.toString())
            if coordinates.count != 2
            {
                result.clear()
                return result
            }

            context.basis = rect.width
            let x  = htmlParseLength(ref values, coordinates[0].toString(), context)
            let px = x.length.resolve(ref values, context)
            context.basis = rect.height
            let y  = htmlParseLength(ref values, coordinates[1].toString(), context)
            let py = y.length.resolve(ref values, context)
            if not x.matched or not y.matched
            {
                result.clear()
                return result
            }

            result.add(HtmlPainter.point(rect.x + px, rect.y + py))
        }

        return result
    }

    // Paints a clipped fill and, when the four border sides form one outline, traces that same
    // polygon. Different side colors are intentionally omitted: clipping each of those sides
    // needs polygon intersection rather than a misleading rectangular approximation.
    private mtd paintClippedDecorations(rect: Math.Rectangle, style: *const HtmlComputedStyle, alpha: f32)
    {
        var points = .clipPolygon(rect, style)
        if points.count < 3
        {
            return
        }

        if style.background.a and not style.masked
        {
            .painter.fillPolygon(points.toSlice(), Brush.createSolid(HtmlPainter.withAlpha(style.background, alpha)))
        }

        let border = ref style.borderTop
        if border.width <= 0 or border.style == .None or not border.color.a
        {
            return
        }

        if style.borderRight.width != border.width or
           style.borderBottom.width != border.width or
           style.borderLeft.width != border.width
        {
            return
        }

        if style.borderRight.color != border.color or
           style.borderBottom.color != border.color or
           style.borderLeft.color != border.color
        {
            return
        }

        var path: LinePath
        path.start(points[0].x, points[0].y)
        for index in 1 until points.count
        {
            path.lineTo(points[index].x, points[index].y)
        }

        path.close()
        .painter.drawPath(ref path, HtmlPainter.withAlpha(border.color, alpha), border.width)
    }

    // Reports whether one stroke can draw the whole border: every side present, and all four
    // agreeing on width and colour.
    private func hasUniformBorder(style: *const HtmlComputedStyle)->bool
    {
        if style.borderTop.width <= 0 or style.borderTop.style == .None
        {
            return false
        }

        if style.borderRight.width != style.borderTop.width or style.borderRight.style != style.borderTop.style
        {
            return false
        }

        if style.borderBottom.width != style.borderTop.width or style.borderBottom.style != style.borderTop.style
        {
            return false
        }

        if style.borderLeft.width != style.borderTop.width or style.borderLeft.style != style.borderTop.style
        {
            return false
        }

        return not hasDistinctSides(style)
    }

    // Reports whether the four sides differ enough for the diagonal between them to be visible.
    private func hasDistinctSides(style: *const HtmlComputedStyle)->bool
    {
        if style.borderTop.color != style.borderBottom.color
        {
            return true
        }

        if style.borderLeft.color != style.borderRight.color
        {
            return true
        }

        if style.borderTop.color != style.borderLeft.color
        {
            return true
        }

        return false
    }

    // A double border is two strokes separated by a gap, each a third of the border width.
    private func doubleStroke(width: f32)->f32
    {
        return Math.max(Math.round(width / 3), 1)
    }

    private mtd fillSide(x, y, width, height: f32, color: Color, kind: HtmlBorderStyle = .Solid)
    {
        if not color.a
        {
            return
        }

        var side: Math.Rectangle
        side.x      = x
        side.y      = y
        side.width  = width
        side.height = height

        // A dashed or dotted side repeats a mark along its length: a dot is as long as the side
        // is thick, a dash three times that, and the gap leaves room for one more mark's worth.
        if kind == .Dashed or kind == .Dotted
        {
            let horizontal = width >= height
            let thick      = Math.max(horizontal ? height : width, 1)
            let mark       = kind == .Dotted ? thick : thick * 3
            let gap        = kind == .Dotted ? thick : thick * 1.5
            let length     = horizontal ? width : height
            var at         = 0.0
            while at < length
            {
                let run   = Math.min(mark, length - at)
                var piece = side
                if horizontal
                {
                    piece.x     = x + at
                    piece.width = run
                }
                else
                {
                    piece.y      = y + at
                    piece.height = run
                }

                .painter.fillRect(Math.Rectangle.intersect(piece, .band()), color)
                at += mark + gap
            }

            return
        }

        // A double side keeps its two outer strokes and leaves the middle open. Below three
        // pixels there is no room for the gap, and it stays solid.
        if kind == .Double
        {
            let horizontal = width >= height
            let thick      = horizontal ? height : width
            if thick >= 3
            {
                let stroke = HtmlPainter.doubleStroke(thick)
                var near   = side
                var far    = side
                if horizontal
                {
                    near.height = stroke
                    far.y       = y + height - stroke
                    far.height  = stroke
                }
                else
                {
                    near.width = stroke
                    far.x      = x + width - stroke
                    far.width  = stroke
                }

                .painter.fillRect(Math.Rectangle.intersect(near, .band()), color)
                .painter.fillRect(Math.Rectangle.intersect(far, .band()), color)
                return
            }
        }

        .painter.fillRect(Math.Rectangle.intersect(side, .band()), color)
    }

    // Fills one border side as the trapezoid it really is, its corners given in order around the
    // shape.
    private mtd fillQuad(ax, ay, bx, by, cx, cy, dx, dy: f32, color: Color)
    {
        if not color.a
        {
            return
        }

        var points: Array!{Math.Vector2}
        points.add(HtmlPainter.point(ax, ay))
        points.add(HtmlPainter.point(bx, by))
        points.add(HtmlPainter.point(cx, cy))
        points.add(HtmlPainter.point(dx, dy))
        .painter.fillPolygon(points.toSlice(), Brush.createSolid(color))
    }

    private func point(x, y: f32)->Math.Vector2
    {
        var result: #returntype
        result.x = x
        result.y = y
        return result
    }

    // Draws the text decorations a run carries, in the color the document chose for them.
    private mtd paintDecorationLines(item: *const HtmlInlineItem, style: *const HtmlComputedStyle, alpha: f32, x: f32, y: f32)
    {
        if style.textDecoration == .None
        {
            return
        }

        let color     = HtmlPainter.withAlpha(style.hasDecorationColor ? style.textDecorationColor : style.color, alpha)
        let thickness = style.textDecorationThickness > 0 ? style.textDecorationThickness : Math.max(Math.round(style.fontSize / 14), 1)
        let offset    = style.textUnderlineOffset != 0 ? style.textUnderlineOffset : thickness
        if style.textDecoration.has(.Underline)
        {
            .paintDecorationLine(Math.Rectangle{x, Math.round(y + item.ascent + offset), item.width, thickness}, color, style.textDecorationStyle)
        }

        if style.textDecoration.has(.Overline)
        {
            .paintDecorationLine(Math.Rectangle{x, Math.round(y), item.width, thickness}, color, style.textDecorationStyle)
        }

        if style.textDecoration.has(.LineThrough)
        {
            .paintDecorationLine(Math.Rectangle{x, Math.round(y + item.ascent * 0.68), item.width, thickness}, color, style.textDecorationStyle)
        }
    }

    private mtd paintDecorationLine(rect: Math.Rectangle, color: Color, style: HtmlTextDecorationStyle)
    {
        if style == .Solid
        {
            .painter.fillRect(rect, color)
            return
        }

        let dot = Math.max(rect.height, 1)
        var x   = rect.x
        while x < rect.right()
        {
            .painter.fillRect(Math.Rectangle{x, rect.y, Math.min(dot, rect.right() - x), rect.height}, color)
            x += dot * 2
        }
    }

    // Reports whether a node is `ancestor` or sits under it.
    private mtd const isInside(node: u32, ancestor: u32)->bool
    {
        var walk = node
        while walk != HtmlNoNode
        {
            if walk == ancestor
            {
                return true
            }

            walk = .layout.document.constNode(walk).parent
        }

        return false
    }

    // Inline links share their containing box. Draw one ring for each visible line fragment.
    private mtd paintFocusedLinkItems(target: *const HtmlBox, first, last: u64, offset: Math.Point)
    {
        if .focusedLink == HtmlNoNode or .layout.nodeBox.tryFind(.focusedLink)
        {
            return
        }

        var band: Math.Rectangle
        for index in first until last
        {
            let item = ref target.items[index]
            if not item.visible or
               item.width <= 0 or
               not .isInside(item.node, .focusedLink) or
               not .styleVisible(.layout.constStyle(item.style))
            {
                continue
            }

            let area = Math.Rectangle{item.x + offset.x, item.y + offset.y, item.width, item.ascent + item.descent}
            if band.isEmpty()
            {
                band = area
            }
            else if area.y >= band.bottom()
            {
                .layout.theme.drawFocusRing(.painter, band)
                band = area
            }
            else
            {
                band.combine(area)
            }
        }

        .layout.theme.drawFocusRing(.painter, band)
    }

    // Fills the width of a tab with its leader, in the glyphs the leader names, aligned to the end of the tab.
    private mtd paintLeader(item: *const HtmlInlineItem, style: *const HtmlComputedStyle, alpha: f32, x, y: f32)
    {
        var glyph = "."
        if item.leader == .Hyphen
        {
            glyph = "-"
        }
        else if item.leader == .Underscore
        {
            glyph = "_"
        }

        let step = .layout.measure(item.style, glyph)
        if step <= 0 or item.width < step
        {
            return
        }

        let count = cast(u64, Math.floor(item.width / step))
        var text: String
        for _ in count
        {
            text += glyph
        }

        let font = .layout.font(item.style)
        .paintTextRun(text.toString(), style, font, HtmlPainter.withAlpha(style.color, alpha), x + item.width - cast(f32, count) * step, y)
    }

    // Draws the bar stops of a block: a vertical rule at each one, over the height of every line.
    private mtd paintTabBars(target: *const HtmlBox, offset: Math.Point, alpha: f32)
    {
        let style = .layout.constStyle(target.style)
        for stop in style.tabStops[0 until style.tabStopCount] where stop.kind == .Bar
        {
            for line in target.lines
            {
                let x = line.left + style.tabOrigin + stop.position + offset.x
                let y = line.top + offset.y
                if y > .visible.bottom() or y + line.height < .visible.y
                {
                    continue
                }

                .painter.fillRect(Math.Rectangle{x, y, Math.max(style.fontSize / 12, 1), line.height}, HtmlPainter.withAlpha(style.color, alpha))
            }
        }
    }

    // Draws the inline content of one box.
    private mtd paintItems(box: u32, offset: Math.Point, alpha: f32)
    {
        let target = .layout.constBox(box)
        let range  = htmlLineItemRange(target, .visible.y - offset.y, .visible.bottom() - offset.y)
        if .layout.constStyle(target.style).tabStopCount
        {
            .paintTabBars(target, offset, alpha)
        }

        for index in range.first until range.last
        {
            let item = ref target.items[index]

            // The edges of an inline element hold its padding and border: its background covers
            // them, so the chip around a `code` run reaches past the glyphs.
            if (item.kind == .OpenInline or item.kind == .CloseInline) and
               item.width > 0 and
               item.style != target.style
            {
                let edgeStyle = .layout.constStyle(item.style)
                if .styleVisible(edgeStyle)
                {
                    let padTop    = item.ascent * 0.28
                    let padBottom = item.descent * 0.4
                    let edgeY     = item.y + offset.y
                    if edgeY <= .visible.bottom() and edgeY + item.ascent + item.descent >= .visible.y
                    {
                        let edge = Math.Rectangle{item.x + offset.x, edgeY - padTop, item.width, item.ascent + item.descent + padTop + padBottom}
                        if edgeStyle.background.a
                        {
                            .painter.fillRect(edge, HtmlPainter.withAlpha(edgeStyle.background, alpha))
                        }

                        .paintInlineBorders(edge, edgeStyle, alpha, item.kind == .OpenInline, item.kind == .CloseInline)
                    }
                }

                continue
            }

            if not item.visible
            {
                continue
            }

            // An atomic inline owns a real box, whose extent can be much taller than the font
            // metrics carried by its line item. Let paintBox prune it by that box's bounds.
            let style = .layout.constStyle(item.style)
            if item.kind == .Atomic
            {
                if item.box != HtmlNoNode
                {
                    .paintBox(item.box, offset, alpha * style.opacity)
                }

                continue
            }

            if not .styleVisible(style)
            {
                continue
            }

            let x = item.x + offset.x
            let y = item.y + offset.y
            if y > .visible.bottom() or y + item.ascent + item.descent < .visible.y
            {
                continue
            }

            // A block's background was already painted with its box. Painting it again for every
            // text run can cover the preceding line's descenders when the runs are close together.
            // Inline descendants have no box of their own, so their fragments still paint here.
            if style.background.a and item.style != target.style
            {
                let padTop    = item.ascent * 0.28
                let padBottom = item.descent * 0.4
                .painter.fillRect(Math.Rectangle{x, y - padTop, item.width, item.ascent + item.descent + padTop + padBottom}, HtmlPainter.withAlpha(style.background, alpha))
            }

            if item.style != target.style and (item.kind == .Text or item.kind == .Space)
            {
                let padTop    = item.ascent * 0.28
                let padBottom = item.descent * 0.4
                .paintInlineBorders(Math.Rectangle{x, y - padTop, item.width, item.ascent + item.descent + padTop + padBottom}, style, alpha, false, false)
            }

            .paintSelectionHit(item, alpha, x, y)
            .paintSearchHit(item, alpha, x, y)

            if item.kind == .Space or item.kind == .Tab
            {
                if item.kind == .Tab and item.leader != .None
                {
                    .paintLeader(item, style, alpha, x, y)
                }

                .paintDecorationLines(item, style, alpha, x, y)
                continue
            }

            let font      = .layout.font(item.style)
            let hot       = .hoverLink != HtmlNoNode and .hotLink.a and .isInside(item.node, .hoverLink)
            let ink       = HtmlPainter.withAlpha(hot ? .hotLink : style.color, item.style == target.style ? alpha : alpha * style.opacity)
            let boxStyle  = .layout.constStyle(target.style)
            let clipRight = target.content.right() + offset.x
            let ellipsis  = boxStyle.textOverflowEllipsis and
                            boxStyle.overflowX != .Visible and
                            style.whiteSpace == .NoWrap and
                            x + item.width > clipRight
            if ellipsis and clipRight > x
            {
                .paintEllipsized(item, style, font, ink, x, y, clipRight - x)
            }
            else if item.hyphenAtBreak
            {
                // The soft hyphen only exists where the line actually broke.
                var hyphenated: String = .layout.inlineText(item)
                hyphenated += "-"
                .paintTextRun(hyphenated.toString(), style, font, ink, x, y)
            }
            else
            {
                .paintTextRun(.layout.inlineText(item), style, font, ink, x, y)
            }

            .paintDecorationLines(item, style, alpha, x, y)
        }

        .paintFocusedLinkItems(target, range.first, range.last, offset)
    }

    // Paints a `linear-gradient()` over a box: the angle or side the function names, then its color
    // stops, each placed where it says or spread evenly between the stops around it.
    private mtd paintGradient(rect: Math.Rectangle, style: *const HtmlComputedStyle, alpha: f32, radius: f32)
    {
        let parsed = htmlFunctionArguments(.layout.pool.text(style.gradient), "linear-gradient")
        if not parsed.matched or parsed.arguments.count < 2 or rect.width <= 0 or rect.height <= 0
        {
            return
        }

        // The direction defaults to "to bottom"; a leading argument that is not a color names it.
        var dirX  = 0.0
        var dirY  = 1.0
        var first = 0_u64
        let lead  = Latin1.trim(parsed.arguments[0].toString())
        if lead.count and not htmlParseColor(lead).matched and not (lead[0] == 'r' or lead[0] == 'h')
        {
            first = 1
            if lead.count > 3 and lead[0] == 't' and lead[1] == 'o' and lead[2] == ' '
            {
                var sx    = 0.0
                var sy    = 0.0
                let words = htmlSplitValue(lead[3 to])
                for word in words
                {
                    switch word.toString()
                    {
                    case "right":  sx = 1
                    case "left":   sx = -1
                    case "bottom": sy = 1
                    case "top":    sy = -1
                    }
                }

                if sx != 0 and sy != 0
                {
                    // A corner keeps its opposite corners on the 50% line.
                    let length = Math.sqrt(rect.width * rect.width + rect.height * rect.height)
                    dirX = sx * rect.height / length
                    dirY = sy * rect.width / length
                }
                else
                {
                    dirX = sx
                    dirY = sy
                }
            }
            else
            {
                let angle = htmlParseNumber(lead)
                if not angle.eat
                {
                    return
                }

                var degrees = angle.value
                if lead.count >= angle.eat + 4 and lead[angle.eat until angle.eat + 4] == "turn"
                {
                    degrees *= 360
                }
                else if lead.count >= angle.eat + 3 and lead[angle.eat until angle.eat + 3] == "rad"
                {
                    degrees *= 57.29578
                }

                let radians = degrees * 0.017453292
                dirX = Math.sin(radians)
                dirY = -Math.cos(radians)
            }
        }

        let length = Math.abs(rect.width * dirX) + Math.abs(rect.height * dirY)
        if length <= 0
        {
            return
        }

        let centerX = rect.x + rect.width * 0.5
        let centerY = rect.y + rect.height * 0.5
        var colors:  Array!{Color}
        var offsets: Array!{f32}
        var known:   Array!{bool}
        for index in first until parsed.arguments.count
        {
            let parts = htmlSplitValue(Latin1.trim(parsed.arguments[index].toString()))
            if not parts.count
            {
                continue
            }

            let color = htmlParseColor(parts[0].toString())
            if not color.matched
            {
                continue
            }

            var offset = 0.0
            var placed = false
            if parts.count > 1
            {
                let number = htmlParseNumber(parts[1].toString())
                if number.eat
                {
                    let unit = parts[1].toString()[number.eat to]
                    if unit == "%"
                    {
                        offset = number.value / 100
                        placed = true
                    }
                    else if unit == "px"
                    {
                        offset = number.value / length
                        placed = true
                    }
                }
            }

            colors.add(color.color)
            offsets.add(offset)
            known.add(placed)
        }

        if colors.count < 2
        {
            return
        }

        // Unplaced stops spread evenly between the placed ones around them.
        if not known[0]
        {
            offsets[0] = 0
        }

        if not known[colors.count - 1]
        {
            offsets[colors.count - 1] = 1
        }

        var anchor = 0_u64
        for index in 1 until colors.count
        {
            if index == colors.count - 1 or known[index]
            {
                let span = index - anchor
                for between in 1 until span
                {
                    offsets[anchor + between] = offsets[anchor] + (offsets[index] - offsets[anchor]) * cast(f32, between) / cast(f32, span)
                }

                anchor = index
            }
        }

        var brush = Brush.createLinearGradient(centerX - dirX * length * 0.5, centerY - dirY * length * 0.5, centerX + dirX * length * 0.5, centerY + dirY * length * 0.5, colors[0], colors[1])
        brush.gradientStops.clear()
        var previous = 0.0
        for index in colors.count
        {
            previous = Math.max(previous, offsets[index])
            brush.addGradientStop(previous, HtmlPainter.withAlpha(colors[index], alpha))
        }

        if radius > 0
        {
            .painter.fillRoundRect(rect, radius, radius, brush)
        }
        else
        {
            .painter.fillRect(Math.Rectangle.intersect(rect, .band()), brush)
        }
    }

    // Strokes the borders of an inline element along one fragment: the top and bottom run the
    // whole way, the left one belongs to the fragment that opens the element and the right one to
    // the fragment that closes it.
    private mtd paintInlineBorders(rect: Math.Rectangle, style: *const HtmlComputedStyle, alpha: f32, opens, closes: bool)
    {
        // Only an inline element frames its fragments; a block's own text sits inside the box
        // that already drew its borders.
        if style.display != .Inline
        {
            return
        }

        if style.borderTop.width > 0 and style.borderTop.style != .None
        {
            .fillSide(rect.x, rect.y, rect.width, style.borderTop.width, HtmlPainter.withAlpha(style.borderTop.color, alpha), style.borderTop.style)
        }

        if style.borderBottom.width > 0 and style.borderBottom.style != .None
        {
            .fillSide(rect.x, rect.bottom() - style.borderBottom.width, rect.width, style.borderBottom.width, HtmlPainter.withAlpha(style.borderBottom.color, alpha), style.borderBottom.style)
        }

        if opens and style.borderLeft.width > 0 and style.borderLeft.style != .None
        {
            .fillSide(rect.x, rect.y, style.borderLeft.width, rect.height, HtmlPainter.withAlpha(style.borderLeft.color, alpha), style.borderLeft.style)
        }

        if closes and style.borderRight.width > 0 and style.borderRight.style != .None
        {
            .fillSide(rect.right() - style.borderRight.width, rect.y, style.borderRight.width, rect.height, HtmlPainter.withAlpha(style.borderRight.color, alpha), style.borderRight.style)
        }
    }

    private mtd paintTextRun(text: string, style: *const HtmlComputedStyle, font: *Font, ink: Color, x, y: f32)
    {
        if style.letterSpacing != 0
        {
            // Extra tracking is a property of the shaped run, not of the draw call, so a run
            // that asks for it is shaped here rather than drawn straight.
            var shaped = Painter.shapeRun(text, font, DefaultTextTabSize, style.letterSpacing)
            .painter.drawShapedRun(x, y, ref shaped, font, Brush.createSolid(ink))
        }
        else
        {
            .painter.drawString(x, y, text, font, ink)
        }
    }

    // Draws the longest UTF-8 prefix that leaves room for a visible truncation marker.
    private mtd paintEllipsized(item: *const HtmlInlineItem, style: *const HtmlComputedStyle, font: *Font, ink: Color, x, y, room: f32)
    {
        const Marker = "..."
        let markerWidth = .layout.measure(item.style, Marker)
        if room < markerWidth
        {
            return
        }

        let source = .layout.inlineText(item)
        var end    = 0_u64
        while end < source.count
        {
            let {c: _, eat} = Utf8.decodeRune(source[end to])
            let next        = end + eat
            if .layout.measure(item.style, source[0 until next]) + markerWidth > room
            {
                break
            }

            end = next
        }

        var clipped: String
        if end
        {
            clipped += source[0 until end]
        }

        clipped += Marker
        .paintTextRun(clipped.toString(), style, font, ink, x, y)
    }

    // Returns the horizontal span a source-offset range covers inside an item, measured with the
    // same font the item is drawn with. An item whose drawn text no longer maps one-to-one onto
    // its source range answers with its whole width.
    private mtd coveredSpan(item: *const HtmlInlineItem, rangeStart, rangeEnd: u64, x: f32)->struct { left: f32, width: f32 }
    {
        var result: #returntype
        result.left  = x
        result.width = item.width

        if item.mapsSource()
        {
            let text  = .layout.inlineText(item)
            let start = Math.max(rangeStart, item.sourceStart) - item.sourceStart
            let end   = Math.min(rangeEnd, item.sourceEnd) - item.sourceStart

            // A range that starts before this item has an empty prefix, and an empty range cannot
            // reach a user opSlice: its inclusive upper bound would underflow.
            if start
            {
                result.left += .layout.measure(item.style, text[0 until start])
            }

            result.width = start < end ? .layout.measure(item.style, text[start until end]) : 0
        }

        return result
    }

    // Reports whether a box can show a part of the match. The text runs of a box follow the
    // document, so its first and last ones tell without reading the runs between them, which would
    // take longer than a frame in a long document. Generated text has no node and decides nothing.
    private mtd const mayHoldSearch(box: *const HtmlBox)->bool
    {
        var first = 0_u64
        while first < box.items.count and
              box.items[first].kind != .Text and
              box.items[first].kind != .Space
        {
            first += 1
        }

        if first == box.items.count
        {
            return false
        }

        var last = box.items.count - 1
        while box.items[last].kind != .Text and box.items[last].kind != .Space
        {
            last -= 1
        }

        let head = box.items[first].node
        let tail = box.items[last].node
        return (head == HtmlNoNode or head <= .searchEndNode) and (tail == HtmlNoNode or tail >= .searchNode)
    }

    // Reports the union of the laid-out runs covered by the current search range, in canvas
    // coordinates. It is exactly the band `paintSearchHit` fills, so a marker drawn over the view
    // frames what the view highlighted rather than a second rectangle beside it. Presentation
    // stays outside the HTML engine; this only exports its geometry.
    mtd searchMatchRect(result: *Math.Rectangle)->bool
    {
        if .searchNode == HtmlNoNode or (.searchNode == .searchEndNode and .searchEnd <= .searchStart)
        {
            return false
        }

        var found: bool
        for ref box, boxIndex in .layout.boxes
        {
            if not .mayHoldSearch(box)
            {
                continue
            }

            for ref item in box.items where item.visible
            {
                let range = .searchRangeInNode(item.node)
                if not range.has or range.end <= item.sourceStart or range.start >= item.sourceEnd
                {
                    continue
                }

                if .pageBottom > .scrollY and
                   (item.y >= .pageBottom or item.y + item.ascent + item.descent <= .scrollY)
                {
                    continue
                }

                let span = .coveredSpan(item, range.start, range.end, item.x)
                if span.width <= 0
                {
                    continue
                }

                let fixed     = .layout.isViewportFixed(cast(u32, boxIndex))
                let pan       = fixed ? Math.Point{} : Math.Point{.offsetX, -.scrollY}
                let padTop    = item.ascent * 0.28
                let padBottom = item.descent * 0.4
                var rect      = Math.Rectangle{span.left, item.y - padTop, span.width,
                                               item.ascent + item.descent + padTop + padBottom}
                var ancestor  = cast(u32, boxIndex)
                var transform = Math.Transform2.Identity
                while ancestor != HtmlNoNode
                {
                    let placed = .layout.constBox(ancestor)
                    if not placed.paintTransform.isIdentity()
                    {
                        transform.multiply(placed.paintTransform)
                    }

                    ancestor = placed.parent
                }

                if not transform.isIdentity()
                {
                    rect = transform.transformBounds(rect)
                }

                rect.offset(pan.x, pan.y)
                if not found
                {
                    deref result = rect
                    found        = true
                    continue
                }

                let right = Math.max(result.right(), rect.right())
                let down  = Math.max(result.bottom(), rect.bottom())
                result.x      = Math.min(result.x, rect.x)
                result.y      = Math.min(result.y, rect.y)
                result.width  = right - result.x
                result.height = down - result.y
            }
        }

        return found
    }

    // Returns the part of the marked passage falling inside one node's text, in that node's offsets.
    private mtd const searchRangeInNode(node: u32)->struct { start: u64, end: u64, has: bool }
    {
        var result: #returntype
        if node == HtmlNoNode or
           .searchNode == HtmlNoNode or
           node < .searchNode or
           node > .searchEndNode
        {
            return result
        }

        result.start = node == .searchNode ? .searchStart : 0
        result.end   = node == .searchEndNode ? .searchEnd : Swag.U64.Max
        result.has   = result.end > result.start
        return result
    }

    // Returns the part of the selection falling inside one node's source text, in that node's
    // offsets. Node identifiers grow in document order, which is what lets a range spanning
    // several nodes cover every node between its two ends.
    private mtd const selectionRangeInNode(node: u32)->struct { start: u64, end: u64, has: bool }
    {
        var result: #returntype
        if node == HtmlNoNode or .selStartNode == HtmlNoNode or .selEndNode == HtmlNoNode
        {
            return result
        }

        if node < .selStartNode or node > .selEndNode
        {
            return result
        }

        result.start = node == .selStartNode ? .selStartOffset : 0
        result.end   = node == .selEndNode ? .selEndOffset : Swag.U64.Max
        result.has   = result.end > result.start
        return result
    }

    // Paints the part of a text run the reader selected, behind the run itself.
    private mtd paintSelectionHit(item: *const HtmlInlineItem, alpha: f32, x: f32, y: f32)
    {
        let range = .selectionRangeInNode(item.node)
        if not range.has or range.end <= item.sourceStart or range.start >= item.sourceEnd
        {
            return
        }

        let span = .coveredSpan(item, range.start, range.end, x)
        .paintRunBand(item, span.left, span.width, alpha, y)
    }

    // Marks the part of a text run covered by the current find result. Source offsets remain on
    // each inline item, so a match split by wrapping or inline markup still paints continuously.
    private mtd paintSearchHit(item: *const HtmlInlineItem, alpha: f32, x: f32, y: f32)
    {
        let range = .searchRangeInNode(item.node)
        if not range.has or range.end <= item.sourceStart or range.start >= item.sourceEnd
        {
            return
        }

        let span = .coveredSpan(item, range.start, range.end, x)
        .paintRunBand(item, span.left, span.width, alpha, y)
    }

    // Fills the highlight band a marked part of a run sits on.
    private mtd paintRunBand(item: *const HtmlInlineItem, left, width, alpha, y: f32)
    {
        if width <= 0
        {
            return
        }

        let padTop    = item.ascent * 0.28
        let padBottom = item.descent * 0.4
        .painter.fillRect(Math.Rectangle{left, y - padTop, width, item.ascent + item.descent + padTop + padBottom}, HtmlPainter.withAlpha(.selection, alpha))
    }

    // Draws the marker a list item or a disclosure summary carries beside its content.
    private mtd paintMarker(box: u32, offset: Math.Point, ink: Color)
    {
        let target  = .layout.constBox(box)
        let content = target.content
        let font    = .layout.font(target.style)
        let inside  = target.markerKind == .DisclosureOpen or target.markerKind == .DisclosureClosed
        let left    = inside ? content.x + offset.x : content.x + offset.x - target.markerWidth - font.height * 0.35
        var top     = content.y + offset.y

        // The marker sits on the baseline of the item's first line, as in a browser, so a taller
        // first line (inline code, a larger run) does not leave it riding above the text.
        var firstLineOwner = box
        while not .layout.constBox(firstLineOwner).lines.count and .layout.constBox(firstLineOwner).children.count
        {
            firstLineOwner = .layout.constBox(firstLineOwner).children[0]
        }

        let owner = .layout.constBox(firstLineOwner)
        if owner.lines.count
        {
            top = owner.lines[0].baseline + offset.y - font.ascent
        }

        if target.markerKind == .Text
        {
            .painter.drawString(left, top, target.marker.toString(), font, ink)
            return
        }

        if target.markerKind == .Checked
        {
            let inside  = content
            let tick    = Math.min(inside.width, inside.height) * 0.9
            let originX = inside.x + offset.x + (inside.width - tick) * 0.5
            let originY = inside.y + offset.y + (inside.height - tick) * 0.5
            let stroke  = Math.max(Math.round(tick * 0.18), 1)
            .fillQuad(originX, originY + tick * 0.5, originX + stroke, originY + tick * 0.5 - stroke, originX + tick * 0.4, originY + tick, originX + tick * 0.4 - stroke, originY + tick, ink)
            .fillQuad(originX + tick * 0.4 - stroke, originY + tick, originX + tick * 0.4, originY + tick, originX + tick, originY + stroke, originX + tick - stroke, originY, ink)
            return
        }

        let size = Math.max(Math.round(font.height * 0.34), 3)
        let midY = top + font.height * 0.5
        var points: Array!{Math.Vector2}
        if target.markerKind == .DisclosureOpen
        {
            points.add(Math.Vector2{left, midY - size * 0.5})
            points.add(Math.Vector2{left + size * 2, midY - size * 0.5})
            points.add(Math.Vector2{left + size, midY + size * 0.7})
        }
        else
        {
            points.add(Math.Vector2{left + size * 0.5, midY - size})
            points.add(Math.Vector2{left + size * 0.5 + size * 1.4, midY})
            points.add(Math.Vector2{left + size * 0.5, midY + size})
        }

        .painter.fillPolygon(points.toSlice(), Brush.createSolid(ink))
    }

    // Draws one sign of positioned stacking levels in ascending order, preserving document order
    // between siblings on the same level.
    private mtd paintStackedChildren(box: u32, offset: Math.Point, alpha: f32, positive: bool)
    {
        let children = .layout.constBox(box).children
        var previous:    s32
        var hasPrevious: bool
        for
        {
            let next = .nextStackingLevel(box, previous, hasPrevious, positive, true)
            if not next.found
            {
                return
            }

            for child in children where .stackingLevel(child) == next.value
            {
                .paintBox(child, offset, alpha)
            }

            previous    = next.value
            hasPrevious = true
        }
    }

    // Draws children in CSS stacking order: negative positioned levels, normal flow, then
    // positive positioned levels.
    private mtd paintChildren(box: u32, offset: Math.Point, alpha: f32)
    {
        if not .layout.constBox(box).hasStacked
        {
            for child in .layout.constBox(box).children
            {
                .paintBox(child, offset, alpha)
            }

            return
        }

        .paintStackedChildren(box, offset, alpha, false)
        for child in .layout.constBox(box).children where .stackingLevel(child) == 0
        {
            .paintBox(child, offset, alpha)
        }

        .paintStackedChildren(box, offset, alpha, true)
    }

    private mtd paintContents(box: u32, offset: Math.Point, alpha: f32)
    {
        .paintItems(box, offset, alpha)
        .paintChildren(box, offset, alpha)
    }

    // Draws a compact themed scrollbar over an independently scrolling CSS region. Keeping the
    // region inside the document tree preserves CSS layout and hit testing; a native child window
    // per `overflow` box would split one DOM into unrelated coordinate systems.
    private mtd const regionScrollBar(box: u32, rect: Math.Rectangle)->HtmlRegionScrollBar
    {
        var result: #returntype
        let target = .layout.constBox(box)
        if not target.scrollable or target.scrollHeight <= target.content.height or rect.height <= 0
        {
            return result
        }

        // Only the region under the pointer swells; the others rest at the thin width.
        let expansion  = box == .barRegion ? .scrollBarExpansion : 0
        let hoverWidth = .scrollBarSize + expansion * (.scrollBarHoverSize - .scrollBarSize)
        let width      = Math.min(Math.max(hoverWidth, 2), rect.width)
        result.box         = box
        result.track       = rect
        result.track.x     = rect.right() - width
        result.track.width = width
        result.hit         = rect
        result.hit.x       = rect.right() - Math.min(.scrollBarHitSize, rect.width)
        result.hit.width   = Math.min(.scrollBarHitSize, rect.width)

        let limit       = target.scrollHeight - target.content.height
        let thumbHeight = Math.min(Math.max(result.track.height * target.content.height / target.scrollHeight, .scrollThumbMin), result.track.height)
        let travel      = Math.max(result.track.height - thumbHeight, 0)
        result.thumb        = result.track
        result.thumb.y      += limit > 0 ? travel * target.scrollTop / limit : 0
        result.thumb.height = thumbHeight
        return result
    }

    private mtd paintRegionScrollBar(box: u32, rect: Math.Rectangle, alpha: f32)
    {
        let bar = .regionScrollBar(box, rect)
        if bar.box == HtmlNoNode
        {
            return
        }

        // Like the GUI scroll bars: a quiet bar at rest that firms up when the pointer reaches it.
        let expansion = box == .barRegion ? .scrollBarExpansion : 0
        let shown     = alpha * (.scrollRest + (1 - .scrollRest) * expansion)
        if .scrollTrack.a
        {
            .painter.fillRect(bar.track, HtmlPainter.withAlpha(.scrollTrack, shown))
        }

        var thumbColor = .scrollThumb
        if box == .barRegion and .barPressed
        {
            thumbColor = .scrollPressedThumb
        }
        else if box == .barRegion and .barHot
        {
            thumbColor = .scrollHotThumb
        }

        var thumb = bar.thumb
        thumb.inflate(-.scrollBoxPadding)
        .painter.fillRect(thumb, HtmlPainter.withAlpha(thumbColor, shown))
    }

    // Draws one box and everything under it.
    mtd paintBox(box: u32, parentOffset: Math.Point, alpha: f32)
        where ends any Painter
    {
        let style = .layout.constStyle(.layout.constBox(box).style)
        if style.display == .None
        {
            return
        }

        let offset    = .boxOffset(box, parentOffset)
        let transform = .paintTransform(box, offset)
        if transform.isIdentity()
        {
            .paintLocalBox(box, offset, style, alpha)
            return
        }

        let oldVisible = .visible
        let oldClip    = .transformOverflowClips
        .visible = transform.inverse().transformBounds(.visible)
        .transformOverflowClips = true
        .painter.pushTransform()
        defer
        {
            .painter.popTransform()
            .visible = oldVisible
            .transformOverflowClips = oldClip
        }

        var combined = transform
        combined.multiply(.painter.transform())
        .painter.setTransform(combined)
        .paintLocalBox(box, offset, style, alpha)
    }

    private mtd paintLocalBox(box: u32, offset: Math.Point, style: *const HtmlComputedStyle, alpha: f32)
    {
        let target = .layout.constBox(box)
        var rect   = target.rect
        var bounds = target.paintBounds
        if not target.inkBounds.isEmpty()
        {
            bounds.combine(target.inkBounds)
        }

        rect.offset(offset.x, offset.y)
        bounds.offset(offset.x, offset.y)

        let combined = alpha * style.opacity
        if combined <= 0.004
        {
            return
        }

        // Visible overflow can outlive the parent's own rectangle, so prune by the complete
        // subtree extent rather than clipping an image or positioned descendant too early.
        if not bounds.intersects(.visible) and not .layout.constBox(box).hasFixedDescendant
        {
            return
        }

        // A visible descendant can override inherited visibility inside a hidden box.
        let visible = .styleVisible(style)
        if visible
        {
            .paintBoxShadow(rect, style, combined)
            .paintDecorations(rect, style, combined, box == .canvasBox)
            if .focusedLink != HtmlNoNode and target.node == .focusedLink
            {
                .layout.theme.drawFocusRing(.painter, rect)
            }
        }

        if .layout.constBox(box).kind == .Replaced
        {
            if visible
            {
                .paintReplaced(box, rect, combined)
            }

            return
        }

        if visible and .layout.constBox(box).markerKind != .None
        {
            .paintMarker(box, offset, HtmlPainter.withAlpha(style.color, combined))
        }

        var inner = offset
        let clips = style.overflowX != .Visible or style.overflowY != .Visible
        if clips
        {
            var clip = rect
            clip.x      += style.borderLeft.width
            clip.y      += style.borderTop.width
            clip.width  -= style.borderLeft.width + style.borderRight.width
            clip.height -= style.borderTop.width + style.borderBottom.width
            if .transformOverflowClips
            {
                .painter.pushClippingSurfaceRect(.painter.transform().transformBounds(clip))
            }
            else
            {
                .painter.pushClippingRect(clip)
            }

            defer .painter.popClippingRect()
            inner.y -= .layout.constBox(box).scrollTop
            .paintContents(box, inner, combined)
            if visible
            {
                .paintRegionScrollBar(box, clip, combined)
            }

            return
        }

        .paintContents(box, inner, combined)
    }

    private mtd paintReplaced(box: u32, rect: Math.Rectangle, alpha: f32)
    {
        let node  = .layout.constBox(box).node
        let inner = .layout.constBox(box).content
        var frame = rect
        frame.x      = inner.x + (rect.x - .layout.constBox(box).rect.x)
        frame.y      = inner.y + (rect.y - .layout.constBox(box).rect.y)
        frame.width  = inner.width
        frame.height = inner.height

        let style = .layout.constStyle(.layout.constBox(box).style)
        if .images and .renderer and node != HtmlNoNode
        {
            .images.finishParsing()
            if let entry = .images.fetchReplaced(.layout.document, node, style.color)
            {
                if .images.paintEntry(.painter, entry, frame, .layout.deviceScale, HtmlPainter.withAlpha(Color.fromArgb(Argb.White), alpha))
                {
                    return
                }

                if .images.asynchronous and .loadingWnd
                {
                    .images.paintLoading(.loadingWnd, .painter, frame)
                    return
                }
            }

            if .layout.document.constNode(node).tag == .Svg and .layout.document.attribute(node, "aria-hidden") == "true"
            {
                return
            }
        }

        // A picture the engine has no bytes for still shows the room it takes, so a broken
        // reference reads as a missing image instead of as a hole in the page.
        .painter.drawRect(frame, HtmlPainter.withAlpha(style.color, alpha * 0.35), 1)
    }

    // Draws the part of the document the viewport shows.
    //
    // Boxes are placed in document coordinates and the whole tree is drawn through one offset, so
    // scrolling costs a translation rather than a relayout.
    // Returns the box whose background the canvas takes, and its painted layers.
    //
    // CSS hands the canvas the root element's background, or the body's when the root sets none,
    // and the element that gave it does not paint it again. Without that rule a page asking for a
    // white ground paints white over its own box and leaves the host's theme showing beside it.
    mtd const canvasBackground()->struct { color: Color, image: u32, box: u32 }
    {
        var result: #returntype
        result.box   = HtmlNoNode
        result.image = HtmlNoNode

        let document = .layout.document
        for child in document.children(0) where document.constNode(child).tag == .Html
        {
            let fromRoot = .backgroundOf(child)
            if fromRoot.box != HtmlNoNode
            {
                return fromRoot
            }

            for inner in document.children(child) where document.constNode(inner).tag == .Body
            {
                return .backgroundOf(inner)
            }

            return result
        }

        return result
    }

    private mtd const backgroundOf(node: u32)->struct { color: Color, image: u32, box: u32 }
    {
        var result: #returntype
        result.box   = HtmlNoNode
        result.image = HtmlNoNode

        let box = .layout.nodeBox.tryFind(node)
        if not box
        {
            return result
        }

        let style = .layout.constStyle(.layout.constBox(box.value).style)
        if style.masked or (not style.background.a and style.backgroundImage == HtmlNoNode)
        {
            return result
        }

        result.color = style.background
        result.image = style.backgroundImage
        result.box   = box.value
        return result
    }

    mtd paint()
    {
        if .layout.root == HtmlNoNode
        {
            return
        }

        let baseTransform = .painter.transform()
        .painter.pushTransform()
        defer .painter.popTransform()
        if .hasDocumentTransform
        {
            let page = .documentTransform.transformBounds({0, 0, .layout.viewport.x, .layout.viewport.y})
            .painter.pushClippingSurfaceRect(baseTransform.transformBounds(page))
            defer .painter.popClippingRect()
            var combined = .documentTransform
            combined.multiply(baseTransform)
            .painter.setTransform(combined)
        }

        let canvas = .canvasBackground()
        .canvasBox = canvas.box
        if canvas.box != HtmlNoNode
        {
            if canvas.color.a
            {
                .painter.fillRect(.canvasVisible, canvas.color)
            }

            if canvas.image != HtmlNoNode
            {
                let style = .layout.constStyle(.layout.constBox(canvas.box).style)
                .paintBackgroundImage(.canvasVisible, style, 1, canvas: true)
            }
        }

        .paintBox(.layout.root, Math.Point{.offsetX, -.scrollY}, 1)
    }
}

// Hit testing.
impl HtmlPainter
{
    // Returns the frontmost region scrollbar under a point.
    mtd const scrollBarAt(point: Math.Point)->HtmlRegionScrollBar
    {
        if .layout.root == HtmlNoNode
        {
            return {}
        }

        return .scrollBarAtBox(.layout.root, point, Math.Point{.offsetX, -.scrollY})
    }

    private mtd const scrollBarAtStackedChildren(box: u32, point: Math.Point, offset: Math.Point, positive: bool)->HtmlRegionScrollBar
    {
        let children = .layout.constBox(box).children
        var previous:    s32
        var hasPrevious: bool
        for
        {
            let next = .nextStackingLevel(box, previous, hasPrevious, positive, false)
            if not next.found
            {
                return {}
            }

            for index in children.count
            {
                let child = children[children.count - index - 1]
                if .stackingLevel(child) != next.value
                {
                    continue
                }

                let found = .scrollBarAtBox(child, point, offset)
                if found.box != HtmlNoNode
                {
                    return found
                }
            }

            previous    = next.value
            hasPrevious = true
        }
    }

    private mtd const scrollBarAtChildren(box: u32, point: Math.Point, offset: Math.Point)->HtmlRegionScrollBar
    {
        let children = .layout.constBox(box).children
        if not .layout.constBox(box).hasStacked
        {
            for index in children.count
            {
                let found = .scrollBarAtBox(children[children.count - index - 1], point, offset)
                if found.box != HtmlNoNode
                {
                    return found
                }
            }

            return {}
        }

        let positive = .scrollBarAtStackedChildren(box, point, offset, true)
        if positive.box != HtmlNoNode
        {
            return positive
        }

        for index in children.count
        {
            let child = children[children.count - index - 1]
            if .stackingLevel(child) != 0
            {
                continue
            }

            let found = .scrollBarAtBox(child, point, offset)
            if found.box != HtmlNoNode
            {
                return found
            }
        }

        return .scrollBarAtStackedChildren(box, point, offset, false)
    }

    private mtd const scrollBarAtBox(box: u32, displayPoint: Math.Point, parentOffset: Math.Point)->HtmlRegionScrollBar
    {
        let style = .layout.constStyle(.layout.constBox(box).style)
        if style.display == .None
        {
            return {}
        }

        let offset = .boxOffset(box, parentOffset)
        let point  = .untransformedPoint(box, displayPoint, offset)

        var rect = .layout.constBox(box).rect
        rect.offset(offset.x, offset.y)
        if not rect.contains(point)
        {
            return .layout.constBox(box).hasFixedDescendant ? .scrollBarAtChildren(box, point, offset) : HtmlRegionScrollBar{}
        }

        // A region paints its own bar after its contents, so that bar also wins hit testing over
        // any descendant that happens to extend beneath it.
        var clip = rect
        clip.x      += style.borderLeft.width
        clip.y      += style.borderTop.width
        clip.width  -= style.borderLeft.width + style.borderRight.width
        clip.height -= style.borderTop.width + style.borderBottom.width
        let result = .regionScrollBar(box, clip)
        if .styleVisible(style) and result.box != HtmlNoNode and result.hit.contains(point)
        {
            return result
        }

        var inner = offset
        if .layout.constBox(box).scrollable
        {
            inner.y -= .layout.constBox(box).scrollTop
        }

        return .scrollBarAtChildren(box, point, inner)
    }

    // Returns the innermost node drawn at a point, or `HtmlNoNode` when nothing is.
    mtd const nodeAt(point: Math.Point)->u32
    {
        if .layout.root == HtmlNoNode or (.pageBottom > .scrollY and not .visible.contains(point))
        {
            return HtmlNoNode
        }

        return .nodeAtBox(.layout.root, point, Math.Point{.offsetX, -.scrollY})
    }

    // Hit-tests one sign of positioned stacking levels from front to back.
    private mtd const nodeAtStackedChildren(box: u32, point: Math.Point, offset: Math.Point, positive: bool)->u32
    {
        let children = .layout.constBox(box).children
        var previous:    s32
        var hasPrevious: bool
        for
        {
            let next = .nextStackingLevel(box, previous, hasPrevious, positive, false)
            if not next.found
            {
                return HtmlNoNode
            }

            for index in children.count
            {
                let child = children[children.count - index - 1]
                if .stackingLevel(child) != next.value
                {
                    continue
                }

                let found = .nodeAtBox(child, point, offset)
                if found != HtmlNoNode
                {
                    return found
                }
            }

            previous    = next.value
            hasPrevious = true
        }
    }

    private mtd const nodeAtChildren(box: u32, point: Math.Point, offset: Math.Point)->u32
    {
        let children = .layout.constBox(box).children
        if not .layout.constBox(box).hasStacked
        {
            for index in children.count
            {
                let found = .nodeAtBox(children[children.count - index - 1], point, offset)
                if found != HtmlNoNode
                {
                    return found
                }
            }

            return HtmlNoNode
        }

        let positive = .nodeAtStackedChildren(box, point, offset, true)
        if positive != HtmlNoNode
        {
            return positive
        }

        for index in children.count
        {
            let child = children[children.count - index - 1]
            if .stackingLevel(child) != 0
            {
                continue
            }

            let found = .nodeAtBox(child, point, offset)
            if found != HtmlNoNode
            {
                return found
            }
        }

        return .nodeAtStackedChildren(box, point, offset, false)
    }

    private mtd const nodeAtBox(box: u32, displayPoint: Math.Point, parentOffset: Math.Point)->u32
    {
        let style = .layout.constStyle(.layout.constBox(box).style)
        if style.display == .None
        {
            return HtmlNoNode
        }

        let offset = .boxOffset(box, parentOffset)
        let point  = .untransformedPoint(box, displayPoint, offset)

        var rect   = .layout.constBox(box).rect
        var bounds = .layout.constBox(box).paintBounds
        rect.offset(offset.x, offset.y)
        bounds.offset(offset.x, offset.y)
        if not bounds.contains(point) and not .layout.constBox(box).hasFixedDescendant
        {
            return HtmlNoNode
        }

        var inner = offset
        if style.overflowX != .Visible or style.overflowY != .Visible
        {
            if not rect.contains(point)
            {
                return HtmlNoNode
            }

            inner.y -= .layout.constBox(box).scrollTop
        }

        let child = .nodeAtChildren(box, point, inner)
        if child != HtmlNoNode
        {
            return child
        }

        let target = .layout.constBox(box)
        let range  = htmlLineItemRange(target, point.y - inner.y, point.y - inner.y)
        for index in range.first until range.last
        {
            let item = ref target.items[index]
            if not item.visible
            {
                continue
            }

            if item.kind == .Atomic and item.box != HtmlNoNode
            {
                let found = .nodeAtBox(item.box, point, inner)
                if found != HtmlNoNode
                {
                    return found
                }

                continue
            }

            let frame = Math.Rectangle{item.x + inner.x, item.y + inner.y, item.width, item.ascent + item.descent}
            if frame.contains(point)
            {
                if .styleVisible(.layout.constStyle(item.style))
                {
                    return item.node
                }

                // The hidden run still occupies its surrounding inline element's hit area.
                // Returning that ancestor also lets it match :hover without making the run a link.
                let ancestor = .visibleInlineAncestor(item.node)
                if ancestor != HtmlNoNode
                {
                    return ancestor
                }
            }
        }

        if rect.contains(point) and target.node != HtmlNoNode and .styleVisible(style)
        {
            return target.node
        }

        return HtmlNoNode
    }

    private mtd const visibleInlineAncestor(node: u32)->u32
    {
        var walk = node
        while walk != HtmlNoNode
        {
            walk = .layout.document.constNode(walk).parent
            if walk == HtmlNoNode
            {
                break
            }

            let style = .layout.styleOfNode(walk)
            if style.display != .Inline
            {
                break
            }

            if .styleVisible(style)
            {
                return walk
            }
        }

        return HtmlNoNode
    }

    // Returns the innermost scrollable region drawn at a point.
    mtd const scrollableAt(point: Math.Point)->u32
    {
        if .layout.root == HtmlNoNode
        {
            return HtmlNoNode
        }

        return .scrollableAtBox(.layout.root, point, Math.Point{.offsetX, -.scrollY})
    }

    // Finds a scrollable box through one sign of positioned stacking levels, frontmost first.
    private mtd const scrollableAtStackedChildren(box: u32, point: Math.Point, offset: Math.Point, positive: bool)->u32
    {
        let children = .layout.constBox(box).children
        var previous:    s32
        var hasPrevious: bool
        for
        {
            let next = .nextStackingLevel(box, previous, hasPrevious, positive, false)
            if not next.found
            {
                return HtmlNoNode
            }

            for index in children.count
            {
                let child = children[children.count - index - 1]
                if .stackingLevel(child) != next.value
                {
                    continue
                }

                let found = .scrollableAtBox(child, point, offset)
                if found != HtmlNoNode
                {
                    return found
                }
            }

            previous    = next.value
            hasPrevious = true
        }
    }

    private mtd const scrollableAtChildren(box: u32, point: Math.Point, offset: Math.Point)->u32
    {
        let children = .layout.constBox(box).children
        if not .layout.constBox(box).hasStacked
        {
            for index in children.count
            {
                let found = .scrollableAtBox(children[children.count - index - 1], point, offset)
                if found != HtmlNoNode
                {
                    return found
                }
            }

            return HtmlNoNode
        }

        let positive = .scrollableAtStackedChildren(box, point, offset, true)
        if positive != HtmlNoNode
        {
            return positive
        }

        for index in children.count
        {
            let child = children[children.count - index - 1]
            if .stackingLevel(child) != 0
            {
                continue
            }

            let found = .scrollableAtBox(child, point, offset)
            if found != HtmlNoNode
            {
                return found
            }
        }

        return .scrollableAtStackedChildren(box, point, offset, false)
    }

    private mtd const scrollableAtBox(box: u32, displayPoint: Math.Point, parentOffset: Math.Point)->u32
    {
        let offset = .boxOffset(box, parentOffset)
        let point  = .untransformedPoint(box, displayPoint, offset)

        var rect = .layout.constBox(box).rect
        rect.offset(offset.x, offset.y)
        if not rect.contains(point)
        {
            return .layout.constBox(box).hasFixedDescendant ? .scrollableAtChildren(box, point, offset) : HtmlNoNode
        }

        var inner = offset
        if .layout.constBox(box).scrollable
        {
            inner.y -= .layout.constBox(box).scrollTop
        }

        let child = .scrollableAtChildren(box, point, inner)
        if child != HtmlNoNode
        {
            return child
        }

        return .layout.constBox(box).scrollable ? box : HtmlNoNode
    }
}

// One position inside the document's text, as hit testing answers it.
struct HtmlTextHit
{
    node = HtmlNoNode     // Text node the position belongs to.
    offset:   u64         // Byte offset into that node's source text.
    distance: f32         // How far the queried point was from the run that answered.
}

// Text hit testing and selection extraction.
impl HtmlPainter
{
    // Returns the text position nearest to a canvas point.
    //
    // A point inside a run answers exactly; a point beside a line snaps to the closest run of
    // that line, so a drag that leaves the text keeps selecting the line it travels along.
    mtd textPositionAt(point: Math.Point)->HtmlTextHit
    {
        var result: #returntype
        result.distance = Swag.F32.Max
        if .layout.root != HtmlNoNode and (.pageBottom <= .scrollY or .visible.contains(point))
        {
            .textHitBox(.layout.root, point, Math.Point{.offsetX, -.scrollY}, ref result)
        }

        return result
    }

    private mtd textHitBox(box: u32, displayPoint: Math.Point, parentOffset: Math.Point, best: *HtmlTextHit)
    {
        let style = .layout.constStyle(.layout.constBox(box).style)
        if style.display == .None
        {
            return
        }

        let offset = .boxOffset(box, parentOffset)
        let point  = .untransformedPoint(box, displayPoint, offset)

        var rect = .layout.constBox(box).rect
        rect.offset(offset.x, offset.y)

        var inner = offset
        if style.overflowX != .Visible or style.overflowY != .Visible
        {
            if not rect.contains(point)
            {
                return
            }

            inner.y -= .layout.constBox(box).scrollTop
        }

        let target = .layout.constBox(box)
        let range  = htmlLineItemRange(target, point.y - inner.y, point.y - inner.y)
        for index in range.first until range.last
        {
            let item = ref target.items[index]
            if not item.visible
            {
                continue
            }

            if item.kind == .Atomic
            {
                if item.box != HtmlNoNode
                {
                    .textHitBox(item.box, point, inner, best)
                }

                continue
            }

            if item.node == HtmlNoNode or
               item.sourceEnd <= item.sourceStart or
               not .styleVisible(.layout.constStyle(item.style))
            {
                continue
            }

            let frame = Math.Rectangle{item.x + inner.x, item.y + inner.y, item.width, item.ascent + item.descent}
            if frame.contains(point)
            {
                best.node     = item.node
                best.offset   = .offsetAtRun(item, point.x - frame.x)
                best.distance = 0
                continue
            }

            // A run on the pointed line beats every run of another line, however close.
            var dx = 0.0_f32
            if point.x < frame.x
            {
                dx = frame.x - point.x
            }
            else if point.x > frame.right()
            {
                dx = point.x - frame.right()
            }

            var dy = 0.0_f32
            if point.y < frame.y
            {
                dy = frame.y - point.y
            }
            else if point.y > frame.bottom()
            {
                dy = point.y - frame.bottom()
            }

            let distance = dy * 4096 + dx
            if distance < best.distance
            {
                best.node     = item.node
                best.offset   = point.x < frame.x ? item.sourceStart : item.sourceEnd
                best.distance = distance
            }
        }

        for child in target.children
        {
            .textHitBox(child, point, inner, best)
        }
    }

    // Returns the source offset nearest to a horizontal position inside a run, on the rune
    // boundary the midpoint rule selects.
    private mtd offsetAtRun(item: *const HtmlInlineItem, localX: f32)->u64
    {
        if not item.mapsSource()
        {
            return localX < item.width * 0.5 ? item.sourceStart : item.sourceEnd
        }

        let source   = .layout.inlineText(item)
        var end      = 0_u64
        var previous = 0.0_f32
        while end < source.count
        {
            let {c: _, eat} = Utf8.decodeRune(source[end to])
            let next        = end + eat
            let width       = .layout.measure(item.style, source[0 until next])
            if width >= localX
            {
                return localX - previous < width - localX ? item.sourceStart + end : item.sourceStart + next
            }

            previous = width
            end      = next
        }

        return item.sourceEnd
    }

    // Appends the selected text in reading order, one space per soft line break and one line
    // per block, which is the plain-text shape a reader expects from a copied page.
    mtd collectSelection(result: *String)
    {
        if .layout.root == HtmlNoNode or .selStartNode == HtmlNoNode
        {
            return
        }

        var lastBox = HtmlNoNode
        var lastY   = 0.0_f32
        .collectBox(.layout.root, result, ref lastBox, ref lastY)
    }

    private mtd collectBox(box: u32, result: *String, lastBox: *u32, lastY: *f32)
    {
        let target = .layout.constBox(box)
        for index in target.items.count
        {
            let item = ref target.items[index]
            if item.kind == .Atomic
            {
                if item.box != HtmlNoNode
                {
                    .collectBox(item.box, result, lastBox, lastY)
                }

                continue
            }

            if not item.visible or
               item.node == HtmlNoNode or
               not .styleVisible(.layout.constStyle(item.style))
            {
                continue
            }

            let range = .selectionRangeInNode(item.node)
            if not range.has or range.end <= item.sourceStart or range.start >= item.sourceEnd
            {
                continue
            }

            if deref lastBox != HtmlNoNode
            {
                if deref lastBox != box
                {
                    deref result += "\n"
                }
                else if item.y != deref lastY
                {
                    deref result += " "
                }
            }

            let text = .layout.inlineText(item)
            if item.mapsSource()
            {
                let start = Math.max(range.start, item.sourceStart) - item.sourceStart
                let end   = Math.min(range.end, item.sourceEnd) - item.sourceStart
                if start < end
                {
                    deref result += text[start until end]
                }
            }
            else
            {
                deref result += text
            }

            deref lastBox = box
            deref lastY   = item.y
        }

        for child in target.children
        {
            .collectBox(child, result, lastBox, lastY)
        }
    }
}
