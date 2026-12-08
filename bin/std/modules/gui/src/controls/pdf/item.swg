#global public
#global namespace Pdf

using Core, Core.Math, Pixel

// Identifies one page item in paint order.
enum ItemKind
{
    Text      // A UTF-8 text run.
    Path      // One filled and/or stroked vector path.
    Image     // One decoded raster image.
}

// Selects the shape at the open ends of a stroked PDF path and its dash segments.
enum StrokeCap
{
    Butt       // End exactly at the path endpoint.
    Round      // Add a semicircular cap.
    Square     // Extend by half the stroke width with a square cap.
}

// Selects how consecutive segments of a stroked PDF path meet.
enum StrokeJoin
{
    Miter     // Extend the outer edges until the miter limit, then bevel the corner.
    Round     // Join the segments with a circular arc.
    Bevel     // Cut the outer corner with a straight edge.
}

// Describes the geometry of a PDF path stroke.
struct PathStrokeStyle
{
    public
    {
        cap:         StrokeCap  = .Butt      // Shape at open path ends and dash ends.
        join:        StrokeJoin = .Miter     // Shape between consecutive segments.
        miterLimit:  f32        = 10         // Maximum miter length relative to the stroke width; at least one.
        dashPattern: Array!{f32}             // Alternating painted and blank lengths in PDF points; empty means solid.
        dashPhase:   f32                     // Signed distance into the repeated dash pattern in PDF points.
    }
}

private struct VerticalOffsetStorage
{
    allocator:  maybe Swag.IAllocator
    references: s32 = 1
    points:     Array!{Math.Point}
}

// Owns immutable baseline positions only for vertical text items.
internal struct VerticalOffsets
{
    private storage: maybe *VerticalOffsetStorage
}

internal impl VerticalOffsets
{
    func create(points: #move Array!{Math.Point})->VerticalOffsets
    {
        let allocator = Swag.getContext().allocator
        let storage   = Memory.new!{VerticalOffsetStorage}(allocator)
        storage.allocator = allocator
        storage.points    = #move points
        return {storage: storage}
    }

    mtd opPostCopy()
    {
        if let storage = .storage
        {
            Atomic.add(ref storage.references, 1)
        }
    }

    mtd opDrop()
    {
        let storage = .storage
        .storage = null
        if let storage = storage where Atomic.add(ref storage.references, -1) == 1
        {
            Memory.delete(storage, #copy storage.allocator)
        }
    }

    mtd const hasValues()->bool  => .storage != null
    mtd const memoryUsage()->u64 => .storage ? #sizeof(VerticalOffsetStorage) + .storage.points.capacity * #sizeof(Math.Point) : 0
    mtd const toSlice()->[..] const Math.Point => .storage ? .storage.points.toSlice() : []
}

// Describes one page item in Pixel's top-left coordinate system.
//
// Use the matching [[Gui.Pdf.Page.addText]], [[Gui.Pdf.Page.addPath]], or
// [[Gui.Pdf.Page.addImage]] operation to construct an item. Fields unrelated to
// `kind` retain their defaults. Decoded invisible text remains in the item sequence for
// search and selection, but contributes no painted marks.
struct Item
{
    public readonly kind: ItemKind     // Active item representation.

    internal
    {
        text:               String
        textCodes:          Array!{u32}
        textAdvances:       Array!{f32}
        invisibleText:      bool
        textRenderMode:     u8
        textClips:          bool
        textStrokeFallback: bool
        path:               LinePathList
        image:              ImageReference
        transform:          Transform2 = Transform2.Identity

        // An unclipped Type3 stencil shares immutable glyph geometry. The page separately
        // owns the mutable outline caches used by its painter.
        type3Outline:       Type3Outline
        paintResourceIndex: u32        = Swag.U32.Max     // The page-owned outline or axial shading.
        type3Placement:     Transform2 = Transform2.Identity

        fillColor:       Color        = Color.fromArgb(Argb.Black)
        strokeColor:     Color        = Color.fromArgb(Argb.Black)
        fontSize:        f32
        strokeWidth:     f32          = 1
        strokeStyle:     PathStrokeStyle
        hasFill:         bool
        hasStroke:       bool
        evenOddFill:     bool
        hasAxialShading: bool
        fontIndex:       u32          = Swag.U32.Max
        standardFont:    StandardFont = StandardFont.Helvetica

        // Region this item is confined to, in page coordinates, when the content stream
        // established one. Marks outside it belong to the page's construction, not to what
        // it means to show.
        clip:    Math.Rectangle
        hasClip: bool

        // Shape this item is confined to beyond `clip`, as an index into the page's clip
        // shapes, or `InvalidClipPath` when the rectangle is the whole clip. A path or a text
        // run is painted through the shape as a clipping region. An image is not: it is drawn as
        // the shape filled with its texture, so `imageClip` holds that same shape in the image's
        // own unit square, where its edge stays antialiased and it moves with the image.
        //
        // The default is spelled out because it is part of the exported layout.
        clipPath:       u32 = Swag.U32.Max
        imageClip:      LinePathList
        imageClipReady: bool

        // How this item's marks combine with what is already on the page. A document states it
        // through `/BM`, and every mode it can name is one the painter composites natively.
        blend: BlendingMode = .Alpha

        // Coverage the item's marks are multiplied by, from a soft mask in the graphics state,
        // and the page-space rectangle it covers.
        //
        // The coverage is anchored to `maskRect` rather than stretched over the shape sampling
        // it, so a mask covering several marks stays one continuous image. An image item never
        // carries one: its coverage is multiplied into its own alpha channel, which is exact and
        // costs no second texture.
        maskImage:     Image
        maskRect:      Math.Rectangle
        hasMask:       bool
        paintBoxKnown: bool     // Whether paintBox bounds this item.

        // Page-space box this item's marks cannot leave, and whether it is known at all. It is
        // computed when the item joins a page and refreshed by every operation that moves or
        // widens its marks, because a frame asks for it once per item and a path answers it in
        // one pass over its segments.
        paintBox: Math.Rectangle

        verticalOffsets: VerticalOffsets
    }
}

internal impl Item
{
    // Returns roughly what this item holds in memory, in bytes.
    //
    // A raster and the geometry cached beside a path are what an item is made of once it has been
    // drawn; the rest of an item is a handful of scalars. A viewer bounding how many decoded
    // pages it keeps needs that order of magnitude.
    mtd const memoryUsage()->u64
    {
        var result = cast(u64, #sizeof(Item))
        result += .text.capacity
        result += .textCodes.capacity * #sizeof(u32)
        result += .textAdvances.capacity * #sizeof(f32)
        result += .verticalOffsets.memoryUsage()
        result += .path.memoryUsage()
        result += .imageClip.memoryUsage()
        if let pixels = .image.value()
        {
            result += pixels.byteCount + .image.encoded().byteCount()
        }

        if .hasMask
        {
            result += .maskImage.byteCount
        }

        return result
    }

    // Returns the page-space box this item's marks cannot leave.
    //
    // Text is the one kind that cannot answer: a run's extent needs the resolved face, which the
    // page does not hold, so it reports the whole plane and is treated as unbounded.
    mtd const paintBounds()->Math.Rectangle
    {
        if not .paintBoxKnown
        {
            return {-Swag.F32.Max * 0.5, -Swag.F32.Max * 0.5, Swag.F32.Max, Swag.F32.Max}
        }

        return .paintBox
    }

    // Encloses one em at each placed baseline origin in the run.
    mtd const verticalTextBounds()->Math.Rectangle
    {
        let offsets = .verticalOffsets.toSlice()
        let first   = offsets[0]
        var left    = first.x
        var right   = first.x
        var top     = first.y
        var bottom  = first.y
        for offset in offsets
        {
            left   = Math.min(left, offset.x)
            right  = Math.max(right, offset.x)
            top    = Math.min(top, offset.y)
            bottom = Math.max(bottom, offset.y)
        }

        return {left, top, right - left + .fontSize, bottom - top + .fontSize}
    }

    // Returns the page-space box a soft mask has to cover for this item's marks.
    //
    // A path and an image both answer from their own geometry. A text run cannot: its extent
    // needs the resolved face, which the page does not hold, so the run is bounded by what the
    // document itself declared about it — the advance it gave every code, and the size it set —
    // widened by the room a face needs above and below the em for its ascenders and descenders.
    mtd const maskRegion()->{ rect: Math.Rectangle, known: bool }
    {
        var result: #returntype
        if .kind != .Text
        {
            result.rect  = .paintBounds()
            result.known = .paintBoxKnown
            return result
        }

        var width = 0.0_f32
        for advance in .textAdvances
        {
            width += advance
        }

        const EmMargin = 0.35_f32
        var local = .verticalOffsets.hasValues() ? .verticalTextBounds() : Math.Rectangle{0, 0, width, .fontSize}
        local.applyPadding(Math.Vector4{-.fontSize * EmMargin, -.fontSize * EmMargin, -.fontSize * EmMargin, -.fontSize * EmMargin})

        let corners: [4] Vector2 = [
            .transform.transformPoint(Math.Vector2{local.x, local.y}),
            .transform.transformPoint(Math.Vector2{local.right(), local.y}),
            .transform.transformPoint(Math.Vector2{local.right(), local.bottom()}),
            .transform.transformPoint(Math.Vector2{local.x, local.bottom()})]

        var min = corners[0]
        var max = corners[0]
        for corner in corners
        {
            min.x = Math.min(min.x, corner.x)
            min.y = Math.min(min.y, corner.y)
            max.x = Math.max(max.x, corner.x)
            max.y = Math.max(max.y, corner.y)
        }

        result.rect  = Math.Rectangle{min.x, min.y, max.x - min.x, max.y - min.y}
        result.known = result.rect.width > 0 and result.rect.height > 0
        return result
    }

    // Multiplies a soft mask's coverage into the one this item already carries.
    //
    // Nested transparency groups each contribute a coverage over the same mark, and coverage
    // composes by multiplication. Both are rasterized over the mark's own box, so they agree on
    // size and no resampling stands between them.
    mtd multiplyMask(coverage: #move Image, rect: Math.Rectangle)
    {
        if not .hasMask
        {
            .maskImage = #move coverage
            .maskRect  = rect
            .hasMask   = true
            return
        }

        if .maskImage.width != coverage.width or .maskImage.height != coverage.height
        {
            return
        }

        for y in cast(u64, .maskImage.height)
        {
            var target = .maskImage.pixels.storage() + y * cast(u64, .maskImage.rowStride)
            var source = coverage.pixels.storage() + y * cast(u64, coverage.rowStride)
            for cast(u64, .maskImage.width)
            {
                target[3] = cast(u8, ((cast(u32, target[3]) * source[3]) / 255))
                target    += 4
                source    += 4
            }
        }
    }

    // Restores page-space geometry for edits, masks, and painters that need the placed path.
    mtd materializeType3Path()
    {
        let outline = .type3Outline.path()
        if not outline
        {
            return
        }

        .path = deref outline
        .path.transform(.type3Placement)
        .type3Outline = {}
        .refreshPaintBounds()
    }

    // Recomputes the box, after the item is built or after something moved or widened its marks.
    mtd refreshPaintBounds()
    {
        var local: Math.Rectangle
        switch .kind
        {
        case .Path:  local = .type3Outline.path() ? .type3Outline.controlBounds() : .path.controlBounds()
        case .Image: local = {0, 0, 1, 1}

        case .Text: .paintBox = {}
            .paintBoxKnown = false
            return
        }

        // A stroke is laid on the path rather than inside it, and a miter reaches past the join
        // by as much as the limit allows, so the marks of a stroked path leave the path's own box.
        if .kind == .Path and .hasStroke
        {
            let reach = .strokeWidth * 0.5 * Math.max(.strokeStyle.miterLimit, 1)
            local.applyPadding(Math.Vector4{-reach, -reach, -reach, -reach})
        }

        let transform = .itemTransform()
        let corners: [4] Vector2 = [
            transform.transformPoint(Math.Vector2{local.x, local.y}),
            transform.transformPoint(Math.Vector2{local.right(), local.y}),
            transform.transformPoint(Math.Vector2{local.right(), local.bottom()}),
            transform.transformPoint(Math.Vector2{local.x, local.bottom()})]

        var min = corners[0]
        var max = corners[0]
        for corner in corners
        {
            min.x = Math.min(min.x, corner.x)
            min.y = Math.min(min.y, corner.y)
            max.x = Math.max(max.x, corner.x)
            max.y = Math.max(max.y, corner.y)
        }

        .paintBox      = Math.Rectangle{min.x, min.y, max.x - min.x, max.y - min.y}
        .paintBoxKnown = true
    }
}

impl Item
{
    // Returns the text carried by a text item, or an empty string for another kind.
    mtd const textValue()->string => .kind == .Text ? .text.toString() : ""

    // Returns the transform applied when this item is rendered.
    mtd const itemTransform()->Transform2 => .type3Outline.path() ? .type3Placement : .transform

    // Returns the page-space region this item is confined to; `clipped` is false, and `rect` the whole page, without a clip.
    mtd const itemClip()->{ rect: Math.Rectangle, clipped: bool } => {rect: .clip, clipped: .hasClip}

    // Returns the fill color of text and filled paths.
    mtd const itemFillColor()->Color => .fillColor

    // Returns the stroke color of a stroked path.
    mtd const itemStrokeColor()->Color => .strokeColor

    // Returns the text size in PDF points, or zero for another kind.
    mtd const textSize()->f32 => .kind == .Text ? .fontSize : 0

    // Returns the standard face this text is written with.
    //
    // A decoded page reports the standard face closest to the font the file names, which is
    // the face the writer would use again.
    mtd const textFont()->StandardFont => .standardFont

    // Returns the stroke width in PDF points, or zero for a hairline or an item with no stroke.
    mtd const pathStrokeWidth()->f32 => .kind == .Path and .hasStroke ? .strokeWidth : 0

    // Returns whether a filled path uses the alternating rule rather than the winding count.
    mtd const pathUsesEvenOddFill()->bool => .kind == .Path and .evenOddFill

    // Returns the stroke geometry of a path item, or the default solid style for another kind.
    mtd const pathStrokeStyle()->PathStrokeStyle => .kind == .Path ? .strokeStyle : {}

    // Returns a borrowed path list for a path item, or null for another kind.
    //
    // The pointer remains valid until the owning page or its item array is mutated.
    mtd const pathValue()->maybe *const LinePathList
    {
        if .kind != .Path
        {
            return null
        }

        if let outline = .type3Outline.path()
        {
            return outline
        }

        return ref .path
    }

    // Returns a borrowed image for an image item, or null for another kind.
    //
    // The pointer remains valid until the owning page or its item array is mutated.
    mtd const imageValue()->maybe *const Image => .kind == .Image ? .image.value() : null
}

internal impl Item
{
    func createText()->Item
    {
        var result: #returntype
        result.kind    = .Text
        result.hasFill = true
        return result
    }

    func createPath()->Item
    {
        var result: #returntype
        result.kind = .Path
        return result
    }

    func createImage()->Item
    {
        var result: #returntype
        result.kind = .Image

        // An image has no colour of its own to fill with: its `fillColor` is the tint its
        // texture is modulated by, so an untinted image starts opaque white rather than black.
        result.fillColor = Color.fromArgb(Argb.White)
        return result
    }
}
