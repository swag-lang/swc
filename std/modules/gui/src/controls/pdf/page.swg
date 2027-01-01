#global public
#global namespace Pdf

using Core, Core.Math, Pixel, Swag

private func isFiniteTransform(transform: Transform2)->bool => Math.isFinite(transform.m11) and
                                                               Math.isFinite(transform.m12) and
                                                               Math.isFinite(transform.m21) and
                                                               Math.isFinite(transform.m22) and
                                                               Math.isFinite(transform.tx) and
                                                               Math.isFinite(transform.ty)

private func isValidStrokeStyle(style: *const PathStrokeStyle)->bool
{
    if style.miterLimit < 1 or not Math.isFinite(style.miterLimit) or not Math.isFinite(style.dashPhase)
    {
        return false
    }

    var hasPositiveLength = false
    for length in style.dashPattern
    {
        if length < 0 or not Math.isFinite(length)
        {
            return false
        }

        hasPositiveLength = hasPositiveLength or length > 0
    }

    return not style.dashPattern.count or hasPositiveLength
}

// PDF repeats an odd dash array before alternating painted and blank intervals.
private func normalizedStrokeStyle(style: PathStrokeStyle)->PathStrokeStyle
{
    var result: #returntype = style
    if result.dashPattern.count & 1
    {
        let count = result.dashPattern.count
        for i in count
        {
            result.dashPattern.add(result.dashPattern[i])
        }
    }

    return result
}

// Stores one editable PDF page.
//
// Dimensions and item coordinates are expressed in PDF points, with an origin at
// the top-left. Items are painted in array order.
struct Page
{
    public
    {
        width:  f32     // Page width in PDF points.
        height: f32     // Page height in PDF points.

        label: PageLabel     // Label authored for this page or retained by Document loading.

        readonly items: Array!{Item}         // Page content in paint order.
        readonly links: Array!{PageLink}     // Passive link annotations in page order.

        // Constructs the page does not show, in the order the decoder met them. Only a page
        // read with [[Gui.Pdf.Reader.loadPage]]'s `allowPartial` option can have any.
        readonly omissions: Array!{PageOmission}
    }

    internal
    {
        fonts: Array!{FontResource}

        // Clip shapes the content stream established beyond a rectangle, in page coordinates.
        //
        // An item names its shape by index, so consecutive items painted through one shape share
        // it, a `q`/`Q` pair copies a number rather than a path, and a frame writes each shape
        // into the painter's clipping region once.
        clipPaths: ArrayPtr!{ClipPath}

        type3Paths:       ArrayPtr!{LinePathList}
        type3PathIds:     HashTable!{Type3PathKey, u32}
        type3PathBytes:   u64
        axialShadings:    Array!{AxialShading}
        hasVerticalFonts: bool
        decodedAllocator: maybe Swag.IAllocator     // Allocator of the caches on a freshly decoded page.
    }
}

internal struct Type3PathKey
{
    stream: u32
    scaleAndOrientation: [4] u32
}

// One clip shape a content stream established, beyond the rectangle every item carries.
internal struct ClipPath
{
    path:    LinePathList     // The authored shape in page coordinates.
    evenOdd: bool             // Whether `W*` chose the alternating rule over the winding count.
    parent:  u32 = InvalidClipPath     // Shaped clip already in force when this one was defined.

    // The polygon fallback is built on demand for tessellation or textured image fills.
    intersection:    LinePathList
    hasIntersection: bool
}

// Marks an item confined by its rectangle alone.
internal const InvalidClipPath = Swag.U32.Max

impl Page
{
    // Creates an empty page with positive dimensions in PDF points.
    func create(width, height: f32)->Page
    {
        Swag.assert(width > 0 and height > 0 and Math.isFinite(width) and Math.isFinite(height), "invalid page dimensions")
        var result: #returntype
        result.width  = width
        result.height = height
        return result
    }

    // Records a construct the decoder skipped, keeping the rest of the page.
    internal mtd addOmission(kind: PageOmissionKind, name: string, outcome: *const Swag.Error, bounds: Math.Rectangle)
        where ends .omissions
    {
        let error = outcome.value()
        let cause = error is Core.Errors.UnsupportedFormatError ? PageOmissionCause.Unsupported : .Damaged
        .addOmission(kind, name, cause, Errors.message(error), bounds)
    }

    internal mtd addOmission(kind: PageOmissionKind, name: string, cause: PageOmissionCause, message: string, bounds = Math.Rectangle{})
        where ends .omissions
    {
        var entry: PageOmission
        entry.kind    = kind
        entry.cause   = cause
        entry.name    = name
        entry.message = message
        if validLinkBounds(bounds)
        {
            entry.bounds = bounds
            entry.bounds.intersect({0, 0, .width, .height})
        }

        .omissions.add(#move entry)
    }

    // Appends one UTF-8 text run.
    //
    // `(x, y)` is the top-left of the text line box. `font` selects one of the standard
    // faces every reader provides; the writer accepts the characters Windows-1252 can
    // represent. Use [[Gui.Pdf.StandardFont.textWidth]] to measure the run before placing it.
    mtd addText(text: string, x, y, size: f32, color = Color.fromArgb(Argb.Black), font = StandardFont.Helvetica)
        where ends .items
        where drops Item
    {
        Swag.assert(size > 0 and Math.isFinite(size) and Math.isFinite(x) and Math.isFinite(y), "invalid text placement")
        with var item = Item.createText()
        {
            .text         = text
            .fontSize     = size
            .fillColor    = color
            .standardFont = font
            .transform    = Transform2.createTranslation(x, y)
        }

        .items.add(#move item)
    }

    // Appends one vector path.
    //
    // `fill` and `stroke` independently select the two paint operations. At least
    // one must be enabled. `strokeStyle` selects the cap, join, miter, and dash
    // geometry when stroking. Path coordinates and dash data are copied into the page.
    mtd addPath(path: LinePathList, fill = true, fillColor = Color.fromArgb(Argb.Black), stroke = false, strokeColor = Color.fromArgb(Argb.Black), strokeWidth = 1.0, strokeStyle: PathStrokeStyle = {})
        where ends .items
        where drops Item
    {
        Swag.assert(fill or stroke, "path has no paint operation")
        Swag.assert(not stroke or (strokeWidth >= 0 and Math.isFinite(strokeWidth)), "invalid stroke width")
        Swag.assert(not stroke or isValidStrokeStyle(ref strokeStyle), "invalid path stroke style")
        with var item = Item.createPath()
        {
            .path        = path
            .hasFill     = fill
            .fillColor   = fillColor
            .hasStroke   = stroke
            .strokeColor = strokeColor
            .strokeWidth = strokeWidth
            .strokeStyle = normalizedStrokeStyle(strokeStyle)
        }

        .decodedAllocator = null
        .items.add(#move item)
    }

    // Appends one raster image in the requested page rectangle.
    //
    // The image pixels are copied. `width` and `height` are expressed in PDF
    // points and must be positive.
    mtd addImage(image: Image, x, y, width, height: f32)
        where ends .items
        where drops Item
    {
        Swag.assert(image.isValid(), "invalid image")
        Swag.assert(width > 0 and
                    height > 0 and
                    Math.isFinite(width) and
                    Math.isFinite(height) and
                    Math.isFinite(x) and
                    Math.isFinite(y),
                    "invalid image placement")
        with var item = Item.createImage()
        {
            var copied = image
            .image     = #move ImageReference.create(#move copied)
            .transform = Transform2{width, 0, 0, height, x, y}
        }

        .items.add(#move item)
    }

    // Appends a link for the given URI reference inside `bounds`.
    //
    // Use a nonempty URI reference. The document may supply a base for relative references.
    mtd addUriLink(bounds: Math.Rectangle, uri: string)
        where ends .links
    {
        Swag.assert(validLinkBounds(bounds) and uri.count, "invalid URI link")
        .links.add(PageLink{bounds: bounds, kind: .Uri, uri: String.from(uri)})
    }

    // Appends a link from `bounds` to a position on a page of the same document.
    //
    // `pageIndex` starts at zero and `position` is measured from that page's top-left.
    // The destination index must be valid when the document is saved.
    mtd addPageLink(bounds: Math.Rectangle, pageIndex: u64, position: Math.Point = {})
        where ends .links
    {
        Swag.assert(validLinkBounds(bounds) and Math.isFinite(position.x) and Math.isFinite(position.y), "invalid PDF page link")
        .links.add(PageLink{bounds: bounds, kind: .Page, pageIndex: pageIndex, position: position})
    }

    // Removes the item at `index` and preserves the paint order of the rest.
    mtd removeItem(index: u64)
        where ends .items
    {
        Swag.assert(index < .items.count, "item index out of range")
        .items.removeAt(index)
    }

    // Replaces the UTF-8 content of a text item.
    mtd setText(index: u64, text: string)
        where ends .items
    {
        Swag.assert(index < .items.count and .items[index].kind == .Text, "item is not text")
        .items[index].text = text
        .items[index].textCodes.clear()
        .items[index].textAdvances.clear()
        .items[index].verticalOffsets = {}
    }

    // Replaces the point size of a text item.
    mtd setTextSize(index: u64, size: f32)
        where ends .items
    {
        Swag.assert(index < .items.count and .items[index].kind == .Text, "item is not text")
        Swag.assert(size > 0 and Math.isFinite(size), "invalid text size")
        .items[index].fontSize = size
        .items[index].textCodes.clear()
        .items[index].textAdvances.clear()
        .items[index].verticalOffsets = {}
    }

    // Replaces the standard face a text item is written with.
    mtd setTextFont(index: u64, font: StandardFont)
        where ends .items
    {
        Swag.assert(index < .items.count and .items[index].kind == .Text, "item is not text")
        .items[index].standardFont = font
        .items[index].textCodes.clear()
        .items[index].textAdvances.clear()
        .items[index].verticalOffsets = {}
    }

    // Replaces the transform applied to an item during rendering and writing.
    mtd setItemTransform(index: u64, transform: Transform2)
        where ends .items
    {
        Swag.assert(index < .items.count, "item index out of range")
        Swag.assert(isFiniteTransform(transform), "invalid item transform")
        .decodedAllocator = null
        let item = ref .items[index]

        // Capture a decoded image's clip in its original image coordinates before moving it.
        if item.kind == .Image and item.clipPath != InvalidClipPath and not item.imageClipReady
        {
            discard .prepareImageClip(item)
        }

        item.materializeType3Path()
        item.transform = transform
        item.refreshPaintBounds()
    }

    // Replaces the fill color of a text or path item.
    mtd setItemFillColor(index: u64, color: Color)
    {
        Swag.assert(index < .items.count and .items[index].kind != .Image, "item has no fill color")
        .items[index].fillColor = color
        if .items[index].hasAxialShading
        {
            .items[index].hasAxialShading    = false
            .items[index].paintResourceIndex = Swag.U32.Max
        }
    }

    // Replaces the stroke color of a path item and enables its stroke.
    mtd setPathStrokeColor(index: u64, color: Color)
        where ends .items
    {
        Swag.assert(index < .items.count and .items[index].kind == .Path, "item is not a path")
        .decodedAllocator = null
        .items[index].materializeType3Path()
        .items[index].strokeColor = color
        .items[index].hasStroke   = true
        .items[index].refreshPaintBounds()
    }

    // Replaces the non-negative stroke width of a path item and enables its stroke.
    //
    // A zero width is rendered as a device-pixel hairline.
    mtd setPathStrokeWidth(index: u64, width: f32)
        where ends .items
    {
        Swag.assert(index < .items.count and .items[index].kind == .Path, "item is not a path")
        Swag.assert(width >= 0 and Math.isFinite(width), "invalid stroke width")
        .decodedAllocator = null
        .items[index].materializeType3Path()
        .items[index].strokeWidth = width
        .items[index].hasStroke   = true
        .items[index].refreshPaintBounds()
    }

    // Replaces the cap, join, miter, and dash geometry of a path stroke and enables the stroke.
    //
    // Dash lengths and phase are expressed in PDF points; the phase may be negative. An odd-length pattern is repeated once, as required by PDF, before its painted and blank intervals alternate.
    mtd setPathStrokeStyle(index: u64, style: PathStrokeStyle)
        where ends .items
    {
        Swag.assert(index < .items.count and .items[index].kind == .Path, "item is not a path")
        Swag.assert(isValidStrokeStyle(ref style), "invalid path stroke style")
        .decodedAllocator = null
        .items[index].materializeType3Path()
        .items[index].strokeStyle = normalizedStrokeStyle(style)
        .items[index].hasStroke   = true
        .items[index].refreshPaintBounds()
    }

    // Removes every page item while preserving the page dimensions.
    mtd clear()
        where ends .items
        where drops LinePathList
    {
        .decodedAllocator = null
        .items.clear()
        .fonts.clear()
        .clipPaths.clear()
        .type3Paths.clear()
        .type3PathIds.clear()
        .type3PathBytes = 0
        .axialShadings.clear()
    }

    // Renders the complete page to an owned Pixel image.
    //
    // Rendering caches each path's tessellation inside the page, so drawing the same page
    // again — another scale, another region — does not pay that preparation twice.
    mtd render(options: RenderOptions = {})->Image fail
    {
        .decodedAllocator = null
        return try renderPage(me, options)
    }

    // Prepares the page's vector geometry for a draw at `scale` device pixels per point.
    //
    // Drawing a page flattens its curves and triangulates its fills at the scale it is drawn at,
    // and keeps both inside the page, which is what makes drawing it again cheap. The frame that
    // first draws it at a given scale therefore pays for the whole page, and a page of a few
    // thousand marks takes long enough that a reader enlarging a window sees it stop following
    // the pointer. This does that work on its own, so a caller that knows the scale before the
    // frame does — a viewer that has just decoded a page, or one whose view has just been
    // resized — can pay it away from the frame, and on a worker.
    //
    // It reads and writes the page, so it must not run while the page is being drawn. A cancelled
    // calling task may stop preparation early; a later preparation can complete the caches.
    //
    // ```swag
    // page.prepare(2.0)
    // ```
    mtd prepare(scale: f32)
        where ends .items
    {
        if scale <= 0 or not Math.isFinite(scale) or Swag.isCancelled()
        {
            return
        }

        let workers = .parallelPrepareWorkers()
        .decodedAllocator = null
        var preparer: Pixel.FillPreparer
        if workers <= 1 or
           .clipPaths.count < ParallelClipThreshold or
           not .prepareClipsInParallel(scale, workers)
        {
            for index in .clipPaths.count
            {
                if Swag.isCancelled()
                {
                    return
                }

                .prepareClipPath(index, scale, ref preparer)
            }
        }

        if Swag.isCancelled()
        {
            return
        }

        if workers > 1 and .items.count >= ParallelItemThreshold
        {
            .prepareItemsInParallel(scale, workers)
        }
        else
        {
            for index in .items.count
            {
                if Swag.isCancelled()
                {
                    return
                }

                .prepareItem(index, scale, ref preparer)
            }
        }
    }
}

internal impl Page
{
    const ParallelItemThreshold = 8_192_u64
    const ParallelClipThreshold = 96_u64

    mtd const parallelPrepareWorkers()->u64
    {
        let allocator = Swag.getContext().allocator
        let standard: typeinfo = Swag.Allocator
        if (.items.count < ParallelItemThreshold and .clipPaths.count < ParallelClipThreshold) or
           not allocator or
           .decodedAllocator != allocator or
           Swag.kindOf(allocator) != standard
        {
            return 0
        }

        let workers = Math.min(cast(u64, Swag.workerCount()), cast(u64, Hardware.processorShare(8)))
        if workers <= 1 or .items.count >= ParallelItemThreshold
        {
            return workers
        }

        var roots: u64
        for clip in .clipPaths where (unwrap clip).parent == InvalidClipPath
        {
            roots += 1
            if roots == 2
            {
                return workers
            }
        }

        return 0
    }

    // A clip inherits from an earlier shape. Independent roots can be prepared together,
    // while each root and its descendants keep their original order and share no cache.
    private mtd prepareClipsInParallel(scale: f32, workers: u64)->bool
    {
        var groups:  Array!{Array!{u64}}
        var groupOf: Array!{u64}
        groupOf.resize(.clipPaths.count)
        for clip, index in .clipPaths
        {
            if Swag.isCancelled()
            {
                return false
            }

            let parent = (unwrap clip).parent
            var group: u64
            if parent == InvalidClipPath
            {
                group = groups.count
                groups.add({})
            }
            else
            {
                group = groupOf[parent]
            }

            groupOf[index] = group
            groups[group].add(index)
        }

        if groups.count < 2
        {
            return false
        }

        let page    = me
        let ordered = groups.toSlice()
        let jobs    = Math.min(workers, groups.count)
        parallel for |page, ordered, scale, jobs| job in jobs
        {
            var scratch: Pixel.FillPreparer
            for var index = job; index < ordered.count and not Swag.isCancelled(); index += jobs
            {
                for clip in ordered[index]
                {
                    if Swag.isCancelled()
                    {
                        break
                    }

                    page.prepareClipPath(clip, scale, ref scratch)
                }
            }
        }

        return true
    }

    // Clip paths and their intersections have already been prepared. Each job only
    // modifies the items it owns and uses its own tessellation scratch.
    private mtd prepareItemsInParallel(scale: f32, workers: u64)
    {
        const Batch = 128_u64
        let count   = .items.count
        let batches = (count + Batch - 1) / Batch
        let page    = me
        var group: Swag.TaskGroup
        for job in workers
        {
            let prepare = func|page, scale, workers, job, batches, count|()
            {
                var scratch: Pixel.FillPreparer
                var batch = job
                while batch < batches and not Swag.isCancelled()
                {
                    let first = batch * Batch
                    for index in first until Math.min(first + Batch, count)
                    {
                        if Swag.isCancelled()
                        {
                            return
                        }

                        page.prepareItem(index, scale, ref scratch)
                    }

                    batch += workers
                }
            }

            group.spawn(prepare)
        }

        group.wait()
    }

    // Returns roughly what this page holds in memory, in bytes.
    //
    // The answer covers every item's rasters and geometry, the tessellation cached inside them,
    // and the page's clip shapes. It is what a viewer bounds a cache of decoded pages with: a
    // page of scans costs a hundred times a page of text, and a page count says nothing about it.
    mtd const memoryUsage()->u64
    {
        var result = cast(u64, #sizeof(Page)) + .links.capacity * #sizeof(PageLink)
        for ref link in .links where link.uri.capacity > StringSmallSize
        {
            result += link.uri.capacity
        }

        result += .omissions.capacity * #sizeof(PageOmission)
        for ref omission in .omissions
        {
            if omission.name.capacity > StringSmallSize
            {
                result += omission.name.capacity
            }

            if omission.message.capacity > StringSmallSize
            {
                result += omission.message.capacity
            }
        }

        for item in .items
        {
            result += item.memoryUsage()
        }

        result += .axialShadings.capacity * #sizeof(AxialShading)
        for ref shading in .axialShadings
        {
            result += shading.brush.gradientStops.capacity * #sizeof(GradientStop)
        }

        // The authored glyph paths may still be shared by placed items beside the painter's copies.
        result += .type3PathBytes
        for value in .type3Paths
        {
            result += (unwrap value).memoryUsage()
        }

        for value in .clipPaths
        {
            let clip = unwrap value
            result += clip.path.memoryUsage() + clip.intersection.memoryUsage()
        }

        return result
    }

    mtd setLinks(links: #move Array!{PageLink})
    {
        .links = #move links
    }

    mtd removeLinkDestination(index: u64)
        where ends .links
    {
        var remaining = .links.count
        while remaining
        {
            remaining -= 1
            let link = ref .links[remaining]
            if link.kind == .Page
            {
                if link.pageIndex == index
                {
                    .links.removeAtOrdered(remaining)
                }
                else if link.pageIndex > index
                {
                    link.pageIndex -= 1
                }
            }
        }
    }

    // Records one item in paint order, dropping a clip that cannot cut it.
    //
    // A writer that draws every glyph through a form of its own gives each one that form's
    // bounding box as a clip, and the box is the glyph. Such a clip removes nothing, and keeping
    // it costs a clipping pass per item and cuts the antialiased fringe of the very shape it
    // bounds, which is what makes a page of small text read as rough.
    mtd appendItem(item: #move Item)
        where ends .items
    {
        item.refreshPaintBounds()

        // The writer needs the original shading clip. An image painted as a textured shape
        // also needs its rectangle, since the shape can reach past the image's unit square.
        let shapedImage = item.kind == .Image and item.clipPath != InvalidClipPath
        if item.hasClip and
           not item.hasAxialShading and
           not shapedImage and
           item.clip.contains(item.paintBounds())
        {
            item.hasClip = false
        }

        .items.add(#move item)
    }

    // Removes the items after a retained prefix, preserving the page's auxiliary resources.
    mtd removeItemTail(count: u64)
        where ends .items
    {
        .items.resize(count)
    }

    // Normalizes the outline to page units once for each scale and orientation in use.
    // Its paint transform then only translates it to the glyph origin, so the painter
    // prepares all its placements at the same tolerance.
    mtd cacheType3Path(stencil: *const Type3Stencil, transform: Transform2)->u32
    {
        const Budget = 1024 * 1024_u64
        let key = Type3PathKey{stencil.stream, [cast #bit(u32, transform.m11), cast #bit(u32, transform.m12),
                                                cast #bit(u32, transform.m21), cast #bit(u32, transform.m22)]}
        if let cached = .type3PathIds.tryFind(key)
        {
            return cached.value
        }

        if stencil.bytes > Budget - .type3PathBytes
        {
            return InvalidNode
        }

        var linear = transform
        linear.tx = 0
        linear.ty = 0
        let index = cast(u32, .type3Paths.count)
        let path  = .type3Paths.addNew()
        deref path = deref (unwrap stencil.outline.path())
        path.transform(linear)
        .type3PathIds[key] = index
        .type3PathBytes    += stencil.bytes
        return index
    }

    // Records one clip shape and returns the index items name it by.
    mtd addClipPath(path: #move LinePathList, evenOdd: bool, parent: u32)->u32
        where ends .clipPaths
    {
        let clip = .clipPaths.addNew()
        clip.path    = #move path
        clip.evenOdd = evenOdd
        clip.parent  = parent
        return cast(u32, (.clipPaths.count - 1))
    }

    // Resolves the fallback polygon only for a consumer that needs tessellated geometry.
    mtd resolveClipPath(index: u32)->struct {path: *LinePathList, rule: PathFillRule}
    {
        let leaf = unwrap .clipPaths[index]
        if leaf.parent == InvalidClipPath
        {
            return {ref leaf.path, leaf.evenOdd ? PathFillRule.EvenOdd : PathFillRule.NonZero}
        }

        if leaf.hasIntersection
        {
            return {ref leaf.intersection, PathFillRule.NonZero}
        }

        // Walk to the nearest cached ancestor, then populate descendants in clip order.
        var pending: Array!{*ClipPath}
        var ancestor = leaf
        while ancestor.parent != InvalidClipPath and not ancestor.hasIntersection
        {
            pending.add(ancestor)
            ancestor = unwrap .clipPaths[ancestor.parent]
        }

        var framePath = ancestor.parent == InvalidClipPath ? ref ancestor.path : ref ancestor.intersection
        var frameRule = ancestor.parent == InvalidClipPath and ancestor.evenOdd ? Clipper.PolyFillType.EvenOdd : Clipper.PolyFillType.NonZero

        // Preserve the page-space tolerance of the polygon fallback at deep zoom levels.
        const IntersectionScale = 20.0_f32
        for index in reversed(pending.count)
        {
            let child = pending[index]
            var frame = deref framePath
            var shape = child.path
            frame.flatten(.High, IntersectionScale)
            shape.flatten(.High, IntersectionScale)
            shape.intersect(ref frame, child.evenOdd ? Clipper.PolyFillType.EvenOdd : Clipper.PolyFillType.NonZero, frameRule)
            child.intersection    = #move shape
            child.hasIntersection = true
            framePath             = ref child.intersection
            frameRule             = .NonZero
        }

        return {ref leaf.intersection, PathFillRule.NonZero}
    }

    // Caches the clip in image coordinates for a textured fill.
    mtd prepareImageClip(item: *Item)->PathFillRule
    {
        let clip = .resolveClipPath(item.clipPath)
        if not item.imageClipReady
        {
            item.imageClip = deref clip.path
            item.imageClip.transform(item.transform.inverse())
            item.imageClipReady = true
        }

        return clip.rule
    }

    // Returns the item at `index` for a decoder that has to revise a mark it already recorded.
    //
    // A transparency group is the case: its marks are recorded as the group's content is read,
    // and only then does the transparency around the group apply to what they produced.
    mtd itemAt(index: u64)->*Item => ref .items[index]

    // Prepares one clip shape for a draw at `scale`, as [[Gui.Pdf.Page.prepare]] describes.
    //
    // A shape is one step of the preparation rather than the whole page, because a viewer
    // preparing a page a worker shares with the thread that draws it hands the page back
    // between steps.
    mtd prepareClipPath(index: u64, scale: f32, preparer: *Pixel.FillPreparer)
    {
        let clip = .resolveClipPath(cast(u32, index))
        preparer.prepare(clip.path, scale, clip.rule)
    }

    // Prepares one item for a draw at `scale`, as [[Gui.Pdf.Page.prepare]] describes.
    //
    // Text carries no geometry of its own — its glyphs come from a face, which the scale does
    // not re-key — so a text item has nothing to prepare.
    mtd prepareItem(index: u64, scale: f32, preparer: *Pixel.FillPreparer)
    {
        let item = ref .items[index]
        switch #complete item.kind
        {
        case .Text:
            break

        case .Path:
            if item.hasFill
            {
                item.materializeType3Path()
                preparer.prepare(ref item.path, scale, item.evenOddFill ? PathFillRule.EvenOdd : PathFillRule.NonZero)
            }
            else if item.hasStroke
            {
                preparer.flatten(ref item.path, scale)
            }

        case .Image:

            // An image is cut by its own shape rather than through a region, and the shape lives
            // in the image's unit square, where a segment is as many times shorter than on the
            // page as the image is wide in points.
            if item.clipPath != InvalidClipPath
            {
                let rule = .prepareImageClip(item)
                preparer.prepare(ref item.imageClip, scale * unitSquareScale(item.transform), rule)
            }
        }
    }
}
