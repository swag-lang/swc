#global public
#global namespace Svg

using Core, Core.Math, Core.Errors

private const RasterSampleTileSide = 1024_s32
private const PaintBlockSize       = 64_u64
private const PaintBinCount        = 128_u64
private const PaintGridColumns     = 16_u64

private const ContourChunkSize = 512_u64

private enum RasterMask
{
    Color
    White
    Black
}

// Controls SVG geometry preparation and external resource resolution.
//
// Data-image URIs are accepted up to `maxImageBytes`. A non-empty
// `externalResourceRoot` additionally permits relative raster-image references whose
// canonical path remains inside that directory; absolute paths and escaping `..`
// references are rejected.
//
// The three typeface names select what `font-family` resolves to. A document names
// faces the machine may not carry, so a family list is reduced to the class it asks
// for — serif, monospace, or anything else — exactly as the HTML view reduces it, and
// the class selects one of these files. Each may be a file path or a filename from the
// system font directory; a name that fails to load falls back to `fontFileName`.
//
// The serif default is the face a browser puts behind `serif` on Windows, so a figure checked in
// a browser lays out the same here. It also draws lining figures: a face with old-style figures,
// such as Georgia, sinks 3, 4, 5, 7 and 9 below the baseline and leaves 0, 1 and 2 at x-height,
// and a number placed to sit centered in a circle no longer does.
struct ParseOptions
{
    public
    {
        externalResourceRoot: string = ""     // Canonical containment root for relative image references; empty disables them.
        fontFileName:         string = "segoe-ui.ttf"       // Typeface used by text with no recognized or no serif/monospace family.
        serifFontFileName:    string = "times.ttf"          // Typeface used by a `serif` family; empty selects `fontFileName`.
        monoFontFileName:     string = "consola.ttf"        // Typeface used by a `monospace` family; empty selects `fontFileName`.
        maxImageBytes:        u64    = 16 * 1024 * 1024     // Maximum encoded bytes accepted for each embedded or external image.
        // Optional source-pixel bound for raster images embedded in the SVG. Zero keeps the full
        // source; a later larger rasterize() call upscales this preview. Codecs without native
        // reduction still decode the full source before resizing.
        rasterPreviewMaxSide: s32 = 0

        inheritedColor: Color = Color.fromArgb(Argb.Black)     // Initial currentColor before any SVG declaration.

        // Preserves the authored contours of eligible solid paths for scan conversion.
        //
        // Use this when preparing a drawing for bitmap output. The scan converter samples
        // coverage at the pixel scale, so edge alpha can differ from the tessellated path.
        preferScanFills: bool
    }
}

private enum DeferredKind: u8
{
    None
    Rect
    Ellipse
    Line
    Instance
}

private struct DeferredContours
{
    paths: maybe *LinePathList
}

private impl DeferredContours
{
    mtd release()
    {
        if .paths
        {
            Memory.delete(.paths)
        }
    }

    mtd duplicate()
    {
        if let original = .paths
        {
            let copy = Memory.new!{LinePathList}()
            deref copy = deref original
            .paths     = copy
        }
    }
}

private struct DeferredGeometry
{
    kind:          DeferredKind
    first, second: Vector2     // Corners, ellipse center and radii, or ordered line endpoints.
    contours:      DeferredContours
}

private struct InstanceBounds
{
    min, max:   Vector2
    arcPadding: Vector2
}

private struct DeferredInstance
{
    source:    u64
    transform: Math.Transform2
    min, max:  Vector2
    contours:  DeferredContours
}

private struct DashRange
{
    first, count: u64
}

private struct DashScaling
{
    source, result: DashRange
    scale: u32
}

private struct ShapeStroke
{
    gradient: u64
    paintId:  u64
    color:    Color
    opacity:  f32 = 1

    width:   f32 = 1
    pattern: DashRange
    offset:  f32
    miter:   f32 = 3

    sharedPattern: bool
    sharedStyle:   bool
    enabled:       bool         = true
    capStyle:      LineCapStyle = None
    joinStyle:     JoinStyle    = Miter
}

// Describes one filled or stroked shape of a parsed [[Pixel.Svg.Drawing]].
//
// The contours are stored in the drawing's user units, already transformed by the
// group transforms they were parsed under.
#[Swag.Opaque]
struct Shape
{
    internal
    {
        geometry: u64     // Index plus one of the contour list, primitive or instance.
        scanFill: u64     // Index plus one of the raster cache for a dense solid fill.

        fillGradient: u64     // Resolved gradient index plus one, or zero for solid paint.
        #[Swag.Offset("fillGradient")]
        paintTransform: u64     // Transform index during parsing, before brushes are resolved.

        fillColor: Color     // Resolved solid fill color, including opacity.
        #[Swag.Offset("fillColor")]
        fillOpacity: f32     // Opacity of a referenced fill before paint resolution.

        hasFill:  bool             // Whether the shape is filled.
        evenOdd:  bool             // Whether the fill uses the even-odd rule.
        hidden:   bool             // Whether the shape is a reusable definition, not painted directly.
        deferred: DeferredKind     // Selects the stored bounds and the contour builder.

        fillPaintId: u64     // Interned fill paint identifier, or zero for a solid fill.
        stroke:      u64     // Index plus one of authored stroke properties.
    }
}

private struct SvgGradientBrush
{
    brush:   Brush
    stops:   u64
    pattern: u64     // Index plus one of the pattern that paints in place of the gradient.
}

// Holds a parsed vector document, ready to paint at any scale.
//
// [[Pixel.Svg.Drawing.parse]] reads the SVG subset used by standalone artwork and the
// standard themes: basic shapes and paths, groups, definitions, uses, symbols and their
// viewports, clipping paths, alpha and luminance masks, start/mid/end markers, linear and radial gradients
// with their inheritance chains and affine radial coordinates, repeating patterns, text runs with
// letter and word spacing, bounded raster images, simple blur and shadow filters,
// and bounded filter graphs, CSS Color 3 solid paints, opacity, path-length-calibrated stroke dashes, the
// complete affine `transform` list, and element/class/id style rules with ancestor conditions.
//
// Arbitrary font fallback and the remaining SVG filter primitives are out of contract; a `font-family` list is reduced to serif, monospace or
// the default face rather than resolved against installed fonts. Because vector geometry
// is not rasterized at parse time, the same drawing renders sharply at any size.
struct Drawing
{
    public
    {
        width:  f32     // View-box width, in user units.
        height: f32     // View-box height, in user units.
    }

    shapes:          Array!{Shape}     // Parsed vector shapes, including hidden definitions.
    imageSize:       Vector2           // Absolute root dimensions in CSS pixels, independent of view-box units.
    rasterAspect:    ViewBoxAspect
    hasRasterAspect: bool
    texts:           Array!{SvgText}                  // Parsed text blocks referenced by the paint-order list.
    images:          Array!{SvgImage}                 // Raster placements referenced by the paint-order list.
    rasterImages:    Array!{Image}                    // Decoded bitmaps shared by their placements.
    items:           Array!{DrawingItem}              // Visible elements in paint order.
    groupRanges:     Array!{DrawingGroupRange}        // Nested source groups and their paint-order item ranges.
    clipRanges:      Array!{ClipRange}                // Clips with more than one shape.
    paintIndex:      Array!{PaintIndex}               // Owned spatial index, mutable when text is first measured.
    paintBlocks:     Array!{PaintBlock}               // Bounds of consecutive runs of paint items.
    textPaths:       Array!{TextPath}                 // The paths that text follows.
    strokes:         Array!{ShapeStroke}              // Paint and line style for stroked shapes.
    dashValues:      Array!{f32}                      // Resolved dash lengths, shared where possible.
    gradientBrushes: Array!{SvgGradientBrush}         // Resolved gradient geometry and tint.
    gradientStops:   Array!{Array!{GradientStop}}     // Stops shared by placements of the same gradient.
    scanFills:       Array!{ScanFill}                 // Raster caches for dense solid fills.
    instances:       Array!{DeferredInstance}         // Affine placements materialized only when used.
    primitives:      Array!{DeferredGeometry}         // Geometry of primitives without contour lists.
    contours:        Array!{Array!{LinePathList}}     // Geometry constructed during parsing, in fixed-capacity chunks.
    contourCount:    u64
    patterns:        Array!{SvgPattern}             // Placed tiles of the patterns that shapes name.
    paintUse:        Array!{PaintUse}               // One entry, mutable while painting, for a drawing with patterns or effects.
    filters:         HashTable!{u64, SvgFilter}     // Resolved filters by their interned identifier.
    filterScopes:    Array!{SvgFilterScope}         // Authored element ranges in closing order.
    filterStarts:    Array!{u64}                    // First graph scope at each item, plus one.
    visibleItems:    u64                            // Items of the picture. Those after them belong to its masks.
    preferScanFills: bool
    scanInk:         u32 = Swag.U32.Max
}

private struct ClipRange
{
    first, count: u64
}

private const NoDrawingGroup = Swag.U64.Max

internal struct DrawingGroupRange
{
    firstItem: u64
    itemCount: u64
    parent:    u64 = NoDrawingGroup
}

private enum DrawingItemKind
{
    Shape
    Text
    Image
}

#[Swag.Opaque]
internal struct DrawingItem
{
    kind: DrawingItemKind

    // Whether `bounds` has been established.
    //
    // A shape or a picture is measured once the document is parsed. Text is measured the
    // first time it is painted, because where a run lands depends on the shaping of the runs
    // before it, and shaping needs the painter's font cache.
    hasBounds:    bool
    refineBounds: bool     // An instance starts with conservative bounds until first seen.
    index:        u64

    // Zero for no clip, a positive shape index plus one, or a negative range index minus one.
    //
    // A `clip-path` is instantiated once per element it applies to, under the transform of the
    // element that named it, so a group's clip stays where the group put it however its
    // children are transformed.
    clip: s64

    // Drawing-space rectangle outside which the item cannot lay ink, already reduced by the
    // clip it is drawn under.
    //
    // A painter whose clipping rectangle misses it skips the item whole, which is what keeps
    // a pan or a zoom proportional to what a window shows rather than to what the document
    // holds. The rectangle is never narrower than the ink and may be wider.
    bounds: Rectangle
}

// Textures of the pattern tiles that one paint has used, by the index of the pattern.
private alias PatternTextures = HashTable!{u64, struct { texture: Texture, scaleX, scaleY: f32 }}

private func releaseTextures(painter: *Painter, textures: *const PatternTextures)
{
    for _, entry in textures
    {
        painter.releaseTexture(entry.texture)
    }
}

private struct PaintBlock
{
    minimum, maximum: Vector2
    bounded: bool
}

private func finitePoint(point: Vector2)->bool => Math.isFinite(point.x) and Math.isFinite(point.y)

private impl PaintBlock
{
    mtd const misses(transform: Math.Transform2, visible: Rectangle, axisAligned: bool)->bool
    {
        if not .bounded
        {
            return false
        }

        let first = transform.transformPoint(.minimum)
        let last  = transform.transformPoint(.maximum)
        if not finitePoint(first) or not finitePoint(last)
        {
            return false
        }

        var lower = Vector2.min(first, last)
        var upper = Vector2.max(first, last)

        // Under a rotation or shear an extremum can be at either remaining corner.
        if not axisAligned
        {
            let topRight   = transform.transformPoint(Vector2{.maximum.x, .minimum.y})
            let bottomLeft = transform.transformPoint(Vector2{.minimum.x, .maximum.y})
            if not finitePoint(topRight) or not finitePoint(bottomLeft)
            {
                return false
            }

            lower = Vector2.min(lower, Vector2.min(topRight, bottomLeft))
            upper = Vector2.max(upper, Vector2.max(topRight, bottomLeft))
        }

        if not finitePoint(upper - lower)
        {
            return false
        }

        // Cover the rounding in individual transformed rectangles and their fringe inflation.
        let xMargin = InkFringeMargin + Math.max(Math.abs(lower.x), Math.abs(upper.x)) * 0.000001
        let yMargin = InkFringeMargin + Math.max(Math.abs(lower.y), Math.abs(upper.y)) * 0.000001
        return upper.x + xMargin < visible.x or
               lower.x - xMargin > visible.right() or
               upper.y + yMargin < visible.y or
               lower.y - yMargin > visible.bottom()
    }
}

private struct PaintBin
{
    bounds:  PaintBlock
    indices: Array!{u32}
}

private enum TextAnchor
{
    Start
    Middle
    End
}

// The families a host can be expected to carry, which a `font-family` list reduces to.
private enum FontFamilyKind
{
    Sans
    Serif
    Mono
}

private struct PaintIndex
{
    bins: Array!{PaintBin}
}

private struct SvgTextMeasure
{
    font:    maybe *Font
    metrics: StringMetrics
    letterSpacing, wordSpacing: u32
}

private const TextMeasureCacheSize = 128

private struct SvgTextScratch
{
    shaped:           ShapedRun
    next:             ShapedRun     // A run after the one in `shaped`, or one of its glyphs.
    measurements:     HashTable!{string, SvgTextMeasure}
    remainingLookups: u32 = TextMeasureCacheSize
}

// The box of a run or of a glyph between the ascent and the descent of its font, and the turn of its baseline.
private struct SvgTextCell
{
    rect:      Rectangle
    placement: Transform2
}

private struct SvgTextRun
{
    text:          String
    late typeFace: *const TypeFace
    x, y:          f32
    dx, dy:        f32
    fontSize:      f32
    letterSpacing: f32
    wordSpacing:   f32
    textLength:    f32
    stretchGlyphs: bool
    rotation:      f32     // Direction the baseline runs in, from the element transform.
    color:         Color
    opacity:       f32 = 1
    anchor:        TextAnchor
    forceBold:     bool
    forceItalic:   bool
    hasX, hasY:    bool

    // A run on a path keeps its position and its shift along the path in `x` and `dx`, and across it in `dy`.
    path:       u64      // Index plus one of the text path.
    startsPath: bool     // Whether the run is the first one of its `textPath` element.
}

// A `textPath` element that waits for the path it names, which can stand anywhere in the document.
private struct TextPathReference
{
    name:      string = ""
    start:     SvgLength
    transform: Transform2     // User units of the text to drawing space.
}

#[Swag.Opaque]
internal struct SvgText
{
    runs: Array!{SvgTextRun}
}

#[Swag.Opaque]
internal struct SvgImage
{
    rasterIndex: u64
    rect:        Rectangle           // Visible destination in the user units of the element.
    paintRect:   Rectangle           // Full raster placement when the viewport slices it.
    transform:   Math.Transform2     // User units to drawing space.
    opacity:     f32 = 1
}

private struct PaintUse
{
    kept:       u64     // Pixels that the kept rasters hold.
    rasterized: u64     // Pixels rasterized during the current paint.
    effects:    f64     // Samples that masks and filters computed during the current paint.
}

// The tile of a `pattern` element, placed for one or more shapes.
#[Swag.Opaque]
internal struct SvgPattern
{
    content:       u64       // Range of items plus one that the tile shows.
    width, height: f32       // Size of the tile, in its own space.
    transform:     Math.Transform2     // Tile space to drawing space. The areas of both have the same scale.
    tile:          Image     // Last raster of the tile, when it is small enough to keep.
}

// Attribute state inherited through `svg` and `g` elements.
// References borrow the SVG source. Shapes copy the references they keep after parsing.
// Element depth that last set each inherited paint property, or zero for its initial value.
//
// A definition keeps these depths so a `use` element can supply the properties that the
// referenced element and its descendants leave unset.
private struct PaintDepths
{
    fill, fillOpacity, fillRule, clipRule:         u32
    stroke, strokeOpacity, strokeWidth:            u32
    strokePattern, strokeOffset, strokeMiter:      u32
    capStyle, joinStyle, currentColor, visibility: u32
}

private struct GroupState
{
    // User space to drawing space, composed down the element tree.
    //
    // It is a full affine matrix rather than a translation and a scale, because that is what
    // `transform` states: a rotated label, a `matrix(...)` from a drawing tool, and a skewed
    // shadow are ordinary authored content, and reducing them to a scale places their geometry
    // somewhere it was never meant to be.
    transform: Math.Transform2 = Math.Transform2.Identity

    fillColor:   Color  = Color.fromArgb(Argb.Black)     // Inherited fill color.
    fillPaintId: string = ""       // Inherited fill paint server.
    fillOpacity: f32    = 1        // Inherited fill-only opacity.
    hasFill:     bool   = true     // Whether fill is enabled.
    evenOdd:     bool              // Inherited fill rule.
    clipEvenOdd: bool              // Inherited clip rule.
    fillUsesCurrentColor: bool

    strokeColor:   Color                 // Inherited stroke color.
    strokePaintId: string       = ""     // Inherited stroke paint server.
    strokeOpacity: f32          = 1      // Inherited stroke-only opacity.
    strokeWidth:   f32          = 1      // Inherited stroke width, in user units.
    strokePattern: string       = ""     // Inherited authored dash and gap lengths.
    strokeOffset:  SvgLength             // Inherited offset into the dash sequence.
    strokeMiter:   f32          = 4      // Inherited miter limit.
    hasStroke:     bool                  // Whether stroke is enabled.
    strokeUsesCurrentColor: bool
    capStyle:      LineCapStyle = None           // Inherited stroke cap.
    joinStyle:     JoinStyle    = MiterBevel     // Inherited stroke join.

    markerStartId: string = ""     // Inherited `marker-start` reference.
    markerMidId:   string = ""     // Inherited `marker-mid` reference.
    markerEndId:   string = ""     // Inherited `marker-end` reference.

    clipPathId:    string = ""     // Inherited `clip-path` reference.
    clipTransform: Math.Transform2 = Math.Transform2.Identity     // Transform of the element that named the clip.
    hasOverflow:   bool            // Whether this element shows what its viewport does not hold.
    hasClip:       bool            // Whether this element or an ancestor names a clip.
    maskId:        string = ""     // `mask` reference of this element.
    isAlphaMask:   bool            // Whether this `mask` element selects its alpha channel.

    currentColor: Color = Color.fromArgb(Argb.Black)     // Inherited `currentColor` value.

    isDisplayed: bool = true     // Whether an ancestor selected `display:none`.
    isVisible:   bool = true     // Inherited visibility state.

    opacity: f32 = 1     // Accumulated group opacity.
    inDefs:  bool        // Whether the element sits inside a definition.
    inClip:  bool        // Whether the element is geometry of a `clipPath`.
    isOpen:  bool        // Whether the element is a line, which has no interior.

    depth:       u32             // Element depth, counted from the root element at one.
    paintDepths: PaintDepths     // Origin of each inherited paint property.

    fontSize:      f32    = 16
    fontFamilies:  string = ""     // The authored list, where a document looks for its own faces.
    fontWeight:    u32    = 400
    fontFamily:    FontFamilyKind
    letterSpacing: FontSpacing     // Extra space between glyphs.
    wordSpacing:   FontSpacing     // Extra space added to each blank.
    textAnchor:    TextAnchor
    forceBold:     bool
    forceItalic:   bool
    filterId:      string = ""
    ownsFilter:    bool
}

private impl GroupState
{
    // The element that references a definition can still paint a shape that has no paint here.
    #[Swag.Inline]
    mtd const drawsShape(strokeOnly = false)->bool =>
        .isDisplayed and (.inDefs or (.isVisible and (.hasStroke or (not strokeOnly and .hasFill))))

    #[Swag.Inline]
    mtd const canDeferPrimitive(allowPaintServer = false)->bool =>
        .drawsShape() and
        not .inDefs and
        not .filterId.count and
        (allowPaintServer or (not .fillPaintId.count and not .strokePaintId.count))

    // Definitions keep their own geometry without placing markers on it.
    #[Swag.Inline]
    mtd const hasMarkers()->bool =>
        not .inDefs and (.markerStartId.count or .markerMidId.count or .markerEndId.count)
}

// Reports whether an element of a definition has an effect that its hidden shapes cannot hold.
private func needsSource(state: *const GroupState)->bool =>
    state.clipPathId.count or
    state.maskId.count or
    state.ownsFilter or
    state.markerStartId.count or
    state.markerMidId.count or
    state.markerEndId.count

// Reports whether an element only defines what others name.
private func isDefinitionElement(name: string)->bool
{
    switch name
    {
    case "defs", "symbol", "clipPath", "mask", "marker",
         "linearGradient", "radialGradient", "pattern", "filter":
        return true

    default: return false
    }
}

// Returns the state in which a definition's children are read. They inherit the paint of
// their ancestors in the document, but not the effects those ancestors apply to their own
// drawing.
private func definitionState(state: *const GroupState)->GroupState
{
    var result = deref state
    result.transform   = Math.Transform2.Identity
    result.clipPathId  = ""
    result.hasClip     = false
    result.maskId      = ""
    result.filterId    = ""
    result.ownsFilter  = false
    result.opacity     = 1
    result.isDisplayed = true
    result.inDefs      = true
    result.inClip      = false
    return result
}

// Reports whether a reference changes the paint a definition recorded for one of its shapes.
//
// A property set from `rootDepth` inward belongs to the referenced subtree. The others come
// from the reference, and they only differ when either side has set them.
private func inheritsPaint(state, outside: *const GroupState, rootDepth: u32)->bool
{
    #[Swag.Inline]
    func differs(authored, outer, rootDepth: u32)->bool => authored < rootDepth and (authored != 0 or outer != 0)

    let authored = ref state.paintDepths
    let outer    = ref outside.paintDepths
    return outside.opacity != 1 or
           differs(authored.fill, outer.fill, rootDepth) or
           differs(authored.fillOpacity, outer.fillOpacity, rootDepth) or
           differs(authored.fillRule, outer.fillRule, rootDepth) or
           differs(authored.clipRule, outer.clipRule, rootDepth) or
           differs(authored.stroke, outer.stroke, rootDepth) or
           differs(authored.strokeOpacity, outer.strokeOpacity, rootDepth) or
           differs(authored.strokeWidth, outer.strokeWidth, rootDepth) or
           differs(authored.strokePattern, outer.strokePattern, rootDepth) or
           differs(authored.strokeOffset, outer.strokeOffset, rootDepth) or
           differs(authored.strokeMiter, outer.strokeMiter, rootDepth) or
           differs(authored.capStyle, outer.capStyle, rootDepth) or
           differs(authored.joinStyle, outer.joinStyle, rootDepth) or
           differs(authored.currentColor, outer.currentColor, rootDepth) or
           differs(authored.visibility, outer.visibility, rootDepth)
}

// Places a definition's recorded state under the reference `outside`, whose transform and
// opacity apply to it, and takes from it the properties set outside the referenced element.
private func inheritPaint(state: *GroupState, outside: *const GroupState, rootDepth: u32)
{
    state.transform.multiply(outside.transform)
    state.opacity *= outside.opacity

    let depths = ref state.paintDepths
    let outer  = ref outside.paintDepths
    if depths.fill < rootDepth
    {
        depths.fill       = outer.fill
        state.fillColor   = outside.fillColor
        state.fillPaintId = outside.fillPaintId
        state.hasFill     = outside.hasFill and not state.isOpen
        state.fillUsesCurrentColor = outside.fillUsesCurrentColor
    }
    else
    {
        depths.fill = outside.depth
    }

    if depths.fillOpacity < rootDepth
    {
        depths.fillOpacity = outer.fillOpacity
        state.fillOpacity  = outside.fillOpacity
    }
    else
    {
        depths.fillOpacity = outside.depth
    }

    if depths.fillRule < rootDepth
    {
        depths.fillRule = outer.fillRule
        state.evenOdd   = outside.evenOdd
    }
    else
    {
        depths.fillRule = outside.depth
    }

    if depths.clipRule < rootDepth
    {
        depths.clipRule   = outer.clipRule
        state.clipEvenOdd = outside.clipEvenOdd
    }
    else
    {
        depths.clipRule = outside.depth
    }

    if depths.stroke < rootDepth
    {
        depths.stroke       = outer.stroke
        state.strokeColor   = outside.strokeColor
        state.strokePaintId = outside.strokePaintId
        state.hasStroke     = outside.hasStroke
        state.strokeUsesCurrentColor = outside.strokeUsesCurrentColor
    }
    else
    {
        depths.stroke = outside.depth
    }

    if depths.strokeOpacity < rootDepth
    {
        depths.strokeOpacity = outer.strokeOpacity
        state.strokeOpacity  = outside.strokeOpacity
    }
    else
    {
        depths.strokeOpacity = outside.depth
    }

    if depths.strokeWidth < rootDepth
    {
        depths.strokeWidth = outer.strokeWidth
        state.strokeWidth  = outside.strokeWidth
    }
    else
    {
        depths.strokeWidth = outside.depth
    }

    if depths.strokePattern < rootDepth
    {
        depths.strokePattern = outer.strokePattern
        state.strokePattern  = outside.strokePattern
    }
    else
    {
        depths.strokePattern = outside.depth
    }

    if depths.strokeOffset < rootDepth
    {
        depths.strokeOffset = outer.strokeOffset
        state.strokeOffset  = outside.strokeOffset
    }
    else
    {
        depths.strokeOffset = outside.depth
    }

    if depths.strokeMiter < rootDepth
    {
        depths.strokeMiter = outer.strokeMiter
        state.strokeMiter  = outside.strokeMiter
    }
    else
    {
        depths.strokeMiter = outside.depth
    }

    if depths.capStyle < rootDepth
    {
        depths.capStyle = outer.capStyle
        state.capStyle  = outside.capStyle
    }
    else
    {
        depths.capStyle = outside.depth
    }

    if depths.joinStyle < rootDepth
    {
        depths.joinStyle = outer.joinStyle
        state.joinStyle  = outside.joinStyle
    }
    else
    {
        depths.joinStyle = outside.depth
    }

    if depths.currentColor < rootDepth
    {
        depths.currentColor = outer.currentColor
        state.currentColor  = outside.currentColor
    }
    else
    {
        depths.currentColor = outside.depth
    }

    if depths.visibility < rootDepth
    {
        depths.visibility = outer.visibility
        state.isVisible   = outside.isVisible
    }
    else
    {
        depths.visibility = outside.depth
    }
}

// Range of hidden shapes that a reference instantiates.
private struct ShapeDefinition
{
    first, count: u64
    depth:        u32     // Depth of the referenced element.
}

private struct ElementScope
{
    state:        GroupState
    firstShape, firstItem: u64
    groupIndex:   u64 = NoDrawingGroup
    pathLength:   f32
    definitionId: maybe string
    omissions:    u64     // Value of the parser's counter before the element.
    isSvg:        bool
    viewport:     ViewportClip
}

// The rectangle outside which an `svg` or a `symbol` element hides its content.
private struct ViewportClip
{
    isClipped: bool
    rect:      Rectangle
    transform: Math.Transform2     // The space of the rectangle to drawing space.
}

// An element that is read for a reference, and the element that holds the reference.
private struct ActiveTarget
{
    target: u64
    source: u64 = NoElement
}

// Bytes of the source that references and masks can have read again.
private const MaxReplayLength = 64_u64 * 1024 * 1024

// Paint servers that one can take its attributes from.
private const MaxInheritanceDepth = 16_u64

private const MaxCachedRasterBytes = 1024 * 1024
private const MaxCachedRasterFiles = 4

private struct CachedExternalRaster
{
    encoded: Array!{u8}
    index:   u64
}

private struct ParsedDashPattern
{
    lengths:          Array!{SvgLength}
    resolved:         DashRange
    geometryScale:    u32
    viewportDiagonal: u32
}

// Paint of a definition's shape before a reference completes it.
private struct DefinitionStyle
{
    state:     GroupState     // State of the shape's element, in the definition's coordinates.
    dashScale: f32 = 1        // Calibration of the dash lengths by `pathLength`.
}

// A `mask` element, read again under the coordinates of each element that names it.
private struct MaskDefinition
{
    state:           GroupState     // Paint its content inherits.
    openElements:    u32            // Elements around the content.
    pos:             u64            // Source position of the content.
    x, y:            SvgLength
    width, height:   SvgLength
    userSpace:       bool     // `maskUnits` is `userSpaceOnUse`.
    contentInBounds: bool     // `maskContentUnits` is `objectBoundingBox`.
    isActive:        bool     // Guards a mask against its own references.
}

// Content already read for one mask under one placement.
private struct MaskPlacement
{
    id:        u64
    transform: Math.Transform2
    region:    Rectangle
    content:   u64
}

// Recent placements of patterns that a new one can share.
private const MaxPatternLookback = 256_u64

private struct PatternDefinition
{
    state:        GroupState       // Paint its content inherits.
    openElements: u32              // Elements around the content.
    pos:          u64              // Source position of the content.
    hasContent:   bool             // Whether the element holds an element.
    attributes:   AttributeMap     // Those it states, then those of the patterns it refers to.
    base:         string = ""      // The pattern whose content it shows.
    isResolved:   bool
}

// Content already read for one pattern under one transform.
private struct PatternContent
{
    pattern:   string = ""
    transform: Math.Transform2
    content:   u64
}

private struct PatternPlacement
{
    pattern:       string = ""
    transform:     Math.Transform2
    width, height: f32
}

// Shapes that the content of a pattern added, in ascending order.
private struct PatternScope
{
    firstShape, endShape: u64
    pattern: string = ""
    parent:  u64     // Index plus one of the scope that holds the shape painted with the pattern.
}

// Intersections of one clip with others.
private struct ClipIntersections
{
    results:    HashTable!{s64, s64}
    outside:    LinePathList
    hasOutside: bool
}

private struct ClipPlacement
{
    definition: ClipRange
    placement:  ClipRange
    transform:  Math.Transform2
    shareable:  bool
}

private alias RasterLoader = func(*Parser, string)->u64 fail

// Supplies an already decoded image for an authored href. The caller owns its resource policy.
alias RasterResolver = func||(string)->Image fail

private struct Parser
{
    rasterLoader:   maybe RasterLoader
    rasterResolver: maybe RasterResolver
    text:           string     // Whole document.
    pos:            u64        // Read position.
    drawing:        *Drawing

    // Shapes defined inside `defs`, by id, instantiated by `use` elements. The
    // ranges index the drawing's shape array: defs shapes are parsed in place and
    // withheld from painting. These lookup tables borrow identifiers from the source.
    defs:              HashTable!{string, ShapeDefinition}
    definitionStyles:  HashTable!{u64, DefinitionStyle}     // Authored paint of each hidden shape.
    clipPaths:         HashTable!{string, struct { first: u64, count: u64, isPartial, inBounds: bool }}
    lastClip:          ClipPlacement
    masks:             HashTable!{u64, MaskDefinition}
    maskPlacements:    Array!{MaskPlacement}
    inMask:            bool     // Whether the content of a mask is being read for painting.
    replayLength:      u64      // Bytes read again so far, with a cost for each reading.
    isReplay:          bool     // Whether the source is being read again, with its definitions already known.
    omissions:         u64      // Contents of definitions that hidden shapes cannot hold, counted.
    instancedShapes:   u64      // Shapes copied from definitions so far.
    elementIds:        HashTable!{string, u64}     // First element of each identifier, once a reference needs the source.
    hasElementIds:     bool
    activeTargets:     Array!{ActiveTarget}     // Elements being read for a reference, from the outermost one.
    symbols:           HashTable!{string, SymbolViewport}
    markers:           HashTable!{string, MarkerDefinition}
    gradients:         HashTable!{string, Gradient}
    referenceIds:      HashTable!{string, u64}
    referenceNames:    Array!{string}
    patterns:          HashTable!{string, PatternDefinition}
    patternContents:   Array!{PatternContent}
    patternPlacements: Array!{PatternPlacement}     // Origin of each pattern of the drawing.
    patternScopes:     Array!{PatternScope}
    filters:           HashTable!{u64, SvgFilter}
    styles:            StyleSheet
    openElements:      u32     // Elements around the current one.
    dashPatterns:      HashTable!{string, ParsedDashPattern}
    lastDashScaling:   DashScaling
    lastSolidStroke:   u64
    embeddedImages:    HashTable!{string, u64}     // Raster indices plus one, keyed by the authored URI.
    lastEmbeddedHref:  string = ""
    lastEmbeddedIndex: u64
    fonts:             FontCache     // Measures the text of effects that depend on its box.
    textPaths:         Array!{TextPathReference}     // Fills the text path of the drawing with the same index.
    currentTextPath:   u64           // Index plus one of the text path whose content is being read.
    pendingTextSpace:  bool          // Whether the last content of the text element ends with a space.
    spaceBeforeText:   bool          // The same for the content before the last text that was read.
    externalImages:    HashTable!{string, CachedExternalRaster}     // Encoded bytes and raster indices for small files.
    options:           ParseOptions
    typeFaces:         [FontFamilyKind.count] maybe *const TypeFace
    svgDepth:          u32
    inDefs:            bool     // Whether parsing currently sits inside a `defs` element.
    dimensionsOnly:    bool
    activeGroup:       u64    = NoDrawingGroup

    paintTransforms: Array!{Math.Transform2}             // Element transforms used to resolve paint references.
    instanceBounds:  HashTable!{u64, InstanceBounds}     // Bounds of reused definitions before placement.

    lastTransform:       string = ""
    lastTransformParent: Math.Transform2
    lastTransformResult: Math.Transform2
    transformMisses:     u8
    transformCooldown:   u8

    lastInlineStyle:    string = ""
    inlineDeclarations: Array!{StyleDeclaration}
    inlineCacheReady:   bool
}

private enum AttributeKind
{
    Unknown
    D
    X
    Y
    Dx
    Dy
    Width
    Height
    Rx
    Ry
    Cx
    Cy
    R
    Fx
    Fy
    Fr
    Points
    PathLength
    X1
    Y1
    X2
    Y2
    ViewBox
    Id
    Class
    Href
    XlinkHref
    PreserveAspectRatio
    GradientUnits
    GradientTransform
    SpreadMethod
    PatternUnits
    PatternContentUnits
    StdDeviation
    Offset
    StopColor
    StopOpacity
    FloodColor
    FloodOpacity
    FilterUnits
    PrimitiveUnits
    FilterColorSpace
    FilterIn
    FilterIn2
    FilterResult
    FilterMode
    FilterType
    FilterValues
    FilterOperator
    FilterK1
    FilterK2
    FilterK3
    FilterK4
    MarkerWidth
    MarkerHeight
    RefX
    RefY
    Orient
    MarkerUnits
    Transform
    Style
    TextLength
    LengthAdjust
    StartOffset
}

#assert(AttributeKind.count <= 64)

private struct AttributeValue
{
    value: string = ""
}

// Uses fixed slots for the attributes that consumers look up after scanning.
// A bit records presence separately from the borrowed source value, which may be empty.
private struct AttributeMap
{
    values:  Array!{AttributeValue}
    present: u64
}

private impl AttributeMap
{
    #[Swag.Inline]
    mtd clear()
    {
        .present = 0
    }

    #[Swag.Inline]
    mtd add(kind: AttributeKind, value: string)
    {
        if .values.isEmpty()
        {
            .values.resize(AttributeKind.count)
        }

        let index = cast(u64, kind)
        .values[index].value = value
        .present |= 1_u64 << index
    }

    #[Swag.Inline]
    mtd const tryFind(kind: AttributeKind)->maybe *const AttributeValue
    {
        let index = cast(u64, kind)
        if not (.present & (1_u64 << index))
        {
            return null
        }

        return ref .values[index]
    }
}

private func attributeKind(name: string)->AttributeKind
{
    switch name
    {
    case "d":                         return .D
    case "x":                         return .X
    case "y":                         return .Y
    case "dx":                        return .Dx
    case "dy":                        return .Dy
    case "width":                     return .Width
    case "height":                    return .Height
    case "rx":                        return .Rx
    case "ry":                        return .Ry
    case "cx":                        return .Cx
    case "cy":                        return .Cy
    case "r":                         return .R
    case "fx":                        return .Fx
    case "fy":                        return .Fy
    case "fr":                        return .Fr
    case "points":                    return .Points
    case "pathLength":                return .PathLength
    case "startOffset":               return .StartOffset
    case "x1":                        return .X1
    case "y1":                        return .Y1
    case "x2":                        return .X2
    case "y2":                        return .Y2
    case "viewBox":                   return .ViewBox
    case "id":                        return .Id
    case "class":                     return .Class
    case "href":                      return .Href
    case "xlink:href":                return .XlinkHref
    case "preserveAspectRatio":       return .PreserveAspectRatio
    case "gradientUnits":             return .GradientUnits
    case "gradientTransform", "patternTransform": return .GradientTransform
    case "spreadMethod":              return .SpreadMethod
    case "patternUnits", "maskUnits": return .PatternUnits

    case "patternContentUnits", "maskContentUnits",
         "clipPathUnits":
        return .PatternContentUnits

    case "stdDeviation":   return .StdDeviation
    case "offset":         return .Offset
    case "stop-color":     return .StopColor
    case "stop-opacity":   return .StopOpacity
    case "flood-color":    return .FloodColor
    case "flood-opacity":  return .FloodOpacity
    case "filterUnits":    return .FilterUnits
    case "primitiveUnits": return .PrimitiveUnits
    case "color-interpolation-filters": return .FilterColorSpace
    case "in":             return .FilterIn
    case "in2":            return .FilterIn2
    case "result":         return .FilterResult
    case "mode":           return .FilterMode
    case "type":           return .FilterType
    case "values":         return .FilterValues
    case "operator":       return .FilterOperator
    case "k1":             return .FilterK1
    case "k2":             return .FilterK2
    case "k3":             return .FilterK3
    case "k4":             return .FilterK4
    case "markerWidth":    return .MarkerWidth
    case "markerHeight":   return .MarkerHeight
    case "refX":           return .RefX
    case "refY":           return .RefY
    case "orient":         return .Orient
    case "markerUnits":    return .MarkerUnits
    case "transform":      return .Transform
    case "style":          return .Style
    case "textLength":     return .TextLength
    case "lengthAdjust":   return .LengthAdjust
    default:               return .Unknown
    }
}

private enum AspectFit
{
    Meet
    Slice
    Stretch
}

private struct ViewBoxAspect
{
    fraction: Vector2 = {0.5, 0.5}
    fit:      AspectFit
}

private func parseViewBoxAspect(aspect: string)->ViewBoxAspect
{
    var result: #returntype
    var text  = Latin1.trim(aspect)
    var align = Tokenize.prefixToWhitespace(text)
    if align == "defer"
    {
        text  = Latin1.trim(text[align.count to])
        align = Tokenize.prefixToWhitespace(text)
    }

    let mode  = Latin1.trim(text[align.count to])
    let slice = mode == "slice"
    if mode != "" and mode != "meet" and not slice
    {
        return result
    }

    switch align
    {
    case "none":
        result.fit = .Stretch
        return result

    case "xMinYMin":
        result.fraction = {0, 0}

    case "xMidYMin":
        result.fraction = {0.5, 0}

    case "xMaxYMin":
        result.fraction = {1, 0}

    case "xMinYMid":
        result.fraction = {0, 0.5}

    case "xMidYMid":
        break

    case "xMaxYMid":
        result.fraction = {1, 0.5}

    case "xMinYMax":
        result.fraction = {0, 1}

    case "xMidYMax":
        result.fraction = {0.5, 1}

    case "xMaxYMax":
        result.fraction = {1, 1}

    default:
        return result
    }

    if slice
    {
        result.fit = .Slice
    }

    return result
}

private func fitViewBox(viewport: Rectangle, sourceWidth, sourceHeight: f64, aspect: ViewBoxAspect)->struct {rect: Rectangle, scaleX, scaleY: f32}
{
    let viewportWidth  = cast(f64, viewport.width)
    let viewportHeight = cast(f64, viewport.height)
    let scaleX         = viewportWidth / sourceWidth
    let scaleY         = viewportHeight / sourceHeight
    if aspect.fit == .Stretch
    {
        return {rect: viewport, scaleX: cast(f32, scaleX), scaleY: cast(f32, scaleY)}
    }

    let scale  = aspect.fit == .Slice ? Math.max(scaleX, scaleY) : Math.min(scaleX, scaleY)
    let width  = sourceWidth * scale
    let height = sourceHeight * scale
    let x      = cast(f64, viewport.x) + (viewportWidth - width) * cast(f64, aspect.fraction.x)
    let y      = cast(f64, viewport.y) + (viewportHeight - height) * cast(f64, aspect.fraction.y)
    let rect   = Rectangle{cast(f32, x), cast(f32, y), cast(f32, width), cast(f32, height)}
    return {rect: rect, scaleX: cast(f32, scale), scaleY: cast(f32, scale)}
}

private func rasterPlacement(viewport: Rectangle, raster: *const Image, aspect: string)->struct {rect, paintRect: Rectangle}
{
    let rasterWidth  = cast(f64, raster.width)
    let rasterHeight = cast(f64, raster.height)
    if cast(f64, viewport.width) * rasterHeight == cast(f64, viewport.height) * rasterWidth
    {
        return {rect: viewport, paintRect: {}}
    }

    let rule   = parseViewBoxAspect(aspect)
    let fitted = fitViewBox(viewport, rasterWidth, rasterHeight, rule)
    if rule.fit == .Slice
    {
        return {rect: viewport, paintRect: fitted.rect}
    }

    return {rect: fitted.rect, paintRect: {}}
}

private struct StyleDeclaration
{
    name, value: string
    isImportant: bool     // The declaration ends with `!important`, which the value leaves out.
}

// One rule of a stylesheet. The alternatives of a selector list share their declarations.
private struct StyleRule
{
    first, count: u64
    next:         u64 = Swag.U64.Max
    firstPart:    u64     // Conditions of the selector, from the outermost ancestor to the element.
    partCount:    u64     // Zero for a selector that its list matches alone.
    specificity:  u32     // Counts of identifiers, classes and tags, from the highest byte.
    layer:        u64     // Index plus one of its cascade layer, or zero outside any layer.
}

// A cascade layer. The later one wins, and a rule outside any layer wins over all of them.
private struct StyleLayer
{
    name:   string = ""     // Empty for a layer that no other block can add to.
    parent: u64
    rank:   u64
}

// An element of the document, as selectors see it. It borrows the bytes of the source.
private struct StyledElement
{
    tag, classes, id: string = ""
    attributes:       string = ""     // The source from the end of the name on.
    parent:           u64    = NoElement
    previous:         u64    = NoElement     // The sibling before this one.
    lastChild:        u64    = NoElement
    position:         u32    = 1     // Place among the children of the parent.
    childCount:       u32
}

private const NoElement = Swag.U64.Max

private const MaxStyleLayers = 1000_u64

private enum SelectorRelation
{
    Descendant
    Child
    Adjacent     // `+`: the next sibling.
    Sibling      // `~`: any later sibling.
}

private enum SelectorTestKind
{
    Present       // `[name]`
    Equal         // `[name=value]`
    Word          // `[name~=value]`: one of the words that blanks separate.
    Language      // `[name|=value]`: the value, alone or before a hyphen.
    Prefix        // `[name^=value]`
    Suffix        // `[name$=value]`
    Substring     // `[name*=value]`
    Root
    FirstChild
    LastChild
    OnlyChild
    Place     // A place among the children of the parent, such as `:nth-child(2n+1)`.
    Any       // Matches one selector of a list, as `:is` and `:where` ask.
    None      // Matches no selector of a list, as `:not` asks.
    Never     // A condition that a picture never meets, such as `:hover`.
}

private enum SelectorSupport
{
    Supported
    Unsupported     // A valid selector that matches nothing here.
    Invalid         // Makes the whole list invalid.
}

// A condition on an attribute or on the place of an element.
private struct SelectorTest
{
    kind:        SelectorTestKind
    name, value: string = ""
    ignoreCase:  bool

    // A place: `step` times any count, plus `offset`.
    step, offset: s32
    fromEnd:      bool
    ofType:       bool     // Counts the children with the same tag only.
    isOnly:       bool     // Asks for the same place from both ends.

    firstNested, nestedCount: u64     // The selectors of a list.
}

// The conditions of a selector on one element, between two combinators.
private struct SelectorPart
{
    tag, id:                string = ""     // Empty accepts any element.
    firstClass, classCount: u64
    firstTest, testCount:   u64
    relation:               SelectorRelation     // Where the next part looks, from this element.
}

private struct StyleRuleList
{
    first:     u64 = Swag.U64.Max
    last:      u64 = Swag.U64.Max
    matchedIn: u64
}

private struct StyleApplication
{
    tag, classes, id: string = ""
    input, output:    GroupState
    valid:            bool
}

// Each selector links rules in source order through the shared array.
private struct StyleSheet
{
    declarations: Array!{StyleDeclaration}
    rules:        Array!{StyleRule}
    byTag:        HashTable!{String, StyleRuleList}
    byClass:      HashTable!{string, StyleRuleList}
    byId:         HashTable!{string, StyleRuleList}
    universal:    StyleRuleList
    parts:        Array!{SelectorPart}
    partClasses:  Array!{string}
    partTests:    Array!{SelectorTest}
    firstOwnPart: u64     // First part of the last selector that was read, after those in its parentheses.
    nested:       Array!{StyleRule}     // Selectors in the parentheses of others, without declarations.
    layers:       Array!{StyleLayer}
    namespaces:   HashTable!{string, bool}     // Declared prefixes, and whether they name the elements of SVG.
    decoded:      Array!{Array!{u8}}           // Sources whose references were replaced, which the rules borrow.
    hasParts:     bool     // Whether a rule needs its conditions checked, or the cascade needs two passes.
    hasImportant: bool
    hasRelations: bool     // Whether a rule looks at other elements than the one it styles.

    // Every element of the document in source order, when `hasParts` is set.
    elements:    Array!{StyledElement}
    lastElement: u64
    scopeRoot:   u64 = NoElement      // The element that a `use` copies, which selectors see without its ancestors and siblings.
    stepsLeft:   u64 = 50_000_000     // Bounds the elements that selectors visit in a hostile document.

    fontFaces: Svg.FontFaces     // The faces that the document brings with it.

    classMatches:    Array!{u64}
    matchGeneration: u64
    lastApplication: StyleApplication
    replayMisses:    u8
    replayDelay:     u8
}

// A marker definition: the shapes it draws, the viewport they are drawn in, and how each
// placement is turned and sized.
private struct MarkerDefinition
{
    first, count: u64     // Shapes of the definition, in the drawing's hidden range.

    refX, refY:     f32             // Point of the marker placed on the vertex.
    width:          f32  = 3        // Marker viewport width.
    height:         f32  = 3        // Marker viewport height.
    scaleWithWidth: bool = true     // `markerUnits` is `strokeWidth` rather than user space.

    hasViewBox: bool
    viewX, viewY, viewWidth, viewHeight: f32
    isClipped:  bool     // Whether the content reaches outside the viewport, which hides it there.

    orientAuto:         bool     // `orient="auto"` or `auto-start-reverse`.
    orientStartReverse: bool     // `orient="auto-start-reverse"`.
    angle:              f32      // Fixed rotation, in radians, when the orientation is not automatic.
}

private impl MarkerDefinition
{
    // The rectangle that shows the content, in the coordinates of the content.
    mtd const viewport()->Rectangle
    {
        if not .hasViewBox or .viewWidth <= 0 or .viewHeight <= 0 or .width <= 0 or .height <= 0
        {
            return Rectangle{0, 0, .width, .height}
        }

        // The view box meets the marker viewport, which can show more on one of its axes.
        let fit    = Math.min(.width / .viewWidth, .height / .viewHeight)
        let width  = .width / fit
        let height = .height / fit
        return Rectangle{.viewX - (width - .viewWidth) * 0.5, .viewY - (height - .viewHeight) * 0.5, width, height}
    }
}

// The viewport a `symbol` establishes for the elements that instantiate it.
private struct SymbolViewport
{
    hasViewBox:    bool
    isClipped:     bool     // Whether the viewport hides the content outside it.
    viewX, viewY, viewWidth, viewHeight: f32
    width, height: SvgLength     // Size that a reference takes when it states none.
    aspect:        ViewBoxAspect
}

internal struct SvgLength
{
    value:     f32
    isPercent: bool
}

private enum GradientKind
{
    Linear
    Radial
}

// Which of a gradient's own attributes the document stated, so inheritance fills in only the
// rest. Without it a default is indistinguishable from an authored value and would overwrite the
// referenced gradient's.
private struct GradientSpecified
{
    x1, y1, x2, y2:        bool
    cx, cy, r, fx, fy, fr: bool
    units, spread:         bool
    transform, stops:      bool
}

private struct Gradient
{
    kind: GradientKind = Linear

    href:      string = ""           // Gradient this one inherits from, without its `#`.
    specified: GradientSpecified     // Attributes this gradient states itself.

    x1: SvgLength = {0, true}
    y1: SvgLength = {0, true}
    x2: SvgLength = {1, true}
    y2: SvgLength = {0, true}

    cx: SvgLength = {0.5, true}
    cy: SvgLength = {0.5, true}
    r:  SvgLength = {0.5, true}
    fx: SvgLength = {0.5, true}
    fy: SvgLength = {0.5, true}
    fr: SvgLength

    userSpace: bool
    spread:    GradientSpread  = Clamp
    transform: Math.Transform2 = Math.Transform2.Identity
    stops:     Array!{GradientStop}

    cachedStops: u64     // Index plus one of the stop list shared by the gradient's brushes.

    // Most user-space references in a group share one transform and opacity.
    cachedBrush:     u64
    cachedTransform: Math.Transform2
    cachedOpacity:   f32
}

// Numeric scanning /////////////////////////////////////////////////////////////

private func isNumberStart(c: u8)->bool => (c >= '0' and c <= '9') or c == '-' or c == '+' or c == '.'

private func skipNumberSeparators(text: string, start: u64)->u64
{
    var pos = start
    while pos < text.count
    {
        let c = text[pos]
        if c != ' ' and c != ',' and c != '\t' and c != '\n' and c != '\r'
        {
            break
        }

        pos += 1
    }

    return pos
}

// Scans one floating-point number at the current position.
private func readNumber(s: string, pos: *u64)->f32
{
    let len   = s.count
    var i     = deref pos
    let start = i
    if i >= len
    {
        return 0
    }

    let negative = s[i] == '-'
    if negative or s[i] == '+'
    {
        i += 1
    }

    // Common path coordinates fit in two digits. The following byte must rule out
    // a longer integer, decimal, or exponent before taking the short path.
    if len - i >= 3 and Latin1.isDigit(s[i])
    {
        let second         = s[i + 1]
        let hasSecondDigit = Latin1.isDigit(second)
        let end            = i + (hasSecondDigit ? 2_u64 : 1_u64)
        let suffix         = s[end]
        if not Latin1.isDigit(suffix) and suffix != '.' and (suffix | ' ') != 'e'
        {
            deref pos = end
            let first = cast(s32, s[i] - '0')
            let value = cast(f32, hasSecondDigit ? first * 10 + cast(s32, second - '0') : first)
            return negative ? -value : value
        }
    }

    let digits   = i
    let exactEnd = i + Math.min(15_u64, len - i)
    var integral = 0_u64
    while i < exactEnd and Latin1.isDigit(s[i])
    {
        integral = integral * 10 + cast(u64, s[i] - '0')
        i        += 1
    }

    if i == exactEnd
    {
        while i < len and Latin1.isDigit(s[i])
        {
            i += 1
        }
    }

    let integerDigits = i - digits
    var divisor       = 1_u64
    var exact         = i <= exactEnd
    if i < len and s[i] == '.'
    {
        i += 1
        let budget      = 15 - Math.min(15_u64, integerDigits)
        let fractionEnd = i + Math.min(budget, len - i)
        while i < fractionEnd and Latin1.isDigit(s[i])
        {
            integral = integral * 10 + cast(u64, s[i] - '0')
            divisor  *= 10
            i        += 1
        }

        if i == fractionEnd
        {
            while i < len and Latin1.isDigit(s[i])
            {
                i += 1
            }
        }

        exact = exact and i <= fractionEnd
    }

    let mantissaEnd = i

    // An exponent needs its digits: `0.5em` is a length in `em`, not a number cut short at
    // `0.5e`, and reading it as one loses the value entirely.
    if i < len and (s[i] == 'e' or s[i] == 'E')
    {
        var look = i + 1
        if look < len and (s[look] == '-' or s[look] == '+')
        {
            look += 1
        }

        if look < len and s[look] >= '0' and s[look] <= '9'
        {
            i = look
            while i < len and s[i] >= '0' and s[i] <= '9'
            {
                i += 1
            }
        }
    }

    deref pos = i

    // The integer mantissa and decimal divisor of a short coordinate are exact in f64.
    if exact and i == mantissaEnd and (integerDigits or divisor > 1)
    {
        let value = divisor == 1 ? cast(f32, integral) : cast(f32, cast(f64, integral) / cast(f64, divisor))
        return negative ? -value : value
    }

    if i == start
    {
        return 0
    }

    return catch StrConv.toF32(s[start until i]) orelse 0
}

private func scanNumber(s: string, pos: *u64)->f32
{
    deref pos = skipNumberSeparators(s, deref pos)
    return readNumber(s, pos)
}

private func parseLength(value: string, defaultValue: SvgLength = {})->SvgLength
{
    var pos = 0_u64
    while pos < value.count and (value[pos] == ' ' or value[pos] == '\t' or value[pos] == '\n' or value[pos] == '\r')
    {
        pos += 1
    }

    if pos >= value.count or not isNumberStart(value[pos])
    {
        return defaultValue
    }

    var result: #returntype
    result.value = readNumber(value, ref pos)
    while pos < value.count and value[pos] == ' '
    {
        pos += 1
    }

    if pos < value.count and value[pos] == '%'
    {
        result.value     *= 0.01
        result.isPercent = true
    }

    return result
}

// Image dimensions have no containing viewport or font against which to resolve relative units.
private func parseImageLength(value: string)->f32
{
    let text = Latin1.trim(value)
    if not text.count or not isNumberStart(text[0])
    {
        return 0
    }

    var pos    = 0_u64
    let number = readNumber(text, ref pos)
    if number <= 0
    {
        return 0
    }

    switch Latin1.trim(text[pos to])
    {
    case "", "px": return number
    case "in":     return number * 96
    case "cm":     return number * (96 / 2.54)
    case "mm":     return number * (96 / 25.4)
    case "Q", "q": return number * (96 / 101.6)
    case "pt":     return number * (96 / 72.0)
    case "pc":     return number * 16
    default:       return 0
    }
}

private func parsePaintId(value: string)->string => readPaintId(Latin1.trim(value))

private func readPaintId(trimmed: string)->string
{
    if trimmed.count < 7 or Latin1.compare(trimmed[until 5], "url(#", ignoreCase: true)
    {
        return ""
    }

    var end = 5_u64
    while end < trimmed.count and trimmed[end] != ')'
    {
        end += 1
    }

    return trimmed[5 until end]
}

// Returns the identifier of a paint server, followed by its closing parenthesis and the fallback color
// when the paint states one. An identifier cannot hold a parenthesis.
private func readPaintReference(trimmed: string)->string
{
    let id = readPaintId(trimmed)
    return not id.count or 5 + id.count + 1 >= trimmed.count ? id : trimmed[5 to]
}

private func splitPaintReference(reference: string)->struct { id: string, fallback: string }
{
    let end = Utf8.indexOf(reference, ')')
    return end == Swag.U64.Max ? {reference, ""} : {reference[until end], Latin1.trim(reference[end + 1 to])}
}

// Reduces a `font-family` list to the class a host can honour.
//
// A list is a preference order over faces the machine may or may not carry, so the
// first recognized name decides and an unrecognized one is skipped. The table is the
// one [[Gui.HtmlView]] reads, for the same reason: a themed application answers with a
// class, not with a face.
private func parseFontFamily(value: string)->struct { kind: FontFamilyKind, matched: bool }
{
    var result: #returntype

    var scan = value
    while scan.count
    {
        var stop = 0_u64
        while stop < scan.count and scan[stop] != ','
        {
            stop += 1
        }

        var name = Latin1.trim(scan[until stop])
        if name.count >= 2 and (name[0] == '"' or name[0] == '\'')
        {
            name = Latin1.trim(name[1 until name.count - 1])
        }

        var lowered = String.from(name)
        lowered = lowered.toLower()
        switch lowered.toString()
        {
        case "monospace", "ui-monospace", "consolas", "menlo",
             "courier", "courier new", "cascadia mono", "cascadia code",
             "sfmono-regular", "dejavu sans mono", "liberation mono":
            result.kind    = .Mono
            result.matched = true
            return result

        case "serif", "ui-serif", "georgia", "times", "times new roman", "cambria", "garamond":
            result.kind    = .Serif
            result.matched = true
            return result

        case "sans-serif", "ui-sans-serif", "system-ui", "-apple-system", "segoe ui",
             "roboto", "arial-regular", "helvetica", "helvetica neue", "inter", "noto sans":
            result.kind    = .Sans
            result.matched = true
            return result
        }

        if stop == scan.count
        {
            break
        }

        scan = scan[stop + 1 until scan.count]
    }

    return result
}

private struct FontSpacing
{
    value: f32
    relativeToFont: bool
}

// A percentage or `em` length needs the cascaded font size before it can be resolved.
private func spacingLength(value: string)->FontSpacing
{
    let text = Latin1.trim(value)
    if not text.count or not isNumberStart(text[0])
    {
        return {}
    }

    var pos    = 0_u64
    let amount = readNumber(text, ref pos)
    while pos < text.count and text[pos] == ' '
    {
        pos += 1
    }

    if pos >= text.count
    {
        return {value: amount}
    }

    let unit = text[pos until text.count]
    if unit[0] == '%'
    {
        return {value: amount * 0.01, relativeToFont: true}
    }

    if not Latin1.compare(unit, "em", ignoreCase: true) or not Latin1.compare(unit, "rem", ignoreCase: true)
    {
        return {value: amount, relativeToFont: true}
    }

    return {value: amount}
}

// Reads a predefined XML entity or character reference after '&'.
// Zero leaves the following bytes untouched so malformed references stay literal.
private func scanTextReference(text: string, pos: *u64)->rune
{
    let rest = text[deref pos to]
    if not rest.count or rest[0] != '#'
    {
        const Names = ["lt;", "gt;", "amp;", "quot;", "apos;"]
        const Chars = "<>&\"'"
        for index in Names.count
        {
            if Utf8.startsWith(rest, Names[index])
            {
                deref pos += Names[index].count
                return cast(rune, Chars[index])
            }
        }

        return 0
    }

    var offset = 1_u64
    var radix  = 10_u32
    if offset < rest.count and rest[offset] == 'x'
    {
        offset += 1
        radix  = 16
    }

    let first = offset
    var value = 0_u32
    while offset < rest.count and rest[offset] != ';'
    {
        let c = rest[offset]
        if not Latin1.isDigit(c) and (radix != 16 or not Latin1.isHexDigit(c))
        {
            return 0
        }

        // At the start of each digit, value is at most the largest Unicode scalar.
        value = value * radix + cast(u32, hexNibble(c))
        if value > 0x10FFFF
        {
            return 0
        }

        offset += 1
    }

    if offset == first or offset == rest.count
    {
        return 0
    }

    // XML 1.0 Char allows only TAB, LF and CR below U+0020 and skips surrogates.
    if not (value == 0x9 or
            value == 0xA or
            value == 0xD or
            (0x20 <= value and value <= 0xD7FF) or
            (0xE000 <= value and value <= 0xFFFD) or
            value >= 0x10000)
    {
        return 0
    }

    deref pos += offset + 1
    return cast(rune, value)
}

// The name after the `#` of a reference to the same document, or an empty one.
private func fragmentName(reference: string)->string
{
    let name = Latin1.trim(reference)
    return name.count > 1 and name[0] == '#' ? name[1 to] : ""
}

// The position of a text element also addresses its first glyph when a descendant holds it.
private func inheritTextPosition(child, parent: *AttributeMap, block: *const SvgText)
{
    if not block.runs.isEmpty()
    {
        return
    }

    for kind in [AttributeKind.X, .Y, .Dx, .Dy] where not child.tryFind(kind)
    {
        if let inherited = parent.tryFind(kind)
        {
            child.add(kind, inherited.value)
        }
    }
}

private func appendNormalizedText(value: string, result: *String, pendingSpace: *bool, decodeReferences: bool)
{
    var pos = 0_u64
    while pos < value.count
    {
        let byte = value[pos]
        pos += 1
        let reference = byte == '&' and decodeReferences ? scanTextReference(value, ref pos) : cast(rune, 0)
        let c         = reference ? reference : cast(rune, byte)
        if c == ' ' or c == '\t' or c == '\r' or c == '\n'
        {
            deref pendingSpace = true
            continue
        }

        if deref pendingSpace
        {
            deref result += ' '
        }

        deref pendingSpace = false
        if reference > 0x7F
        {
            result.append(reference)
        }
        else
        {
            result.append(cast(u8, c))
        }
    }
}

// Colors ///////////////////////////////////////////////////////////////////////

// An invalid digit counts as zero.
private func hexNibble(c: u8)->u8 => Latin1.isHexDigit(c) ? Latin1.hexValue(c) : 0

private func scanCssComponent(value: string, pos: *u64, scale: f32)->f32
{
    var result = scanNumber(value, pos)
    if deref pos < value.count and value[deref pos] == '%'
    {
        result    *= 0.01 * scale
        deref pos += 1
    }

    return Math.clamp(result, 0, scale)
}

// The named-color search uses the alphabetical order of the reflected ARGB names.
private const ArgbNamesSorted = #run
{
    var previous = ""
    for entry in #typeof(Argb).values
    {
        let name = entry.name orelse ""
        if Latin1.compare(previous, name, ignoreCase: true) >= 0
        {
            return false
        }

        previous = name
    }

    return true
}

#assert(ArgbNamesSorted)

// Decodes a trimmed hexadecimal paint, including the optional alpha digits.
private func readHexPaint(text: string)->Color
{
    let len = text.count
    if len == 4 or len == 5
    {
        let r = hexNibble(text[1]) * 17
        let g = hexNibble(text[2]) * 17
        let b = hexNibble(text[3]) * 17
        let a = len == 5 ? hexNibble(text[4]) * 17 : 255_u8
        return Color.fromArgb(a, r, g, b)
    }

    if len == 7 or len == 9
    {
        let r = hexNibble(text[1]) * 16 + hexNibble(text[2])
        let g = hexNibble(text[3]) * 16 + hexNibble(text[4])
        let b = hexNibble(text[5]) * 16 + hexNibble(text[6])
        let a = len == 9 ? hexNibble(text[7]) * 16 + hexNibble(text[8]) : 255_u8
        return Color.fromArgb(a, r, g, b)
    }

    return Color.fromArgb(Argb.Black)
}

// Parses a solid paint value. Returns the color and whether painting is enabled.
private func parseColor(value: string)->struct { color: Color, enabled: bool } => readColor(Latin1.trim(value))

private func readColor(text: string)->struct { color: Color, enabled: bool }
{
    var result: #returntype
    result.color   = Color.fromArgb(Argb.Black)
    result.enabled = true

    let len = text.count
    if len and text[0] == '#'
    {
        result.color = readHexPaint(text)
        return result
    }

    if not Latin1.compare(text, "none", ignoreCase: true)
    {
        result.enabled = false
        return result
    }

    if not Latin1.compare(text, "transparent", ignoreCase: true)
    {
        result.color = Color.fromArgb(Argb.Zero)
        return result
    }

    let isRgb  = len > 4 and not Latin1.compare(text[until 4], "rgb(", ignoreCase: true)
    let isRgba = len > 5 and not Latin1.compare(text[until 5], "rgba(", ignoreCase: true)
    if isRgb or isRgba
    {
        var pos = isRgba ? 5_u64 : 4_u64
        let r   = scanCssComponent(text, ref pos, 255)
        let g   = scanCssComponent(text, ref pos, 255)
        let b   = scanCssComponent(text, ref pos, 255)
        let a   = isRgba ? scanCssComponent(text, ref pos, 1) : 1.0
        result.color = Color.fromArgb(cast(u8, Math.round(a * 255)),
                                      cast(u8, Math.round(r)),
                                      cast(u8, Math.round(g)),
                                      cast(u8, Math.round(b)))
        return result
    }

    let isHsl  = len > 4 and not Latin1.compare(text[until 4], "hsl(", ignoreCase: true)
    let isHsla = len > 5 and not Latin1.compare(text[until 5], "hsla(", ignoreCase: true)
    if isHsl or isHsla
    {
        var pos = isHsla ? 5_u64 : 4_u64
        var hue = scanNumber(text, ref pos)
        hue -= Math.floor(hue / 360) * 360
        let saturation = scanCssComponent(text, ref pos, 1)
        let lightness  = scanCssComponent(text, ref pos, 1)
        let alpha      = isHsla ? scanCssComponent(text, ref pos, 1) : 1.0
        result.color   = Color.fromHsl(hue / 360, saturation, lightness)
        result.color.a = cast(u8, Math.round(alpha * 255))
        return result
    }

    let entries = #typeof(Argb).values
    var first   = 0_u64
    var end     = cast(u64, entries.count)
    while first < end
    {
        let middle = first + (end - first) / 2
        let entry  = ref entries[middle]
        let order  = Latin1.compare(unwrap entry.name, text, ignoreCase: true)
        if order < 0
        {
            first = middle + 1
        }
        else if order > 0
        {
            end = middle
        }
        else
        {
            result.color = Color.fromArgb(deref cast(*const Argb, unwrap entry.value))
            break
        }
    }

    return result
}

private func parseDashPattern(value: string)->Array!{SvgLength}
{
    var result: #returntype
    var total:  f32
    let text = Latin1.trim(value)
    if not Latin1.compare(text, "none", ignoreCase: true)
    {
        return result
    }

    var pos = 0_u64
    while pos < text.count
    {
        pos = skipNumberSeparators(text, pos)
        if pos >= text.count or not isNumberStart(text[pos])
        {
            break
        }

        var length = SvgLength{value: readNumber(text, ref pos)}
        if pos < text.count and text[pos] == '%'
        {
            length.value     *= 0.01
            length.isPercent = true
            pos += 1
        }

        if length.value < 0
        {
            return {}
        }

        result.add(length)
        total += length.value
    }

    if total == 0
    {
        return {}
    }

    if result.count & 1
    {
        let count = result.count
        for i in count
        {
            result.add(result[i])
        }
    }

    return result
}

// Group attributes /////////////////////////////////////////////////////////////

private func readStylePaint(value: string, previousColor: Color)->struct { id: string, color: Color, enabled: bool, usesCurrentColor: bool }
{
    let text = Latin1.trim(value)
    if text.count and text[0] == '#'
    {
        return {id: "", color: readHexPaint(text), enabled: true, usesCurrentColor: false}
    }

    let reference = readPaintReference(text)
    if reference.count
    {
        return {id: reference, color: previousColor, enabled: true, usesCurrentColor: false}
    }

    if not Latin1.compare(text, "currentColor", ignoreCase: true)
    {
        return {id: "", color: previousColor, enabled: true, usesCurrentColor: true}
    }

    let {color, enabled} = readColor(text)
    return {id: "", color: enabled ? color : previousColor, enabled: enabled, usesCurrentColor: false}
}

private func applyStyleProperty(state: *GroupState, name, value: string)
{
    switch name
    {
    case "fill":
        let paint = readStylePaint(value, state.fillColor)
        state.fillPaintId          = paint.id
        state.fillColor            = paint.color
        state.hasFill              = paint.enabled
        state.fillUsesCurrentColor = paint.usesCurrentColor
        state.paintDepths.fill     = state.depth

    case "stroke":
        let paint = readStylePaint(value, state.strokeColor)
        state.strokePaintId          = paint.id
        state.strokeColor            = paint.color
        state.hasStroke              = paint.enabled
        state.strokeUsesCurrentColor = paint.usesCurrentColor
        state.paintDepths.stroke     = state.depth

    case "color":
        state.currentColor = parseColor(value).color
        state.paintDepths.currentColor = state.depth

    case "display":
        if not Latin1.compare(Latin1.trim(value), "none", ignoreCase: true)
        {
            state.isDisplayed = false
        }

    case "visibility":
        let visibility = Latin1.trim(value)
        state.isVisible = Latin1.compare(visibility, "hidden", ignoreCase: true) != 0 and
                          Latin1.compare(visibility, "collapse", ignoreCase: true) != 0
        state.paintDepths.visibility = state.depth

    case "fill-opacity":
        state.fillOpacity = Math.saturate(parseLength(value).value)
        state.paintDepths.fillOpacity = state.depth

    case "stroke-opacity":
        state.strokeOpacity = Math.saturate(parseLength(value).value)
        state.paintDepths.strokeOpacity = state.depth

    case "opacity":
        state.opacity = Math.saturate(parseLength(value).value)

    case "filter":
        state.filterId   = parsePaintId(value)
        state.ownsFilter = true

    case "clip-path":
        state.clipPathId = parsePaintId(value)

    case "mask":
        state.maskId = parsePaintId(value)

    case "mask-type":
        state.isAlphaMask = not Latin1.compare(Latin1.trim(value), "alpha", ignoreCase: true)

    case "overflow":
        let overflow = Latin1.trim(value)
        state.hasOverflow = overflow == "visible" or overflow == "auto"

    // The shorthand sets all three positions, and a specific property overrides it.
    case "marker":
        let all = parsePaintId(value)
        state.markerStartId = all
        state.markerMidId   = all
        state.markerEndId   = all

    case "marker-start":
        state.markerStartId = parsePaintId(value)

    case "marker-mid":
        state.markerMidId = parsePaintId(value)

    case "marker-end":
        state.markerEndId = parsePaintId(value)

    case "font-family":
        state.fontFamilies = value
        let family = parseFontFamily(value)
        if family.matched
        {
            state.fontFamily = family.kind
        }

    case "font-size":
        state.fontSize = Math.max(parseLength(value, SvgLength{state.fontSize, false}).value, 1)

    case "letter-spacing":
        state.letterSpacing = spacingLength(value)

    case "word-spacing":
        state.wordSpacing = spacingLength(value)

    case "font-weight":
        let weight = Latin1.trim(value)
        var pos    = 0_u64
        let number = scanNumber(weight, ref pos)
        state.fontWeight = not Latin1.compare(weight, "bold", ignoreCase: true) ? 700_u32 :
                           number >= 1 and number <= 1000 ? cast(u32, number) :
                           400
        state.forceBold = state.fontWeight >= 600

    case "font-style":
        let style = Latin1.trim(value)
        state.forceItalic = not Latin1.compare(style, "italic", ignoreCase: true) or not Latin1.compare(style, "oblique", ignoreCase: true)

    case "text-anchor":
        switch Latin1.trim(value)
        {
        case "middle": state.textAnchor = .Middle
        case "end":    state.textAnchor = .End
        default:       state.textAnchor = .Start
        }

    case "stroke-width":
        var pos = 0_u64
        state.strokeWidth = scanNumber(value, ref pos)
        state.paintDepths.strokeWidth = state.depth

    case "stroke-dasharray":
        state.strokePattern = value
        state.paintDepths.strokePattern = state.depth

    case "stroke-dashoffset":
        state.strokeOffset = parseLength(value)
        state.paintDepths.strokeOffset = state.depth

    case "stroke-miterlimit":
        var pos = 0_u64
        state.strokeMiter = Math.max(scanNumber(value, ref pos), 1)
        state.paintDepths.strokeMiter = state.depth

    case "fill-rule":
        state.evenOdd = Latin1.trim(value) == "evenodd"
        state.paintDepths.fillRule = state.depth

    case "clip-rule":
        state.clipEvenOdd = Latin1.trim(value) == "evenodd"
        state.paintDepths.clipRule = state.depth

    case "stroke-linecap":
        switch value
        {
        case "round":  state.capStyle = .Round
        case "square": state.capStyle = .Square
        default:       state.capStyle = .None
        }

        state.paintDepths.capStyle = state.depth

    case "stroke-linejoin":
        switch value
        {
        case "round": state.joinStyle = .Round
        case "bevel": state.joinStyle = .Bevel
        default:      state.joinStyle = .MiterBevel
        }

        state.paintDepths.joinStyle = state.depth

    case "transform":
        state.transform = composeTransformList(value, state.transform)
    }
}

// Composes a `transform` list onto the transform it is written under.
//
// The list is read left to right and each function applies to what the ones after it produce,
// which is what makes `translate(60,120) scale(0.6)` place a scaled drawing at that corner
// rather than scale a translation.
private func composeTransformList(value: string, parent: Math.Transform2)->Math.Transform2
{
    var result = parent

    var pos = 0_u64
    let len = value.count
    while pos < len
    {
        pos = skipNumberSeparators(value, pos)

        let nameStart = pos
        while pos < len and ((value[pos] >= 'a' and value[pos] <= 'z') or (value[pos] >= 'A' and value[pos] <= 'Z'))
        {
            pos += 1
        }

        let name = value[nameStart until pos]
        if name.count == 0
        {
            break
        }

        while pos < len and value[pos] != '('
        {
            pos += 1
        }

        if pos >= len
        {
            break
        }

        pos += 1

        // Every function takes a bounded list of numbers; read what is there and let the
        // defaults of the shorter forms stand.
        var arguments: [6] f32
        var count = 0_u64
        while count < 6
        {
            let look = skipNumberSeparators(value, pos)
            if look >= len or not isNumberStart(value[look])
            {
                break
            }

            pos   = look
            arguments[count] = readNumber(value, ref pos)
            count += 1
        }

        while pos < len and value[pos] != ')'
        {
            pos += 1
        }

        pos += 1

        var step = Math.Transform2.Identity
        switch name
        {
        case "translate":
            step = Math.Transform2.createTranslation(arguments[0], count > 1 ? arguments[1] : 0)

        case "scale":
            step = Math.Transform2.createScale(arguments[0], count > 1 ? arguments[1] : arguments[0], 0, 0)

        case "rotate":
            let angle = Math.toRadians(arguments[0])
            if count > 2
            {
                step = Math.Transform2.createRotation(angle, arguments[1], arguments[2])
            }
            else
            {
                step = Math.Transform2.createRotation(angle, 0, 0)
            }

        case "skewX":
            step.m21 = Math.tan(Math.toRadians(arguments[0]))

        case "skewY":
            step.m12 = Math.tan(Math.toRadians(arguments[0]))

        case "matrix":
            step = Math.Transform2{arguments[0], arguments[1], arguments[2], arguments[3], arguments[4], arguments[5]}

        default:

            // An unknown function leaves the transform alone rather than dropping the rest of
            // the list, so one unsupported spelling cannot displace the whole subtree.
            continue
        }

        step.multiply(result)
        result = step
    }

    return result
}

// Reads the next name/value pair and leaves the cursor on the following declaration.
private func nextStyleDeclaration(text: string, cursor: *u64)->StyleDeclaration
{
    while deref cursor < text.count
    {
        let start = deref cursor
        var end   = start
        while end < text.count and text[end] != ';'
        {
            end += 1
        }

        deref cursor = end < text.count ? end + 1 : end

        var colon = start
        while colon < end and text[colon] != ':'
        {
            colon += 1
        }

        if colon == end
        {
            continue
        }

        let name = Latin1.trim(text[start until colon])
        if name.count
        {
            let {value, isImportant, isValid} = splitImportance(Latin1.trim(text[colon + 1 until end]))
            if isValid
            {
                return {name, value, isImportant}
            }
        }
    }

    return {name: "", value: ""}
}

// Separates `!important` from the value it ends. Any other `!` outside a string makes the declaration invalid.
private func splitImportance(text: string)->struct { value: string, isImportant, isValid: bool }
{
    let mark = Utf8.lastIndexOf(text, "!")
    if mark == Swag.U64.Max
    {
        return {text, false, true}
    }

    let isImportant = Latin1.compare(Latin1.trim(text[mark + 1 to]), "important", ignoreCase: true) == 0
    return {isImportant ? Latin1.trim(text[0 until mark]) : text, isImportant, isImportant or Utf8.contains(text, '"'_u8) or Utf8.contains(text, '\''_u8)}
}

// Applies the declarations of a `style` attribute that have the given importance.
private func applyDeclarations(state: *GroupState, style: string, important: bool)
{
    var cursor = 0_u64
    while cursor < style.count
    {
        let declaration = nextStyleDeclaration(style, ref cursor)
        if declaration.name.count and declaration.isImportant == important
        {
            applyStyleProperty(state, declaration.name, declaration.value)
        }
    }
}

// Geometry /////////////////////////////////////////////////////////////////////

// Returns `transform` with a translation applied before it, which is what a viewport origin
// and a `use` offset both state: a shift of the space the children are written in.
private func prependTranslation(transform: Math.Transform2, x, y: f32)->Math.Transform2
{
    var result = Math.Transform2.createTranslation(x, y)
    result.multiply(transform)
    return result
}

// Maps path coordinates with each multiply rounded before the translation.
#[Swag.Inline]
private func mapPoint(state: *const GroupState, x, y: f32)->Vector2
{
    let transform = ref state.transform
    return {Math.mulAdd(y, transform.m21, x * transform.m11) + transform.tx,
            Math.mulAdd(y, transform.m22, x * transform.m12) + transform.ty}
}

// The single length scale a transform applies, as the square root of the area it multiplies.
//
// A stroke width, a dash length and a dash offset are one number in user units, and an
// anisotropic transform has no exact answer for them; this is the value SVG's own
// `stroke-width` resolves to under such a transform, and it reduces to the plain factor
// whenever the transform is uniform.
private func transformScale(transform: Math.Transform2)->f32
    => Math.sqrt(Math.abs(transform.m11 * transform.m22 - transform.m12 * transform.m21))

// Reports whether a transform keeps the axes and their directions, so a shape can be built
// from its raw axis-aligned primitive instead of from curves.
//
// A mirror keeps the axes but reverses one: the mapped origin becomes the far corner and an
// arc runs the other way, which a primitive measured with positive extents cannot state.
#[Swag.Inline]
private func isAxisAligned(transform: Math.Transform2)->bool
    => Math.isZeroEpsilon(transform.m12) and
       Math.isZeroEpsilon(transform.m21) and
       transform.m11 > 0 and
       transform.m22 > 0

// The angle a transform turns the horizontal axis by, which is the direction text runs in.
#[Swag.Inline]
private func transformRotation(transform: Math.Transform2)->f32 => Math.atan2(transform.m12, transform.m11)

// Circular-arc control-point distance for a quarter turn, as a fraction of the radius.
private const ArcKappa = 0.5522847498_f32

// Appends a rectangle contour, rounded corners included, transformed into drawing space.
//
// A transform that turns or shears the axes has no axis-aligned rectangle to state, so the
// contour is written out corner by corner and every point goes through the transform.
private func appendRectContour(path: *LinePath, state: *GroupState, x, y, w, h, rx, ry: f32)
{
    let right  = x + w
    let bottom = y + h
    if rx <= 0 or ry <= 0
    {
        var corner = mapPoint(state, x, y)
        path.start(corner.x, corner.y)
        corner = mapPoint(state, right, y)
        path.lineTo(corner.x, corner.y)
        corner = mapPoint(state, right, bottom)
        path.lineTo(corner.x, corner.y)
        corner = mapPoint(state, x, bottom)
        path.lineTo(corner.x, corner.y)
        path.close()
        return
    }

    let kx = rx * ArcKappa
    let ky = ry * ArcKappa

    var point = mapPoint(state, x + rx, y)
    path.start(point.x, point.y)

    point = mapPoint(state, right - rx, y)
    path.lineTo(point.x, point.y)
    appendEllipseQuarter(path, state, right - rx + kx, y, right, y + ry - ky, right, y + ry)

    point = mapPoint(state, right, bottom - ry)
    path.lineTo(point.x, point.y)
    appendEllipseQuarter(path, state, right, bottom - ry + ky, right - rx + kx, bottom, right - rx, bottom)

    point = mapPoint(state, x + rx, bottom)
    path.lineTo(point.x, point.y)
    appendEllipseQuarter(path, state, x + rx - kx, bottom, x, bottom - ry + ky, x, bottom - ry)

    point = mapPoint(state, x, y + ry)
    path.lineTo(point.x, point.y)
    appendEllipseQuarter(path, state, x, y + ry - ky, x + rx - kx, y, x + rx, y)
    path.close()
}

// Appends one arc element of a definition, transformed into drawing space.
//
// An arc states an axis-aligned ellipse, which a transform that turns or shears the axes cannot
// carry; there the arc is written out as the curves it stands for, sampled the same way an
// authored arc is.
private func appendArcElement(path: *LinePath, state: *const GroupState, center, angles, radii: Vector2)
{
    let cx = center.x
    let cy = center.y
    if isAxisAligned(state.transform)
    {
        let mapped = mapPoint(state, cx, cy)
        let scale  = state.transform.axisScale()
        path.arcTo(mapped.x, mapped.y, radii.x * scale.x, radii.y * scale.y, Math.Angle.fromRadians(angles.x), Math.Angle.fromRadians(angles.y))
        return
    }

    // The stored parameterization runs clockwise from the top of the ellipse.
    let sweepAngle = angles.y - angles.x
    let segCount   = cast(s32, Math.max(Math.ceil(Math.abs(sweepAngle) / (Math.ConstF32.Pi * 0.5) - 0.0001), 1.0))
    let segAngle   = sweepAngle / cast(f32, segCount)
    let k          = 4.0 / 3.0 * Math.tan(segAngle * 0.25)

    var angle    = angles.x
    var sinAngle = Math.sin(angle)
    var cosAngle = Math.cos(angle)
    for _ in segCount
    {
        let nextAngle = angle + segAngle
        let sinNext   = Math.sin(nextAngle)
        let cosNext   = Math.cos(nextAngle)

        let p0x = cx + sinAngle * radii.x
        let p0y = cy - cosAngle * radii.y
        let p1x = cx + sinNext * radii.x
        let p1y = cy - cosNext * radii.y

        let control0 = mapPoint(state, p0x + k * cosAngle * radii.x, p0y + k * sinAngle * radii.y)
        let control1 = mapPoint(state, p1x - k * cosNext * radii.x, p1y - k * sinNext * radii.y)
        let end      = mapPoint(state, p1x, p1y)
        path.bezierTo(end.x, end.y, control0.x, control0.y, control1.x, control1.y)
        angle    = nextAngle
        sinAngle = sinNext
        cosAngle = cosNext
    }
}

// Appends the four cubic segments of an ellipse, transformed into drawing space.
//
// A transform that turns or shears the axes has no axis-aligned ellipse to state, so the
// contour is written as curves whose control points go through the transform like any other
// point. The raw primitive stays the path for an axis-preserving transform, where it is both
// cheaper and exact.
private func appendEllipse(path: *LinePath, state: *GroupState, cx, cy, rx, ry: f32)
{
    // Dashes start at the authored first point, which the primitive does not keep.
    if isAxisAligned(state.transform) and not state.strokePattern.count
    {
        let center = mapPoint(state, cx, cy)
        let scale  = state.transform.axisScale()
        path.setEllipseRaw(center.x, center.y, rx * scale.x, ry * scale.y)
        return
    }

    let kx = rx * ArcKappa
    let ky = ry * ArcKappa

    var start = mapPoint(state, cx + rx, cy)
    path.start(start.x, start.y)
    appendEllipseQuarter(path, state, cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry)
    appendEllipseQuarter(path, state, cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy)
    appendEllipseQuarter(path, state, cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry)
    appendEllipseQuarter(path, state, cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy)
    path.close()
}

private func appendEllipseQuarter(path: *LinePath, state: *GroupState, c0x, c0y, c1x, c1y, ex, ey: f32)
{
    let control0 = mapPoint(state, c0x, c0y)
    let control1 = mapPoint(state, c1x, c1y)
    let end      = mapPoint(state, ex, ey)
    path.bezierTo(end.x, end.y, control0.x, control0.y, control1.x, control1.y)
}

// Places one point of an arc's own frame into drawing space.
private func placeArcPoint(state: *GroupState, cx, cy, cosPhi, sinPhi, lx, ly: f32)->Vector2
    => mapPoint(state, cx + lx * cosPhi - ly * sinPhi, cy + lx * sinPhi + ly * cosPhi)

// Appends one endpoint-parameterized elliptical arc as cubic Beziers, in drawing space.
//
// The arc is solved in the user space it was authored in, x-axis rotation included, and every
// point it produces goes through `state`. That is what keeps an arc under a turned or sheared
// transform an arc of the ellipse the document named, instead of an axis-aligned stand-in.
private func appendArc(path: *LinePath, state: *GroupState, x0, y0: f32, rxIn, ryIn, xAxisRotation: f32, largeArc, sweep: bool, x1, y1: f32)
{
    var rx = Math.abs(rxIn)
    var ry = Math.abs(ryIn)
    if rx <= 0.000001 or ry <= 0.000001 or (x0 == x1 and y0 == y1)
    {
        let end = mapPoint(state, x1, y1)
        path.lineTo(end.x, end.y)
        return
    }

    let phi    = Math.toRadians(xAxisRotation)
    let cosPhi = phi == 0 ? 1.0 : Math.cos(phi)
    let sinPhi = phi == 0 ? phi : Math.sin(phi)

    // Endpoint to center parameterization (SVG specification appendix), in the frame the
    // ellipse's own axes define.
    let dx = (x0 - x1) * 0.5
    let dy = (y0 - y1) * 0.5
    let px = cosPhi * dx + sinPhi * dy
    let py = -sinPhi * dx + cosPhi * dy

    var lambda = (px * px) / (rx * rx) + (py * py) / (ry * ry)
    if lambda > 1
    {
        lambda = Math.sqrt(lambda)
        rx     *= lambda
        ry     *= lambda
    }

    let rx2 = rx * rx
    let ry2 = ry * ry
    var num = rx2 * ry2 - rx2 * py * py - ry2 * px * px
    if num < 0
    {
        num = 0
    }

    let den  = rx2 * py * py + ry2 * px * px
    var coef = Math.sqrt(num / Math.max(den, 0.000001))
    if largeArc == sweep
    {
        coef = -coef
    }

    let cxp = coef * rx * py / ry
    let cyp = -coef * ry * px / rx
    let cx  = cosPhi * cxp - sinPhi * cyp + (x0 + x1) * 0.5
    let cy  = sinPhi * cxp + cosPhi * cyp + (y0 + y1) * 0.5

    // Round double-precision angles to path precision. Platform atan2f approximations
    // can otherwise change the quarter-turn segment count and the resulting raster.
    let startAngle = cast(f32, Math.atan2(cast(f64, (py - cyp) / ry), cast(f64, (px - cxp) / rx)))
    let endAngle   = cast(f32, Math.atan2(cast(f64, (-py - cyp) / ry), cast(f64, (-px - cxp) / rx)))

    var sweepAngle = endAngle - startAngle
    if sweep and sweepAngle < 0
    {
        sweepAngle += 2 * Math.ConstF32.Pi
    }
    else if not sweep and sweepAngle > 0
    {
        sweepAngle -= 2 * Math.ConstF32.Pi
    }

    // Split into segments no larger than a quarter turn and emit each as a cubic. A quarter turn is one of them,
    // whichever side of it the roundings above leave the angle.
    let segCount = cast(s32, Math.max(Math.ceil(Math.abs(sweepAngle) / (Math.ConstF32.Pi * 0.5) - 0.0001), 1.0))
    let segAngle = sweepAngle / cast(f32, segCount)
    let k        = 4.0 / 3.0 * Math.tan(segAngle * 0.25)

    var angle    = startAngle
    var sinAngle = Math.sin(angle)
    var cosAngle = Math.cos(angle)
    for _ in segCount
    {
        let nextAngle = angle + segAngle
        let sinNext   = Math.sin(nextAngle)
        let cosNext   = Math.cos(nextAngle)
        let p1x       = rx * cosNext
        let p1y       = ry * sinNext
        let c0x       = rx * cosAngle - k * rx * sinAngle
        let c0y       = ry * sinAngle + k * ry * cosAngle
        let c1x       = p1x + k * rx * sinNext
        let c1y       = p1y - k * ry * cosNext

        let end      = placeArcPoint(state, cx, cy, cosPhi, sinPhi, p1x, p1y)
        let control0 = placeArcPoint(state, cx, cy, cosPhi, sinPhi, c0x, c0y)
        let control1 = placeArcPoint(state, cx, cy, cosPhi, sinPhi, c1x, c1y)
        path.bezierTo(end.x, end.y, control0.x, control0.y, control1.x, control1.y)
        angle    = nextAngle
        sinAngle = sinNext
        cosAngle = cosNext
    }
}

// One place a marker can be drawn: a vertex of an authored contour, in user units.
//
// The two directions are the ones the outline arrives and leaves along. A vertex that ends a
// contour has no outgoing direction and one that begins it has no incoming one, which is what
// makes a start marker point forward and an end marker point back along the last segment.
private struct MarkerVertex
{
    point:         Vector2
    inDir, outDir: Vector2
}

// Records the vertex a segment just reached, and the direction it left the previous one along.
private func addMarkerVertex(vertices: maybe *Array!{MarkerVertex}, point, inDir, previousOutDir: Vector2)
{
    if not vertices
    {
        return
    }

    if vertices.count and (previousOutDir.x != 0 or previousOutDir.y != 0)
    {
        vertices[vertices.count - 1].outDir = previousOutDir
    }

    vertices.add(MarkerVertex{point, inDir, Vector2{}})
}

private func readPathNumber(data: string, pos: *u64, valid: *bool)->f32
{
    func readFraction(data: string, pos: *u64, start, point: u64, whole: s32, negative: bool)->f32
    {
        let limit   = data.count
        var cursor  = point + 1
        let end     = cursor + Math.min(3_u64, limit - cursor)
        var value   = whole
        var divisor = 1_s32
        while cursor < end and Latin1.isDigit(data[cursor])
        {
            value   = value * 10 + cast(s32, data[cursor] - '0')
            divisor *= 10
            cursor  += 1
        }

        // Longer fractions and exponents need the general reader's complete token.
        if cursor < limit and (Latin1.isDigit(data[cursor]) or (data[cursor] | ' ') == 'e')
        {
            deref pos = start
            return readNumber(data, pos)
        }

        deref pos = cursor
        let number = cast(f32, cast(f64, value) / cast(f64, divisor))
        return negative ? -number : number
    }

    if not deref valid
    {
        return 0
    }

    // Most path coordinates are short integers with at most one separator.
    // Five available bytes cover one separator, a sign, two digits, and a suffix.
    var cursor = deref pos
    let limit  = data.count
    if cursor < limit and limit - cursor >= 5
    {
        let separator = data[cursor]
        if separator == ' ' or separator == ','
        {
            cursor += 1
        }

        let start    = cursor
        let sign     = data[cursor]
        let negative = sign == '-'
        if negative or sign == '+'
        {
            cursor += 1
        }

        let first = data[cursor]
        if Latin1.isDigit(first)
        {
            let second         = data[cursor + 1]
            let hasSecondDigit = Latin1.isDigit(second)
            let next           = cursor + (hasSecondDigit ? 2_u64 : 1_u64)
            let suffix         = data[next]
            if not Latin1.isDigit(suffix) and (suffix | ' ') != 'e'
            {
                let digit = cast(s32, first - '0')
                let value = hasSecondDigit ? digit * 10 + cast(s32, second - '0') : digit
                if suffix == '.'
                {
                    return readFraction(data, pos, start, next, value, negative)
                }

                deref pos = next
                return negative ? -cast(f32, value) : cast(f32, value)
            }
        }
    }

    let start = skipNumberSeparators(data, deref pos)
    if start >= data.count or not isNumberStart(data[start])
    {
        deref valid = false
        return 0
    }

    deref pos = start
    return readNumber(data, pos)
}

// A single open segment can keep its two endpoints until it is painted.
private func readStraightStroke(data: string, state: *GroupState)->DeferredGeometry
{
    var pos = skipNumberSeparators(data, 0)
    if pos >= data.count or data[pos] != 'M'
    {
        return {}
    }

    pos += 1

    var valid  = true
    let startX = readPathNumber(data, ref pos, ref valid)
    let startY = readPathNumber(data, ref pos, ref valid)
    pos = skipNumberSeparators(data, pos)
    if not valid or pos >= data.count
    {
        return {}
    }

    let command = data[pos]
    pos += 1
    var endX = startX
    var endY = startY
    switch command
    {
    case 'H', 'h':
        endX = readPathNumber(data, ref pos, ref valid)
        if command == 'h'
        {
            endX += startX
        }

    case 'V', 'v':
        endY = readPathNumber(data, ref pos, ref valid)
        if command == 'v'
        {
            endY += startY
        }

    case 'L', 'l':
        endX = readPathNumber(data, ref pos, ref valid)
        endY = readPathNumber(data, ref pos, ref valid)
        if command == 'l'
        {
            endX += startX
            endY += startY
        }

    default:
        return {}
    }

    if not valid or skipNumberSeparators(data, pos) != data.count
    {
        return {}
    }

    let start = mapPoint(state, startX, startY)
    let end   = mapPoint(state, endX, endY)
    if not start.isFinite() or not end.isFinite() or not (end - start).isFinite()
    {
        return {}
    }

    return DeferredGeometry{.Line, start, end}
}

// The compact builder only accepts straight segments. Exponents are consumed by
// the number reader, so their e and E do not denote curves.
private func hasPathCurveCommand(data: string)->bool
{
    const Width = #sizeof(Simd.U8x16)
    let lower       = Simd.splat(0x20_u8)
    let arc         = Simd.splat(cast(u8, 'a'))
    let cubic       = Simd.splat(cast(u8, 'c'))
    let quad        = Simd.splat(cast(u8, 'q'))
    let smoothCubic = Simd.splat(cast(u8, 's'))
    let smoothQuad  = Simd.splat(cast(u8, 't'))
    var cursor      = 0_u64
    while data.count - cursor >= Width
    {
        let letters = Simd.load(data.buffer + cursor) | lower
        let curves  = Simd.bitmask(letters == arc) | Simd.bitmask(letters == cubic) |
                      Simd.bitmask(letters == quad) | Simd.bitmask(letters == smoothCubic) |
                      Simd.bitmask(letters == smoothQuad)
        if curves
        {
            return true
        }

        cursor += Width
    }

    for pos in cursor until data.count
    {
        switch data[pos]
        {
        case 'C', 'c', 'S', 's', 'Q', 'q', 'T', 't', 'A', 'a': return true
        default: break
        }
    }

    return false
}

#[Swag.Inline]
private func appendPathLine(path: *LinePath, target: Vector2, linear: bool, segments: *u64)
{
    if linear
    {
        if path.appendLinear(target)
        {
            deref segments += 1
        }
    }
    else
    {
        path.lineTo(target.x, target.y)
    }
}

// Parses one `d` attribute into subpath contours, transformed by `state`.
//
// `vertices` collects the authored vertices markers are placed on; pass null when the element
// carries none, which is the common case and skips the bookkeeping entirely.
private func parsePathData(list: *LinePathList, data: string, state: *GroupState, vertices: maybe *Array!{MarkerVertex}, linear: bool, segments: *u64)
    where ends list
    where ends list.paths
    where ends vertices
{
    let len = data.count
    var pos = 0_u64

    var cmd:        u8
    var curX, curY: f32     // Current point, user units.
    var begX, begY: f32     // Subpath start, user units.
    var ctlX, ctlY: f32     // Last cubic/quadratic control point, for S/T reflection.
    var lastCurve:  u8      // 'c' when the previous command was cubic-ish, 'q' for quadratic.

    var path:    maybe *LinePath
    var started: bool

    func flag(data: string, pos: *u64, valid: *bool)->bool
    {
        if not deref valid
        {
            return false
        }

        deref pos = skipNumberSeparators(data, deref pos)
        if deref pos >= data.count or (data[deref pos] != '0' and data[deref pos] != '1')
        {
            deref valid = false
            return false
        }

        let f = data[deref pos] == '1'
        deref pos += 1
        return f
    }

    while pos < len
    {
        let c = data[pos]
        if c == ' ' or c == ',' or c == '\t' or c == '\n' or c == '\r'
        {
            pos += 1
            continue
        }

        if (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z')
        {
            switch c
            {
            case 'M', 'm', 'L', 'l', 'H', 'h', 'V', 'v', 'C', 'c',
                 'S', 's', 'Q', 'q', 'T', 't', 'A', 'a', 'Z', 'z':
                discard c

            default: return
            }

            cmd = c
            pos += 1
            if cmd == 'Z' or cmd == 'z'
            {
                if not path
                {
                    return
                }

                if started
                {
                    if linear
                    {
                        if path.closeLinear()
                        {
                            deref segments += 1
                        }
                    }
                    else
                    {
                        path.close()
                    }
                }

                curX      = begX
                curY      = begY
                started   = false
                lastCurve = 0
                continue
            }
        }
        else if not isNumberStart(c)
        {
            return
        }

        if not path and cmd != 'M' and cmd != 'm'
        {
            return
        }

        let rel   = cmd >= 'a'
        var valid = true
        switch cmd
        {
        case 'M', 'm':
            var x = readPathNumber(data, ref pos, ref valid)
            var y = readPathNumber(data, ref pos, ref valid)
            if not valid
            {
                return
            }

            if rel
            {
                x += curX
                y += curY
            }

            let start = mapPoint(state, x, y)
            path = list.newPath()
            if linear
            {
                path.startLinear(start)
            }
            else
            {
                path.start(start.x, start.y)
            }

            addMarkerVertex(vertices, Vector2{x, y}, {}, {})
            started = true
            curX    = x
            curY    = y
            begX    = x
            begY    = y

            // Following coordinate pairs are implicit line-to commands.
            cmd = rel ? cast(u8, 'l') : cast(u8, 'L')

        case 'L', 'l':
            var x = readPathNumber(data, ref pos, ref valid)
            var y = readPathNumber(data, ref pos, ref valid)
            if not valid
            {
                return
            }

            if rel
            {
                x += curX
                y += curY
            }

            // Only coincident authored points can be discarded before the transform.
            if x != curX or y != curY
            {
                let target = mapPoint(state, x, y)
                appendPathLine(unwrap path, target, linear, segments)
                addMarkerVertex(vertices, Vector2{x, y}, Vector2{x - curX, y - curY}, Vector2{x - curX, y - curY})
            }

            curX = x
            curY = y

        case 'H', 'h':
            var x = readPathNumber(data, ref pos, ref valid)
            if not valid
            {
                return
            }

            if rel
            {
                x += curX
            }

            let target = mapPoint(state, x, curY)
            appendPathLine(unwrap path, target, linear, segments)
            addMarkerVertex(vertices, Vector2{x, curY}, Vector2{x - curX, 0}, Vector2{x - curX, 0})
            curX = x

        case 'V', 'v':
            var y = readPathNumber(data, ref pos, ref valid)
            if not valid
            {
                return
            }

            if rel
            {
                y += curY
            }

            let target = mapPoint(state, curX, y)
            appendPathLine(unwrap path, target, linear, segments)
            addMarkerVertex(vertices, Vector2{curX, y}, Vector2{0, y - curY}, Vector2{0, y - curY})
            curY = y

        case 'C', 'c', 'S', 's':
            var c1x, c1y: f32
            if cmd == 'C' or cmd == 'c'
            {
                c1x = readPathNumber(data, ref pos, ref valid)
                c1y = readPathNumber(data, ref pos, ref valid)
                if rel
                {
                    c1x += curX
                    c1y += curY
                }
            }
            else
            {
                // Reflect the previous cubic control point, or reuse the current point.
                c1x = curX
                c1y = curY
                if lastCurve == 'c'
                {
                    c1x = 2 * curX - ctlX
                    c1y = 2 * curY - ctlY
                }
            }

            var c2x = readPathNumber(data, ref pos, ref valid)
            var c2y = readPathNumber(data, ref pos, ref valid)
            var x   = readPathNumber(data, ref pos, ref valid)
            var y   = readPathNumber(data, ref pos, ref valid)
            if not valid
            {
                return
            }

            if rel
            {
                c2x += curX
                c2y += curY
                x   += curX
                y   += curY
            }

            let target   = mapPoint(state, x, y)
            let control1 = mapPoint(state, c1x, c1y)
            let control2 = mapPoint(state, c2x, c2y)

            // A number following a cubic parameter group repeats the command.
            if not path!.elements.capacity
            {
                let following = skipNumberSeparators(data, pos)
                if following < len and isNumberStart(data[following])
                {
                    path.reserveSegments(4)
                }
            }

            path.bezierTo(target.x, target.y, control1.x, control1.y, control2.x, control2.y)
            addMarkerVertex(vertices, Vector2{x, y}, Vector2{x - c2x, y - c2y}, Vector2{c1x - curX, c1y - curY})
            ctlX      = c2x
            ctlY      = c2y
            curX      = x
            curY      = y
            lastCurve = 'c'
            continue

        case 'Q', 'q', 'T', 't':
            var c1x, c1y: f32
            if cmd == 'Q' or cmd == 'q'
            {
                c1x = readPathNumber(data, ref pos, ref valid)
                c1y = readPathNumber(data, ref pos, ref valid)
                if rel
                {
                    c1x += curX
                    c1y += curY
                }
            }
            else
            {
                c1x = curX
                c1y = curY
                if lastCurve == 'q'
                {
                    c1x = 2 * curX - ctlX
                    c1y = 2 * curY - ctlY
                }
            }

            var x = readPathNumber(data, ref pos, ref valid)
            var y = readPathNumber(data, ref pos, ref valid)
            if not valid
            {
                return
            }

            if rel
            {
                x += curX
                y += curY
            }

            let target  = mapPoint(state, x, y)
            let control = mapPoint(state, c1x, c1y)
            path!.bezierTo(target.x, target.y, control.x, control.y)
            addMarkerVertex(vertices, Vector2{x, y}, Vector2{x - c1x, y - c1y}, Vector2{c1x - curX, c1y - curY})
            ctlX      = c1x
            ctlY      = c1y
            curX      = x
            curY      = y
            lastCurve = 'q'
            continue

        case 'A', 'a':
            let rx       = readPathNumber(data, ref pos, ref valid)
            let ry       = readPathNumber(data, ref pos, ref valid)
            let rotation = readPathNumber(data, ref pos, ref valid)
            let largeArc = flag(data, ref pos, ref valid)
            let sweepF   = flag(data, ref pos, ref valid)
            var x        = readPathNumber(data, ref pos, ref valid)
            var y        = readPathNumber(data, ref pos, ref valid)
            if not valid
            {
                return
            }

            if rel
            {
                x += curX
                y += curY
            }

            appendArc(unwrap path, state, curX, curY, rx, ry, rotation, largeArc, sweepF, x, y)
            addMarkerVertex(vertices, Vector2{x, y}, Vector2{x - curX, y - curY}, Vector2{x - curX, y - curY})
            curX = x
            curY = y

        default:
            return
        }

        lastCurve = 0
    }
}

// Returns the contours of one `d` attribute, as `parsePathData` adds them to a list.
private func readPathData(data: string, state: *GroupState, vertices: maybe *Array!{MarkerVertex}, linear: bool, segments: *u64)->LinePathList
    where result from nothing
    where ends vertices
{
    var result: LinePathList
    parsePathData(ref result, data, state, vertices, linear, segments)
    return result
}

// Returns the open contour of one segment.
private func lineContour(from, target: Vector2)->LinePathList
{
    var result: LinePathList
    let path = result.newPath()
    path.start(from.x, from.y)
    path.lineTo(target.x, target.y)
    return result
}

// Elements /////////////////////////////////////////////////////////////////////

// Dense solid fills can scan-convert their original winding directly, avoiding both the
// contour-containment walk and the triangulation of regions with thousands of holes.
private func usesScanFill(list: *const LinePathList, state: *const GroupState, linearSegments: u64, preferScanFills: bool)->bool
{
    if not state.hasFill or
       state.hasStroke or
       state.inDefs or
       state.fillPaintId.count or
       state.filterId.count
    {
        return false
    }

    if preferScanFills and not state.hasClip and not state.hasMarkers()
    {
        return true
    }

    if list.paths.count >= 512 or linearSegments >= 8192
    {
        return true
    }

    var segments = linearSegments
    for ref owner in list.paths
    {
        let path = owner.get()
        segments += path.elements.count
        if segments >= 8192
        {
            return true
        }
    }

    return false
}

#[Swag.Inline]
private func containerCount!{Candidates}(paths: *const LinePathList, probe: Vector2, excluded: u64, candidates: Candidates)->s32
{
    var depth = 0
    for j in candidates where j != excluded
    {
        if paths.at(j).polygon.contains(probe)
        {
            depth += 1
        }
    }

    return depth
}

#[Swag.Inline]
private func appendHoles!{Candidates}(group: *Array!{u64}, paths: *const LinePathList, depth: [..] const s32, root: u64, candidates: Candidates)
{
    let outer     = ref paths.at(root).polygon
    let holeDepth = depth[root] + 1
    for j in candidates where depth[j] == holeDepth
    {
        let path = paths.at(j)
        if path.polygon.points.count and outer.contains(path.polygon.points[0])
        {
            group.add(j)
        }
    }
}

private func applyPaintOpacity(color: Color, opacity: f32)->Color
{
    return color.withAlphaF32((cast(f32, color.a) / 255.0) * Math.saturate(opacity))
}

private impl Parser
{
    mtd appendDashValues(lengths: [..] const SvgLength, geometryScale, viewportDiagonal: f32)->DashRange
    {
        let first = .drawing.dashValues.count
        .drawing.dashValues.resize(first + lengths.count)
        for value, index in lengths
        {
            let length = value.isPercent ? value.value * viewportDiagonal : value.value
            .drawing.dashValues[first + index] = length * geometryScale
        }

        return DashRange{first, lengths.count}
    }

    mtd resolveStrokePattern(stroke: *ShapeStroke, value: string, geometryScale, viewportDiagonal: f32)
    {
        if not value.count
        {
            return
        }

        let key   = .sourceView(value)
        var entry = .dashPatterns.tryFind(key)
        if not entry
        {
            var lengths = parseDashPattern(key)

            // Bound the cache for artwork with a unique pattern on each shape.
            if .dashPatterns.count >= 64 or lengths.count > 64
            {
                stroke.pattern = .appendDashValues(lengths.toSlice(), geometryScale, viewportDiagonal)
                return
            }

            entry = .dashPatterns.add(key, {lengths: #move lengths})
        }

        let pattern = ref entry.value
        if pattern.lengths.isEmpty()
        {
            return
        }

        let scaleBits    = cast #bit(u32, geometryScale)
        let diagonalBits = cast #bit(u32, viewportDiagonal)

        // Keep the first resolution of each pattern so calibration has a single stable
        // source even when successive shapes use different transforms.
        if not pattern.resolved.count
        {
            pattern.resolved         = .appendDashValues(pattern.lengths.toSlice(), geometryScale, viewportDiagonal)
            pattern.geometryScale    = scaleBits
            pattern.viewportDiagonal = diagonalBits
        }

        if pattern.geometryScale == scaleBits and pattern.viewportDiagonal == diagonalBits
        {
            stroke.pattern       = pattern.resolved
            stroke.sharedPattern = true
        }
        else
        {
            stroke.pattern = .appendDashValues(pattern.lengths.toSlice(), geometryScale, viewportDiagonal)
        }
    }

    mtd scaleDashValues(stroke: *ShapeStroke, scale: f32)
    {
        let range = stroke.pattern
        if not range.count or scale == 1
        {
            return
        }

        if stroke.sharedPattern
        {
            let factor = cast #bit(u32, scale)
            let last   = ref .lastDashScaling
            if last.source.first == range.first and
               last.source.count == range.count and
               last.scale == factor
            {
                stroke.pattern = last.result
                return
            }

            let first = .drawing.dashValues.count
            .drawing.dashValues.resize(first + range.count)
            for i in range.count
            {
                .drawing.dashValues[first + i] = .drawing.dashValues[range.first + i] * scale
            }

            stroke.pattern.first = first
            deref last = DashScaling{range, stroke.pattern, factor}
        }
        else
        {
            for i in range.count
            {
                .drawing.dashValues[range.first + i] *= scale
            }
        }
    }

    mtd emitShape(list: #move LinePathList, state: *GroupState, linearSegments = 0_u64)
    {
        if list.paths.isEmpty()
        {
            return
        }

        if not state.drawsShape()
        {
            return
        }

        // A triangulated fill needs one outer contour followed by its holes. Split separate islands
        // by containment depth, keeping the source order of both islands and holes.
        // A referenced paint stays on the whole path, whose bounds place it.
        let scanFill = usesScanFill(ref list, state, linearSegments, .options.preferScanFills)
        if state.hasFill and
           list.paths.count > 1 and
           not scanFill and
           not state.inDefs and
           not state.fillPaintId.count and
           not state.strokePaintId.count
        {
            var work  = #move list
            let count = work.paths.count
            for ref owner in work.paths
            {
                let path = owner.getMutable()
                path.flatten(.Normal)
            }

            let indexed = count >= MinIndexedContours
            var index: ContourIndex
            if indexed
            {
                index.build(ref work)
            }

            var depth: Array!{s32}
            depth.resize(count)
            for i in count
            {
                let points = ref work.at(i).polygon.points
                if points.isEmpty()
                {
                    continue
                }

                let probe = points[0]
                if indexed
                {
                    depth[i] = containerCount(ref work, probe, i, index.candidateContainers(probe))
                }
                else
                {
                    depth[i] = containerCount(ref work, probe, i, count)
                }
            }

            var roots  = 0
            var nested = false
            for i in count where depth[i] % 2 == 0
            {
                roots  += 1
                nested = nested or depth[i] != 0
            }

            // Only the even-odd rule makes every second level a separate island. Under the
            // nonzero rule an inner contour can repeat the area of the one around it.
            if roots <= 1 or (nested and not state.evenOdd)
            {
                .emitShapeOne(#move work, state)
                return
            }

            // Contours that overlap can leave one between two levels: its first point lies inside a neighbor
            // that is no island itself. No group holds it then, so the shape stays whole.
            var grouped: Array!{u64}
            var ends:    Array!{u64}
            for i in count where depth[i] % 2 == 0
            {
                grouped.add(i)
                if indexed
                {
                    appendHoles(ref grouped, ref work, depth.toSlice(), i, index.candidateHoles(i))
                }
                else
                {
                    appendHoles(ref grouped, ref work, depth.toSlice(), i, count)
                }

                ends.add(grouped.count)
            }

            // A contour that two islands claim cannot go to both.
            var claimed: Array!{bool}
            claimed.resize(count)
            var isWhole = grouped.count == count
            for index in grouped
            {
                isWhole        = isWhole and not claimed[index]
                claimed[index] = true
            }

            if not isWhole
            {
                .emitShapeOne(#move work, state)
                return
            }

            var first = 0_u64
            for end in ends
            {
                var group: LinePathList
                for index in grouped.toSlice()[first until end]
                {
                    group.paths.add(work.paths[index].take())
                }

                first = end
                .emitShape(#move group, state)
            }

            return
        }

        .emitShapeOne(#move list, state, scanFill)
    }

    mtd storeStroke(state: *const GroupState, dashScale = 1.0_f32)->u64
    {
        var stroke: ShapeStroke
        stroke.color   = state.strokeUsesCurrentColor ? state.currentColor : state.strokeColor
        stroke.paintId = .internReference(state.strokePaintId)
        stroke.opacity = state.strokeOpacity * state.opacity

        let geometryScale = transformScale(state.transform)
        stroke.width = state.strokeWidth * geometryScale
        let diagonal = state.strokePattern.count or state.strokeOffset.isPercent ?
                       Math.sqrt(.drawing.width * .drawing.width + .drawing.height * .drawing.height) / Math.ConstF32.Sqrt2 :
                       0_f32
        stroke.offset = (state.strokeOffset.isPercent ? state.strokeOffset.value * diagonal : state.strokeOffset.value) * geometryScale
        stroke.miter  = state.strokeMiter
        .resolveStrokePattern(ref stroke, state.strokePattern, geometryScale, diagonal)
        stroke.capStyle  = state.capStyle
        stroke.joinStyle = state.joinStyle
        if dashScale != 1
        {
            .scaleDashValues(ref stroke, dashScale)
            stroke.offset *= dashScale
        }

        if not stroke.paintId
        {
            stroke.color = applyPaintOpacity(stroke.color, stroke.opacity)
            if not stroke.pattern.count and stroke.offset == 0
            {
                stroke.sharedStyle = true
                if .lastSolidStroke
                {
                    let previous = ref .drawing.strokes[.lastSolidStroke - 1]
                    if previous.color.argb == stroke.color.argb and
                       cast #bit(u32, previous.width) == cast #bit(u32, stroke.width) and
                       cast #bit(u32, previous.miter) == cast #bit(u32, stroke.miter) and
                       previous.capStyle == stroke.capStyle and
                       previous.joinStyle == stroke.joinStyle
                    {
                        return .lastSolidStroke
                    }
                }

                .lastSolidStroke = .drawing.strokes.count + 1
            }
        }

        .drawing.strokes.add(stroke)
        return .drawing.strokes.count
    }

    mtd emitShapeOne(list: #move LinePathList, state: *GroupState, scanFill = false, geometry: DeferredGeometry = {})
    {
        let shapeIndex = .drawing.shapes.count
        let shape      = .drawing.shapes.emplaceInitAddress()
        if scanFill
        {
            let cache = .drawing.scanFills.emplaceInitAddress()
            cache.measureGeometry(ref list)
            shape.scanFill = .drawing.scanFills.count
        }

        shape.hidden   = state.inDefs
        shape.deferred = geometry.kind
        if geometry.kind != .None
        {
            .drawing.primitives.add(geometry)
            shape.geometry = .drawing.primitives.count
        }
        else
        {
            .drawing.storeContours(shape, #move list)
        }

        if state.inDefs
        {
            .definitionStyles.add(shapeIndex, {state: deref state})
        }

        if state.inClip
        {
            shape.hasFill   = state.isVisible
            shape.evenOdd   = state.clipEvenOdd
            shape.fillColor = Color.fromArgb(Argb.White)
            return
        }

        shape.hasFill = state.hasFill and state.isVisible
        if shape.hasFill
        {
            shape.fillPaintId = .internReference(state.fillPaintId)
            shape.evenOdd     = state.evenOdd
            let opacity = state.fillOpacity * state.opacity
            if shape.fillPaintId
            {
                shape.fillOpacity = opacity
            }
            else
            {
                let color = state.fillUsesCurrentColor ? state.currentColor : state.fillColor
                shape.fillColor = applyPaintOpacity(color, opacity)
            }
        }

        if state.hasStroke and state.isVisible
        {
            shape.stroke = .storeStroke(state)
        }

        let stroke = .drawing.strokeFor(shape)
        if shape.fillPaintId or (stroke and stroke.paintId)
        {
            shape.paintTransform = .storePaintTransform(ref state.transform)
        }

        if not shape.hidden
        {
            .drawing.items.add(DrawingItem{kind: .Shape, index: shapeIndex})
        }
    }

    mtd emitRect(state: *GroupState, x, y, w, h, rx, ry: f32)
    {
        if w <= 0 or h <= 0
        {
            return
        }

        var list: LinePathList
        let crx = Math.min(rx, w * 0.5)
        let cry = Math.min(ry, h * 0.5)

        if crx >= w * 0.5 - 0.001 and cry >= h * 0.5 - 0.001
        {
            // Full horizontal and vertical corner radii form an ellipse.
            appendEllipse(list.newPath(), state, x + w * 0.5, y + h * 0.5, w * 0.5, h * 0.5)
        }
        else if isAxisAligned(state.transform)
        {
            let origin   = mapPoint(state, x, y)
            let scale    = state.transform.axisScale()
            let rect     = Rectangle{origin.x, origin.y, w * scale.x, h * scale.y}
            let opposite = Vector2{rect.right(), rect.bottom()}
            if crx > 0 and cry > 0
            {
                list.newPath().setRoundRectRaw(rect.x, rect.y, rect.width, rect.height, crx * scale.x, cry * scale.y)
            }
            // A gradient's object bounds come from the flattened path. Each edge must
            // survive the flattening duplicate threshold for those bounds to be exact.
            else if state.canDeferPrimitive(allowPaintServer: true) and
                    finitePoint(origin) and
                    finitePoint(opposite) and
                    not Math.isEqualEpsilon(rect.x, opposite.x) and
                    not Math.isEqualEpsilon(rect.y, opposite.y) and
                    ((not state.fillPaintId.count and not state.strokePaintId.count) or
                     (opposite.x - origin.x >= 0.0001 and opposite.y - origin.y >= 0.0001))
            {
                .emitShapeOne(#move list, state, geometry: DeferredGeometry{.Rect, origin, opposite})
                return
            }
            else
            {
                list.newPath().setRectRaw(rect.x, rect.y, rect.width, rect.height)
            }
        }
        else
        {
            appendRectContour(list.newPath(), state, x, y, w, h, crx, cry)
        }

        .emitShapeOne(#move list, state)
    }

    mtd emitEllipse(state: *GroupState, cx, cy, rx, ry: f32)
    {
        if rx <= 0 or ry <= 0
        {
            return
        }

        var list: LinePathList
        if isAxisAligned(state.transform) and not state.strokePattern.count
        {
            let center = mapPoint(state, cx, cy)
            let scale  = state.transform.axisScale()
            let radii  = Vector2{rx * scale.x, ry * scale.y}
            if state.canDeferPrimitive()
            {
                if finitePoint(center - radii) and finitePoint(center + radii)
                {
                    .emitShapeOne(#move list, state, geometry: DeferredGeometry{.Ellipse, center, radii})
                    return
                }
            }

            list.newPath().setEllipseRaw(center.x, center.y, radii.x, radii.y)
        }
        else
        {
            appendEllipse(list.newPath(), state, cx, cy, rx, ry)
        }

        .emitShapeOne(#move list, state)
    }

    mtd emitPoly(state: *GroupState, points: string, closeIt: bool) fail
    {
        let drawsPath  = state.drawsShape()
        let hasMarkers = state.hasMarkers()
        if not drawsPath and not hasMarkers
        {
            return
        }

        var list:     LinePathList
        var vertices: Array!{MarkerVertex}
        let path   = drawsPath ? list.newPath() : null
        let linear = path and points.count >= 1024 and not hasMarkers and state.canDeferPrimitive()
        var pos, count, linearSegments: u64

        while pos < points.count
        {
            var look = pos
            while look < points.count and (points[look] == ' ' or points[look] == ',')
            {
                look += 1
            }

            if look >= points.count or not isNumberStart(points[look])
            {
                break
            }

            pos = look
            let x = readNumber(points, ref pos)
            let y = scanNumber(points, ref pos)
            if path
            {
                let point = mapPoint(state, x, y)
                if linear
                {
                    if not count
                    {
                        path.startLinear(point)
                    }
                    else if path.appendLinear(point)
                    {
                        linearSegments += 1
                    }
                }
                else if not count
                {
                    path.start(point.x, point.y)
                }
                else
                {
                    path.lineTo(point.x, point.y)
                }
            }

            if hasMarkers
            {
                let point = Vector2{x, y}
                var direction: Vector2
                if count
                {
                    let previous = vertices.backPtr()
                    direction       = Vector2{x - previous.point.x, y - previous.point.y}
                    previous.outDir = direction
                }

                vertices.add(MarkerVertex{point, direction, Vector2{}})
            }

            count += 1
        }

        if path and count >= 2
        {
            if closeIt
            {
                if linear
                {
                    if path.closeLinear()
                    {
                        linearSegments += 1
                    }
                }
                else
                {
                    path.close()
                }
            }

            .emitShape(#move list, state, linearSegments)
        }

        if hasMarkers
        {
            try .applyMarkers(state, vertices.toSlice())
        }
    }
}

private func hasClass(classes, name: string)->bool
{
    var start = 0_u64
    while start < classes.count
    {
        var end = start
        while end < classes.count and not Latin1.isSpace(classes[end])
        {
            end += 1
        }

        if classes[start until end] == name
        {
            return true
        }

        start = end + 1
    }

    return false
}

// Returns the end of the alternative that starts at `start` in a selector list.
private func selectorEnd(selectors: string, start: u64)->u64
{
    var pos   = start
    var depth = 0
    var quote = 0_u8
    while pos < selectors.count
    {
        let c = selectors[pos]
        if c == '\\'
        {
            pos = Math.min(pos + 2, selectors.count)
            continue
        }

        if quote
        {
            quote = c == quote ? 0 : quote
        }
        else if c == '"' or c == '\''
        {
            quote = c
        }
        else if c == '(' or c == '['
        {
            depth += 1
        }
        else if c == ')' or c == ']'
        {
            depth -= 1
        }
        else if c == ',' and depth <= 0
        {
            break
        }

        pos += 1
    }

    return pos
}

private func isSelectorName(c: u8)->bool => Latin1.isAsciiLetterOrDigit(c) or c == '-' or c == '_' or c >= 0x80

// Skips the blanks, comments and combinator at `start` in a selector.
private func skipCombinator(selector: string, start: u64)->struct { next: u64, isSeparated, isExplicit: bool, relation: SelectorRelation }
{
    var pos      = start
    var isSeparated, isExplicit: bool
    var relation = SelectorRelation.Descendant
    while pos < selector.count
    {
        let c = selector[pos]
        if c == '/' and pos + 1 < selector.count and selector[pos + 1] == '*'
        {
            let end = Utf8.indexOf(selector, "*/", pos + 2)
            pos = end == Swag.U64.Max ? selector.count : end + 2
            continue
        }

        if not isExplicit and (c == '>' or c == '+' or c == '~')
        {
            isExplicit = true
            relation   = c == '+' ? .Adjacent : c == '~' ? .Sibling : .Child
        }
        else if not Latin1.isSpace(c)
        {
            break
        }

        isSeparated = true
        pos         += 1
    }

    return {pos, isSeparated, isExplicit, relation}
}

// Returns the position after the comment that starts at `pos`, or `pos` when none does.
private func skipStyleComment(text: string, pos: u64)->u64
{
    if Utf8.startsWith(text[pos to], "/*")
    {
        let end = Utf8.indexOf(text, "*/", pos + 2)
        return end == Swag.U64.Max ? text.count : end + 2
    }

    // A stylesheet can hide in a markup comment, whose ends mean nothing.
    return Utf8.startsWith(text[pos to], "<!--") ? pos + 4 : Utf8.startsWith(text[pos to], "-->") ? pos + 3 : pos
}

// Returns the position of the first of `stops` outside strings, comments and brackets, or the end of the text.
internal func styleBlockEnd(text: string, start: u64, stops: string)->u64
{
    var pos   = start
    var depth = 0_u64
    while pos < text.count
    {
        let c = text[pos]
        if not depth and Utf8.contains(stops, c)
        {
            return pos
        }

        switch c
        {
        case '"', '\'':
            pos += 1
            while pos < text.count and text[pos] != c and text[pos] != '\n'
            {
                pos += text[pos] == '\\' ? 2 : 1
            }

        case '/':
            let next = skipStyleComment(text, pos)
            if next > pos
            {
                pos = next
                continue
            }

        case '\\':
            pos += 1

        case '(', '[', '{':
            depth += 1

        case ')', ']', '}':
            depth -= depth ? 1 : 0
        }

        pos += 1
    }

    return text.count
}

// Returns the position of the bracket that closes the one at `start`, or the end of the text.
private func bracketEnd(text: string, start: u64)->u64 =>
    styleBlockEnd(text, start + 1, text[start] == '(' ? ")" : "]")

// Whether the text before a block or a semicolon starts with an at-rule name.
private func isStyleBlock(prelude, name: string)->bool =>
    Utf8.startsWith(prelude, name, .Latin1NoCase) and (prelude.count == name.count or not isSelectorName(prelude[name.count]))

private enum MediaResult
{
    False
    True
    Unknown     // A feature or a syntax that is not known, which also keeps `not` from matching.
}

private func splitMediaFeature(text: string)->struct { name, value: string }
{
    let colon = Utf8.indexOf(text, ":")
    if colon == Swag.U64.Max
    {
        return {text, ""}
    }

    return {Latin1.trim(text[0 until colon]), Latin1.trim(text[colon + 1 to])}
}

private struct SourceAttribute
{
    name, value: string = ""
    isLast:      bool     // The tag ends here, without an attribute.
    isClosed:    bool     // The tag ends with a slash.
}

private func isMarkupSpace(c: u8)->bool => c == ' ' or c == '\t' or c == '\n' or c == '\r'

// Reads the next attribute of a tag, or its end.
private func nextAttribute(text: string, pos: *u64)->SourceAttribute
{
    var result: #returntype
    var at = deref pos
    while at < text.count
    {
        let c = text[at]
        if isMarkupSpace(c)
        {
            at += 1
            continue
        }

        if c == '/'
        {
            result.isClosed = true
            at += 1
            continue
        }

        if c == '>'
        {
            at += 1
            break
        }

        let nameStart = at
        while at < text.count and
              text[at] != '=' and
              text[at] != '>' and
              text[at] != '/' and
              not isMarkupSpace(text[at])
        {
            at += 1
        }

        let name = text[nameStart until at]
        while at < text.count and text[at] != '=' and text[at] != '>' and text[at] != '/'
        {
            at += 1
        }

        if at >= text.count or text[at] != '='
        {
            continue
        }

        while at < text.count and text[at] != '"' and text[at] != '\''
        {
            at += 1
        }

        if at >= text.count
        {
            break
        }

        let end = Math.min(Utf8.indexOf(text, cast(rune, text[at]), at + 1), text.count)
        result.name  = name
        result.value = text[at + 1 until end]
        deref pos    = Math.min(end + 1, text.count)
        return result
    }

    deref pos     = at
    result.isLast = true
    return result
}

// The value of an attribute or the text of a stylesheet, with its references and its blanks replaced.
private func attributeText(value: string)->String
{
    var result: #returntype
    var pos = 0_u64
    while pos < value.count
    {
        let c = value[pos]
        pos += 1
        let reference = c == '&' ? scanTextReference(value, ref pos) : cast(rune, 0)
        if reference
        {
            result.append(reference)
        }
        else
        {
            result.append(isMarkupSpace(c) ? ' '_u8 : c)
        }
    }

    return result
}

// Whether a pseudo-class is known. `Never` conditions ask for a pointer, a focus or a form.
private func pseudoClassSupport(name: string)->struct { isKnown, isNever: bool }
{
    const Never: [?] string = ["hover", "active", "focus", "focus-visible", "focus-within", "visited", "target", "checked", "disabled", "indeterminate",
                               "default", "required", "optional", "valid", "invalid", "in-range", "out-of-range", "read-write", "placeholder-shown", "autofill",
                               "fullscreen"]
    const Known: [?] string = ["link", "any-link", "enabled", "empty", "has", "lang", "dir", "defined", "scope", "read-only", "host",
                               "before", "after", "first-line", "first-letter"]
    for known in Never where not Latin1.compare(known, name, ignoreCase: true)
    {
        return {true, true}
    }

    for known in Known where not Latin1.compare(known, name, ignoreCase: true)
    {
        return {true, false}
    }

    return {false, false}
}

// Reads the place that an `:nth-` pseudo-class asks for: `odd`, `even`, a number, or `An+B`.
private func readPlace(text: string)->struct { step, offset: s32, isValid: bool }
{
    // Blanks can only stand around the text and around its sign.
    let source = String.toLower(Latin1.trim(text))
    switch source.toString()
    {
    case "odd":  return {2, 1, true}
    case "even": return {2, 0, true}
    }

    func readInteger(digits: string, pos: *u64)->struct { value: s32, isValid: bool }
    {
        const Largest = 100_000_000
        let start = deref pos
        var value: s32
        while deref pos < digits.count and digits[deref pos] >= '0' and digits[deref pos] <= '9'
        {
            value     = Math.min(value * 10 + cast(s32, digits[deref pos] - '0'), Largest)
            deref pos += 1
        }

        return {value, deref pos > start}
    }

    let body = source.toString()
    var pos  = 0_u64
    var sign = 1
    if body.count and (body[0] == '-' or body[0] == '+')
    {
        sign = body[0] == '-' ? -1 : 1
        pos  = 1
    }

    let first = readInteger(body, ref pos)
    if pos == body.count or body[pos] != 'n'
    {
        return {0, sign * first.value, first.isValid and pos == body.count}
    }

    pos += 1
    let step = sign * (first.isValid ? first.value : 1)
    while pos < body.count and Latin1.isSpace(body[pos])
    {
        pos += 1
    }

    if pos == body.count
    {
        return {step, 0, true}
    }

    if body[pos] != '-' and body[pos] != '+'
    {
        return {0, 0, false}
    }

    sign = body[pos] == '-' ? -1 : 1
    pos  += 1
    while pos < body.count and Latin1.isSpace(body[pos])
    {
        pos += 1
    }

    let last = readInteger(body, ref pos)
    return {step, sign * last.value, last.isValid and pos == body.count}
}

// Reads the condition between the brackets of an attribute selector.
private func readAttributeTest(text: string)->struct { test: SelectorTest, support: SelectorSupport }
{
    let body = Latin1.trim(text)
    var pos  = 0_u64
    while pos < body.count and isSelectorName(body[pos])
    {
        pos += 1
    }

    var result = SelectorTest{name: body[0 until pos]}
    while pos < body.count and Latin1.isSpace(body[pos])
    {
        pos += 1
    }

    if pos == body.count and result.name.count
    {
        return {result, .Supported}
    }

    if body.count and
       (body[pos] == '|' or body[pos] == '*' or body[pos] == '\\') and
       (pos + 1 == body.count or body[pos + 1] != '=')
    {
        // A namespace or an escape.
        return {{}, .Unsupported}
    }

    result.kind = .Equal
    if pos < body.count and body[pos] != '='
    {
        switch body[pos]
        {
        case '~': result.kind = .Word
        case '|': result.kind = .Language
        case '^': result.kind = .Prefix
        case '$': result.kind = .Suffix
        case '*': result.kind = .Substring
        default:  return {{}, .Invalid}
        }

        pos += 1
    }

    if not result.name.count or pos >= body.count or body[pos] != '='
    {
        return {{}, .Invalid}
    }

    let rest = Latin1.trim(body[pos + 1 to])
    if not rest.count
    {
        return {{}, .Invalid}
    }

    var end = 0_u64
    if rest[0] == '"' or rest[0] == '\''
    {
        end = Utf8.indexOf(rest, cast(rune, rest[0]), 1)
        if end == Swag.U64.Max
        {
            return {{}, .Invalid}
        }

        result.value = rest[1 until end]
        end += 1
    }
    else
    {
        while end < rest.count and isSelectorName(rest[end])
        {
            end += 1
        }

        result.value = rest[0 until end]
        if not end or Latin1.isDigit(rest[0])
        {
            return {{}, .Invalid}
        }
    }

    if Utf8.contains(result.value, "\\")
    {
        return {{}, .Unsupported}
    }

    let flag = Latin1.trim(rest[end to])
    result.ignoreCase = flag == "i" or flag == "I"
    if flag.count and not result.ignoreCase and flag != "s" and flag != "S"
    {
        return {{}, .Invalid}
    }

    return {result, .Supported}
}

// The parts of a selector that other elements must still match, one bit for each.
private struct PendingParts
{
    parent, ancestors, adjacent, siblings: u64
}

private impl PendingParts
{
    mtd add(relation: SelectorRelation, part: u64)
    {
        switch relation
        {
        case .Child:      .parent |= part
        case .Descendant: .ancestors |= part
        case .Adjacent:   .adjacent |= part
        case .Sibling:    .siblings |= part
        }
    }
}

private func matchesValue(test: *const SelectorTest, value: string)->bool
{
    let wanted  = test.value
    let compare = test.ignoreCase ? Utf8.ComparisonType.Latin1NoCase : Utf8.ComparisonType.Latin1
    switch test.kind
    {
    case .Equal:
        return Utf8.compare(value, wanted, compare) == 0

    case .Language:
        return Utf8.startsWith(value, wanted, compare) and (value.count == wanted.count or value[wanted.count] == '-')

    case .Prefix:
        return wanted.count and Utf8.startsWith(value, wanted, compare)

    case .Suffix:
        return wanted.count and Utf8.endsWith(value, wanted, compare)

    case .Substring:
        return wanted.count and Utf8.indexOf(value, wanted, 0, compare) != Swag.U64.Max

    case .Word:
        if not wanted.count
        {
            return false
        }

        for word in Tokenize.split(value, " ") where Utf8.compare(word, wanted, compare) == 0
        {
            return true
        }

        return false

    default:
        return true
    }
}

private impl StyleSheet
{
    // Adds a rule for each alternative of a selector list. An alternative with a condition that is not
    // supported matches nothing. An invalid one makes the whole list invalid.
    mtd add(selectors, declarations: string, layer = 0_u64)
    {
        let firstPart  = .parts.count
        let firstClass = .partClasses.count
        let firstTest  = .partTests.count
        var shared     = StyleRule{first: .declarations.count, layer: layer}
        var rules: Array!{StyleRule}
        var start      = 0_u64
        while start <= selectors.count
        {
            let end  = selectorEnd(selectors, start)
            var rule = shared
            rule.firstPart = .parts.count
            let classes = .partClasses.count
            let tests   = .partTests.count
            let {specificity, support} = .readSelector(selectors[start until end], 0)
            rule.specificity = specificity
            start = end + 1
            if support == .Unsupported
            {
                .dropParts(rule.firstPart, classes, tests)
                continue
            }

            if support == .Invalid
            {
                .dropParts(firstPart, firstClass, firstTest)
                return
            }

            rule.firstPart = .firstOwnPart
            rule.partCount = .parts.count - rule.firstPart
            rules.add(rule)
        }

        .lastApplication.valid = false
        .replayMisses = 0
        .replayDelay  = 0

        var cursor = 0_u64
        while cursor < declarations.count
        {
            let declaration = nextStyleDeclaration(declarations, ref cursor)
            if declaration.name.count
            {
                .declarations.add(declaration)
                .hasImportant = .hasImportant or declaration.isImportant
                .hasParts     = .hasParts or
                                layer != 0 or
                                declaration.isImportant or
                                Utf8.startsWith(declaration.name, "stop-", .Latin1NoCase)
            }
        }

        for ref rule in rules
        {
            rule.count = .declarations.count - rule.first
            .fileRule(rule)
        }
    }

    mtd dropParts(parts, classes, tests: u64)
    {
        while .parts.count > parts
        {
            .parts.removeBack()
        }

        while .partClasses.count > classes
        {
            .partClasses.removeBack()
        }

        while .partTests.count > tests
        {
            .partTests.removeBack()
        }
    }

    // Reads a name of a selector, whose escapes stand for characters that a name cannot hold as they are.
    mtd readName(selector: string, pos: *u64)->string
    {
        let start = deref pos
        var hasEscape: bool
        var at    = start
        while at < selector.count
        {
            if isSelectorName(selector[at])
            {
                at += 1
                continue
            }

            if selector[at] != '\\' or at + 1 == selector.count or selector[at + 1] == '\n'
            {
                break
            }

            hasEscape = true
            at        += 2
        }

        deref pos = at
        if not hasEscape
        {
            return selector[start until at]
        }

        const MaxDigits = 6
        var name: String
        at = start
        while at < selector.count and (isSelectorName(selector[at]) or (selector[at] == '\\' and at + 1 < selector.count and selector[at + 1] != '\n'))
        {
            if selector[at] != '\\'
            {
                name.append(selector[at])
                at += 1
                continue
            }

            at += 1
            var code:   u32
            var digits: u32
            while digits < MaxDigits and at < selector.count and Latin1.isHexDigit(selector[at])
            {
                let digit = selector[at] | 0x20
                code   = code * 16 + (digit >= 'a' ? digit - 'a' + 10 : selector[at] - '0')
                digits += 1
                at     += 1
            }

            if not digits
            {
                // The other bytes of a longer character follow as parts of the name.
                name.append(selector[at])
                at += 1
                continue
            }

            let isScalar = code and code <= 0x10FFFF and not (code >= 0xD800 and code <= 0xDFFF)
            name.append(cast(rune, isScalar ? code : 0xFFFD))
            if at < selector.count and Latin1.isSpace(selector[at])
            {
                at += 1
            }
        }

        deref pos = at
        let bytes = .decoded.emplaceInitAddress()
        bytes.add(name.toSlice())
        return cast(string, bytes.toSlice())
    }

    // Reads the list in the parentheses of a pseudo-class into `test`, and returns its highest specificity.
    // A list that `isForgiving` leaves out what it cannot read.
    mtd readNestedSelectors(list: string, test: *SelectorTest, isForgiving: bool, depth: u32)->struct { specificity: u32, support: SelectorSupport }
    {
        const MaxDepth = 8_u32
        if depth == MaxDepth
        {
            return {0, .Unsupported}
        }

        var rules: Array!{StyleRule}
        var highest = 0_u32
        var start   = 0_u64
        while start <= list.count
        {
            let end = selectorEnd(list, start)
            var rule: StyleRule
            let {specificity, support} = .readSelector(list[start until end], depth + 1)
            start = end + 1
            if support != .Supported
            {
                if not isForgiving
                {
                    return {0, support}
                }

                continue
            }

            // The parts of the lists inside this selector come before its own.
            rule.firstPart = .firstOwnPart
            rule.partCount = .parts.count - rule.firstPart
            highest        = Math.max(highest, specificity)
            rules.add(rule)
        }

        test.firstNested = .nested.count
        test.nestedCount = rules.count
        .nested.add(rules.toSlice())
        return {highest, .Supported}
    }

    // Reads the condition of a pseudo-class, whose arguments stand between parentheses when `hasArguments`
    // is set, and its share of the specificity.
    mtd readPseudoClass(name, arguments: string, hasArguments: bool, test: *SelectorTest, depth: u32)->struct { specificity: u32, support: SelectorSupport }
    {
        const ClassWeight = 1_u32 << 8
        let folded  = String.toLower(name)
        let keyword = folded.toString()
        if hasArguments
        {
            switch keyword
            {
            case "not", "is", "where", "-webkit-any", "matches":
                test.kind = keyword == "not" ? .None : .Any
                let {specificity, support} = .readNestedSelectors(arguments, test, isForgiving: keyword != "not", depth: depth)
                return {keyword == "where" ? 0 : specificity, support}

            case "nth-child", "nth-last-child", "nth-of-type", "nth-last-of-type":
                let {step, offset, isValid} = readPlace(arguments)
                test.kind    = .Place
                test.step    = step
                test.offset  = offset
                test.fromEnd = Utf8.startsWith(keyword, "nth-last")
                test.ofType  = Utf8.endsWith(keyword, "of-type")

                // `2n of .name` counts the elements that match a selector.
                return {ClassWeight, isValid ? .Supported : Utf8.contains(arguments, "of") ? .Unsupported : .Invalid}
            }

            return {ClassWeight, pseudoClassSupport(name).isKnown ? .Unsupported : .Invalid}
        }

        test.offset = 1
        switch keyword
        {
        case "root":
            test.kind = .Root

        case "first-child":
            test.kind = .FirstChild

        case "last-child":
            test.kind = .LastChild

        case "only-child":
            test.kind = .OnlyChild

        case "first-of-type", "last-of-type", "only-of-type":
            test.kind    = .Place
            test.ofType  = true
            test.fromEnd = keyword == "last-of-type"
            test.isOnly  = keyword == "only-of-type"

        default:
            let {isKnown, isNever} = pseudoClassSupport(name)
            if not isNever
            {
                return {ClassWeight, isKnown ? .Unsupported : .Invalid}
            }

            test.kind = .Never
        }

        return {ClassWeight, .Supported}
    }

    // Reads the parts of one selector after the ones of the sheet, and returns their specificity.
    // It is zero for `*` alone. The parts start at `firstOwnPart`.
    mtd readSelector(selector: string, depth: u32)->struct { specificity: u32, support: SelectorSupport }
    {
        const MaxParts = 64_u64
        var parts:                Array!{SelectorPart}
        var classes:              Array!{string}
        var tests:                Array!{SelectorTest}
        var part:                 SelectorPart
        var ids, classLike, tags: u32
        var isOpen, isSupported:  bool
        var pos = 0_u64
        isSupported = true

        // Selectors in parentheses add their own conditions, so those of a part are stored when it ends.
        #[Swag.Inline]
        func closePart(sheet: *StyleSheet, closed: *SelectorPart, partClasses: *Array!{string}, partTests: *Array!{SelectorTest}, all: *Array!{SelectorPart})
        {
            closed.firstClass = sheet.partClasses.count
            closed.classCount = partClasses.count
            closed.firstTest  = sheet.partTests.count
            closed.testCount  = partTests.count
            sheet.partClasses.add(partClasses.toSlice())
            sheet.partTests.add(partTests.toSlice())
            partClasses.clear()
            partTests.clear()
            all.add(deref closed)
        }

        for
        {
            // Blanks and a combinator end the part before them.
            let {next, isSeparated, isExplicit, relation} = skipCombinator(selector, pos)
            pos = next
            if isExplicit and (not isOpen or pos == selector.count)
            {
                return {0, .Invalid}
            }

            if pos == selector.count
            {
                break
            }

            if isOpen and isSeparated
            {
                part.relation = relation
                closePart(me, ref part, ref classes, ref tests, ref parts)
                part   = {}
                isOpen = false
            }

            let kind = selector[pos]
            if kind == '['
            {
                let end = bracketEnd(selector, pos)
                if end == selector.count
                {
                    return {0, .Invalid}
                }

                let {test, support} = readAttributeTest(selector[pos + 1 until end])
                if support == .Invalid
                {
                    return {0, .Invalid}
                }

                isSupported = isSupported and support == .Supported
                tests.add(test)
                classLike += 1
                isOpen    = true
                pos       = end + 1
                continue
            }

            if kind == '&'
            {
                return {0, .Unsupported}
            }

            if kind != '.' and kind != '#' and kind != ':'
            {
                // A tag comes first, after the prefix of its namespace.
                if isOpen
                {
                    return {0, .Invalid}
                }

                var isAny = kind == '*'
                pos += isAny ? 1 : 0
                var name = isAny ? "" : .readName(selector, ref pos)
                if pos < selector.count and
                   selector[pos] == '|' and
                   not (pos + 1 < selector.count and selector[pos + 1] == '=')
                {
                    // Every element of a drawing has the namespace of SVG.
                    let space = .namespaces.tryFind(name)
                    if not isAny and name.count and not space
                    {
                        return {0, .Invalid}
                    }

                    if not isAny and (not name.count or not space!.value)
                    {
                        tests.add({kind: .Never})
                    }

                    pos   += 1
                    isAny = pos < selector.count and selector[pos] == '*'
                    pos   += isAny ? 1 : 0
                    name  = isAny ? "" : .readName(selector, ref pos)
                }

                if not isAny and not name.count
                {
                    return {0, .Invalid}
                }

                part.tag = name
                tags     += isAny ? 0 : 1
                isOpen   = true
                continue
            }

            let isElement = kind == ':' and pos + 1 < selector.count and selector[pos + 1] == ':'
            pos += isElement ? 2 : 1
            let name = .readName(selector, ref pos)
            if not name.count
            {
                return {0, .Invalid}
            }

            isOpen = true
            switch kind
            {
            case '#':

                // An element has one identifier.
                if part.id.count and part.id != name
                {
                    tests.add({kind: .Never})
                }

                part.id = name
                ids     += 1

            case '.':
                classes.add(name)
                classLike += 1

            default:
                let hasArguments      = pos < selector.count and selector[pos] == '('
                var arguments: string = ""
                if hasArguments
                {
                    let end = bracketEnd(selector, pos)
                    arguments = selector[pos + 1 until end]
                    pos       = Math.min(end + 1, selector.count)
                }

                if isElement
                {
                    isSupported = false
                    continue
                }

                var test: SelectorTest
                let {specificity, support} = .readPseudoClass(name, arguments, hasArguments, ref test, depth)
                if support == .Invalid
                {
                    return {0, .Invalid}
                }

                isSupported = isSupported and support == .Supported
                ids         += specificity >> 16
                classLike   += specificity >> 8 & 0xFF
                tags        += specificity & 0xFF
                tests.add(test)
            }
        }

        if not isOpen
        {
            return {0, .Invalid}
        }

        if not isSupported or parts.count >= MaxParts
        {
            return {0, .Unsupported}
        }

        closePart(me, ref part, ref classes, ref tests, ref parts)
        .firstOwnPart = .parts.count
        .parts.add(parts.toSlice())
        return {Math.min(ids, 255) << 16 | Math.min(classLike, 255) << 8 | Math.min(tags, 255), .Supported}
    }

    // Files a rule under the last element that its selector names.
    mtd fileRule(shared: StyleRule)
    {
        var rule = shared
        let part = .parts[rule.firstPart + rule.partCount - 1]
        .hasRelations = .hasRelations or rule.partCount > 1
        for i in part.testCount where .partTests[part.firstTest + i].kind >= .Root
        {
            .hasRelations = true
        }

        let conditions = (part.tag.count != 0 ? 1_u64 : 0) + (part.id.count != 0 ? 1_u64 : 0) + part.classCount + part.testCount
        if rule.partCount > 1 or conditions > 1
        {
            .hasParts = true
        }
        else if not part.testCount
        {
            rule.partCount = 0
        }

        if part.id.count
        {
            .appendRule(ref .byId.findOrAdd(part.id).value, rule)
        }
        else if part.classCount
        {
            .appendRule(ref .byClass.findOrAdd(.partClasses[part.firstClass]).value, rule)
        }
        else if part.tag.count
        {
            .appendRule(ref .byTag.findOrAdd(String.toLower(part.tag)).value, rule)
        }
        else
        {
            // Rules for every element have no key, so they are checked with the others.
            .hasParts = true
            .appendRule(ref .universal, rule)
        }
    }

    mtd appendRule(list: *StyleRuleList, rule: StyleRule)
    {
        let index = .rules.count
        if list.last == Swag.U64.Max
        {
            list.first = index
        }
        else
        {
            .rules[list.last].next = index
        }

        list.last = index
        .rules.add(rule)
    }

    // Reports whether an element stands at a place that a test asks for.
    mtd matchesPlace(test: SelectorTest, element: *const StyledElement, fromEnd: bool)->bool
    {
        let parent = .parentOf(element)
        var place  = 1_s64
        if parent != NoElement and test.ofType
        {
            // Walks the siblings on one side of the element.
            var other = fromEnd ? .elements[parent].lastChild : element.previous
            while other != NoElement and .elements[other].tag.buffer != element.tag.buffer
            {
                if not .stepsLeft
                {
                    return false
                }

                .stepsLeft -= 1
                place      += .elements[other].tag == element.tag ? 1 : 0
                other      = .elements[other].previous
            }
        }
        else if parent != NoElement
        {
            place = fromEnd ? cast(s64, .elements[parent].childCount) - element.position + 1 : element.position
        }

        let distance = place - test.offset
        return test.step ? distance % test.step == 0 and distance / test.step >= 0 : distance == 0
    }

    mtd matchesNested(test: SelectorTest, element: *const StyledElement)->bool
    {
        for i in test.nestedCount
        {
            let rule = .nested[test.firstNested + i]
            if .matchesRule(ref rule, element)
            {
                return true
            }
        }

        return false
    }

    mtd matchesTest(test: SelectorTest, element: *const StyledElement)->bool
    {
        switch test.kind
        {
        case .Never:      return false
        case .Any:        return .matchesNested(test, element)
        case .None:       return not .matchesNested(test, element)
        case .Place:      return .matchesPlace(test, element, test.fromEnd) and (not test.isOnly or .matchesPlace(test, element, true))
        case .Root:       return element.parent == NoElement
        case .FirstChild: return .previousSibling(element) == NoElement
        case .LastChild:  return .isLastChild(element)
        case .OnlyChild:  return .previousSibling(element) == NoElement and .isLastChild(element)
        default:          break
        }

        var pos = 0_u64
        for
        {
            let attribute = nextAttribute(element.attributes, ref pos)
            if attribute.isLast
            {
                return false
            }

            if attribute.name == test.name
            {
                return test.kind == .Present or matchesValue(ref test, attributeText(attribute.value).toString())
            }
        }
    }

    mtd const isScopeRoot(element: *const StyledElement)->bool =>
        .scopeRoot != NoElement and .elements[.scopeRoot].tag.buffer == element.tag.buffer

    // Reports whether `element` is `ancestor` or stands inside it.
    mtd isInside(element, ancestor: u64)->bool
    {
        var level = element
        while level != NoElement and level != ancestor and .stepsLeft
        {
            level      = .elements[level].parent
            .stepsLeft -= 1
        }

        return level != NoElement
    }

    mtd const previousSibling(element: *const StyledElement)->u64 => .isScopeRoot(element) ? NoElement : element.previous

    mtd const parentOf(element: *const StyledElement)->u64 => .isScopeRoot(element) ? NoElement : element.parent

    mtd const isLastChild(element: *const StyledElement)->bool
    {
        if .parentOf(element) == NoElement
        {
            return true
        }

        return .elements[.elements[element.parent].lastChild].tag.buffer == element.tag.buffer
    }

    mtd matchesPart(part: *const SelectorPart, element: *const StyledElement)->bool
    {
        if (part.id.count and part.id != element.id) or
           (part.tag.count and Latin1.compare(part.tag, element.tag, ignoreCase: true) != 0)
        {
            return false
        }

        for i in part.classCount where not hasClass(element.classes, .partClasses[part.firstClass + i])
        {
            return false
        }

        for i in part.testCount where not .matchesTest(.partTests[part.firstTest + i], element)
        {
            return false
        }

        return true
    }

    // Finds the parts among `expected` that match an element, and adds the part before each of them to the elements
    // it can be on. Tells whether the first part of the selector matched.
    mtd matchParts(parts: [..] const SelectorPart, expected: u64, element: *const StyledElement, pending: *PendingParts)->bool
    {
        var left = expected
        while left
        {
            let index = Math.trailingZeros(left)
            left &= left - 1
            if not .matchesPart(ref parts[index], element)
            {
                continue
            }

            if index == 0
            {
                return true
            }

            pending.add(parts[index - 1].relation, 1_u64 << (index - 1))
        }

        return false
    }

    // Tests a selector on an element, then its other parts on the siblings before it and on its ancestors, from the
    // nearest one.
    mtd matchesRule(rule: *const StyleRule, element: *const StyledElement)->bool
    {
        if not rule.partCount
        {
            return true
        }

        let parts = .parts.toSlice()[rule.firstPart until rule.firstPart + rule.partCount]
        var pending: PendingParts
        if .matchParts(parts, 1_u64 << (parts.count - 1), element, ref pending)
        {
            return true
        }

        var level = element
        for
        {
            var previous = .previousSibling(level)
            while previous != NoElement and pending.adjacent | pending.siblings
            {
                if not .stepsLeft
                {
                    return false
                }

                .stepsLeft -= 1
                let expected = pending.adjacent | pending.siblings
                let sibling  = ref .elements[previous]
                pending.adjacent = 0
                if .matchParts(parts, expected, sibling, ref pending)
                {
                    return true
                }

                previous = sibling.previous
            }

            let expected = pending.parent | pending.ancestors
            let parent   = .parentOf(level)
            if parent == NoElement or not expected or not .stepsLeft
            {
                return false
            }

            .stepsLeft       -= 1
            pending.parent   = 0
            pending.adjacent = 0
            pending.siblings = 0
            level            = ref .elements[parent]
            if .matchParts(parts, expected, level, ref pending)
            {
                return true
            }
        }
    }

    mtd const applyRule(rule: *const StyleRule, state: *GroupState, important = false)
    {
        for i in rule.first until rule.first + rule.count
        {
            let declaration = ref .declarations[i]
            if declaration.isImportant != important
            {
                continue
            }

            applyStyleProperty(state, declaration.name, declaration.value)
        }
    }

    mtd const applyRules(list: *const StyleRuleList, state: *GroupState)
    {
        var index = list.first
        while index != Swag.U64.Max
        {
            let rule = ref .rules[index]
            .applyRule(rule, state)
            index = rule.next
        }
    }

    // Adds the rules of a list to the candidates.
    mtd collect(list: *const StyleRuleList)
    {
        var index = list.first
        while index != Swag.U64.Max
        {
            .classMatches.add(index)
            index = .rules[index].next
        }
    }

    // Collects the rules filed under the classes of an element, and returns the number of lists.
    mtd collectClassRules(value: string)->u64
    {
        .matchGeneration += 1
        var classes      = value
        var matchedLists = 0_u64
        while classes.count
        {
            var end = 0_u64
            while end < classes.count and
                  classes[end] != ' ' and
                  classes[end] != '\t' and
                  classes[end] != '\n' and
                  classes[end] != '\r'
            {
                end += 1
            }

            // A class may appear more than once on an element. Apply its rules once.
            let entry = .byClass.tryFind(classes[until end])
            if entry and entry.value.matchedIn != .matchGeneration
            {
                entry.value.matchedIn = .matchGeneration
                matchedLists += 1
                .collect(ref entry.value)
            }

            if end == classes.count
            {
                break
            }

            classes = Latin1.trim(classes[end to])
        }

        return matchedLists
    }

    mtd applyClassRules(value: string, state: *GroupState)
    {
        .classMatches.clear()
        let matchedLists = .collectClassRules(value)

        // Different classes have equal specificity; their rules follow stylesheet order.
        if matchedLists > 1
        {
            .classMatches.sort()
        }

        for index in .classMatches
        {
            .applyRule(ref .rules[index], state)
        }
    }

    // The element whose name is `name`, a view into `source`, or null when the document has no such element.
    mtd findElement(source, name: string)->maybe *const StyledElement
    {
        // The document is read in order, except for the content of masks.
        let elements = .elements.toSlice()
        let next     = .lastElement + 1
        if next < elements.count and elements[next].tag.buffer == name.buffer
        {
            .lastElement = next
            return ref elements[next]
        }

        let position = cast(u64, name.buffer - source.buffer)
        var first    = 0_u64
        var last     = elements.count
        while first < last
        {
            let middle = first + (last - first) / 2
            let at     = cast(u64, elements[middle].tag.buffer - source.buffer)
            if at == position
            {
                .lastElement = middle
                return ref elements[middle]
            }

            if at < position
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return null
    }

    // Finds the rules that match an element, by specificity then source order.
    mtd match(element: *const StyledElement)
    {
        .classMatches.clear()
        .collect(ref .universal)
        if .byTag.count
        {
            if let rules = .byTag.tryFind(String.toLower(element.tag))
            {
                .collect(ref rules.value)
            }
        }

        if element.classes.count
        {
            discard .collectClassRules(element.classes)
        }

        if element.id.count
        {
            if let rules = .byId.tryFind(element.id)
            {
                .collect(ref rules.value)
            }
        }

        var kept = 0_u64
        for i in .classMatches.count
        {
            let index = .classMatches[i]
            if .matchesRule(ref .rules[index], element)
            {
                .classMatches[kept] = index
                kept += 1
            }
        }

        .classMatches.resize(kept)
        .orderMatches(important: false)
    }

    // Orders the rules that [[match]] found: by layer, by specificity, then as in the source. The first
    // layer wins between important declarations, and the last one between the others.
    mtd orderMatches(important: bool)
    {
        const IndexBits = 30
        const LayerBit  = 54
        for ref key in .classMatches
        {
            let rule = ref .rules[deref key]
            let rank = rule.layer ? .layers[rule.layer - 1].rank : MaxStyleLayers
            deref key |= cast(u64, rule.specificity) << IndexBits | (important ? MaxStyleLayers - rank : rank) << LayerBit
        }

        .classMatches.sort()
        for ref key in .classMatches
        {
            deref key &= (1_u64 << IndexBits) - 1
        }
    }

    // Returns the index plus one of the layer that a name, with dots between its levels, gives inside
    // another one. An empty name gives a new layer.
    mtd findLayer(name: string, parent: u64)->u64
    {
        if not Latin1.trim(name).count
        {
            if .layers.count < MaxStyleLayers
            {
                .layers.add({parent: parent})
            }

            return .layers.count
        }

        var result = parent
        for level in Tokenize.split(name, ".")
        {
            let wanted = Latin1.trim(level)
            var found  = 0_u64
            for ref layer, index in .layers where layer.parent == result and layer.name == wanted
            {
                found = index + 1
                break
            }

            if not found
            {
                if .layers.count == MaxStyleLayers
                {
                    return result
                }

                .layers.add({name: wanted, parent: result})
                found = .layers.count
            }

            result = found
        }

        return result
    }

    // Ranks the layers inside another one, each after the layers that it holds.
    mtd rankLayers(parent: u64, next: *u64, depth = 0_u32)
    {
        const MaxDepth = 32_u32
        for index in .layers.count where .layers[index].parent == parent
        {
            if depth < MaxDepth
            {
                .rankLayers(index + 1, next, depth + 1)
            }

            .layers[index].rank = deref next
            deref next += 1
        }
    }

    // Applies the declarations of one importance of the rules that [[match]] found.
    mtd applyMatches(state: *GroupState, important: bool)
    {
        if important and .layers.count
        {
            .orderMatches(important: true)
        }

        for index in .classMatches
        {
            .applyRule(ref .rules[index], state, important)
        }
    }

    // Applies the rules of a sheet without `hasParts`.
    mtd apply(elementName: string, geo: *AttributeMap, state: *GroupState)
    {
        let tag       = .byTag.count ? elementName : ""
        let classAttr = .byClass.count ? geo.tryFind(.Class) : null
        let idAttr    = .byId.count ? geo.tryFind(.Id) : null
        let classes   = classAttr ? classAttr.value : ""
        let id        = idAttr ? idAttr.value : ""
        if not tag.count and not classes.count and not id.count
        {
            return
        }

        if .replayDelay
        {
            .replayDelay -= 1
            .applyIndexed(tag, classes, id, state)
            return
        }

        // Adjacent shapes often inherit the same presentation and match the same rules.
        let last = ref .lastApplication
        if last.valid
        {
            if last.tag == tag and
               last.classes == classes and
               last.id == id and
               Memory.compare(ref last.input, state, #sizeof(GroupState)) == 0
            {
                deref state   = last.output
                .replayMisses = 0
                return
            }

            // Pause comparisons when consecutive elements use distinct styles.
            .replayMisses += 1
            if .replayMisses >= 4
            {
                last.valid    = false
                .replayMisses = 0
                .replayDelay  = 64
                .applyIndexed(tag, classes, id, state)
                return
            }
        }

        last.tag     = tag
        last.classes = classes
        last.id      = id
        last.input   = deref state
        .applyIndexed(tag, classes, id, state)
        last.output = deref state
        last.valid  = true
    }

    mtd applyIndexed(tag, classes, id: string, state: *GroupState)
    {
        // Apply the indexed rules in increasing selector specificity.
        if tag.count
        {
            if let rules = .byTag.tryFind(String.toLower(tag))
            {
                .applyRules(ref rules.value, state)
            }
        }

        if classes.count
        {
            .applyClassRules(classes, state)
        }

        if id.count
        {
            if let rules = .byId.tryFind(id)
            {
                .applyRules(ref rules.value, state)
            }
        }
    }
}

private impl Parser
{
    // Returns an attribute value as a view into the SVG source.
    mtd const sourceView(value: string)->string
    {
        if not value.count
        {
            return ""
        }

        let start = cast(u64, value.buffer - .text.buffer)
        return .text[start until start + value.count]
    }

    mtd internReference(value: string)->u64
    {
        if not value.count
        {
            return 0
        }

        let name  = .sourceView(value)
        let entry = .referenceIds.findOrAdd(name)
        if not entry.value
        {
            .referenceNames.add(name)
            entry.value = .referenceNames.count
        }

        return entry.value
    }

    mtd skipUntil(c: u8)
    {
        let len = (.text).count
        if .pos >= len or .text[.pos] == c
        {
            return
        }

        let end = Utf8.indexOf(.text, cast(rune, c), .pos)
        .pos = end == Swag.U64.Max ? len : end
    }

    // At the byte after '<', consumes a comment or processing instruction.
    mtd skipCommentOrInstruction()->bool
    {
        let remaining    = .text[.pos to]
        var openerLength = 1_u64
        var terminator   = "?>"
        if remaining[0] != '?'
        {
            if not Utf8.startsWith(remaining, "!--")
            {
                return false
            }

            openerLength = 3
            terminator   = "-->"
        }

        let end = Utf8.indexOf(.text, terminator, .pos + openerLength)
        .pos = end == Swag.U64.Max ? (.text).count : end + terminator.count
        return true
    }

    mtd skipMarkupDeclaration()
    {
        if not .skipCommentOrInstruction()
        {
            .skipUntil('>')
            .pos += 1
        }
    }

    // Reads every stylesheet of the document before its elements. A rule also applies to the
    // elements that come before its stylesheet or contain it.
    mtd parseStyleSheets() fail
    {
        const OpenTag    = "<style"
        const CDataStart = "<![CDATA["
        const CDataEnd   = "]]>"
        let len = (.text).count
        if Utf8.indexOf(.text, OpenTag) == Swag.U64.Max
        {
            return
        }

        defer .pos = 0
        while .pos < len
        {
            .skipUntil('<')
            let markup = .text[.pos to]
            .pos = Math.min(.pos + 1, len)
            if Utf8.startsWith(markup, CDataStart)
            {
                let end = Utf8.indexOf(.text, CDataEnd, .pos)
                .pos = end == Swag.U64.Max ? len : end + CDataEnd.count
                continue
            }

            if .pos < len and (.text[.pos] == '!' or .text[.pos] == '?')
            {
                .skipMarkupDeclaration()
                continue
            }

            if not Utf8.startsWith(markup, OpenTag) or
               markup.count == OpenTag.count or
               not (markup[OpenTag.count] == '>' or Latin1.isSpace(markup[OpenTag.count]))
            {
                continue
            }

            // An attribute value can hold the closing character.
            var quote = 0_u8
            while .pos < len and (quote or .text[.pos] != '>')
            {
                let c = .text[.pos]
                if quote
                {
                    quote = c == quote ? 0 : quote
                }
                else if c == '"' or c == '\''
                {
                    quote = c
                }

                .pos += 1
            }

            if .pos < len and .text[.pos - 1] != '/'
            {
                .pos += 1
                try .parseStyleSheet(collect: true)
            }
        }

        var rank = 0_u64
        .styles.rankLayers(0, ref rank)
        if .styles.hasParts and not .dimensionsOnly
        {
            try .indexElements()
        }
    }

    // Records every element of the document with its parent and its siblings, for the selectors.
    mtd indexElements() fail
    {
        const CDataStart = "![CDATA["
        const CDataEnd   = "]]>"
        let len  = (.text).count
        var open = NoElement
        .pos = 0
        while .pos < len
        {
            .skipUntil('<')
            .pos += 1
            if .pos >= len
            {
                break
            }

            if .text[.pos] == '/'
            {
                .skipUntil('>')
                if open != NoElement
                {
                    open = .styles.elements[open].parent
                }

                continue
            }

            if Utf8.startsWith(.text[.pos to], CDataStart)
            {
                let end = Utf8.indexOf(.text, CDataEnd, .pos)
                .pos = end == Swag.U64.Max ? len : end + CDataEnd.count
                continue
            }

            if .text[.pos] == '?' or .text[.pos] == '!'
            {
                .skipMarkupDeclaration()
                continue
            }

            let nameStart = .pos
            while .pos < len and
                  .text[.pos] != '>' and
                  .text[.pos] != '/' and
                  not isMarkupSpace(.text[.pos])
            {
                .pos += 1
            }

            var element = StyledElement{tag: .text[nameStart until .pos], attributes: .text[.pos to], parent: open}
            var isClosed: bool
            for
            {
                let attribute = nextAttribute(.text, ref .pos)
                isClosed = isClosed or attribute.isClosed
                if attribute.isLast
                {
                    break
                }

                switch attribute.name
                {
                case "class": element.classes = attribute.value
                case "id":    element.id = attribute.value
                }
            }

            let index = .styles.elements.count
            if open != NoElement
            {
                let parent = ref .styles.elements[open]
                element.previous  = parent.lastChild
                parent.lastChild  = index
                parent.childCount += 1
                element.position  = parent.childCount
            }

            let isStyle = element.tag == "style"
            .styles.elements.add(element)
            if isClosed
            {
                continue
            }

            if isStyle
            {
                try .parseStyleSheet(collect: false)
                continue
            }

            open = index
        }
    }

    // Reads the content of a stylesheet up to the end of its element, and keeps the rules when
    // `collect` is set.
    mtd parseStyleSheet(collect: bool) fail
    {
        const CloseTag   = "</style"
        const CDataStart = "<![CDATA["
        const CDataEnd   = "]]>"
        let len   = (.text).count
        var start = .pos
        while .pos < len
        {
            .skipUntil('<')
            let end    = .pos
            let markup = .text[end to]
            if end == len or
               (markup.count > CloseTag.count and
                Utf8.startsWith(markup, CloseTag, .Latin1NoCase) and
                (markup[CloseTag.count] == '>' or Latin1.isSpace(markup[CloseTag.count])))
            {
                break
            }

            // The stylesheet's selectors and declarations borrow their bytes from .text.
            if Utf8.startsWith(markup, CDataStart)
            {
                let bodyStart = end + CDataStart.count
                let bodyEnd   = Utf8.indexOf(.text, CDataEnd, bodyStart)
                if bodyEnd == Swag.U64.Max
                {
                    fail Errors.InvalidFormatError{}
                }

                .collectRules(collect, .text[start until end])
                .collectRules(collect, .text[bodyStart until bodyEnd], isLiteral: true)
                .pos  = bodyEnd + CDataEnd.count
                start = .pos
                continue
            }

            .pos += 1
            if end + 1 < len and
               (.text[.pos] == '!' or .text[.pos] == '?') and
               .skipCommentOrInstruction()
            {
                .collectRules(collect, .text[start until end])
                start = .pos
            }
        }

        .collectRules(collect, .text[start until .pos])
        .skipUntil('>')
        if .pos < len
        {
            .pos += 1
        }
    }

    mtd collectRules(collect: bool, content: string, isLiteral = false)
    {
        if not collect
        {
            return
        }

        if isLiteral or not Utf8.contains(content, '&'_u8)
        {
            .collectRuleList(content, 0)
            return
        }

        // Outside a character data section, a serializer writes `>` as a reference.
        let text  = attributeText(content)
        let bytes = .styles.decoded.emplaceInitAddress()
        bytes.add(text.toSlice())
        .collectRuleList(cast(string, bytes.toSlice()), 0)
    }

    // Reads the rules of a stylesheet or of a block. An unclosed block ends with its text.
    mtd collectRuleList(content: string, depth: u32, layer = 0_u64)
    {
        const MaxDepth = 8
        var pos = 0_u64
        while pos < content.count
        {
            if Latin1.isSpace(content[pos])
            {
                pos += 1
                continue
            }

            let skipped = skipStyleComment(content, pos)
            if skipped > pos
            {
                pos = skipped
                continue
            }

            let start  = pos
            let isRule = content[pos] != '@'
            pos = styleBlockEnd(content, start, isRule ? "{" : "{;")
            let prelude = Latin1.trim(content[start until pos])
            if pos == content.count or content[pos] == ';'
            {
                pos += 1
                if isStyleBlock(prelude, "@layer")
                {
                    // Fixes the order of layers before their rules.
                    for name in Tokenize.split(prelude[6 to], ",") where Latin1.trim(name).count
                    {
                        discard .styles.findLayer(name, layer)
                    }
                }
                else if isStyleBlock(prelude, "@namespace")
                {
                    let declared = Latin1.trim(prelude[10 to])
                    var end      = 0_u64
                    while end < declared.count and isSelectorName(declared[end])
                    {
                        end += 1
                    }

                    // The default namespace has no prefix, and `url(` starts it.
                    if end and end < declared.count and declared[end] != '('
                    {
                        .styles.namespaces.add(declared[0 until end], Utf8.contains(declared[end to], "http://www.w3.org/2000/svg"))
                    }
                }

                continue
            }

            let bodyStart = pos + 1
            pos = styleBlockEnd(content, bodyStart, "}")
            let body = Latin1.trim(content[bodyStart until pos])
            pos += 1
            if isRule
            {
                .styles.add(prelude, body, layer)
            }
            else if Latin1.compare(prelude, "@font-face", ignoreCase: true) == 0
            {
                .styles.fontFaces.add(body)
            }
            else if depth < MaxDepth and isStyleBlock(prelude, "@layer")
            {
                .collectRuleList(body, depth + 1, .styles.findLayer(prelude[6 to], layer))
            }
            else if depth < MaxDepth and
                    ((isStyleBlock(prelude, "@media") and .matchesMedia(prelude[6 to
                     ])) or
                     (isStyleBlock(prelude, "@supports") and .supportsCondition(prelude[9 to], 0)))
            {
                .collectRuleList(body, depth + 1, layer)
            }
        }
    }

    // Evaluates the condition of a `@supports` rule.
    mtd supportsCondition(text: string, depth: u32)->bool
    {
        const MaxDepth = 8_u32
        var result, hasTerm, isInverted, isEither: bool
        var pos = 0_u64
        for
        {
            while pos < text.count and Latin1.isSpace(text[pos])
            {
                pos += 1
            }

            if pos == text.count
            {
                return hasTerm and result != isInverted
            }

            let start = pos
            while pos < text.count and isSelectorName(text[pos])
            {
                pos += 1
            }

            let word = String.toLower(text[start until pos])
            if pos == text.count or text[pos] != '('
            {
                switch word.toString()
                {
                case "not" where not hasTerm and not isInverted: isInverted = true
                case "and" where hasTerm: isEither = false
                case "or" where hasTerm:  isEither = true
                default: return false
                }

                continue
            }

            let end = bracketEnd(text, pos)
            if end == text.count or depth == MaxDepth
            {
                return false
            }

            let inner = Latin1.trim(text[pos + 1 until end])
            pos = end + 1
            var term = false
            if word == "selector"
            {
                let parts   = .styles.parts.count
                let classes = .styles.partClasses.count
                let tests   = .styles.partTests.count
                term = .styles.readSelector(inner, 0).support != .Invalid
                .styles.dropParts(parts, classes, tests)
            }
            else if word.isEmpty()
            {
                // A browser knows all the properties that a drawing asks for, except those of other browsers.
                let {name, value} = splitMediaFeature(inner)
                let isNested      = inner.count and
                                    (inner[0] == '(' or
                                     Utf8.startsWith(inner, "not", .Latin1NoCase) or
                                     Utf8.startsWith(inner, "selector", .Latin1NoCase))
                term = isNested ? .supportsCondition(inner, depth + 1) :
                       value.count and
                       name.count and
                       (name[0] != '-' or
                        Utf8.startsWith(name, "--") or
                        Utf8.startsWith(name, "-webkit-", .Latin1NoCase))
            }

            result  = not hasTerm ? term : isEither ? result or term : result and term
            hasTerm = true
        }
    }

    // Whether a list of media queries accepts a picture on a screen, under a light color scheme.
    mtd matchesMedia(queries: string)->bool
    {
        var start = 0_u64
        if not Latin1.trim(queries).count
        {
            return true
        }

        while start <= queries.count
        {
            let end = selectorEnd(queries, start)
            if .evaluateMedia(queries[start until end], isQuery: true) == .True
            {
                return true
            }

            start = end + 1
        }

        return false
    }

    // The size of the root element, which is the viewport of a picture.
    mtd readRootSize()->Vector2
    {
        let start = Utf8.indexOf(.text, "<svg")
        if start == Swag.U64.Max
        {
            return {}
        }

        var size, view: Vector2
        var pos = start + 4
        for
        {
            let attribute = nextAttribute(.text, ref pos)
            if attribute.isLast
            {
                break
            }

            switch attribute.name
            {
            case "width":
                size.x = parseImageLength(attribute.value)

            case "height":
                size.y = parseImageLength(attribute.value)

            case "viewBox":
                var at = 0_u64
                discard scanNumber(attribute.value, ref at)
                discard scanNumber(attribute.value, ref at)
                view.x = scanNumber(attribute.value, ref at)
                view.y = scanNumber(attribute.value, ref at)
            }
        }

        return {size.x > 0 ? size.x : view.x, size.y > 0 ? size.y : view.y}
    }

    // Evaluates what stands between the parentheses of a media query.
    mtd evaluateMediaTerm(text: string, depth: u32)->MediaResult
    {
        const MaxDepth = 8_u32
        if text.count and (text[0] == '(' or Utf8.startsWith(text, "not", .Latin1NoCase))
        {
            return depth == MaxDepth ? .Unknown : .evaluateMedia(text, isQuery: false, depth: depth + 1)
        }

        var {name, value} = splitMediaFeature(text)
        let feature       = String.toLower(name)
        let expected      = String.toLower(value)
        switch feature.toString()
        {
        case "prefers-color-scheme": return expected.isEmpty() or expected == "light" ? .True : expected == "dark" ? .False : .Unknown
        case "prefers-reduced-motion", "prefers-contrast", "prefers-reduced-transparency": return expected == "no-preference" ? .True : .False
        case "forced-colors", "inverted-colors": return expected == "none" ? .True : .False
        }

        let size = .readRootSize()
        if feature == "orientation"
        {
            return expected.isEmpty() or (expected == "portrait") == (size.y >= size.x) ? .True : .False
        }

        // A comparison, with the smallest or the largest length on either side.
        for sign, index in ["<=", ">=", "<", ">", "="]
        {
            let at = Utf8.indexOf(text, sign)
            if at == Swag.U64.Max
            {
                continue
            }

            let left  = Latin1.trim(text[0 until at])
            let right = Latin1.trim(text[at + sign.count to])
            let isOut = Latin1.compare(left, "width", ignoreCase: true) != 0 and Latin1.compare(left, "height", ignoreCase: true) != 0
            var tail  = right
            if isOut
            {
                // `400px <= width <= 700px`
                let second = Utf8.indexOf(right, sign[0 until 1])
                if second != Swag.U64.Max
                {
                    if .evaluateMediaTerm(right, depth) != .True
                    {
                        return .evaluateMediaTerm(right, depth)
                    }

                    tail = Latin1.trim(right[0 until second])
                }
            }

            let axis   = isOut ? tail : left
            let bound  = parseImageLength(isOut ? left : right)
            let isWide = Latin1.compare(axis, "width", ignoreCase: true) == 0
            if not isWide and Latin1.compare(axis, "height", ignoreCase: true) != 0
            {
                return .Unknown
            }

            let actual = isWide ? size.x : size.y
            let first  = isOut ? bound : actual
            let last   = isOut ? actual : bound
            var holds: bool
            switch index
            {
            case 0:  holds = first <= last
            case 1:  holds = first >= last
            case 2:  holds = first < last
            case 3:  holds = first > last
            default: holds = first == last
            }

            return holds ? .True : .False
        }

        let bound = parseImageLength(expected.toString())
        var holds: bool
        switch feature.toString()
        {
        case "width":      holds = expected.isEmpty() ? size.x > 0 : size.x == bound
        case "height":     holds = expected.isEmpty() ? size.y > 0 : size.y == bound
        case "min-width":  holds = size.x >= bound
        case "max-width":  holds = size.x <= bound
        case "min-height": holds = size.y >= bound
        case "max-height": holds = size.y <= bound
        default:           return .Unknown
        }

        return holds ? .True : .False
    }

    // Evaluates a media query, or the condition between two parentheses.
    mtd evaluateMedia(text: string, isQuery: bool, depth = 0_u32)->MediaResult
    {
        var pos = 0_u64
        var result:     MediaResult
        var hasTerm:    bool
        var isInverted: bool     // `not` before the query or before its only condition.
        var joint:      string = ""
        for
        {
            while pos < text.count and Latin1.isSpace(text[pos])
            {
                pos += 1
            }

            if pos == text.count
            {
                break
            }

            var term: MediaResult
            if text[pos] == '('
            {
                let end = bracketEnd(text, pos)
                if end == text.count
                {
                    return .Unknown
                }

                let inner = Latin1.trim(text[pos + 1 until end])
                pos  = end + 1
                term = .evaluateMediaTerm(inner, depth)
            }
            else
            {
                let start = pos
                while pos < text.count and isSelectorName(text[pos])
                {
                    pos += 1
                }

                let word = String.toLower(text[start until pos])
                switch word.toString()
                {
                case "not" where not hasTerm and not isInverted:
                    isInverted = true
                    continue

                case "only" where not hasTerm and not isInverted and isQuery:
                    continue

                case "and", "or" where hasTerm and not joint.count or joint == word.toString():
                    joint = word.toString() == "and" ? "and" : "or"
                    continue

                case "all", "screen" where not hasTerm and isQuery:
                    term = .True

                default:
                    if hasTerm or not isQuery or start == pos
                    {
                        return .Unknown
                    }

                    term = .False
                }
            }

            if not hasTerm
            {
                result = term
            }
            else if joint == "or"
            {
                result = result == .True or term == .True ? .True : result == .Unknown or term == .Unknown ? .Unknown : .False
            }
            else
            {
                result = result == .False or term == .False ? .False : result == .Unknown or term == .Unknown ? .Unknown : .True
            }

            hasTerm = true
        }

        if not hasTerm or result == .Unknown
        {
            return .Unknown
        }

        return (result == .True) != isInverted ? .True : .False
    }

    mtd applyInlineStyle(state: *GroupState, value: string)
    {
        if Utf8.contains(value, '!'_u8)
        {
            applyDeclarations(state, value, important: false)
            return
        }

        // Cache repeated styles with enough declarations to benefit from a saved scan.
        if value.count < 32 or value.count > 1024
        {
            applyDeclarations(state, value, important: false)
            return
        }

        if value != .lastInlineStyle
        {
            .lastInlineStyle  = .sourceView(value)
            .inlineCacheReady = false
        }

        if not .inlineCacheReady and value.buffer == .lastInlineStyle.buffer
        {
            applyDeclarations(state, value, important: false)
            return
        }

        // A second authored attribute uses the same declaration list.
        if not .inlineCacheReady
        {
            .inlineDeclarations.clear()
            var cursor = 0_u64
            while cursor < value.count
            {
                let declaration = nextStyleDeclaration(value, ref cursor)
                if declaration.name.count
                {
                    .inlineDeclarations.add(declaration)
                }
            }

            .inlineCacheReady = true
        }

        for ref declaration in .inlineDeclarations
        {
            applyStyleProperty(state, declaration.name, declaration.value)
        }
    }

    mtd applyStyles(elementName: string, geo: *AttributeMap, state: *GroupState)
    {
        if not .styles.rules.count
        {
            .finishStyles(geo, state, isImportant: false)
            return
        }

        if not .styles.hasParts
        {
            .styles.apply(elementName, geo, state)
            .finishStyles(geo, state, isImportant: false)
            return
        }

        .matchStyles(elementName)
        .styles.applyMatches(state, important: false)
        .finishStyles(geo, state, isImportant: .styles.hasImportant)
    }

    // Finds the rules that apply to an element of a sheet with `hasParts`.
    mtd matchStyles(elementName: string)
    {
        .styles.classMatches.clear()
        if .styles.hasParts
        {
            if let element = .styles.findElement(.text, elementName)
            {
                .styles.match(element)
            }
        }
    }

    // The value of a property that is not part of the state, after the rules and the `style` attribute.
    mtd cascadedValue(authored: string, property: string, style: string)->string
    {
        var result = authored
        for important in [false, true]
        {
            if .styles.layers.count
            {
                .styles.orderMatches(important)
            }

            for index in .styles.classMatches
            {
                let rule = ref .styles.rules[index]
                for i in rule.first until rule.first + rule.count
                {
                    let declaration = ref .styles.declarations[i]
                    if declaration.isImportant == important and
                       declaration.value.count and
                       not Latin1.compare(declaration.name, property, ignoreCase: true)
                    {
                        result = declaration.value
                    }
                }
            }

            var cursor = 0_u64
            while cursor < style.count
            {
                let declaration = nextStyleDeclaration(style, ref cursor)
                if declaration.isImportant == important and
                   declaration.value.count and
                   not Latin1.compare(declaration.name, property, ignoreCase: true)
                {
                    result = declaration.value
                }
            }
        }

        return result
    }

    mtd finishStyles(geo: *AttributeMap, state: *GroupState, isImportant: bool)
    {
        let inlineStyle = geo.tryFind(.Style)
        if inlineStyle
        {
            .applyInlineStyle(state, inlineStyle.value)
        }

        if isImportant
        {
            .styles.applyMatches(state, important: true)
        }

        if inlineStyle and Utf8.contains(inlineStyle.value, '!'_u8)
        {
            applyDeclarations(state, inlineStyle.value, important: true)
        }

        // Children inherit the computed spacing length, even if they change the font size.
        if state.letterSpacing.relativeToFont
        {
            state.letterSpacing = {value: state.letterSpacing.value * state.fontSize}
        }

        if state.wordSpacing.relativeToFont
        {
            state.wordSpacing = {value: state.wordSpacing.value * state.fontSize}
        }
    }

    mtd applyTransform(state: *GroupState, value: string)
    {
        // Simple translations and scales are cheap to parse. Cache longer lists while
        // successive elements reuse them, with a short pause if their values keep changing.
        if value.count < 24 or value.count > 1024
        {
            state.transform = composeTransformList(value, state.transform)
            return
        }

        if .transformCooldown
        {
            .transformCooldown -= 1
            state.transform    = composeTransformList(value, state.transform)
            return
        }

        if value == .lastTransform and
           Memory.compare(ref state.transform, ref .lastTransformParent, #sizeof(Math.Transform2)) == 0
        {
            state.transform  = .lastTransformResult
            .transformMisses = 0
            return
        }

        .lastTransform       = .sourceView(value)
        .lastTransformParent = state.transform
        state.transform      = composeTransformList(value, state.transform)
        .lastTransformResult = state.transform
        .transformMisses     += 1
        if .transformMisses == 4
        {
            .transformCooldown = 16
            .transformMisses   = 0
        }
    }

    // Applies presentation attributes and collects slices of the remaining supported attributes.
    // Each nesting level reuses its map for siblings.
    mtd scanAttributes(state: *GroupState, geo: *AttributeMap)->struct { selfClosed: bool }
    {
        geo.clear()

        var result: #returntype
        let len = (.text).count
        while .pos < len
        {
            while .pos < len and (.text[.pos] == ' ' or .text[.pos] == '\t' or .text[.pos] == '\n' or .text[.pos] == '\r')
            {
                .pos += 1
            }

            if .pos >= len
            {
                break
            }

            if .text[.pos] == '/'
            {
                result.selfClosed = true
                .pos += 1
                continue
            }

            if .text[.pos] == '>'
            {
                .pos += 1
                break
            }

            let nameStart = .pos
            while .pos < len
            {
                let c = .text[.pos]
                if c == '=' or c == '>' or c == '/' or c == ' ' or c == '\t' or c == '\n' or c == '\r'
                {
                    break
                }

                .pos += 1
            }

            let name = .text[nameStart until .pos]

            while .pos < len and .text[.pos] != '=' and .text[.pos] != '>' and .text[.pos] != '/'
            {
                .pos += 1
            }

            if .pos >= len or .text[.pos] != '='
            {
                continue
            }

            .pos += 1

            while .pos < len and .text[.pos] != '"' and .text[.pos] != '\''
            {
                .pos += 1
            }

            if .pos >= len
            {
                break
            }

            let quote = .text[.pos]
            .pos += 1
            let valueStart = .pos
            .skipUntil(quote)
            let value = .text[valueStart until .pos]
            .pos += 1

            let kind = attributeKind(name)
            switch kind
            {
            case .Unknown:   applyStyleProperty(state, name, value)
            case .Transform: .applyTransform(state, value)
            default:         geo.add(kind, value)
            }
        }

        return result
    }

    mtd geoNumber(geo: *const AttributeMap, kind: AttributeKind, defaultValue = 0.0_f32)->f32
    {
        let here = geo.tryFind(kind)
        if not here
        {
            return defaultValue
        }

        var pos = 0_u64
        return scanNumber(here.value, ref pos)
    }

    mtd geoLength(geo: *const AttributeMap, kind: AttributeKind, defaultValue: SvgLength)->SvgLength
    {
        let here = geo.tryFind(kind)
        if not here
        {
            return defaultValue
        }

        return parseLength(here.value, defaultValue)
    }

    mtd accumulatePathLength(shape: *Shape, length: *f32)
    {
        if shape.deferred == .Rect or shape.deferred == .Line
        {
            let primitive = ref .drawing.primitives[shape.geometry - 1]
            let first     = primitive.first
            let last      = primitive.second
            let size      = last - first
            if shape.deferred == .Line
            {
                if Math.abs(size.x) >= 0.0001 or Math.abs(size.y) >= 0.0001
                {
                    deref length += first.distanceTo(last)
                }

                return
            }

            // These edges survive flattening. Add them in contour order so the
            // rounding of a group with many paths stays the same.
            if size.isFinite() and size.x >= 0.0001 and size.y >= 0.0001
            {
                let horizontal = first.distanceTo(Vector2{last.x, first.y})
                let vertical   = first.distanceTo(Vector2{first.x, last.y})
                deref length += horizontal
                deref length += vertical
                deref length += horizontal
                deref length += vertical
                return
            }
        }

        let paths = .drawing.materializeShape(shape)
        paths.flatten(.Normal)
        for ref owner in paths.paths
        {
            let path       = owner.get()
            let pointCount = path.polygon.points.count
            for j in 1 until pointCount
            {
                deref length += path.polygon.points[j - 1].distanceTo(path.polygon.points[j])
            }

            if path.isClosed and pointCount > 1
            {
                deref length += path.polygon.points[pointCount - 1].distanceTo(path.polygon.points[0])
            }
        }
    }

    mtd applyPathLength(first, count: u64, authoredLength, geometryScale: f32)
    {
        if authoredLength <= 0 or Math.abs(geometryScale) <= 0.000001
        {
            return
        }

        // The calibrated length only affects a stroke's dash pattern and offset.
        var calibrateStroke = false
        for i in count
        {
            let stroke = .drawing.strokeFor(ref .drawing.shapes[first + i])
            if .definitionStyles.contains(first + i) or (stroke and (stroke.pattern.count or stroke.offset != 0))
            {
                calibrateStroke = true
                break
            }
        }

        if not calibrateStroke
        {
            // Keep the original tolerance for curves before a draft-quality paint.
            for i in count
            {
                let shape = ref .drawing.shapes[first + i]
                if shape.deferred == .Rect or shape.deferred == .Line
                {
                    continue
                }

                let paths = .drawing.materializeShape(shape)
                for ref owner in paths.paths where owner.get().hasCurves()
                {
                    let path = owner.getMutable()
                    path.flatten(.Normal)
                }
            }

            return
        }

        var actualLength: f32
        for i in count
        {
            .accumulatePathLength(ref .drawing.shapes[first + i], ref actualLength)
        }

        if actualLength <= 0
        {
            return
        }

        let scale = actualLength / (authoredLength * Math.abs(geometryScale))
        for i in count
        {
            let shape  = ref .drawing.shapes[first + i]
            let stroke = .drawing.strokeFor(shape)
            if stroke and not stroke.sharedStyle
            {
                .scaleDashValues(stroke, scale)
                stroke.offset *= scale
            }

            if let style = .definitionStyles.tryFind(first + i)
            {
                style.value.dashScale *= scale
            }
        }
    }

    mtd parseGradientStops(gradient: *Gradient) fail
    {
        let len = (.text).count
        var geo: AttributeMap
        while .pos < len
        {
            .skipUntil('<')
            if .pos >= len
            {
                return
            }

            .pos += 1
            if .pos >= len
            {
                return
            }

            if .text[.pos] == '/'
            {
                .skipUntil('>')
                .pos += 1
                return
            }

            if .text[.pos] == '?' or .text[.pos] == '!'
            {
                .skipMarkupDeclaration()
                continue
            }

            let nameStart = .pos
            while .pos < len and
                  .text[.pos] != ' ' and
                  .text[.pos] != '>' and
                  .text[.pos] != '/' and
                  .text[.pos] != '\t' and
                  .text[.pos] != '\n' and
                  .text[.pos] != '\r'
            {
                .pos += 1
            }

            let name = .text[nameStart until .pos]

            var state: GroupState
            let {selfClosed} = .scanAttributes(ref state, ref geo)
            if name == "stop"
            {
                var offset     = SvgLength{}
                let offsetAttr = geo.tryFind(.Offset)
                if offsetAttr
                {
                    offset = parseLength(offsetAttr.value)
                }

                var color       = Color.fromArgb(Argb.Black)
                let colorAttr   = geo.tryFind(.StopColor)
                let opacityAttr = geo.tryFind(.StopOpacity)
                let styleAttr   = geo.tryFind(.Style)
                let style       = styleAttr ? styleAttr.value : ""
                .matchStyles(name)
                let colorValue = .cascadedValue(colorAttr ? colorAttr.value : "", "stop-color", style)
                if colorValue.count
                {
                    color = parseColor(colorValue).color
                }

                var opacity      = 1.0_f32
                let opacityValue = .cascadedValue(opacityAttr ? opacityAttr.value : "", "stop-opacity", style)
                if opacityValue.count
                {
                    opacity = Math.saturate(parseLength(opacityValue, {1, false}).value)
                }

                color.a = cast(u8, Math.round(cast(f32, color.a) * opacity))
                var normalizedOffset = Math.saturate(offset.value)
                if not gradient.stops.isEmpty()
                {
                    normalizedOffset = Math.max(normalizedOffset, gradient.stops.back().offset)
                }

                gradient.stops.add(GradientStop{normalizedOffset, color})
            }

            if not selfClosed
            {
                try .parseGradientStops(gradient)
            }
        }
    }

    mtd parseGradient(kind: GradientKind, geo: *AttributeMap, selfClosed: bool) fail
    {
        var gradient: Gradient

        // The reference is kept rather than followed: a document may name a gradient defined
        // further down, and only the finished document knows every identifier.
        var href = geo.tryFind(.Href)
        if not href
        {
            href = geo.tryFind(.XlinkHref)
        }

        if href
        {
            var baseId = href.value
            if baseId.count and baseId[0] == '#'
            {
                baseId = baseId[1 until baseId.count]
            }

            gradient.href = .sourceView(baseId)
        }

        gradient.kind = kind
        switch kind
        {
        case .Linear:
            gradient.x1 = .geoLength(geo, .X1, gradient.x1)
            gradient.y1 = .geoLength(geo, .Y1, gradient.y1)
            gradient.x2 = .geoLength(geo, .X2, gradient.x2)
            gradient.y2 = .geoLength(geo, .Y2, gradient.y2)

            gradient.specified.x1 = geo.tryFind(.X1) != null
            gradient.specified.y1 = geo.tryFind(.Y1) != null
            gradient.specified.x2 = geo.tryFind(.X2) != null
            gradient.specified.y2 = geo.tryFind(.Y2) != null

        case .Radial:
            gradient.cx = .geoLength(geo, .Cx, gradient.cx)
            gradient.cy = .geoLength(geo, .Cy, gradient.cy)
            gradient.r  = .geoLength(geo, .R, gradient.r)
            gradient.fx = .geoLength(geo, .Fx, gradient.cx)
            gradient.fy = .geoLength(geo, .Fy, gradient.cy)
            gradient.fr = .geoLength(geo, .Fr, gradient.fr)

            gradient.specified.cx = geo.tryFind(.Cx) != null
            gradient.specified.cy = geo.tryFind(.Cy) != null
            gradient.specified.r  = geo.tryFind(.R) != null
            gradient.specified.fx = geo.tryFind(.Fx) != null
            gradient.specified.fy = geo.tryFind(.Fy) != null
            gradient.specified.fr = geo.tryFind(.Fr) != null
        }

        let units = geo.tryFind(.GradientUnits)
        if units
        {
            gradient.userSpace       = units.value == "userSpaceOnUse"
            gradient.specified.units = true
        }

        let spread = geo.tryFind(.SpreadMethod)
        if spread
        {
            switch spread.value
            {
            case "repeat":  gradient.spread = .Repeat
            case "reflect": gradient.spread = .Mirror
            default:        gradient.spread = .Clamp
            }

            gradient.specified.spread = true
        }

        let transform = geo.tryFind(.GradientTransform)
        if transform
        {
            gradient.transform = composeTransformList(transform.value, Math.Transform2.Identity)
            gradient.specified.transform = true
        }

        if not selfClosed
        {
            gradient.stops.clear()
            try .parseGradientStops(ref gradient)
            gradient.specified.stops = not gradient.stops.isEmpty()
        }

        let id = geo.tryFind(.Id)
        if id
        {
            .gradients.add(.sourceView(id.value), #move gradient)
        }
    }

    mtd decodeRasterPreview(fileName: string, encoded: [..] const u8)->Image fail
    {
        var reader  = try ImageReader.decode(fileName, encoded, {useDisplayColors: true, maxInputBytes: .options.maxImageBytes})
        var preview = try reader.readPreview(0, .options.rasterPreviewMaxSide)
        return #move preview.image
    }

    mtd loadRasterPreview(fileName: string)->Image fail
    {
        var reader  = try ImageReader.load(fileName, {useDisplayColors: true, maxInputBytes: .options.maxImageBytes})
        var preview = try reader.readPreview(0, .options.rasterPreviewMaxSide)
        return #move preview.image
    }

    mtd decodeRasterPreviewDataUri(uri: string)->Image fail
    {
        if not Utf8.startsWith(uri, "data:image/", .Latin1NoCase)
        {
            fail UnsupportedFormatError{"not an image data URI"}
        }

        let marker = Utf8.indexOf(uri, ";base64,")
        if marker == Swag.U64.Max
        {
            fail UnsupportedFormatError{"data URI images must use base64 encoding"}
        }

        var mediaType = uri[11 until marker]
        let semicolon = Utf8.indexOf(mediaType, ';'_rune)
        if semicolon != Swag.U64.Max
        {
            mediaType = mediaType[0 until semicolon]
        }

        var extension = String.from(mediaType).toLower()
        switch extension.toString()
        {
        case "jpeg": extension = "jpg"
        case "x-icon", "vnd.microsoft.icon": extension = "ico"
        }

        let fileName = #move Format.toString("embedded.%", extension.toString())
        let bytes    = #move try Base64.decode(uri[marker + 8 to], .options.maxImageBytes)
        return try .decodeRasterPreview(fileName.toString(), bytes.toSlice())
    }

    mtd loadRaster(href: string)->u64 fail
    {
        let index = .drawing.rasterImages.count
        if Utf8.startsWith(href, "data:")
        {
            // Check the Base64 byte limit before hashing or decoding the URI.
            if (href.count / 4) * 3 > .options.maxImageBytes
            {
                fail Swag.SystemError{"embedded SVG image exceeds the configured byte limit"}
            }

            // Compare from the end so a changed tail does not scan a common bitmap
            // payload before the hash table would scan it again.
            let previous = .lastEmbeddedHref
            if href.count == previous.count
            {
                let tail = href.count - Math.min(href.count, 64_u64)
                if href[tail to ] == previous[tail to ] and (not tail or href[until tail] == previous[until tail])
                {
                    return .lastEmbeddedIndex
                }
            }

            let key   = .sourceView(href)
            let entry = .embeddedImages.findOrAdd(key)
            if not entry.value
            {
                var raster: Image
                if .options.rasterPreviewMaxSide > 0
                {
                    raster = #move try .decodeRasterPreviewDataUri(href)
                }
                else
                {
                    raster = #move try Image.fromDataUri(href, {useDisplayColors: true})
                }

                .storeRaster(#move raster)
                entry.value = index + 1
            }

            .lastEmbeddedHref  = key
            .lastEmbeddedIndex = entry.value - 1
            return .lastEmbeddedIndex
        }

        if (.options.externalResourceRoot).count == 0
        {
            fail Swag.SystemError{"external SVG image references are disabled"}
        }

        if Path.isRooted(href)
        {
            fail Swag.SystemError{"absolute SVG image references are not allowed"}
        }

        let combined = Path.combine(.options.externalResourceRoot, href)
        let fullPath = try Path.absolute(combined.toString())
        if not Env.isInsideDirectory(.options.externalResourceRoot, fullPath.toString())
        {
            fail Swag.SystemError{"SVG image reference escapes its configured resource root"}
        }

        let info = try File.info(fullPath.toString())
        if info.size > .options.maxImageBytes
        {
            fail Swag.SystemError{"external SVG image exceeds the configured byte limit"}
        }

        if info.size <= MaxCachedRasterBytes
        {
            let key    = .sourceView(href)
            let cached = .externalImages.tryFind(key)
            if (cached or .externalImages.count < MaxCachedRasterFiles) and Image.canLoad(fullPath.toString())
            {
                var file     = try File.MappedFile.open(fullPath.toString())
                let fileSize = try file.size()
                if fileSize <= MaxCachedRasterBytes
                {
                    let region  = try file.mapAll()
                    let encoded = region.bytes()

                    // Check the contents of the current file before reusing earlier pixels.
                    if cached and
                       encoded.count == cached.value.encoded.count and
                       not Memory.compare(encoded.buffer, cached.value.encoded.storage(), encoded.count)
                    {
                        return cached.value.index
                    }

                    var raster: Image
                    if .options.rasterPreviewMaxSide > 0
                    {
                        raster = #move try .decodeRasterPreview(fullPath.toString(), encoded)
                    }
                    else
                    {
                        raster = #move try Image.decode(fullPath.toString(), encoded, {useDisplayColors: true})
                    }

                    .storeRaster(#move raster)
                    let entry = .externalImages.findOrAdd(key)
                    entry.value.index = index
                    entry.value.encoded.clear()
                    entry.value.encoded.add(encoded)
                    return index
                }
            }
        }

        var raster: Image
        if .options.rasterPreviewMaxSide > 0
        {
            raster = #move try .loadRasterPreview(fullPath.toString())
        }
        else
        {
            raster = #move try Image.load(fullPath.toString(), {useDisplayColors: true})
        }

        .storeRaster(#move raster)
        return index
    }

    // Keeps a picture for painting. The painter filters straight colors, so a transparent pixel takes the color of an
    // opaque neighbor: whatever color the file gives it would show as a rim around an enlarged picture.
    mtd storeRaster(image: #move Image)
    {
        let order = image.pixelFormat
        if (order == .BGRA8 or order == .RGBA8) and image.alphaMode == .Straight
        {
            let width  = cast(u64, image.width)
            let height = cast(u64, image.height)
            let stride = cast(u64, image.rowStride)
            let pixels = image.pixels.storage()
            for y in height
            {
                let row = pixels + y * stride
                for x in width where row[x * 4 + 3] == 0
                {
                    let pixel = row + x * 4
                    if x and row[x * 4 - 1] != 0
                    {
                        Memory.copy(pixel, pixel - 4, 3)
                    }
                    else if x + 1 < width and pixel[7] != 0
                    {
                        Memory.copy(pixel, pixel + 4, 3)
                    }
                    else
                    {
                        // The rows below and above, with their diagonals.
                        for offset in 6
                        {
                            let column  = cast(s64, x) + offset % 3 - 1
                            let isBelow = offset < 3
                            if column < 0 or
                               column >= cast(s64, width) or
                               (isBelow ? y == 0 : y + 1 == height)
                            {
                                continue
                            }

                            let other = (isBelow ? row - stride : row + stride) + cast(u64, column) * 4
                            if other[3] != 0
                            {
                                Memory.copy(pixel, other, 3)
                                break
                            }
                        }
                    }
                }
            }
        }

        .drawing.rasterImages.add(#move image)
    }

    mtd loadResolvedRaster(href: string)->u64 fail
    {
        let key   = .sourceView(href)
        let found = .embeddedImages.tryFind(key)
        if found
        {
            return found.value - 1
        }

        let index = .drawing.rasterImages.count
        var image = try .rasterResolver!(href)
        .storeRaster(#move image)
        .embeddedImages.add(key, index + 1)
        return index
    }

    mtd emitImage(state: *GroupState, geo: *AttributeMap) fail
    {
        if not state.isDisplayed or not state.isVisible
        {
            return
        }

        var href = geo.tryFind(.Href)
        if not href
        {
            href = geo.tryFind(.XlinkHref)
        }

        if not href
        {
            return
        }

        let width  = .geoNumber(geo, .Width)
        let height = .geoNumber(geo, .Height)
        if width <= 0 or height <= 0
        {
            return
        }

        if state.inDefs
        {
            .omissions += 1
            return
        }

        if not .rasterLoader
        {
            fail Swag.SystemError{"raster images are not allowed in a vector SVG"}
        }

        let index = .drawing.images.count
        let item  = .drawing.images.emplaceInitAddress()
        item.rasterIndex = try .rasterLoader(me, href.value)

        // The rectangle stays in user units and carries its transform, so a mirrored or turned
        // picture is painted through the same matrix as its siblings instead of being
        // flattened into an upright rectangle.
        let viewport  = Rectangle{.geoNumber(geo, .X), .geoNumber(geo, .Y), width, height}
        let aspect    = geo.tryFind(.PreserveAspectRatio)
        let placement = rasterPlacement(viewport, ref .drawing.rasterImages[item.rasterIndex], aspect ? aspect.value : "")
        item.rect      = placement.rect
        item.paintRect = placement.paintRect
        item.transform = state.transform
        item.opacity   = state.opacity
        .drawing.items.add(DrawingItem{kind: .Image, index: index})
    }

    // Loads, once per document, the typeface a family class resolves to.
    //
    // A machine that does not carry the configured serif or monospace file still has to
    // draw the text, so a family that cannot be loaded falls back to the default face
    // instead of failing the document; only a document with no usable face at all fails.
    mtd typeFaceFor(kind: FontFamilyKind)->*const TypeFace fail
    {
        let slot = cast(u64, kind)
        if .typeFaces[slot]
        {
            return unwrap .typeFaces[slot]
        }

        var fileName = .options.fontFileName
        switch kind
        {
        case .Sans:  break
        case .Serif: fileName = .options.serifFontFileName
        case .Mono:  fileName = .options.monoFontFileName
        }

        if fileName.count == 0 or not TypeFace.exists(fileName)
        {
            fileName = .options.fontFileName
        }

        if fileName.count == 0
        {
            fail Swag.SystemError{"SVG text requires a configured font file"}
        }

        let face = try TypeFace.load(fileName)
        .typeFaces[slot] = face
        return face
    }

    // The face of the document that draws a text, unless a family that stands before it in the list is a common one.
    mtd embeddedFace(state: *const GroupState, text: string)->Svg.FontChoice
    {
        let faces = ref .styles.fontFaces
        if faces.faces.isEmpty()
        {
            return {}
        }

        // The first character that is not a space decides between the faces that share a family by script.
        let {c: letter} = Utf8.decodeRune(cast([..] const u8, Latin1.trim(text)))

        var start = 0_u64
        while start < state.fontFamilies.count
        {
            let end    = styleBlockEnd(state.fontFamilies, start, ",")
            let family = state.fontFamilies[start until end]
            let choice = faces.choose(unquotedName(family), state.fontWeight, state.forceItalic, letter)
            if choice.typeFace or parseFontFamily(family).matched
            {
                return choice
            }

            start = end + 1
        }

        return {}
    }

    mtd addTextRun(text: #move String, state: *const GroupState, geo: *AttributeMap, block: *SvgText, first: bool) fail
    {
        if text.isEmpty()
        {
            return
        }

        // Spaces collapse across elements, and the text element starts without one.
        if first or .spaceBeforeText
        {
            if text[0] == ' '
            {
                text.remove(0, 1)
            }

            if not first and not geo.tryFind(.X)
            {
                block.runs.backPtr().text += ' '
            }
        }

        let embedded = .embeddedFace(state, text.toString())
        let typeFace = embedded.typeFace ? embedded.typeFace : try .typeFaceFor(state.fontFamily)

        let x   = geo.tryFind(.X)
        let y   = geo.tryFind(.Y)
        let dx  = .geoNumber(geo, .Dx)
        let dy  = .geoNumber(geo, .Dy)
        let run = block.runs.emplaceInitAddress()
        run.text     = #move text
        run.typeFace = typeFace
        run.hasX     = first or x != null
        run.hasY     = first or y != null
        let anchor = mapPoint(state, x ? .geoNumber(geo, .X) : 0, y ? .geoNumber(geo, .Y) : 0)
        let offset = state.transform.transformVector(Vector2{dx, dy})
        run.x  = anchor.x
        run.y  = anchor.y
        run.dx = offset.x
        run.dy = offset.y
        let scale = state.transform.axisScale()
        run.fontSize      = state.fontSize * scale.y
        run.letterSpacing = state.letterSpacing.value * scale.x
        run.wordSpacing   = state.wordSpacing.value * scale.x
        run.rotation      = transformRotation(state.transform)
        run.color         = state.fillUsesCurrentColor ? state.currentColor : state.fillColor
        run.opacity       = state.fillOpacity * state.opacity
        run.anchor        = state.textAnchor
        if .currentTextPath
        {
            run.path       = .currentTextPath
            run.startsPath = block.runs.count == 1 or block.runs[block.runs.count - 2].path != run.path
            run.x          = x ? .geoNumber(geo, .X) * scale.x : 0
            run.dx         = dx * scale.x
            run.dy         = dy * scale.y
        }

        run.forceBold   = embedded.typeFace ? embedded.bold : state.forceBold
        run.forceItalic = embedded.typeFace ? embedded.italic : state.forceItalic
    }

    mtd setTextLength(run: *SvgTextRun, state: *const GroupState, geo: *AttributeMap)
    {
        if let authored = geo.tryFind(.TextLength)
        {
            let length = parseImageLength(authored.value) * state.transform.axisScale().x
            if length > 0 and Math.isFinite(length)
            {
                let adjust = geo.tryFind(.LengthAdjust)
                run.textLength    = length
                run.stretchGlyphs = adjust and Latin1.trim(adjust.value) == "spacingAndGlyphs"
            }
        }
    }

    // Normalizes a text run across XML nodes, interpreting references only in ordinary text.
    // A space at the end of the content waits in `pendingTextSpace` for the next character of the text element.
    mtd readTextContent(state: *const GroupState)->struct {text: String, hasContent: bool} fail
    {
        const CDataStart = "![CDATA["
        const CDataEnd   = "]]>"
        var result: #returntype
        let drawable     = state.isDisplayed and state.isVisible and state.hasFill
        let len          = (.text).count
        var pendingSpace = false
        for
        {
            let start = .pos
            .skipUntil('<')
            let end = .pos
            if end > start
            {
                result.hasContent = true
                if drawable
                {
                    appendNormalizedText(.text[start until end], ref result.text, ref pendingSpace, decodeReferences: true)
                }
            }

            if end + 1 >= len or (.text[end + 1] != '!' and .text[end + 1] != '?')
            {
                .keepTextSpace(ref result.text, pendingSpace)
                return result
            }

            .pos += 1
            if .skipCommentOrInstruction()
            {
                continue
            }

            if not Utf8.startsWith(.text[.pos to], CDataStart)
            {
                .pos = end
                .keepTextSpace(ref result.text, pendingSpace)
                return result
            }

            let literalStart = .pos + CDataStart.count
            let literalEnd   = Utf8.indexOf(.text, CDataEnd, literalStart)
            if literalEnd == Swag.U64.Max
            {
                fail Errors.InvalidFormatError{}
            }

            .pos = literalEnd + CDataEnd.count
            if literalEnd > literalStart
            {
                result.hasContent = true
                if drawable
                {
                    appendNormalizedText(.text[literalStart until literalEnd], ref result.text, ref pendingSpace, decodeReferences: false)
                }
            }
        }
    }

    // A space between two elements belongs to the first one, and spaces around it collapse into it.
    mtd keepTextSpace(text: *String, endsWithSpace: bool)
    {
        if text.isEmpty()
        {
            .pendingTextSpace = .pendingTextSpace or endsWithSpace
        }
        else
        {
            .spaceBeforeText  = .pendingTextSpace
            .pendingTextSpace = endsWithSpace
        }
    }

    mtd parseText(state: GroupState, geo: *AttributeMap, selfClosed: bool) fail
    {
        if selfClosed
        {
            return
        }

        if state.inDefs
        {
            .omissions += 1
            try .skipContent()
            return
        }

        .pendingTextSpace = false
        var block: SvgText
        try .parseTextNodes(ref state, geo, ref block)

        // An ancestor's requested length covers all its runs as a unit.
        if block.runs.count == 1 and not block.runs[0].textLength
        {
            .setTextLength(block.runs.backPtr(), ref state, geo)
        }

        if block.runs.count
        {
            let index = .drawing.texts.count
            .drawing.texts.add(#move block)
            .drawing.items.add(DrawingItem{kind: .Text, index: index})
        }
    }

    // Reads the runs of a `text` or a `textPath` element, up to the end of the element.
    mtd parseTextNodes(state: *GroupState, geo: *AttributeMap, block: *SvgText) fail
    {
        let len = (.text).count
        var childGeo:        AttributeMap
        var continuationGeo: AttributeMap
        while .pos < len
        {
            var content = try .readTextContent(state)
            if content.hasContent
            {
                // Later direct text continues from the preceding glyph.
                let first  = block.runs.isEmpty()
                let runGeo = first ? geo : ref continuationGeo
                try .addTextRun(#move content.text, state, runGeo, block, first)
            }

            if .pos >= len
            {
                break
            }

            .pos += 1
            if .pos < len and .text[.pos] == '/'
            {
                .skipUntil('>')
                .pos += 1
                break
            }

            let nameStart = .pos
            while .pos < len and
                  .text[.pos] != ' ' and
                  .text[.pos] != '>' and
                  .text[.pos] != '/' and
                  .text[.pos] != '\t' and
                  .text[.pos] != '\n' and
                  .text[.pos] != '\r'
            {
                .pos += 1
            }

            let name = .text[nameStart until .pos]

            var childState = deref state
            childState.opacity = 1
            let {selfClosed: childClosed} = .scanAttributes(ref childState, ref childGeo)
            if childClosed
            {
                continue
            }

            .applyStyles(name, ref childGeo, ref childState)
            childState.opacity *= state.opacity
            if name == "textPath" and not .currentTextPath
            {
                inheritTextPosition(ref childGeo, geo, block)
                let href  = childGeo.tryFind(.Href) orelse childGeo.tryFind(.XlinkHref)
                let start = .geoLength(ref childGeo, .StartOffset, {})
                .textPaths.add({.sourceView(href ? fragmentName(href.value) : ""), start, childState.transform})
                .currentTextPath = .textPaths.count
                defer .currentTextPath = 0
                .openElements += 1
                try .parseTextNodes(ref childState, ref childGeo, block)
                .openElements -= 1
                continue
            }

            if name != "tspan"
            {
                .openElements += 1
                try .parseContent(childState)
                .openElements -= 1
                continue
            }

            var childText = try .readTextContent(ref childState)
            let first     = block.runs.isEmpty()
            if not childText.text.isEmpty()
            {
                inheritTextPosition(ref childGeo, geo, block)
                try .addTextRun(#move childText.text, ref childState, ref childGeo, block, first)
                .setTextLength(block.runs.backPtr(), ref childState, ref childGeo)
            }

            .skipUntil('>')
            .pos += 1
        }
    }

    // Finds the paths that texts follow and measures them.
    mtd resolveTextPaths()
    {
        struct NamedPath
        {
            points:  Array!{Vector2}
            lengths: Array!{f32}
            scale:   f32 = 1     // Authored units of length to user units.
        }

        const PointLimit = 4_000_000_u64
        let firstPath = .drawing.textPaths.count
        if firstPath == .textPaths.count
        {
            return
        }

        var paths: HashTable!{string, NamedPath}
        for ref reference in .textPaths.toSlice()[firstPath to] where reference.name.count
        {
            paths.add(reference.name, {})
        }

        .pos = 0
        while .pos < (.text).count
        {
            .skipUntil('<')
            .pos += 1
            if .pos >= (.text).count
            {
                break
            }

            if .text[.pos] == '?' or .text[.pos] == '!'
            {
                .skipMarkupDeclaration()
                continue
            }

            if not Utf8.startsWith(.text[.pos to], "path") or
               .pos + 4 >= (.text).count or
               not isMarkupSpace(.text[.pos + 4])
            {
                continue
            }

            .pos += 4
            var id, data, length: string = ""
            var state: GroupState
            for
            {
                let attribute = nextAttribute(.text, ref .pos)
                if attribute.isLast
                {
                    break
                }

                switch attribute.name
                {
                case "id":         id = attribute.value
                case "d":          data = attribute.value
                case "pathLength": length = attribute.value
                case "transform":  .applyTransform(ref state, attribute.value)
                }
            }

            // The first element of a name is the one that a reference finds.
            let path = paths.tryFind(id)
            if not path or path.value.points.count or not data.count
            {
                continue
            }

            var segments: u64
            var list = readPathData(data, ref state, null, false, ref segments)
            measureTextPath(ref list, ref path.value.points, ref path.value.lengths)
            var at       = 0_u64
            let authored = length.count ? scanNumber(length, ref at) : 0
            if authored > 0 and path.value.lengths.count
            {
                path.value.scale = path.value.lengths.back() / authored
            }
        }

        var pointsLeft = PointLimit
        for ref reference in .textPaths.toSlice()[firstPath to]
        {
            let path = paths.tryFind(reference.name)
            let text = .drawing.textPaths.emplaceInitAddress()
            if not path or path.value.points.count < 2 or path.value.points.count > pointsLeft
            {
                continue
            }

            pointsLeft -= path.value.points.count
            let scale = transformScale(reference.transform)
            for point, index in path.value.points
            {
                text.points.add(reference.transform.transformPoint(point))
                text.lengths.add(path.value.lengths[index] * scale)
            }

            text.offset = reference.start.isPercent ? reference.start.value * text.length() : reference.start.value * scale * path.value.scale
        }
    }

    mtd parsePattern(state: *const GroupState, geo: *AttributeMap, selfClosed: bool) fail
    {
        var pattern: PatternDefinition
        pattern.state        = definitionState(state)
        pattern.attributes   = deref geo
        pattern.openElements = .openElements
        pattern.pos          = .pos
        if not selfClosed
        {
            pattern.hasContent = .holdsElement()

            // Reading the content here registers the definitions inside it.
            try .parseContent(pattern.state)
        }

        // The content is read again once a shape shows it.
        pattern.state.inDefs = false
        let id = geo.tryFind(.Id)
        if id and not .patterns.tryFind(id.value)
        {
            .patterns.add(.sourceView(id.value), #move pattern)
        }
    }

    // Reports whether an element starts before the next end tag.
    mtd holdsElement()->bool
    {
        let start = .pos
        defer .pos = start
        for
        {
            .skipUntil('<')
            .pos += 1
            if .pos >= (.text).count
            {
                return false
            }

            let next = .text[.pos]
            if next != '!' and next != '?'
            {
                return next != '/'
            }

            .skipMarkupDeclaration()
        }
    }

    mtd parseFilter(geo: *AttributeMap, selfClosed: bool) fail
    {
        var filter: SvgFilter
        var names:  HashTable!{u64, s32}
        var supported = true
        filter.x      = .geoLength(geo, .X, {-0.1, true})
        filter.y      = .geoLength(geo, .Y, {-0.1, true})
        filter.width  = .geoLength(geo, .Width, {1.2, true})
        filter.height = .geoLength(geo, .Height, {1.2, true})
        while not selfClosed
        {
            let name = .nextFilterElement()
            if not name.count
            {
                break
            }

            var attrs: AttributeMap
            var state: GroupState
            let {selfClosed: childClosed} = .scanAttributes(ref state, ref attrs)

            var primitive: FilterPrimitive
            let previous = cast(s32, filter.primitives.count) - 1
            if let space = attrs.tryFind(.FilterColorSpace)
            {
                primitive.colorSpace = space.value == "sRGB" ? .Srgb : .Linear
            }

            primitive.first  = .filterInput(ref names, attrs.tryFind(.FilterIn), previous)
            primitive.second = .filterInput(ref names, attrs.tryFind(.FilterIn2), previous)
            if name == "feMerge"
            {
                supported = .readFilterMerge(ref filter, ref names, primitive, childClosed) and supported
            }
            else
            {
                supported = .readFilterPrimitive(ref filter, primitive, name, ref attrs) and supported
                if not childClosed
                {
                    .finishStyles(ref attrs, ref state, isImportant: false)
                    try .parseContent(state)
                }
            }

            let result = attrs.tryFind(.FilterResult)
            if result and result.value.count
            {
                names.add(.internReference(result.value), cast(s32, filter.primitives.count) - 1)
            }
        }

        let units      = geo.tryFind(.FilterUnits)
        let primitives = geo.tryFind(.PrimitiveUnits)
        let colorSpace = geo.tryFind(.FilterColorSpace)
        filter.userSpace = units != null and units.value == "userSpaceOnUse"
        supported        = supported and (not primitives or primitives.value == "userSpaceOnUse")
        for ref primitive in filter.primitives
        {
            supported = supported and
                        primitive.first != InvalidFilterInput and
                        (primitive.kind != .Composite or primitive.second != InvalidFilterInput)
            primitive.isLinear = primitive.colorSpace == .Unstated ? not colorSpace or colorSpace.value != "sRGB" :
                                 primitive.colorSpace == .Linear
        }

        filter.isUnsupported = not supported
        filter.finishGraph()

        let id = geo.tryFind(.Id)
        if id
        {
            .filters.add(.internReference(id.value), #move filter)
        }
    }

    // Moves to the attributes of the next element inside a filter, and returns its name. Passes the end of
    // the parent, and returns an empty name, when there is none.
    mtd nextFilterElement()->string
    {
        let len = (.text).count
        while .pos < len
        {
            .skipUntil('<')
            .pos += 1
            if .pos >= len
            {
                break
            }

            if .text[.pos] == '/'
            {
                .skipUntil('>')
                .pos += 1
                break
            }

            if .text[.pos] == '!' or .text[.pos] == '?'
            {
                .skipMarkupDeclaration()
                continue
            }

            let start = .pos
            while .pos < len and
                  not isMarkupSpace(.text[.pos]) and
                  .text[.pos] != '>' and
                  .text[.pos] != '/'
            {
                .pos += 1
            }

            return .text[start until .pos]
        }

        return ""
    }

    // Adds the layers of a `feMerge` element, each one over those before it.
    mtd readFilterMerge(filter: *SvgFilter, names: *HashTable!{u64, s32}, base: FilterPrimitive, selfClosed: bool)->bool
    {
        var layer = base
        var count = 0
        while not selfClosed
        {
            let name = .nextFilterElement()
            if not name.count
            {
                break
            }

            var attrs: AttributeMap
            var state: GroupState
            let {selfClosed: childClosed} = .scanAttributes(ref state, ref attrs)
            if not childClosed
            {
                .skipUntil('>')
                .pos += 1
            }

            if name != "feMergeNode"
            {
                return false
            }

            // The first layer is only a copy.
            layer.first = .filterInput(names, attrs.tryFind(.FilterIn), base.first)
            layer.kind  = count ? .Composite : .Offset
            if count
            {
                layer.second = cast(s32, filter.primitives.count) - 1
            }

            count += 1
            filter.primitives.add(layer)
        }

        if not count
        {
            layer.kind  = .Flood
            layer.color = Color.fromArgb(Argb.Zero)
            filter.primitives.add(layer)
        }

        return true
    }

    mtd filterInput(names: *HashTable!{u64, s32}, attribute: maybe *const AttributeValue, fallback: s32)->s32
    {
        if not attribute
        {
            return fallback
        }

        switch attribute.value
        {
        case "SourceGraphic":
            return SourceGraphicFilterInput

        case "SourceAlpha":
            return SourceAlphaFilterInput

        default:
            let named = names.tryFind(.internReference(attribute.value))
            return named ? named.value : InvalidFilterInput
        }
    }

    // Adds one primitive, or the few that give the same picture. Reports false for one that is not supported.
    mtd readFilterPrimitive(filter: *SvgFilter, base: FilterPrimitive, name: string, attrs: *const AttributeMap)->bool
    {
        var primitive = base
        switch name
        {
        case "feGaussianBlur":
            primitive.kind = .GaussianBlur
            .readFilterDeviation(ref primitive, attrs, 0)

        case "feOffset":
            primitive.kind = .Offset
            primitive.x    = .geoNumber(attrs, .Dx)
            primitive.y    = .geoNumber(attrs, .Dy)

        case "feDropShadow":

            // The color fills the blurred and moved shape, and the input covers it.
            var part = base
            part.kind = .GaussianBlur
            .readFilterDeviation(ref part, attrs, 2)
            filter.primitives.add(part)

            let next = cast(s32, filter.primitives.count)
            part.kind  = .Offset
            part.first = next - 1
            part.x     = .geoNumber(attrs, .Dx, 2)
            part.y     = .geoNumber(attrs, .Dy, 2)
            if not (Vector2{part.x, part.y}).isFinite() or not (Vector2{part.radius, part.radiusY}).isFinite()
            {
                return false
            }

            filter.primitives.add(part)

            part.kind  = .Flood
            part.color = .filterFloodColor(attrs)
            filter.primitives.add(part)

            part.kind      = .Composite
            part.composite = .In
            part.first     = next + 1
            part.second    = next
            filter.primitives.add(part)

            primitive.kind   = .Composite
            primitive.second = next + 2

        case "feFlood":
            primitive.kind  = .Flood
            primitive.color = .filterFloodColor(attrs)

        case "feBlend":
            primitive.kind = .Composite
            let mode = attrs.tryFind(.FilterMode)
            switch mode ? mode.value : "normal"
            {
            case "normal":   primitive.composite = .Over
            case "multiply": primitive.composite = .Multiply
            case "screen":   primitive.composite = .Screen
            case "darken":   primitive.composite = .Darken
            case "lighten":  primitive.composite = .Lighten
            default:         return false
            }

        case "feColorMatrix":
            primitive.kind = .ColorMatrix
            if not readFilterMatrix(ref primitive.matrix, attrs)
            {
                return false
            }

        case "feComposite":
            primitive.kind = .Composite
            let op = attrs.tryFind(.FilterOperator)
            switch op ? op.value : "over"
            {
            case "over":
                primitive.composite = .Over

            case "in":
                primitive.composite = .In

            case "out":
                primitive.composite = .Out

            case "atop":
                primitive.composite = .Atop

            case "xor":
                primitive.composite = .Xor

            case "arithmetic":
                primitive.composite    = .Arithmetic
                primitive.coefficients = {.geoNumber(attrs, .FilterK1), .geoNumber(attrs, .FilterK2),
                                          .geoNumber(attrs, .FilterK3), .geoNumber(attrs, .FilterK4)}

            default:
                return false
            }

        default:
            return false
        }

        filter.primitives.add(primitive)
        return Vector2{primitive.x, primitive.y}.isFinite() and
               Vector2{primitive.radius, primitive.radiusY}.isFinite() and
               Vector2{primitive.coefficients.x, primitive.coefficients.y}.isFinite() and
               Vector2{primitive.coefficients.z, primitive.coefficients.w}.isFinite()
    }

    mtd const readFilterDeviation(primitive: *FilterPrimitive, attrs: *const AttributeMap, initial: f32)
    {
        primitive.radius  = initial
        primitive.radiusY = initial
        if let deviation = attrs.tryFind(.StdDeviation)
        {
            var pos: u64
            primitive.radius = Math.max(scanNumber(deviation.value, ref pos), 0)
            let end = skipNumberSeparators(deviation.value, pos)
            primitive.radiusY = end < deviation.value.count ? Math.max(scanNumber(deviation.value, ref pos), 0) : primitive.radius
        }
    }

    // Reads the rows of a color matrix, or those that a named kind of matrix stands for.
    func readFilterMatrix(matrix: *[20] f32, attrs: *const AttributeMap)->bool
    {
        let kind   = attrs.tryFind(.FilterType)
        let name   = kind ? kind.value : "matrix"
        let source = attrs.tryFind(.FilterValues)
        let values = source ? source.value : ""
        var pos: u64
        if name == "matrix"
        {
            if not source
            {
                deref matrix = [1.0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0]
                return true
            }

            for ref value in deref matrix
            {
                let start = skipNumberSeparators(values, pos)
                pos         = start
                deref value = readNumber(values, ref pos)
                if pos == start or not Math.isFinite(deref value)
                {
                    return false
                }
            }

            return skipNumberSeparators(values, pos) == values.count
        }

        // Shares of light of the three colors, which a gray keeps.
        const Red   = 0.213_f32
        const Green = 0.715_f32
        const Blue  = 0.072_f32
        var amount = 1.0_f32
        if skipNumberSeparators(values, 0) < values.count
        {
            amount = scanNumber(values, ref pos)
            if not Math.isFinite(amount)
            {
                return false
            }
        }

        switch name
        {
        case "saturate":
            let rest = 1 - amount
            deref matrix = [Red * rest + amount, Green * rest, Blue * rest, 0, 0,
                            Red * rest, Green * rest + amount, Blue * rest, 0, 0,
                            Red * rest, Green * rest, Blue * rest + amount, 0, 0,
                            0, 0, 0, 1, 0]

        case "hueRotate":
            let angle = source ? Math.toRadians(amount) : 0.0_f32
            let c     = Math.cos(angle)
            let s     = Math.sin(angle)
            deref matrix = [Red + c * (1 - Red) - s * Red, Green - c * Green - s * Green, Blue - c * Blue + s * (1 - Blue), 0, 0,
                            Red - c * Red + s * 0.143, Green + c * (1 - Green) + s * 0.140, Blue - c * Blue - s * 0.283, 0, 0,
                            Red - c * Red - s * (1 - Red), Green - c * Green + s * Green, Blue + c * (1 - Blue) + s * Blue, 0, 0,
                            0, 0, 0, 1, 0]

        case "luminanceToAlpha":
            deref matrix = [0.0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.2125, 0.7154, 0.0721, 0, 0]

        default:
            return false
        }

        return true
    }

    mtd const filterFloodColor(attrs: *const AttributeMap)->Color
    {
        let value   = attrs.tryFind(.FloodColor)
        let color   = value ? parseColor(value.value).color : Color.fromArgb(Argb.Black)
        let opacity = attrs.tryFind(.FloodOpacity)
        return opacity ? color.withAlphaF32(Math.saturate(parseLength(opacity.value).value)) : color
    }

    // Parses the elements between the current position and the parent's close tag, or only the next element
    // when a reference is given, whose attributes are those of the `use` that names the element.
    mtd parseContent(parent: GroupState, reference: maybe *const AttributeMap = null) fail
    {
        let len       = (.text).count
        var geo:    AttributeMap
        var scopes: Array!{ElementScope}
        var inherited = ref parent
        while .pos < len
        {
            .skipUntil('<')
            if .pos >= len
            {
                break
            }

            .pos += 1
            if .pos >= len
            {
                break
            }

            if .text[.pos] == '/'
            {
                .skipUntil('>')
                .pos += 1
                if scopes.isEmpty()
                {
                    return
                }

                try .closeScope(ref scopes)
                if reference and scopes.isEmpty()
                {
                    return
                }

                inherited = scopes.isEmpty() ? ref parent : ref scopes.backPtr().state
                continue
            }

            // Declarations and comments.
            if .text[.pos] == '?' or .text[.pos] == '!'
            {
                .skipMarkupDeclaration()
                continue
            }

            let nameStart = .pos
            while .pos < len and
                  .text[.pos] != ' ' and
                  .text[.pos] != '>' and
                  .text[.pos] != '/' and
                  .text[.pos] != '\t' and
                  .text[.pos] != '\n' and
                  .text[.pos] != '\r'
            {
                .pos += 1
            }

            let name = .text[nameStart until .pos]

            var state = deref inherited

            // The property is not inherited. Ancestor clips are applied to the completed
            // subtree below, after any clip that a descendant declares for itself.
            state.clipPathId  = ""
            state.hasOverflow = false
            state.maskId      = ""
            state.ownsFilter  = false
            state.opacity     = 1
            state.depth       = .openElements + 1
            let {selfClosed} = .scanAttributes(ref state, ref geo)
            .applyStyles(name, ref geo, ref state)
            state.opacity *= inherited.opacity

            // The element that a `use` names takes the size that the `use` gives.
            let source = scopes.isEmpty() ? reference : null
            if .isReplay and not source and isDefinitionElement(name)
            {
                if not selfClosed
                {
                    try .skipContent()
                }

                continue
            }

            if not selfClosed
            {
                .openElements += 1
            }

            // A clip is stated in the user space of the element that names it, and children may
            // add transforms of their own; remembering that space here is what keeps an
            // inherited clip where the group put it.
            if state.clipPathId.count
            {
                state.clipTransform = state.transform
                state.hasClip       = true
            }

            let firstShape = .drawing.shapes.count
            let firstItem  = .drawing.items.count
            let omissions  = .omissions
            var groupIndex = NoDrawingGroup
            if not .dimensionsOnly and
               not state.inDefs and
               not .inMask and
               (name == "svg" or name == "g" or name == "a" or name == "use")
            {
                groupIndex = .beginDrawingGroup(firstItem)
            }

            var isSvg, consumedChildren: bool
            var viewport: ViewportClip

            switch name
            {
            case "svg":
                let isRoot = .svgDepth == 0
                .svgDepth += 1
                isSvg     = true
                if isRoot
                {
                    if let width = geo.tryFind(.Width)
                    {
                        .drawing.imageSize.x = parseImageLength(width.value)
                    }

                    if let height = geo.tryFind(.Height)
                    {
                        .drawing.imageSize.y = parseImageLength(height.value)
                    }

                    let vb = geo.tryFind(.ViewBox)
                    if vb
                    {
                        var pos   = 0_u64
                        let viewX = scanNumber(vb.value, ref pos)
                        let viewY = scanNumber(vb.value, ref pos)
                        .drawing.width  = scanNumber(vb.value, ref pos)
                        .drawing.height = scanNumber(vb.value, ref pos)
                        state.transform = prependTranslation(state.transform, -viewX, -viewY)

                        let aspect = geo.tryFind(.PreserveAspectRatio)
                        if aspect
                        {
                            .drawing.rasterAspect = parseViewBoxAspect(aspect.value)
                        }

                        let size = .drawing.imageSize
                        .drawing.hasRasterAspect = aspect or
                                                   (size.x > 0 and
                                                    size.y > 0 and
                                                    cast(f64, size.x) * cast(f64, .drawing.height) !=
                                                    cast(f64, size.y) * cast(f64, .drawing.width))
                    }
                    else
                    {
                        // Without a view box, user units are CSS pixels.
                        let size = .drawing.imageSize
                        .drawing.width  = size.x > 0 ? size.x : .geoNumber(ref geo, .Width)
                        .drawing.height = size.y > 0 ? size.y : .geoNumber(ref geo, .Height)
                    }

                    if .dimensionsOnly
                    {
                        return
                    }
                }
                else
                {
                    state.transform = prependTranslation(state.transform, .geoNumber(ref geo, .X), .geoNumber(ref geo, .Y))
                    viewport        = .placeViewport(.readViewport(ref geo, state.hasOverflow), source, ref state)
                }

            case "g", "a":
                break

            case "path":
                let d = geo.tryFind(.D)
                let hasMarkers = state.hasMarkers()
                if d and (state.drawsShape() or hasMarkers)
                {
                    var segment: DeferredGeometry
                    if not hasMarkers and
                       not state.hasFill and
                       state.hasStroke and
                       state.canDeferPrimitive() and
                       d.value.count <= 64
                    {
                        segment = readStraightStroke(d.value, ref state)
                    }

                    if segment.kind == .Line
                    {
                        var list: LinePathList
                        .emitShapeOne(#move list, ref state, geometry: segment)
                    }
                    else
                    {
                        var vertices: Array!{MarkerVertex}

                        let linear = d.value.count >= 1024 and
                                     not hasMarkers and
                                     state.canDeferPrimitive() and
                                     not hasPathCurveCommand(d.value)
                        var segments: u64
                        var list = readPathData(d.value, ref state, hasMarkers ? ref vertices : null, linear, ref segments)
                        .emitShape(#move list, ref state, segments)
                        if hasMarkers
                        {
                            try .applyMarkers(ref state, vertices.toSlice())
                        }
                    }
                }

            case "rect":
                if state.drawsShape()
                {
                    var rx = .geoNumber(ref geo, .Rx, -1)
                    var ry = .geoNumber(ref geo, .Ry, -1)
                    if rx < 0
                    {
                        rx = ry
                    }

                    if ry < 0
                    {
                        ry = rx
                    }

                    .emitRect(ref state,
                              .geoNumber(ref geo, .X),
                              .geoNumber(ref geo, .Y),
                              .geoNumber(ref geo, .Width),
                              .geoNumber(ref geo, .Height),
                              Math.max(rx, 0),
                              Math.max(ry, 0))
                }

            case "circle":
                if state.drawsShape()
                {
                    let r = .geoNumber(ref geo, .R)
                    .emitEllipse(ref state, .geoNumber(ref geo, .Cx), .geoNumber(ref geo, .Cy), r, r)
                }

            case "ellipse":
                if state.drawsShape()
                {
                    .emitEllipse(ref state,
                                 .geoNumber(ref geo, .Cx),
                                 .geoNumber(ref geo, .Cy),
                                 .geoNumber(ref geo, .Rx),
                                 .geoNumber(ref geo, .Ry))
                }

            case "line":
                let drawsLine  = state.drawsShape(strokeOnly: true)
                let hasMarkers = state.hasMarkers()
                if drawsLine or hasMarkers
                {
                    let x1 = .geoNumber(ref geo, .X1)
                    let y1 = .geoNumber(ref geo, .Y1)
                    let x2 = .geoNumber(ref geo, .X2)
                    let y2 = .geoNumber(ref geo, .Y2)
                    if drawsLine
                    {
                        let from       = mapPoint(ref state, x1, y1)
                        let target     = mapPoint(ref state, x2, y2)
                        var strokeOnly = state
                        strokeOnly.hasFill = false
                        strokeOnly.isOpen  = true
                        if strokeOnly.canDeferPrimitive() and
                           from.isFinite() and
                           target.isFinite() and
                           (target - from).isFinite()
                        {
                            var list: LinePathList
                            .emitShapeOne(#move list, ref strokeOnly, geometry: DeferredGeometry{.Line, from, target})
                        }
                        else
                        {
                            var list = lineContour(from, target)
                            .emitShape(#move list, ref strokeOnly)
                        }
                    }

                    if hasMarkers
                    {
                        let direction = Vector2{x2 - x1, y2 - y1}
                        let vertices  = [MarkerVertex{Vector2{x1, y1}, Vector2{}, direction},
                                         MarkerVertex{Vector2{x2, y2}, direction, Vector2{}}]
                        try .applyMarkers(ref state, vertices)
                    }
                }

            case "defs":
                consumedChildren = true

                // Definitions are parsed in local coordinates and withheld from
                // painting; `use` elements instantiate them.
                if not selfClosed
                {
                    try .parseContent(definitionState(ref state))
                }

            case "clipPath":
                consumedChildren = true

                // A clip is geometry, not paint: its children are parsed in their own
                // coordinates and kept out of the paint order, and every element that names the
                // clip instantiates a copy under its own transform.
                var clipState = definitionState(ref state)
                clipState.inClip = true
                let clipFirst = .drawing.shapes.count
                if not selfClosed
                {
                    try .parseContent(clipState)
                }

                let clipId = geo.tryFind(.Id)
                if clipId and not .clipPaths.tryFind(clipId.value)
                {
                    let units = geo.tryFind(.PatternContentUnits)
                    .clipPaths.add(.sourceView(clipId.value), {clipFirst, .drawing.shapes.count - clipFirst, .omissions != omissions,
                                                               units != null and units.value == "objectBoundingBox"})
                }

            case "symbol":
                if source
                {
                    viewport = .placeViewport(.readViewport(ref geo, state.hasOverflow), source, ref state)
                    break
                }

                consumedChildren = true

                // A symbol is a definition with a viewport. Its children are parsed like any
                // other definition, and the view box it declares is what a `use` fits into the
                // size it asks for.
                let symbolFirst = .drawing.shapes.count
                if not selfClosed
                {
                    try .parseContent(definitionState(ref state))
                }

                let symbolId = geo.tryFind(.Id)
                if symbolId and
                   .drawing.shapes.count > symbolFirst and
                   .omissions == omissions and
                   not needsSource(ref state) and
                   not .defs.tryFind(symbolId.value)
                {
                    let id = .sourceView(symbolId.value)
                    .defs.add(id, {symbolFirst, .drawing.shapes.count - symbolFirst, state.depth})
                    .symbols.add(id, .readViewport(ref geo, state.hasOverflow))
                }

            case "mask":
                consumedChildren = true

                // This pass only registers the identifiers of the content. Its shapes need the
                // coordinates of the masked element and are read once the document is known.
                let maskPos = .pos
                if not selfClosed
                {
                    try .parseContent(definitionState(ref state))
                }

                if let maskId = geo.tryFind(.Id)
                {
                    .addMask(maskId.value, ref state, ref geo, selfClosed ? (.text).count : maskPos)
                }

            case "marker":
                consumedChildren = true

                // A marker is a definition with its own viewport and its own orientation rule.
                // Its children are parsed in that viewport's coordinates and kept out of the
                // paint order; the elements that reference it place copies on their vertices.
                let markerFirst = .drawing.shapes.count
                if not selfClosed
                {
                    try .parseContent(definitionState(ref state))
                }

                let markerId = geo.tryFind(.Id)
                if markerId and not .markers.tryFind(markerId.value)
                {
                    .markers.add(.sourceView(markerId.value), .readMarkerDefinition(ref geo, markerFirst, .drawing.shapes.count - markerFirst, not state.hasOverflow))
                }

            case "linearGradient":
                consumedChildren = true
                try .parseGradient(.Linear, ref geo, selfClosed)

            case "radialGradient":
                consumedChildren = true
                try .parseGradient(.Radial, ref geo, selfClosed)

            case "pattern":
                consumedChildren = true
                try .parsePattern(ref state, ref geo, selfClosed)

            case "filter":
                consumedChildren = true
                try .parseFilter(ref geo, selfClosed)

            case "style":
                consumedChildren = true
                if not selfClosed
                {
                    try .parseStyleSheet(collect: false)
                }

            case "text":
                consumedChildren = true
                try .parseText(state, ref geo, selfClosed)

            case "image":
                try .emitImage(ref state, ref geo)

            case "use":
                try .drawReference(ref state, ref geo, name)

            case "polygon", "polyline":
                let pts = geo.tryFind(.Points)
                if pts
                {
                    try .emitPoly(ref state, pts.value, name == "polygon")
                }
            }

            if not selfClosed and not consumedChildren
            {
                if .dimensionsOnly
                {
                    try .parseContent(state)
                }
                else
                {
                    let frame = scopes.emplaceInitAddress()
                    frame.state        = #move state
                    frame.firstShape   = firstShape
                    frame.firstItem    = firstItem
                    frame.groupIndex   = groupIndex
                    frame.pathLength   = .geoNumber(ref geo, .PathLength, -1)
                    frame.definitionId = .elementDefinitionId(ref frame.state, ref geo)
                    frame.omissions    = omissions
                    frame.isSvg        = isSvg
                    frame.viewport     = viewport
                    inherited          = ref frame.state
                    continue
                }
            }

            if isSvg
            {
                .svgDepth -= 1
            }

            try .finishElement(ref state, firstShape, firstItem, groupIndex, .geoNumber(ref geo, .PathLength, -1), .elementDefinitionId(ref state, ref geo), omissions)
            if not selfClosed
            {
                .openElements -= 1
            }

            if source
            {
                return
            }
        }

        // As before, end of input completes any open scopes from the innermost out.
        while not scopes.isEmpty()
        {
            try .closeScope(ref scopes)
        }
    }

    mtd closeScope(scopes: *Array!{ElementScope}) fail
    {
        let frame = scopes.backPtr()
        if frame.isSvg
        {
            .svgDepth -= 1
        }

        if frame.viewport.isClipped
        {
            if frame.state.inDefs
            {
                .omissions += 1
            }
            else
            {
                .clipUnlessHeld(frame.viewport.rect, ref frame.viewport.transform, frame.firstItem)
            }
        }

        try .finishElement(ref frame.state, frame.firstShape, frame.firstItem, frame.groupIndex, frame.pathLength, frame.definitionId, frame.omissions)
        scopes.removeBack()
        .openElements -= 1
    }

    // Reads the viewport of an `svg` or `symbol` element.
    mtd readViewport(geo: *AttributeMap, hasOverflow: bool)->SymbolViewport
    {
        var result: #returntype
        result.isClipped = not hasOverflow
        result.width     = .geoLength(geo, .Width, {1, true})
        result.height    = .geoLength(geo, .Height, {1, true})
        if let aspect = geo.tryFind(.PreserveAspectRatio)
        {
            result.aspect = parseViewBoxAspect(aspect.value)
        }

        if let box = geo.tryFind(.ViewBox)
        {
            var pos = 0_u64
            result.viewX      = scanNumber(box.value, ref pos)
            result.viewY      = scanNumber(box.value, ref pos)
            result.viewWidth  = scanNumber(box.value, ref pos)
            result.viewHeight = scanNumber(box.value, ref pos)
            result.hasViewBox = true
        }

        return result
    }

    // Fits the view box of an element into its viewport, whose size a `use` can state, and moves `state` to
    // the space of the view box. An empty viewport hides its content.
    mtd placeViewport(symbol: SymbolViewport, reference: maybe *const AttributeMap, state: *GroupState)->ViewportClip
    {
        var result = ViewportClip{isClipped: symbol.isClipped, transform: state.transform}
        let width  = reference ? .geoLength(reference, .Width, symbol.width) : symbol.width
        let height = reference ? .geoLength(reference, .Height, symbol.height) : symbol.height
        result.rect.width  = width.isPercent ? width.value * .drawing.width : width.value
        result.rect.height = height.isPercent ? height.value * .drawing.height : height.value
        if result.rect.width <= 0 or result.rect.height <= 0
        {
            state.isDisplayed = false
            return result
        }

        if symbol.hasViewBox and symbol.viewWidth > 0 and symbol.viewHeight > 0
        {
            let box = fitViewBox(result.rect, symbol.viewWidth, symbol.viewHeight, symbol.aspect)
            var fit = Math.Transform2.createTranslation(-symbol.viewX, -symbol.viewY)
            fit.multiply(Math.Transform2{box.scaleX, 0, 0, box.scaleY, box.rect.x, box.rect.y})
            fit.multiply(state.transform)
            state.transform = fit
        }

        return result
    }

    // Passes the content of an element and its end tag.
    mtd skipContent() fail
    {
        let len   = (.text).count
        var depth = 1_u64
        while depth
        {
            .skipUntil('<')
            .pos += 1
            if .pos >= len
            {
                .pos = len
                return
            }

            if .text[.pos] == '/'
            {
                .skipUntil('>')
                .pos  += 1
                depth -= 1
                continue
            }

            if .text[.pos] == '?' or .text[.pos] == '!'
            {
                .skipMarkupDeclaration()
                continue
            }

            let isStyle  = Utf8.startsWith(.text[.pos to], "style>") or Utf8.startsWith(.text[.pos to], "style ")
            var isClosed = false
            for
            {
                let attribute = nextAttribute(.text, ref .pos)
                isClosed = isClosed or attribute.isClosed
                if attribute.isLast
                {
                    break
                }
            }

            if isClosed
            {
                continue
            }

            if isStyle
            {
                try .parseStyleSheet(collect: false)
                continue
            }

            depth += 1
        }
    }

    // Returns the first element of the document with an identifier, which can stand anywhere.
    mtd findTarget(id: string)->u64 fail
    {
        if not .hasElementIds
        {
            .hasElementIds = true
            if .styles.elements.isEmpty()
            {
                let resume = .pos
                try .indexElements()
                .pos = resume
            }

            for ref element, index in .styles.elements where element.id.count
            {
                if not .elementIds.tryFind(element.id)
                {
                    .elementIds.add(element.id, index)
                }
            }
        }

        let found = .elementIds.tryFind(id)
        return found ? found.value : NoElement
    }

    // Reports whether an element is being read, or holds `source` or a reference that is being followed.
    mtd isActiveTarget(target: u64, source = NoElement)->bool
    {
        if .styles.isInside(source, target)
        {
            return true
        }

        for ref active in .activeTargets
        {
            if active.target == target or .styles.isInside(active.source, target)
            {
                return true
            }
        }

        return false
    }

    // Reads one element of the source again under `state`. A reference to it from its own content has no effect.
    mtd readElement(target: ActiveTarget, state: *const GroupState, reference: *const AttributeMap, isReplay: bool) fail
    {
        const MaxDepth = 32
        .activeTargets.add(target)
        defer .activeTargets.removeBack()
        if .activeTargets.count > MaxDepth or .replayLength > MaxReplayLength
        {
            return
        }

        let resume     = .pos
        let wasReplay  = .isReplay
        let outerScope = .styles.scopeRoot
        let tag        = .styles.elements[target.target].tag
        let start      = cast(u64, tag.buffer - .text.buffer) - 1
        .isReplay         = isReplay
        .styles.scopeRoot = isReplay ? target.target : NoElement
        .pos              = start
        defer
        {
            .pos              = resume
            .isReplay         = wasReplay
            .styles.scopeRoot = outerScope
        }

        try .parseContent(deref state, reference)

        // Small elements also cost the shapes that they add.
        .replayLength += .pos - start + 256
    }

    // Reads a definition that stands after the element that needs it.
    mtd readDefinition(id, tag: string) fail
    {
        let index = try .findTarget(id)
        if index == NoElement or .styles.elements[index].tag != tag or .isActiveTarget(index)
        {
            return
        }

        let state = GroupState{currentColor: .options.inheritedColor}
        let attributes: AttributeMap
        try .readElement({index}, ref state, ref attributes, isReplay: false)
    }

    // Draws the element that a `use` names, under the state of the `use`. The shapes of a plain definition
    // are copied, and any other element is read again.
    mtd drawReference(state: *const GroupState, geo: *AttributeMap, tag: string) fail
    {
        let href = geo.tryFind(.Href) orelse geo.tryFind(.XlinkHref)
        let id   = href ? fragmentName(href.value) : ""
        if not id.count or not state.isDisplayed
        {
            return
        }

        var useState = deref state
        useState.transform = prependTranslation(state.transform, .geoNumber(geo, .X), .geoNumber(geo, .Y))

        // The rules of a definition can depend on the elements around it, which a reference leaves out.
        if let definition = .styles.hasRelations ? null : .defs.tryFind(id)
        {
            // Definitions that hold references to each other can multiply without end.
            let maxInstances = 256_u64 * 1024 + (.text).count * 4
            .instancedShapes += definition.value.count
            if .instancedShapes > maxInstances
            {
                return
            }

            // A referenced `symbol` brings its own viewport: its view box is fitted
            // into the width and height the instance states, which is what makes one
            // symbol usable at several sizes.
            var viewport: ViewportClip
            if let symbol = .symbols.tryFind(id)
            {
                viewport = .placeViewport(symbol.value, geo, ref useState)
                if not useState.isDisplayed
                {
                    return
                }
            }

            let first = .drawing.items.count
            discard .instantiate(definition.value.first, definition.value.count, ref useState, deferGeometry: true, rootDepth: definition.value.depth)
            if viewport.isClipped
            {
                .clipUnlessHeld(viewport.rect, ref viewport.transform, first)
            }

            return
        }

        let target = try .findTarget(id)
        if target == NoElement or not .styles.findElement(.text, tag)
        {
            return
        }

        let sourceIndex = .styles.lastElement
        if not .isActiveTarget(target, sourceIndex)
        {
            try .readElement({target, sourceIndex}, ref useState, geo, isReplay: true)
        }
    }

    mtd const elementDefinitionId(state: *const GroupState, geo: *const AttributeMap)->maybe string
    {
        if state.inDefs and not .isReplay
        {
            if let id = geo.tryFind(.Id)
            {
                return .sourceView(id.value)
            }
        }

        return null
    }

    mtd beginDrawingGroup(firstItem: u64)->u64
    {
        let index = .drawing.groupRanges.count
        .drawing.groupRanges.add({firstItem, parent: .activeGroup})
        .activeGroup = index
        return index
    }

    mtd finishElement(state: *GroupState, firstShape, firstItem, groupIndex: u64, pathLength: f32, definitionId: maybe string, omissions: u64) fail
    {
        if state.inDefs and needsSource(state)
        {
            .omissions += 1
        }

        if .drawing.shapes.count > firstShape
        {
            let count = .drawing.shapes.count - firstShape
            if pathLength > 0
            {
                .applyPathLength(firstShape, count, pathLength, transformScale(state.transform))
            }

            // Register the shapes a defs child emitted under its id. The first element of a name is the
            // one that a reference finds.
            if definitionId != null and .omissions == omissions and not .defs.tryFind(definitionId)
            {
                .defs.add(.sourceView(definitionId), {firstShape, count, state.depth})
            }
        }

        if state.ownsFilter and
           not state.inDefs and
           state.filterId.count and
           .drawing.items.count > firstItem
        {
            .drawing.filterScopes.add({first: firstItem, end: .drawing.items.count,
                                       filterId: .internReference(state.filterId), transform: state.transform})
        }

        try .applyClipPath(state, firstItem)
        if state.maskId.count and not state.inDefs and .drawing.items.count > firstItem
        {
            .drawing.filterScopes.add({first: firstItem, end: .drawing.items.count,
                                       maskId: .internReference(state.maskId), transform: state.transform})
        }

        if groupIndex != NoDrawingGroup
        {
            let group = ref .drawing.groupRanges[groupIndex]
            group.itemCount = .drawing.items.count - group.firstItem
            .activeGroup    = group.parent
        }
    }

    // Reads a `marker` element's viewport, reference point and orientation rule.
    mtd readMarkerDefinition(geo: *AttributeMap, first, count: u64, isClipped: bool)->MarkerDefinition
    {
        var result: #returntype
        result.first  = first
        result.count  = count
        result.refX   = .geoNumber(geo, .RefX)
        result.refY   = .geoNumber(geo, .RefY)
        result.width  = .geoNumber(geo, .MarkerWidth, 3)
        result.height = .geoNumber(geo, .MarkerHeight, 3)

        let units = geo.tryFind(.MarkerUnits)
        if units
        {
            result.scaleWithWidth = units.value != "userSpaceOnUse"
        }

        let box = geo.tryFind(.ViewBox)
        if box
        {
            var boxPos = 0_u64
            result.viewX      = scanNumber(box.value, ref boxPos)
            result.viewY      = scanNumber(box.value, ref boxPos)
            result.viewWidth  = scanNumber(box.value, ref boxPos)
            result.viewHeight = scanNumber(box.value, ref boxPos)
            result.hasViewBox = true
        }

        result.isClipped = isClipped and .reachesOutside(first, count, result.viewport())

        let orient = geo.tryFind(.Orient)
        if orient
        {
            let text = Latin1.trim(orient.value)
            if not Latin1.compare(text, "auto-start-reverse", ignoreCase: true)
            {
                result.orientAuto         = true
                result.orientStartReverse = true
            }
            else if not Latin1.compare(text, "auto", ignoreCase: true)
            {
                result.orientAuto = true
            }
            else
            {
                var anglePos = 0_u64
                let value    = scanNumber(text, ref anglePos)
                let unit     = text[anglePos to]
                if not Latin1.compare(unit, "rad", ignoreCase: true)
                {
                    result.angle = value
                }
                else if not Latin1.compare(unit, "grad", ignoreCase: true)
                {
                    result.angle = Math.toRadians(value * 0.9)
                }
                else if not Latin1.compare(unit, "turn", ignoreCase: true)
                {
                    result.angle = value * (2 * Math.ConstF32.Pi)
                }
                else
                {
                    result.angle = Math.toRadians(value)
                }
            }
        }

        return result
    }

    // Draws the markers an element's state names on the vertices it produced.
    //
    // The first vertex takes `marker-start`, the last takes `marker-end`, and every other one
    // takes `marker-mid`; a contour of a single point is a start, which is what makes a lone
    // `moveto` still show its marker.
    mtd applyMarkers(state: *GroupState, vertices: [..] const MarkerVertex) fail
    {
        if not vertices.count or not state.hasMarkers()
        {
            return
        }

        for vertex, index in vertices
        {
            let isStart = index == 0
            var id      = state.markerMidId
            if isStart
            {
                id = state.markerStartId
            }
            else if index == vertices.count - 1
            {
                id = state.markerEndId
            }

            if not id.count
            {
                continue
            }

            var definition = .markers.tryFind(id)
            if not definition
            {
                try .readDefinition(id, "marker")
                definition = .markers.tryFind(id)
            }

            if not definition or definition.value.count == 0
            {
                continue
            }

            .placeMarker(ref definition.value, state, vertex, isStart)
        }
    }

    // Instantiates one marker on one vertex.
    //
    // The definition's own viewport is fitted first, then the reference point is moved onto the
    // vertex, then the stroke width scales it and the tangent turns it. `auto` splits the angle
    // between the directions the outline arrives and leaves along, which is what keeps a marker
    // aligned on a corner instead of on one of its two sides.
    mtd placeMarker(definition: *const MarkerDefinition, state: *GroupState, vertex: MarkerVertex, isStart: bool)
    {
        var angle = definition.angle
        if definition.orientAuto
        {
            var direction = Vector2{vertex.inDir.x + vertex.outDir.x, vertex.inDir.y + vertex.outDir.y}
            if Math.isZeroEpsilon(direction.x) and Math.isZeroEpsilon(direction.y)
            {
                direction = (vertex.outDir.x != 0 or vertex.outDir.y != 0) ? vertex.outDir : vertex.inDir
            }

            if direction.x != 0 or direction.y != 0
            {
                angle = Math.atan2(direction.y, direction.x)
            }

            if isStart and definition.orientStartReverse
            {
                angle += Math.ConstF32.Pi
            }
        }

        var placement = Math.Transform2.Identity
        if definition.hasViewBox and definition.viewWidth > 0 and definition.viewHeight > 0
        {
            // The view box meets the marker viewport: one uniform scale, centred on the axis
            // that has room left over.
            let fit = Math.min(definition.width / definition.viewWidth, definition.height / definition.viewHeight)
            placement = Math.Transform2.createTranslation(-definition.viewX, -definition.viewY)
            placement.multiply(Math.Transform2.createScale(fit, fit, 0, 0))
            placement.multiply(Math.Transform2.createTranslation((definition.width - definition.viewWidth * fit) * 0.5, (definition.height - definition.viewHeight * fit) * 0.5))

            let reference = placement.transformPoint(Vector2{definition.refX, definition.refY})
            placement.multiply(Math.Transform2.createTranslation(-reference.x, -reference.y))
        }
        else
        {
            placement = Math.Transform2.createTranslation(-definition.refX, -definition.refY)
        }

        if definition.scaleWithWidth
        {
            let width = Math.max(state.strokeWidth, 0)
            placement.multiply(Math.Transform2.createScale(width, width, 0, 0))
        }

        placement.multiply(Math.Transform2.createRotation(angle, 0, 0))
        placement.multiply(Math.Transform2.createTranslation(vertex.point.x, vertex.point.y))
        placement.multiply(state.transform)

        var markerState: GroupState
        markerState.transform = placement
        markerState.opacity   = state.opacity
        let firstItem = .drawing.items.count
        discard .instantiate(definition.first, definition.count, ref markerState, deferGeometry: true)
        if definition.isClipped
        {
            .clipToViewport(definition.viewport(), ref placement, firstItem)
        }
    }

    // Reports whether the ink of a definition can leave a rectangle of its own coordinates.
    mtd reachesOutside(first, count: u64, viewport: Rectangle)->bool
    {
        for i in count
        {
            let ink = .drawing.shapeInkBounds(ref .drawing.shapes[first + i])
            if ink.x < viewport.x - 0.01 or
               ink.y < viewport.y - 0.01 or
               ink.right() > viewport.right() + 0.01 or
               ink.bottom() > viewport.bottom() + 0.01
            {
                return true
            }
        }

        return false
    }

    // Hides the items from `firstItem` on outside a rectangle, unless it holds all their ink.
    mtd clipUnlessHeld(viewport: Rectangle, transform: *const Math.Transform2, firstItem: u64)
    {
        // A filter can move or spread the ink of its items.
        let rangeCount = .drawing.filterScopes.count
        for index in rangeCount
        {
            let effectRange = ref .drawing.filterScopes[rangeCount - 1 - index]
            if effectRange.first < firstItem
            {
                break
            }

            if effectRange.filterId
            {
                .clipToViewport(viewport, transform, firstItem)
                return
            }
        }

        let toViewport = transform.inverse()
        var limits     = viewport
        limits.inflate(0.01)
        for i in firstItem until .drawing.items.count
        {
            let item = ref .drawing.items[i]
            if item.kind != .Shape or
               not limits.contains(toViewport.transformBounds(.drawing.shapeInkBounds(ref .drawing.shapes[item.index])))
            {
                .clipToViewport(viewport, transform, firstItem)
                return
            }
        }
    }

    // Restricts the items from `firstItem` on to a rectangle placed by `transform`.
    mtd clipToViewport(viewport: Rectangle, transform: *const Math.Transform2, firstItem: u64)
    {
        if .drawing.items.count == firstItem
        {
            return
        }

        var state = GroupState{transform: deref transform}
        var paths: LinePathList
        var shape: Shape
        appendRectContour(paths.newPath(), ref state, viewport.x, viewport.y, viewport.width, viewport.height, 0, 0)
        .drawing.storeContours(shape, #move paths)
        shape.hidden = true
        .drawing.shapes.add(#move shape)
        .clipItems(ClipRange{.drawing.shapes.count - 1, 1}, firstItem)
    }

    func clipHasCurves(paths: *const LinePathList)->bool
    {
        for ref owner in paths.paths where owner.get().hasCurves()
        {
            return true
        }

        return false
    }

    // A clip made only of straight solid contours can reuse identical transformed geometry.
    // Keep the hidden shapes in parse order because a parent pathLength traverses that range.
    mtd instantiateClip(first, count: u64, state: *GroupState)->ClipRange
    {
        let previous       = ref .lastClip
        let sameDefinition = previous.definition.first == first and previous.definition.count == count
        if sameDefinition and
           previous.shareable and
           Memory.compare(ref previous.transform, ref state.transform, #sizeof(Math.Transform2)) == 0
        {
            let firstCopy = .drawing.shapes.count
            for i in previous.placement.count
            {
                let shape = .drawing.shapes[previous.placement.first + i]
                .drawing.shapes.add(shape)
            }

            return ClipRange{firstCopy, previous.placement.count}
        }

        let range = .instantiate(first, count, state, hidden: true)
        if not sameDefinition
        {
            previous.definition = ClipRange{first, count}
            previous.shareable  = true
            for i in range.count
            {
                let shape = ref .drawing.shapes[range.first + i]
                if shape.stroke or shape.fillPaintId
                {
                    previous.shareable = false
                    break
                }

                if clipHasCurves(.drawing.pathsFor(shape))
                {
                    previous.shareable = false
                    break
                }
            }
        }

        previous.transform = state.transform
        previous.placement = ClipRange{range.first, range.count}
        return previous.placement
    }

    // Gives the items an element just emitted the clip its state names.
    //
    // The clip's own shapes are instantiated once, under the transform of the element that
    // named the clip rather than of the element being drawn, and every item of the element
    // points at that one copy. An element with no clip or an unresolved reference is left alone, and an
    // empty clip hides its element.
    mtd applyClipPath(state: *GroupState, firstItem: u64) fail
    {
        if state.inDefs or not state.clipPathId.count or .drawing.items.count == firstItem
        {
            return
        }

        var definition = .clipPaths.tryFind(state.clipPathId)
        if not definition
        {
            try .readDefinition(state.clipPathId, "clipPath")
            definition = .clipPaths.tryFind(state.clipPathId)
        }

        if not definition or (not definition.value.count and definition.value.isPartial)
        {
            return
        }

        var clipState: GroupState
        clipState.transform = state.clipTransform
        if definition.value.inBounds
        {
            let {bounds} = .itemBounds(firstItem, .drawing.items.count, ref state.clipTransform)
            clipState.transform = Math.Transform2{bounds.width, 0, 0, bounds.height, bounds.x, bounds.y}
            clipState.transform.multiply(state.clipTransform)
        }

        var clip = .instantiateClip(definition.value.first, definition.value.count, ref clipState)
        if clip.count == 0
        {
            var empty: Shape
            .drawing.storeContours(empty, {})
            empty.hidden = true
            clip         = ClipRange{.drawing.shapes.count, 1}
            .drawing.shapes.add(#move empty)
        }

        .clipItems(clip, firstItem)
    }

    // Restricts what the items from `firstItem` on paint to a clip, within any clip that it already has.
    mtd clipItems(clip: ClipRange, firstItem: u64) =>
        .clipItemRange(.drawing.storeClip(clip.first, clip.count), firstItem, .drawing.items.count, .drawing.filterScopes.count)

    // Clips the items of a range, except those that a filter reads: their clip applies to its result.
    // `endRange` ends the effect ranges that can lie inside.
    mtd clipItemRange(outer: s64, firstItem, endItem, endRange: u64)
    {
        var intersections: ClipIntersections
        var end   = endItem
        var range = endRange
        while end > firstItem
        {
            // Ranges close after those inside them, so the first filter met from the end is an outer one.
            var filter = 0_u64
            while range and not filter
            {
                range -= 1
                let candidate = ref .drawing.filterScopes[range]
                if candidate.first < firstItem
                {
                    range = 0
                }
                else if candidate.filterId and candidate.end <= end
                {
                    filter = range + 1
                }
            }

            let first = filter ? .drawing.filterScopes[filter - 1].end : firstItem
            for index in first until end
            {
                .drawing.items[index].clip = .intersectClips(outer, .drawing.items[index].clip, ref intersections)
            }

            if not filter
            {
                break
            }

            let clip = .intersectClips(outer, .drawing.filterScopes[filter - 1].clip, ref intersections)
            .drawing.filterScopes[filter - 1].clip = clip
            end = .drawing.filterScopes[filter - 1].first
        }
    }

    // Returns the part of `outer` that another clip keeps.
    mtd intersectClips(outer, inner: s64, known: *ClipIntersections)->s64
    {
        if not inner
        {
            return outer
        }

        if let found = known.results.tryFind(inner)
        {
            return found.value
        }

        let range  = .drawing.clipRange(inner)
        var inside = .clipGeometry(range.first, range.count)
        if not known.hasOutside
        {
            let clip = .drawing.clipRange(outer)
            known.outside    = .clipGeometry(clip.first, clip.count)
            known.hasOutside = true
        }

        inside.intersect(ref known.outside)
        var shape: Shape
        .drawing.storeContours(shape, #move inside)
        shape.hidden = true

        // An empty intersection is still a clip; zero would mean unbounded ink.
        let result = .drawing.storeClip(.drawing.shapes.count, 1)
        .drawing.shapes.add(#move shape)
        known.results.add(inner, result)
        return result
    }

    mtd addMask(id: string, state: *GroupState, geo: *AttributeMap, pos: u64)
    {
        var mask: MaskDefinition
        mask.state             = definitionState(state)
        mask.state.inDefs      = false
        mask.state.isAlphaMask = state.isAlphaMask
        mask.openElements      = .openElements
        mask.pos               = pos
        mask.x                 = .geoLength(geo, .X, {-0.1, true})
        mask.y                 = .geoLength(geo, .Y, {-0.1, true})
        mask.width             = .geoLength(geo, .Width, {1.2, true})
        mask.height            = .geoLength(geo, .Height, {1.2, true})
        if let units = geo.tryFind(.PatternUnits)
        {
            mask.userSpace = units.value == "userSpaceOnUse"
        }

        if let units = geo.tryFind(.PatternContentUnits)
        {
            mask.contentInBounds = units.value == "objectBoundingBox"
        }

        .masks.add(.internReference(id), #move mask)
    }

    // Places every filter on its element and reads the content of the masks, after the document's
    // definitions.
    mtd resolveEffects() fail
    {
        .drawing.visibleItems = .drawing.items.count
        .inMask   = true
        .isReplay = true
        for index in .drawing.filterScopes.count
        {
            .resolveFilterRegion(index)
            try .resolveMask(index, 0)
        }
    }

    // Finds the rectangle that a filter covers, in the space of its element. A filter without an area, or
    // without a primitive, hides its element. A reference to no filter leaves the element as it is.
    mtd resolveFilterRegion(index: u64)
    {
        let effectRange = .drawing.filterScopes[index]
        let entry       = .filters.tryFind(effectRange.filterId)
        if not effectRange.filterId
        {
            return
        }

        if not entry or entry.value.isUnsupported
        {
            .dropFilter(index)
            return
        }

        let filter = ref entry.value
        var bounds: Rectangle
        if not filter.userSpace
        {
            bounds = .itemBounds(effectRange.first, effectRange.end, ref effectRange.transform).bounds
        }

        let region = Rectangle{.gradientCoordinate(filter.x, bounds.x, bounds.width, .drawing.width, filter.userSpace),
                               .gradientCoordinate(filter.y, bounds.y, bounds.height, .drawing.height, filter.userSpace),
                               .gradientCoordinate(filter.width, 0, bounds.width, .drawing.width, filter.userSpace),
                               .gradientCoordinate(filter.height, 0, bounds.height, .drawing.height, filter.userSpace)}
        if filter.primitives.count and
           (Vector2{region.x, region.y}).isFinite() and
           (Vector2{region.right(), region.bottom()}).isFinite()
        {
            .drawing.filterScopes[index].region = region
        }
    }

    // Leaves the items of a range without its filter, and gives them the clip of the filtered picture.
    mtd dropFilter(index: u64)
    {
        let effectRange = .drawing.filterScopes[index]
        .drawing.filterScopes[index].filterId = 0
        if effectRange.clip
        {
            .clipItemRange(effectRange.clip, effectRange.first, effectRange.end, index)
        }
    }

    mtd resolveMask(index: u64, depth: u32) fail
    {
        const MaxDepth = 8_u32

        let effectRange = .drawing.filterScopes[index]
        if not effectRange.maskId or depth >= MaxDepth
        {
            return
        }

        let entry = .masks.tryFind(effectRange.maskId)
        if not entry or entry.value.isActive
        {
            return
        }

        let mask = ref entry.value

        // A mask is measured against the geometry of its element, without strokes or clips.
        let {bounds, isKnown} = .itemBounds(effectRange.first, effectRange.end, ref effectRange.transform)
        if not isKnown and mask.contentInBounds
        {
            return
        }

        var transform = effectRange.transform
        if mask.contentInBounds
        {
            transform = Math.Transform2{bounds.width, 0, 0, bounds.height, bounds.x, bounds.y}
            transform.multiply(effectRange.transform)
        }

        var region: Rectangle
        region.x      = .gradientCoordinate(mask.x, bounds.x, bounds.width, .drawing.width, mask.userSpace)
        region.y      = .gradientCoordinate(mask.y, bounds.y, bounds.height, .drawing.height, mask.userSpace)
        region.width  = .gradientCoordinate(mask.width, 0, bounds.width, .drawing.width, mask.userSpace)
        region.height = .gradientCoordinate(mask.height, 0, bounds.height, .drawing.height, mask.userSpace)
        let isBounded = isKnown or mask.userSpace
        let covered   = isBounded ? effectRange.transform.transformBounds(region) : Rectangle{0, 0, .drawing.width, .drawing.height}
        if not (Vector2{covered.x, covered.y}).isFinite() or not (Vector2{covered.right(), covered.bottom()}).isFinite()
        {
            return
        }

        .drawing.filterScopes[index].maskBounds  = covered
        .drawing.filterScopes[index].isAlphaMask = mask.state.isAlphaMask
        for i in .maskPlacements.count
        {
            let previous = ref .maskPlacements[i]
            if previous.id == effectRange.maskId and
               previous.region == region and
               Memory.compare(ref previous.transform, ref transform, #sizeof(Math.Transform2)) == 0
            {
                .drawing.filterScopes[index].mask = previous.content
                return
            }
        }

        if .replayLength > MaxReplayLength
        {
            return
        }

        let firstItem  = .drawing.items.count
        let firstRange = .drawing.filterScopes.count
        if region.width > 0 and region.height > 0
        {
            var state = mask.state
            state.transform = transform
            .pos            = mask.pos
            .openElements   = mask.openElements
            .svgDepth       = 1
            let start = .pos
            try .parseContent(state)
            .replayLength += .pos - start + 256
            if isBounded and .drawing.items.count > firstItem
            {
                .clipToViewport(region, ref effectRange.transform, firstItem)
            }
        }

        // The content closes after the ranges inside it, which keeps their order by nesting.
        let endRange = .drawing.filterScopes.count
        .drawing.filterScopes.add({first: firstItem, end: .drawing.items.count})
        .drawing.filterScopes[index].mask = endRange + 1
        if .maskPlacements.count == 64
        {
            .maskPlacements.clear()
        }

        .maskPlacements.add({effectRange.maskId, transform, region, endRange + 1})

        // Reading the content does not add masks: their identifiers were known before.
        mask.isActive = true
        defer mask.isActive = false
        for nested in firstRange until endRange
        {
            .resolveFilterRegion(nested)
            try .resolveMask(nested, depth + 1)
        }
    }

    // Returns the box of the geometry some items paint, in the space `transform` leaves. It is not known
    // for items that paint nothing.
    mtd itemBounds(first, end: u64, transform: *const Math.Transform2)->struct {bounds: Rectangle, isKnown: bool}
    {
        let toLocal = transform.inverse()
        var min     = Vector2.Max
        var max     = Vector2.Min
        for index in first until end
        {
            let item = ref .drawing.items[index]
            switch item.kind
            {
            case .Text:
                var cells:   Array!{SvgTextCell}
                var scratch: SvgTextScratch
                discard .drawing.paintText(null, ref .fonts, ref cells, ref .drawing.texts[item.index], ref scratch, {}, clipRuns: false)
                for ref cell in cells
                {
                    var placement = cell.placement
                    placement.multiply(toLocal)
                    let rect = placement.transformBounds(cell.rect)
                    min = Vector2.min(min, Vector2{rect.x, rect.y})
                    max = Vector2.max(max, Vector2{rect.right(), rect.bottom()})
                }

            case .Shape:
                let paths = .drawing.materializeShape(ref .drawing.shapes[item.index])
                for ref owner in paths.paths
                {
                    let path = owner.getMutable()
                    path.flattenPoints(.Normal, 1)
                    for point in path.polygon.points
                    {
                        let local = toLocal.transformPoint(point)
                        min = Vector2.min(min, local)
                        max = Vector2.max(max, local)
                    }
                }

            case .Image:
                let image     = ref .drawing.images[item.index]
                var placement = image.transform
                placement.multiply(toLocal)
                let rect = placement.transformBounds(image.rect)
                min = Vector2.min(min, Vector2{rect.x, rect.y})
                max = Vector2.max(max, Vector2{rect.right(), rect.bottom()})
            }
        }

        if not min.isFinite() or not max.isFinite() or min.x > max.x or min.y > max.y
        {
            return {{}, false}
        }

        return {Rectangle{min.x, min.y, max.x - min.x, max.y - min.y}, true}
    }

    // Normalize each clip shape before unioning its contours, so independently authored
    // winding directions do not turn overlapping clip shapes into holes.
    mtd clipGeometry(first, count: u64)->LinePathList
    {
        var result: #returntype
        for index in first until first + count
        {
            var shape = deref .drawing.pathsFor(ref .drawing.shapes[index])
            shape.flatten(.High)
            shape.clean(.drawing.shapes[index].evenOdd ? .EvenOdd : .NonZero)
            for ref owner in shape.paths
            {
                let path = owner.get()
                deref result.newPath() = deref path
            }
        }

        return result
    }

    mtd const paintTransformAt(index: u64)->Math.Transform2
    {
        return index ? .paintTransforms[index - 1] : Math.Transform2.Identity
    }

    mtd storePaintTransform(transform: *const Math.Transform2)->u64
    {
        let identity = Math.Transform2.Identity
        if Memory.compare(transform, ref identity, #sizeof(Math.Transform2)) == 0
        {
            return 0
        }

        let count = .paintTransforms.count
        if count and Memory.compare(transform, ref .paintTransforms[count - 1], #sizeof(Math.Transform2)) == 0
        {
            return count
        }

        .paintTransforms.add(deref transform)
        return count + 1
    }

    mtd gradientCoordinate(length: SvgLength, begin, extent, viewportExtent: f32, userSpace: bool)->f32
    {
        if userSpace
        {
            return length.isPercent ? length.value * viewportExtent : length.value
        }

        return begin + length.value * extent
    }

    mtd gradientPoint(gradient: *const Gradient, transform: *const Math.Transform2, x, y: SvgLength, boundsMin, boundsSize: Vector2)->Vector2
    {
        let px = .gradientCoordinate(x, boundsMin.x, boundsSize.x, .drawing.width, gradient.userSpace)
        let py = .gradientCoordinate(y, boundsMin.y, boundsSize.y, .drawing.height, gradient.userSpace)

        // A user-space stop is a point of the element's own coordinate system, so it goes
        // through the gradient's transform and then through the element's.
        if gradient.userSpace
        {
            return transform.transformPoint(gradient.transform.transformPoint(Vector2{px, py}))
        }

        // An object-bounding-box stop is a fraction of the shape's extent, and the gradient
        // transform applies in that unit square before it is stretched back over the bounds.
        let unit = gradient.transform.transformPoint(Vector2{(px - boundsMin.x) / Math.max(boundsSize.x, 0.000001), (py - boundsMin.y) / Math.max(boundsSize.y, 0.000001)})
        return Vector2{boundsMin.x + unit.x * boundsSize.x, boundsMin.y + unit.y * boundsSize.y}
    }

    mtd gradientBrush(gradient: *const Gradient, transform: *const Math.Transform2, min, max: Vector2)->Brush
    {
        if gradient.stops.isEmpty()
        {
            return Brush.createSolid(Color.fromArgb(Argb.Zero))
        }

        let size = max - min

        var result: #returntype
        result.color = Color.fromArgb(Argb.White)
        result.gradientSpread = gradient.spread
        switch gradient.kind
        {
        case .Linear:
            result.type          = .LinearGradient
            result.gradientStart = .gradientPoint(gradient, transform, gradient.x1, gradient.y1, min, size)
            result.gradientEnd   = .gradientPoint(gradient, transform, gradient.x2, gradient.y2, min, size)

        case .Radial:
            var placement = gradient.transform

            // An unstated focus component defaults to the final center, after inheritance.
            let fx = gradient.specified.fx ? gradient.fx : gradient.cx
            let fy = gradient.specified.fy ? gradient.fy : gradient.cy
            var center, focus: Vector2
            var inner:         f32
            var outer:         f32
            if gradient.userSpace
            {
                let viewportDiagonal = Math.sqrt(.drawing.width * .drawing.width + .drawing.height * .drawing.height) / Math.ConstF32.Sqrt2
                center = {.gradientCoordinate(gradient.cx, 0, 0, .drawing.width, true),
                          .gradientCoordinate(gradient.cy, 0, 0, .drawing.height, true)}
                focus = {.gradientCoordinate(fx, 0, 0, .drawing.width, true),
                         .gradientCoordinate(fy, 0, 0, .drawing.height, true)}
                inner = gradient.fr.isPercent ? gradient.fr.value * viewportDiagonal : gradient.fr.value
                outer = gradient.r.isPercent ? gradient.r.value * viewportDiagonal : gradient.r.value
            }
            else
            {
                if size.x <= 0 or size.y <= 0
                {
                    return Brush.createSolid(Color.fromArgb(Argb.Zero))
                }

                center = {gradient.cx.value, gradient.cy.value}
                focus  = {fx.value, fy.value}
                inner  = gradient.fr.value
                outer  = gradient.r.value
                placement.multiply(Math.Transform2{size.x, 0, 0, size.y, min.x, min.y})
            }

            placement.multiplyBorrowed(transform)
            let inverse = placement.inverse()
            if inverse.isIdentity() and not placement.isIdentity()
            {
                return Brush.createSolid(Color.fromArgb(Argb.Zero))
            }

            result.type          = .RadialGradient
            result.gradientStart = placement.transformPoint(center)
            result.gradientEnd   = result.gradientStart

            // Without an outer radius, the last stop covers everything.
            result.gradientRadius1 = Math.max(outer, 0)
            result.gradientRadius0 = result.gradientRadius1 > 0 ? Math.max(inner, 0) : 0.0
            result.radialTransform = {inverse.m11, inverse.m21, inverse.m12, inverse.m22}
            if result.gradientRadius1 > 0 and focus != center
            {
                let x = (cast(f64, focus.x) - center.x) / result.gradientRadius1
                let y = (cast(f64, focus.y) - center.y) / result.gradientRadius1
                let normalized = Math.Vector3{cast(f32, x), cast(f32, y), cast(f32, 1 - (x * x + y * y))}
                if Math.isFinite(normalized.x) and
                   Math.isFinite(normalized.y) and
                   Math.isFinite(normalized.z)
                {
                    result.radialFocus = normalized
                }
            }
        }

        return result
    }

    // Fills every gradient's unstated attributes from the chain of gradients it references.
    //
    // The chain is followed after the whole document is read, so a gradient may name one defined
    // further down, and it is bounded: a reference that loops back on itself stops contributing
    // instead of hanging, and a reference to nothing leaves the gradient with its own values.
    mtd resolveGradientInheritance()
    {
        // Values can be edited in slot order while the keys and table capacity stay fixed.
        let lookup: *const HashTable!{string, Gradient} = ref .gradients
        for ref id, resolved in .gradients where resolved.href.count and resolved.href != deref id
        {
            var visited: StaticArray!{maybe *const Gradient, MaxInheritanceDepth + 1}
            visited.add(resolved)

            var current = resolved.href
            while current.count and visited.count <= MaxInheritanceDepth
            {
                let base = lookup.tryFind(current)
                if not base
                {
                    break
                }

                let from = ref base.value
                if visited.contains(from)
                {
                    break
                }

                visited.add(from)

                if not resolved.specified.x1
                {
                    resolved.x1 = from.x1
                    resolved.specified.x1 = from.specified.x1
                }

                if not resolved.specified.y1
                {
                    resolved.y1 = from.y1
                    resolved.specified.y1 = from.specified.y1
                }

                if not resolved.specified.x2
                {
                    resolved.x2 = from.x2
                    resolved.specified.x2 = from.specified.x2
                }

                if not resolved.specified.y2
                {
                    resolved.y2 = from.y2
                    resolved.specified.y2 = from.specified.y2
                }

                if not resolved.specified.cx
                {
                    resolved.cx = from.cx
                    resolved.specified.cx = from.specified.cx
                }

                if not resolved.specified.cy
                {
                    resolved.cy = from.cy
                    resolved.specified.cy = from.specified.cy
                }

                if not resolved.specified.r
                {
                    resolved.r = from.r
                    resolved.specified.r = from.specified.r
                }

                if not resolved.specified.fx
                {
                    resolved.fx = from.fx
                    resolved.specified.fx = from.specified.fx
                }

                if not resolved.specified.fy
                {
                    resolved.fy = from.fy
                    resolved.specified.fy = from.specified.fy
                }

                if not resolved.specified.fr
                {
                    resolved.fr = from.fr
                    resolved.specified.fr = from.specified.fr
                }

                if not resolved.specified.units
                {
                    resolved.userSpace       = from.userSpace
                    resolved.specified.units = from.specified.units
                }

                if not resolved.specified.spread
                {
                    resolved.spread = from.spread
                    resolved.specified.spread = from.specified.spread
                }

                if not resolved.specified.transform
                {
                    resolved.transform = from.transform
                    resolved.specified.transform = from.specified.transform
                }

                if not resolved.specified.stops and from.stops.count
                {
                    resolved.stops = from.stops
                    resolved.specified.stops = true
                }

                current = from.href
            }
        }
    }

    mtd storeGradient(gradient: *Gradient, shape: *Shape, opacity: f32, paintTransform: u64)->u64
    {
        let transform = .paintTransformAt(paintTransform)

        // The bounding box is in the element's space, before its outer transform.
        // Keep the existing fast page-space bounds for untransformed paths and linear paints.
        let objectRadial = gradient.kind == .Radial and not gradient.userSpace and not transform.isIdentity()
        let toLocal      = objectRadial ? transform.inverse() : Math.Transform2.Identity
        var min          = Vector2.Max
        var max          = Vector2.Min
        if shape.deferred == .Rect
        {
            let rect = ref .drawing.primitives[shape.geometry - 1]
            min = rect.first
            max = rect.second
            if objectRadial
            {
                let first = toLocal.transformPoint(min)
                let last  = toLocal.transformPoint(max)
                min = Vector2.min(first, last)
                max = Vector2.max(first, last)
            }
        }
        else if gradient.userSpace
        {
            // Preserve the decode-time curve tolerance for the first paint at draft quality.
            for ref owner in .drawing.pathsFor(shape).paths where owner.get().hasCurves()
            {
                let path = owner.getMutable()
                path.flattenPoints(.Normal, 1)
            }
        }
        else
        {
            // A bounding-box gradient needs the flattened bounds. Polygon simplicity, winding
            // and tessellation are only needed when the contour is actually painted.
            for ref owner in .drawing.pathsFor(shape).paths
            {
                let path = owner.getMutable()
                path.flattenPoints(.Normal, 1)
                if objectRadial
                {
                    for point in path.polygon.points
                    {
                        let local = toLocal.transformPoint(point)
                        min = Vector2.min(min, local)
                        max = Vector2.max(max, local)
                    }
                }
                else
                {
                    min = Vector2.min(min, path.minBounds)
                    max = Vector2.max(max, path.maxBounds)
                }
            }
        }

        // User-space coordinates depend on the transform, independently of the shape bounds.
        if gradient.userSpace and
           gradient.cachedBrush and
           gradient.cachedOpacity == opacity and
           Memory.compare(ref gradient.cachedTransform, ref transform, #sizeof(Math.Transform2)) == 0
        {
            return gradient.cachedBrush
        }

        var entry: SvgGradientBrush
        entry.brush = .gradientBrush(gradient, ref transform, min, max)
        entry.brush.multiplyOpacity(opacity)
        if gradient.stops.count
        {
            if not gradient.cachedStops
            {
                .drawing.gradientStops.add(gradient.stops)
                gradient.cachedStops = .drawing.gradientStops.count
            }

            entry.stops = gradient.cachedStops
        }

        .drawing.gradientBrushes.add(#move entry)
        let index = .drawing.gradientBrushes.count
        if gradient.userSpace
        {
            gradient.cachedBrush     = index
            gradient.cachedTransform = transform
            gradient.cachedOpacity   = opacity
        }

        return index
    }

    // Finds the brush of each paint server that a shape names. The content of a pattern adds shapes, whose
    // paints are resolved in turn.
    mtd resolvePaints() fail
    {
        var scopeIndex = 0_u64
        var index      = 0_u64
        while index < .drawing.shapes.count
        {
            while scopeIndex < .patternScopes.count and index >= .patternScopes[scopeIndex].endShape
            {
                scopeIndex += 1
            }

            let isInside       = scopeIndex < .patternScopes.count and index >= .patternScopes[scopeIndex].firstShape
            let enclosing      = isInside ? scopeIndex + 1 : 0_u64
            var shape          = ref .drawing.shapes[index]
            let paintTransform = shape.paintTransform
            if paintTransform
            {
                shape.fillGradient = 0
            }

            if shape.hasFill and shape.fillPaintId
            {
                let opacity = shape.fillOpacity
                let paint   = try .resolvePaint(shape.fillPaintId, index, opacity, paintTransform, enclosing)
                shape              = ref .drawing.shapes[index]
                shape.fillGradient = paint.brush
                shape.hasFill      = paint.brush != 0 or paint.color.a != 0
                shape.fillColor    = paint.color
            }

            if let stroke = .drawing.strokeFor(shape) where stroke.paintId
            {
                let paint    = try .resolvePaint(stroke.paintId, index, stroke.opacity, paintTransform, enclosing)
                let resolved = unwrap .drawing.strokeFor(ref .drawing.shapes[index])
                resolved.gradient = paint.brush
                resolved.enabled  = resolved.enabled and (paint.brush != 0 or paint.color.a != 0)
                resolved.color    = paint.color
            }

            index += 1
        }
    }

    // Returns the brush of a paint server plus one, or the color that replaces it.
    mtd resolvePaint(reference, shapeIndex: u64, opacity: f32, paintTransform, enclosing: u64)->struct { brush: u64, color: Color } fail
    {
        let {id, fallback} = splitPaintReference(.referenceNames[reference - 1])
        if let gradient = .gradients.tryFind(id)
        {
            return {.storeGradient(ref gradient.value, ref .drawing.shapes[shapeIndex], opacity, paintTransform), {}}
        }

        // Nothing draws the shapes of a definition.
        if .drawing.shapes[shapeIndex].hidden
        {
            return {0, {}}
        }

        let {index, isValid} = try .placePattern(id, shapeIndex, .paintTransformAt(paintTransform), enclosing)
        if index
        {
            var entry: SvgGradientBrush
            entry.pattern = index
            entry.brush.multiplyOpacity(opacity)
            .drawing.gradientBrushes.add(#move entry)
            return {.drawing.gradientBrushes.count, {}}
        }

        let {color, enabled} = readColor(fallback)
        return {0, isValid or not fallback.count or not enabled ? Color.fromArgb(Argb.Zero) : applyPaintOpacity(color, opacity)}
    }

    // Gives a pattern the attributes and the content of the patterns it refers to.
    mtd resolvePatternInheritance(pattern: *PatternDefinition, id: string)
    {
        pattern.isResolved = true
        pattern.base       = pattern.hasContent ? id : ""

        var current = ref pattern.attributes
        for _ in MaxInheritanceDepth
        {
            let href = current.tryFind(.Href) orelse current.tryFind(.XlinkHref)
            let next = href ? .patterns.tryFind(fragmentName(href.value)) : null
            if not next
            {
                break
            }

            current = ref next.value.attributes
            for kind in [AttributeKind.X, .Y, .Width, .Height, .PatternUnits, .PatternContentUnits, .GradientTransform, .ViewBox, .PreserveAspectRatio]
            {
                let inherited = pattern.attributes.tryFind(kind) ? null : current.tryFind(kind)
                if inherited
                {
                    pattern.attributes.add(kind, inherited.value)
                }
            }

            if not pattern.base.count and next.value.hasContent
            {
                pattern.base = next.key
            }
        }
    }

    // Places the tile of a pattern for one shape, and returns its index plus one. A valid pattern can paint
    // nothing, while the fallback color replaces one that is not valid.
    mtd placePattern(id: string, shapeIndex: u64, transform: Math.Transform2, enclosing: u64)->struct { index: u64, isValid: bool } fail
    {
        const MaxDepth = 8

        let entry = .patterns.tryFind(id)
        if not entry
        {
            return {0, false}
        }

        if not entry.value.isResolved
        {
            .resolvePatternInheritance(ref entry.value, entry.key)
        }

        let attributes = ref entry.value.attributes
        let baseId     = entry.value.base
        let width      = .geoLength(attributes, .Width, {})
        let height     = .geoLength(attributes, .Height, {})
        if not baseId.count or width.value <= 0 or height.value <= 0
        {
            return {0, false}
        }

        // A pattern inside its own content paints nothing.
        var depth  = 0
        var parent = enclosing
        while parent
        {
            depth += 1
            if depth >= MaxDepth or .patternScopes[parent - 1].pattern == baseId
            {
                return {0, true}
            }

            parent = .patternScopes[parent - 1].parent
        }

        let units           = attributes.tryFind(.PatternUnits)
        let contentUnits    = attributes.tryFind(.PatternContentUnits)
        let viewBox         = attributes.tryFind(.ViewBox)
        let userSpace       = units != null and units.value == "userSpaceOnUse"
        let contentInBounds = not viewBox and contentUnits != null and contentUnits.value == "objectBoundingBox"
        var bounds: Rectangle
        if not userSpace or contentInBounds
        {
            bounds = .shapeBounds(ref .drawing.shapes[shapeIndex], ref transform)
            if bounds.width <= 0 or bounds.height <= 0
            {
                return {0, true}
            }
        }

        let tile = Rectangle{.gradientCoordinate(.geoLength(attributes, .X, {}), bounds.x, bounds.width, .drawing.width, userSpace),
                             .gradientCoordinate(.geoLength(attributes, .Y, {}), bounds.y, bounds.height, .drawing.height, userSpace),
                             .gradientCoordinate(width, 0, bounds.width, .drawing.width, userSpace),
                             .gradientCoordinate(height, 0, bounds.height, .drawing.height, userSpace)}
        var placed = Math.Transform2.createTranslation(tile.x, tile.y)
        if let authored = attributes.tryFind(.GradientTransform)
        {
            placed.multiply(composeTransformList(authored.value, transform))
        }
        else
        {
            placed.multiply(transform)
        }

        // The tile keeps the scale of the drawing, which the curves of its content are made for.
        let scale = transformScale(placed)
        let size  = Vector2{tile.width, tile.height} * scale
        if not (scale > 0) or
           not size.isFinite() or
           size.x <= 0 or
           size.y <= 0 or
           not (Vector2{placed.tx, placed.ty}).isFinite()
        {
            return {0, true}
        }

        var toDrawing = Math.Transform2.createScale(1 / scale, 1 / scale, 0, 0)
        toDrawing.multiply(placed)
        let placementCount = .patternPlacements.count
        for i in placementCount - Math.min(placementCount, MaxPatternLookback) until placementCount
        {
            let previous = ref .patternPlacements[i]
            if previous.pattern == entry.key and
               previous.width == size.x and
               previous.height == size.y and
               Memory.compare(ref previous.transform, ref toDrawing, #sizeof(Math.Transform2)) == 0
            {
                return {i + 1, true}
            }
        }

        var toTile = Math.Transform2.Identity
        if viewBox
        {
            var pos        = 0_u64
            let viewX      = scanNumber(viewBox.value, ref pos)
            let viewY      = scanNumber(viewBox.value, ref pos)
            let viewWidth  = scanNumber(viewBox.value, ref pos)
            let viewHeight = scanNumber(viewBox.value, ref pos)
            if viewWidth <= 0 or viewHeight <= 0
            {
                return {0, true}
            }

            let aspect = attributes.tryFind(.PreserveAspectRatio)
            let fit    = fitViewBox({0, 0, tile.width, tile.height}, viewWidth, viewHeight, aspect ? parseViewBoxAspect(aspect.value) : {})
            toTile = Math.Transform2.createTranslation(-viewX, -viewY)
            toTile.multiply(Math.Transform2{fit.scaleX, 0, 0, fit.scaleY, fit.rect.x, fit.rect.y})
        }
        else if contentInBounds
        {
            toTile = Math.Transform2.createScale(bounds.width, bounds.height, 0, 0)
        }

        toTile.multiply(Math.Transform2.createScale(scale, scale, 0, 0))
        let content = try .readPatternContent(baseId, toTile, enclosing)
        if not content
        {
            return {0, true}
        }

        .patternPlacements.add({entry.key, toDrawing, size.x, size.y})
        if .drawing.paintUse.isEmpty()
        {
            .drawing.paintUse.add({})
        }

        .drawing.patterns.add({content: content, width: size.x, height: size.y, transform: toDrawing})
        return {.drawing.patterns.count, true}
    }

    // Reads the content of a pattern into items that only its tile shows, and returns their range plus one.
    mtd readPatternContent(id: string, transform: Math.Transform2, enclosing: u64)->u64 fail
    {
        let count = .patternContents.count
        for i in count - Math.min(count, MaxPatternLookback) until count
        {
            let previous = ref .patternContents[i]
            if previous.pattern == id and
               Memory.compare(ref previous.transform, ref transform, #sizeof(Math.Transform2)) == 0
            {
                return previous.content
            }
        }

        if .replayLength > MaxReplayLength
        {
            return 0
        }

        let entry      = unwrap .patterns.tryFind(id)
        let pattern    = ref entry.value
        let firstShape = .drawing.shapes.count
        let firstItem  = .drawing.items.count
        let firstRange = .drawing.filterScopes.count
        var state      = pattern.state
        state.transform = transform
        .pos            = pattern.pos
        .openElements   = pattern.openElements
        .svgDepth       = 1
        try .parseContent(state)
        .replayLength += .pos - pattern.pos + 256

        let endRange = .drawing.filterScopes.count
        .drawing.filterScopes.add({first: firstItem, end: .drawing.items.count})
        for nested in firstRange until endRange
        {
            .resolveFilterRegion(nested)
            try .resolveMask(nested, 1)
        }

        .patternScopes.add({firstShape, .drawing.shapes.count, id, enclosing})
        .patternContents.add({id, transform, endRange + 1})
        return endRange + 1
    }

    // Returns the box of a shape without its stroke, in the space that `transform` leaves.
    mtd shapeBounds(shape: *Shape, transform: *const Math.Transform2)->Rectangle
    {
        let toLocal = transform.inverse()
        var min     = Vector2.Max
        var max     = Vector2.Min
        for ref owner in .drawing.materializeShape(shape).paths
        {
            let path = owner.getMutable()
            path.flattenPoints(.Normal, 1)
            for point in path.polygon.points
            {
                let local = toLocal.transformPoint(point)
                min = Vector2.min(min, local)
                max = Vector2.max(max, local)
            }
        }

        let size = max - min
        return size.isFinite() and min.isFinite() ? Rectangle{min.x, min.y, size.x, size.y} : {}
    }

    // Appends transformed copies of a definition's shapes and reports the range they occupy.
    //
    // `state` carries the complete transform the copies are placed under, so a `use` offset, a
    // `symbol` viewport and a clip reference all reach here the same way. `hidden` withholds the
    // copies from the paint order, which is what a clip needs: its shapes exist as geometry and
    // are never drawn.
    mtd deferInstance(source: u64, paths: *const LinePathList, transform: Math.Transform2)->u64
    {
        if paths.paths.isEmpty()
        {
            return 0
        }

        var bounds: InstanceBounds
        if let cached = .instanceBounds.tryFind(source)
        {
            bounds = cached.value
        }
        else
        {
            let rect  = paths.controlBounds()
            let first = Vector2{rect.x, rect.y}
            let last  = Vector2{rect.right(), rect.bottom()}

            // The rectangle stores extent instead of the upper corner. Expand both ends
            // enough to cover its reconstruction and the arithmetic of an authored arc.
            let extent  = Vector2.max(Vector2{Math.abs(first.x), Math.abs(first.y)}, Vector2{Math.abs(last.x), Math.abs(last.y)})
            let padding = extent * (8 * Math.ConstF32.Epsilon) + Vector2{0.0001, 0.0001}
            bounds.min = first - padding
            bounds.max = last + padding

            // A turned or sheared ellipse uses cubic controls. Their tangent component is
            // at most 0.553 radii, so they stay within 1.143 radii on either source axis.
            for ref owner in paths.paths
            {
                let path = owner.get()
                for ref element in path.elements where element.type == .Arc
                {
                    bounds.arcPadding = Vector2.max(bounds.arcPadding, Vector2{Math.abs(element.p2.x), Math.abs(element.p2.y)} * 0.25)
                }
            }

            .instanceBounds.add(source, bounds)
        }

        var min, max: Vector2
        if transform.m12 == 0 and transform.m21 == 0 and transform.m11 > 0 and transform.m22 > 0
        {
            min = transform.transformPoint(bounds.min)
            max = transform.transformPoint(bounds.max)
        }
        else
        {
            let low  = bounds.min - bounds.arcPadding
            let high = bounds.max + bounds.arcPadding
            let p0   = transform.transformPoint(low)
            let p1   = transform.transformPoint(Vector2{low.x, high.y})
            let p2   = transform.transformPoint(Vector2{high.x, low.y})
            let p3   = transform.transformPoint(high)
            if not p0.isFinite() or not p1.isFinite() or not p2.isFinite() or not p3.isFinite()
            {
                return 0
            }

            min = Vector2.min(Vector2.min(p0, p1), Vector2.min(p2, p3))
            max = Vector2.max(Vector2.max(p0, p1), Vector2.max(p2, p3))
        }

        if not min.isFinite() or not max.isFinite() or not (max - min).isFinite()
        {
            return 0
        }

        .drawing.instances.add(DeferredInstance{source, transform, min, max})
        return .drawing.instances.count
    }

    //
    // `rootDepth` is the depth of the element a `use` references. The copies inherit from that
    // `use` every property set further out than the referenced element, or not set at all.
    // Zero keeps the paint the definition inherited where it was written.
    mtd instantiate(first, count: u64, state: *GroupState, hidden = false, deferGeometry = false, rootDepth: u32 = 0)->struct { first: u64, count: u64 }
    {
        var result: #returntype
        result.first = .drawing.shapes.count

        let deferPlacement = deferGeometry and not hidden and not state.inDefs
        for i in count
        {
            // Build the transformed copy fully before appending: appending can
            // reallocate the array and invalidate the source borrow.
            var list:                     LinePathList
            var fillColor:                Color
            var fillPaintId, strokeIndex: u64
            var fillOpacity:              f32
            var hasFill, evenOdd:         bool
            var paintTransform:           u64
            var instance:                 u64
            var style:                    DefinitionStyle
            let authored = .definitionStyles.tryFind(first + i)
            let restyled = authored != null and inheritsPaint(ref authored.value.state, state, rootDepth)
            if authored and (restyled or state.inDefs)
            {
                style = authored.value
                inheritPaint(ref style.state, state, rootDepth)
            }

            if authored and not state.inDefs
            {
                let paint = restyled ? ref style.state : ref authored.value.state
                if not paint.isVisible or (not paint.inClip and not paint.hasFill and not paint.hasStroke)
                {
                    continue
                }
            }

            scope
            {
                let src = ref .drawing.shapes[first + i]
                var hasPaintReference = false
                if state.inClip
                {
                    hasFill   = true
                    evenOdd   = style.state.clipEvenOdd
                    fillColor = Color.fromArgb(Argb.White)
                }
                else if restyled
                {
                    let paint = ref style.state
                    hasFill = paint.hasFill
                    evenOdd = paint.evenOdd
                    if hasFill
                    {
                        fillPaintId = .internReference(paint.fillPaintId)
                        fillOpacity = paint.fillOpacity * paint.opacity
                        fillColor   = applyPaintOpacity(paint.fillUsesCurrentColor ? paint.currentColor : paint.fillColor, fillOpacity)
                    }

                    if paint.hasStroke
                    {
                        strokeIndex = .storeStroke(paint, style.dashScale)
                    }

                    hasPaintReference = fillPaintId != 0 or (paint.hasStroke and paint.strokePaintId.count != 0)
                    if hasPaintReference
                    {
                        paintTransform = .storePaintTransform(ref paint.transform)
                    }
                }
                else
                {
                    fillPaintId = src.fillPaintId
                    if fillPaintId
                    {
                        fillOpacity = src.fillOpacity
                    }
                    else
                    {
                        fillColor = src.fillColor
                    }

                    hasFill = src.hasFill
                    evenOdd = src.evenOdd
                    hasPaintReference = fillPaintId != 0
                }

                if let original = (restyled or state.inClip) ? null : .drawing.strokeFor(src)
                {
                    let scale = transformScale(state.transform)
                    hasPaintReference = hasPaintReference or original.paintId != 0
                    if original.sharedStyle and scale == 1
                    {
                        strokeIndex = src.stroke
                    }
                    else
                    {
                        var stroke = deref original
                        stroke.sharedStyle = false
                        stroke.width       *= scale
                        stroke.offset      *= scale
                        if stroke.pattern.count
                        {
                            // A copied range can be the source of a cached calibration.
                            // Later calibrations must leave that source unchanged.
                            stroke.sharedPattern   = true
                            original.sharedPattern = true
                            .scaleDashValues(ref stroke, scale)
                        }

                        .drawing.strokes.add(stroke)
                        strokeIndex = .drawing.strokes.count
                    }
                }

                if hasPaintReference and not restyled
                {
                    // Compose the definition's paint space with the instance's, including its offset.
                    var transform = .paintTransformAt(src.paintTransform)
                    transform.multiply(state.transform)
                    paintTransform = .storePaintTransform(ref transform)
                }

                let paths = .drawing.pathsFor(src)
                if deferPlacement and
                   (hasFill or strokeIndex) and
                   not hasPaintReference
                {
                    instance = .deferInstance(first + i, paths, state.transform)
                }

                if not instance
                {
                    copyContours(ref list, paths, state)
                }
            }

            let shapeIndex = .drawing.shapes.count
            with let shape = .drawing.shapes.emplaceInitAddress()
            {
                .fillPaintId = fillPaintId
                if fillPaintId
                {
                    .fillOpacity = fillOpacity
                }
                else
                {
                    .fillColor = fillColor
                }

                .hasFill        = hasFill
                .evenOdd        = evenOdd
                .stroke         = strokeIndex
                .paintTransform = paintTransform
                .hidden         = hidden or state.inDefs
                if instance
                {
                    .deferred = .Instance
                    .geometry = instance
                }
                else
                {
                    me.drawing.storeContours(shape, #move list)
                }
            }

            if authored and state.inDefs
            {
                style.state.inClip = state.inClip
                .definitionStyles.add(shapeIndex, style)
            }

            if not shape.hidden
            {
                .drawing.items.add(DrawingItem{kind: .Shape, index: shapeIndex, refineBounds: instance != 0})
            }
        }

        result.count = .drawing.shapes.count - result.first
        return result
    }
}

#[Swag.Inline]
private func copyContours(destination: *LinePathList, source: *const LinePathList, state: *const GroupState)
    where ends destination
    where ends destination.paths
{
    for ref owner in source.paths
    {
        let srcPath = owner.get()
        let path    = destination.newPath()
        let origin  = mapPoint(state, srcPath.startPoint.x, srcPath.startPoint.y)
        path.start(origin.x, origin.y)
        for ref element in srcPath.elements
        {
            switch element.type
            {
            case .Line:
                let target = mapPoint(state, element.position.x, element.position.y)
                path.lineTo(target.x, target.y)

            case .Bezier1:
                let target  = mapPoint(state, element.position.x, element.position.y)
                let control = mapPoint(state, element.p1.x, element.p1.y)
                path.bezierTo(target.x, target.y, control.x, control.y)

            case .Bezier2:
                let target   = mapPoint(state, element.position.x, element.position.y)
                let control1 = mapPoint(state, element.p1.x, element.p1.y)
                let control2 = mapPoint(state, element.p2.x, element.p2.y)
                path.bezierTo(target.x, target.y, control1.x, control1.y, control2.x, control2.y)

            case .Arc:

                // An arc stores its center in `position`, its angle
                // interval in `p1`, and its radii in `p2`.
                appendArcElement(path, state, element.position, element.p1, element.p2)

            default:
                Swag.assert(false, "definition uses an unsupported segment type")
            }
        }

        if srcPath.isClosed
        {
            path.close()
        }
    }
}

// How far outside its geometry an antialiased edge lays its fringe, which a rectangle tested
// against a viewport is widened by so an item touching the edge is never rejected.
private const InkFringeMargin = 2.0_f32

private impl Drawing
{
    mtd const pathsFor(shape: *const Shape)->*const LinePathList
    {
        let index = shape.geometry - 1
        return ref .contours[index / ContourChunkSize][index % ContourChunkSize]
    }

    mtd pathsFor(shape: *const Shape)->*LinePathList
    {
        let index = shape.geometry - 1
        return ref .contours[index / ContourChunkSize][index % ContourChunkSize]
    }

    mtd storeContours(shape: *Shape, paths: #move LinePathList)
    {
        if .contourCount % ContourChunkSize == 0
        {
            .contours.emplaceInitAddress().reserve(ContourChunkSize)
        }

        .contours.backPtr().add(#move paths)
        .contourCount  += 1
        shape.geometry = .contourCount
    }

    mtd materializeShape(shape: *const Shape)->*LinePathList
    {
        if shape.deferred == .None
        {
            return .pathsFor(shape)
        }

        if shape.deferred == .Instance
        {
            let instance = ref .instances[shape.geometry - 1]
            if not instance.contours.paths
            {
                let paths = Memory.new!{LinePathList}()
                var state = GroupState{transform: instance.transform}
                copyContours(paths, .pathsFor(ref .shapes[instance.source]), ref state)
                instance.contours.paths = paths
            }

            return instance.contours.paths
        }

        let primitive = ref .primitives[shape.geometry - 1]
        if not primitive.contours.paths
        {
            let paths  = Memory.new!{LinePathList}()
            let first  = primitive.first
            let second = primitive.second
            let path   = paths.newPath()
            if shape.deferred == .Rect
            {
                path.setRectCornersRaw(first.x, first.y, second.x, second.y)
            }
            else if shape.deferred == .Ellipse
            {
                path.setEllipseRaw(first.x, first.y, second.x, second.y)
            }
            else
            {
                path.start(first.x, first.y)
                path.lineTo(second.x, second.y)
            }

            primitive.contours.paths = paths
        }

        return primitive.contours.paths
    }

    mtd const strokeFor(shape: *const Shape)->maybe *const ShapeStroke
    {
        return shape.stroke ? ref .strokes[shape.stroke - 1] : null
    }

    mtd strokeFor(shape: *const Shape)->maybe *ShapeStroke
    {
        return shape.stroke ? ref .strokes[shape.stroke - 1] : null
    }

    // Returns the rectangle this shape can ink, its contours plus whatever a stroke adds
    // around them.
    mtd shapeInkBounds(shape: *const Shape, materialized = false)->Rectangle
    {
        var result: #returntype
        if materialized
        {
            result = .materializeShape(shape).controlBounds()
        }
        else if shape.deferred != .None
        {
            var min, max: Vector2
            if shape.deferred == .Instance
            {
                let instance = ref .instances[shape.geometry - 1]
                min = instance.min
                max = instance.max
            }
            else
            {
                let primitive = ref .primitives[shape.geometry - 1]
                let first     = primitive.first
                let second    = primitive.second
                min = first
                max = second
                if shape.deferred == .Line
                {
                    min = Vector2.min(first, second)
                    max = Vector2.max(first, second)
                }
                else if shape.deferred == .Ellipse
                {
                    min = first - second
                    max = first + second
                }
            }

            let size = max - min
            result = Rectangle{min.x, min.y, size.x, size.y}
        }
        else if shape.scanFill
        {
            return .scanFills[shape.scanFill - 1].bounds
        }
        else
        {
            result = .pathsFor(shape).controlBounds()
        }

        let stroke = .strokeFor(shape)
        if stroke and stroke.enabled
        {
            // Half the width lies either side of the contour, and a miter join reaches at
            // most the miter limit past a corner. A cap never reaches further than a join.
            let margin = Math.abs(stroke.width) * 0.5 * Math.max(stroke.miter, 1.0_f32)
            result.inflate(margin)
        }

        return result
    }
}

// Parses the root viewport's natural image size in CSS pixels without decoding its contents.
//
// The same width, height and view-box rules as [[Pixel.Svg.Drawing.naturalSize]] apply.
// Missing, nonpositive, or unrepresentable natural dimensions fail. Child elements and their
// resources are deliberately not validated; use [[Pixel.Svg.Drawing.parse]] to prepare the complete drawing.
func parseImageSize(text: string)->Vector2 fail
{
    var drawing: Drawing
    var parser = Parser{text: text, drawing: ref drawing, dimensionsOnly: true}
    var root:    GroupState
    try parser.parseStyleSheets()
    try parser.parseContent(root)
    if drawing.width <= 0 or drawing.height <= 0
    {
        fail Swag.SystemError{"SVG document has no valid dimensions"}
    }

    let size = drawing.naturalSize()
    if not validNaturalSize(size)
    {
        fail Swag.SystemError{"SVG document has no finite image size"}
    }

    return size
}

private func validNaturalSize(size: Vector2)->bool =>
    size.x > 0 and size.y > 0 and Math.isFinite(size.x) and Math.isFinite(size.y)

impl Drawing
{
    mtd opDrop()
    {
        for ref primitive in .primitives
        {
            primitive.contours.release()
        }

        for ref instance in .instances
        {
            instance.contours.release()
        }
    }

    mtd opPostCopy()
    {
        for ref primitive in .primitives
        {
            primitive.contours.duplicate()
        }

        for ref instance in .instances
        {
            instance.contours.duplicate()
        }
    }

    // Returns the number of parsed shapes.
    mtd const shapeCount()->u64 => .shapes.count

    // Returns the preferred image dimensions in CSS pixels.
    //
    // Absolute root `width` and `height` attributes determine this size. A missing or relative
    // dimension is inferred from the other dimension and the view-box aspect ratio; if neither
    // dimension is absolute, the view-box size is returned. Nonpositive dimensions are treated
    // as unspecified. This query does not change the user-space coordinates used by
    // [[Pixel.Svg.Drawing.paint]] and [[Pixel.Svg.Drawing.rasterize]].
    mtd const naturalSize()->Vector2
    {
        if .imageSize.x > 0 and .imageSize.y > 0
        {
            return .imageSize
        }

        if .imageSize.x > 0 and .width > 0
        {
            return Vector2{.imageSize.x,
                           cast(f32, cast(f64, .imageSize.x) * cast(f64, .height) / cast(f64, .width))}
        }

        if .imageSize.y > 0 and .height > 0
        {
            return Vector2{cast(f32, cast(f64, .imageSize.y) * cast(f64, .width) / cast(f64, .height)),
                           .imageSize.y}
        }

        return Vector2{.width, .height}
    }

    // Parses an SVG document authored in the supported subset.
    //
    // The result owns its shapes and decoded images. Text supports one-level `tspan`
    // runs with `x`, `y`, `dx`, `dy`, size, family class, anchor, weight, style, letter
    // and word spacing, solid fill, and opacity, and runs along the direction its element
    // is turned by. A positive absolute `textLength` uses either `lengthAdjust` mode
    // when the element's text forms one run. A `textPath` places its text along a referenced `path`, one glyph at a
    // time. `@font-face` rules supply TrueType, OpenType and WOFF faces from `data:` addresses, before the configured
    // ones; a WOFF2 face, a remote one and a damaged one are passed over. Raster images honor `preserveAspectRatio`, with centered `meet`
    // as the default. Patterns repeat tiles in the space of the element they paint. Filters support either a
    // simple blur and offset or shadow, plus graphs in sRGB or linear light with
    // named inputs, flood, matrix, blur, offset, normal blend and selected composite operators.
    // Unsupported graphs leave the source visible.
    //
    // A `clip-path` is instantiated in the space of the element that names it, a `use`
    // draws any element of the document, with a `symbol` or an `svg` fitted into the size it asks for, and
    // markers are placed on authored vertices with the tangent orientation `orient="auto"` states.
    // A reference to an identifier the document does not define leaves its element alone.
    // Missing, nonpositive, or unrepresentable natural dimensions fail.
    //
    // `options` confines external image references and selects the typefaces for text;
    // see [[Pixel.Svg.ParseOptions]]. Unknown elements and attributes are ignored.
    func parse(text: string, options: ParseOptions = {})->Drawing fail =>
        try parseDrawing(text, options, func(parser: *Parser, href: string)->u64 fail => try parser.loadRaster(href))

    // Parses an SVG document that contains vector shapes and text only.
    //
    // Uses the same geometry and paint rules as [[Pixel.Svg.Drawing.parse]]. A visible raster
    // image reference fails without loading it. Use this for vector assets such as icon sheets.
    func parseVector(text: string, options: ParseOptions = {})->Drawing fail =>
        try parseDrawing(text, options, null)

    // Parses the drawing with raster references resolved exclusively by the given caller.
    // Repeated references to the same authored href reuse its image.
    func parseWithRasterResolver(text: string, resolver: RasterResolver, options: ParseOptions = {})->Drawing fail =>
        try parseDrawing(text, options, func(parser: *Parser, href: string)->u64 fail => try parser.loadResolvedRaster(href), resolver)

    private func parseDrawing(text: string, options: ParseOptions, rasterLoader: maybe RasterLoader, rasterResolver: maybe RasterResolver = null)->Drawing fail
    {
        var result: #returntype
        result.preferScanFills = options.preferScanFills

        var parser = Parser{text: text, drawing: ref result, options: options, rasterLoader: rasterLoader, rasterResolver: rasterResolver}

        let root = GroupState{currentColor: options.inheritedColor}
        try parser.parseStyleSheets()
        try parser.parseContent(root)
        parser.resolveTextPaths()
        try parser.resolveEffects()
        parser.resolveGradientInheritance()
        try parser.resolvePaints()
        parser.resolveTextPaths()
        result.filters = #move parser.filters
        result.indexFilterScopes()

        if result.width <= 0 or result.height <= 0
        {
            fail Swag.SystemError{"SVG document has no valid dimensions"}
        }

        if not validNaturalSize(result.naturalSize())
        {
            fail Swag.SystemError{"SVG document has no finite image size"}
        }

        result.measureItems()
        result.measurePaintBlocks()
        if result.preferScanFills
        {
            result.scanInk = result.monochromeScanInk()
        }

        if result.visibleItems >= PaintBlockSize * 64
        {
            var index: PaintIndex
            result.measurePaintBins(ref index.bins)
            if not index.bins.isEmpty() or result.texts.count
            {
                result.paintIndex.add(#move index)
            }
        }

        return result
    }

    // Records what each item can ink, so painting can reject the ones a viewport misses.
    //
    // Shapes and pictures are bounded from the geometry the parser produced. A text block is
    // left unmeasured: its runs are placed by the advances of the runs before them, which only
    // shaping can give, so the first paint measures it and every later one rejects it.
    private mtd measureItems()
    {
        var clip:       s64
        var clipBounds: Rectangle
        for ref item in .items
        {
            switch item.kind
            {
            case .Shape:
                item.bounds    = .shapeInkBounds(ref .shapes[item.index])
                item.hasBounds = true

            case .Image:
                let image = ref .images[item.index]
                item.bounds    = image.transform.transformBounds(image.rect)
                item.hasBounds = true

            case .Text:
                break
            }

            if item.hasBounds and item.clip
            {
                // A group can apply the same complex clip to every one of its children.
                if not .sameClip(item.clip, clip)
                {
                    clip       = item.clip
                    clipBounds = .clipRangeBounds(clip)
                }

                item.bounds.intersect(clipBounds)
            }
        }
    }

    private mtd const measurePaintBlock(first: u64)->PaintBlock
    {
        let end = first + Math.min(PaintBlockSize, .visibleItems - first)
        var result: #returntype = {minimum: Vector2.Max, maximum: Vector2.Min, bounded: true}
        for i in first until end
        {
            let item = ref .items[i]
            if not item.hasBounds
            {
                return {}
            }

            let corner   = Vector2{item.bounds.x, item.bounds.y}
            let opposite = Vector2{item.bounds.right(), item.bounds.bottom()}
            if not finitePoint(corner) or not finitePoint(opposite)
            {
                return {}
            }

            result.minimum = Vector2.min(result.minimum, Vector2.min(corner, opposite))
            result.maximum = Vector2.max(result.maximum, Vector2.max(corner, opposite))
        }

        return result
    }

    private mtd measurePaintBlocks()
    {
        if .visibleItems < PaintBlockSize * 8
        {
            return
        }

        var first = 0_u64
        while first < .visibleItems
        {
            .paintBlocks.add(.measurePaintBlock(first))
            first += Math.min(PaintBlockSize, .visibleItems - first)
        }
    }

    // Bucket widely dispersed items by centre, using both axes for near-square drawings.
    private mtd const measurePaintBins(bins: *Array!{PaintBin}, measuredText = false)
    {
        if .items.count > Swag.U32.Max
        {
            return
        }

        var minimum = Vector2.Max
        var maximum = Vector2.Min
        var spanX, spanY: f64
        for ref block in .paintBlocks
        {
            if not block.bounded
            {
                return
            }

            minimum = Vector2.min(minimum, block.minimum)
            maximum = Vector2.max(maximum, block.maximum)
            spanX   += cast(f64, block.maximum.x) - block.minimum.x
            spanY   += cast(f64, block.maximum.y) - block.minimum.y
        }

        let width  = cast(f64, maximum.x) - minimum.x
        let height = cast(f64, maximum.y) - minimum.y
        let useY   = height > width
        let origin = cast(f64, useY ? minimum.y : minimum.x)
        let extent = useY ? height : width
        let span   = useY ? spanY : spanX
        let spread = cast(f64, .paintBlocks.count) * 0.25
        if extent <= 0 or span < extent * spread
        {
            return
        }

        // Near-square drawings spread through their authored runs on both axes.
        let square  = width > 0 and height > 0 and width <= height * 4 and height <= width * 4
        let useGrid = square and spanX >= width * spread and spanY >= height * spread

        // Text arranged in rows or columns is already culled by its measured runs.
        if measuredText and square and not useGrid
        {
            return
        }

        const GridRows = PaintBinCount / PaintGridColumns
        let densityX = useGrid ? cast(f64, PaintGridColumns) / width : 0.0
        let densityY = useGrid ? cast(f64, GridRows) / height : 0.0

        bins.resize(PaintBinCount)
        let density  = cast(f64, PaintBinCount) / extent
        var occupied = 0
        for index in .visibleItems
        {
            let item  = ref .items[index]
            let first = Vector2{item.bounds.x, item.bounds.y}
            let last  = Vector2{item.bounds.right(), item.bounds.bottom()}
            var bucket: u64
            if useGrid
            {
                let centreX = (cast(f64, first.x) + last.x) * 0.5
                let centreY = (cast(f64, first.y) + last.y) * 0.5
                let column  = cast(u64, Math.clamp((centreX - minimum.x) * densityX, 0.0_f64, cast(f64, PaintGridColumns - 1)))
                let row     = cast(u64, Math.clamp((centreY - minimum.y) * densityY, 0.0_f64, cast(f64, GridRows - 1)))
                bucket = row * PaintGridColumns + column
            }
            else
            {
                let centre = useY ? (cast(f64, first.y) + last.y) * 0.5 : (cast(f64, first.x) + last.x) * 0.5
                bucket = cast(u64, Math.clamp((centre - origin) * density, 0.0_f64, cast(f64, PaintBinCount - 1)))
            }

            let bin   = ref bins[bucket]
            let lower = Vector2.min(first, last)
            let upper = Vector2.max(first, last)
            if bin.indices.isEmpty()
            {
                bin.bounds = PaintBlock{minimum: lower, maximum: upper, bounded: true}
                occupied   += 1
            }
            else
            {
                bin.bounds.minimum = Vector2.min(bin.bounds.minimum, lower)
                bin.bounds.maximum = Vector2.max(bin.bounds.maximum, upper)
            }

            bin.indices.add(cast(u32, index))
        }

        if occupied <= 1
        {
            bins.free()
        }
    }

    // Collect the spatial candidates in authored order when only a small portion is visible.
    private mtd const collectPaintCandidates(transform: Transform2, visible: Rectangle, axisAligned: bool, candidates: *Array!{u32})->bool
    {
        if .paintIndex.isEmpty()
        {
            return false
        }

        let bins = .paintIndex[0].bins.toSlice()
        if not bins.count
        {
            return false
        }

        var selected: StaticArray!{u64, PaintBinCount}
        var count = 0_u64
        for ref bin, index in bins where bin.indices.count and not bin.bounds.misses(transform, visible, axisAligned)
        {
            count += bin.indices.count
            if count > .items.count / 4
            {
                return false
            }

            selected.add(index)
        }

        candidates.reserve(count)
        for index in selected
        {
            candidates.add(bins[index].indices.toSlice())
        }

        if selected.count > 1
        {
            candidates.sort()
        }

        return true
    }

    private mtd storeClip(first, count: u64)->s64
    {
        if count == 1
        {
            return cast(s64, first) + 1
        }

        .clipRanges.add(ClipRange{first, count})
        return -cast(s64, .clipRanges.count)
    }

    private mtd const clipRange(clip: s64)->ClipRange
    {
        if clip > 0
        {
            return ClipRange{cast(u64, clip - 1), 1}
        }

        if clip < 0
        {
            return .clipRanges[cast(u64, -clip - 1)]
        }

        return {}
    }

    // When a whole placement is shared, its first shape's contour identifies the placement.
    private mtd const sameClip(left, right: s64)->bool
    {
        if left == right
        {
            return true
        }

        if not left or not right
        {
            return false
        }

        let a = .clipRange(left)
        let b = .clipRange(right)
        return a.count == b.count and .shapes[a.first].geometry == .shapes[b.first].geometry
    }

    // Returns the rectangle a clip range can keep, which is the union of its shapes.
    private mtd const clipRangeBounds(clip: s64)->Rectangle
    {
        let range = .clipRange(clip)
        var result: #returntype
        for i in range.count
        {
            let bounds = .pathsFor(ref .shapes[range.first + i]).controlBounds()
            if not i
            {
                result = bounds
            }
            else
            {
                result.expandToInclude(bounds)
            }
        }

        return result
    }

    // Paints the drawing with its origin at `(x, y)` of the current path space, scaled by `scale`.
    //
    // Fills follow the fill rule of each shape, normalized when the document is parsed, and
    // strokes honor width, caps, and joins scaled by `scale`.
    mtd paint(painter: *Painter, x, y: f32, scale = 1.0_f32)
        where painter keeps .texts
        where ends any LinePath.polygon.points
        where ends painter.commandBuffer
        where ends painter.vertexBuffer
    {
        // Contours are flattened in drawing units, so a magnified drawing needs the scale to
        // reach the tolerance or its curves show their segments. Shown smaller than its own
        // units the same statement runs the other way: a document poster-sized next to the
        // window it is fitted into holds far more contour points than the window has pixels,
        // and the stroker is told so here rather than walking all of them. The painter buckets
        // the value, so a viewer that zooms continuously re-keys only on doublings.
        //
        // [[Pixel.Svg.Drawing.rasterize]] deliberately declares nothing. A contour keeps the
        // finest flattening anything ever asked it for, so a drawing rasterized at several sizes
        // would carry the tolerance of whichever size came first, and a cached sheet — a theme's
        // icon atlas — would depend on the order its sizes were first requested.
        let previousFlattenScale = painter.flattenScale()
        defer painter.setFlattenScale(previousFlattenScale)
        painter.setFlattenScale(Math.max(scale * painter.contentScale(), 1.0_f32 / 64))

        .paintImpl(painter, x, y, scale)
    }

    // Materializes the shared stops when this placement first reaches the painter.
    private mtd gradientBrushAt(index: u64)->*Brush
    {
        let entry = ref .gradientBrushes[index - 1]
        if entry.stops and entry.brush.gradientStops.isEmpty()
        {
            entry.brush.gradientStops = .gradientStops[entry.stops - 1]
        }

        return ref entry.brush
    }

    private mtd paintShapeCore(painter: *Painter, shape: *Shape, textures: *PatternTextures, cancellable = false)
    {
        if shape.hasFill
        {
            if shape.scanFill
            {
                .scanFills[shape.scanFill - 1].paint(painter, .materializeShape(shape), shape.fillColor, shape.evenOdd)
            }
            else if shape.fillGradient and .gradientBrushes[shape.fillGradient - 1].pattern
            {
                .paintPatternPaths(painter, .materializeShape(shape), ref .gradientBrushes[shape.fillGradient - 1], textures, shape.evenOdd, null)
            }
            else if shape.fillGradient
            {
                painter.fillPath(.materializeShape(shape), deref .gradientBrushAt(shape.fillGradient), shape.evenOdd ? .EvenOdd : .NonZero)
            }
            else
            {
                painter.fillPath(.materializeShape(shape), shape.fillColor, shape.evenOdd ? .EvenOdd : .NonZero)
            }
        }

        let stroke = .strokeFor(shape)
        if stroke and stroke.enabled
        {
            var pen: Pen
            let isPattern = stroke.gradient and .gradientBrushes[stroke.gradient - 1].pattern
            if stroke.gradient and not isPattern
            {
                pen.brush = deref .gradientBrushAt(stroke.gradient)
            }
            else
            {
                pen.brush.color = stroke.color
            }

            pen.size             = stroke.width
            pen.begCapStyle      = stroke.capStyle
            pen.endCapStyle      = stroke.capStyle
            pen.joinStyle        = stroke.joinStyle
            pen.joinMiterLimit   = stroke.miter
            pen.dashOffset       = stroke.offset
            pen.dashFitPerimeter = false
            pen.dashBegCapStyle  = stroke.capStyle == .Round ? .Round : stroke.capStyle == .Square ? .Square : .None
            pen.dashEndCapStyle  = pen.dashBegCapStyle
            if stroke.pattern.count
            {
                let range = stroke.pattern
                pen.pattern.add(.dashValues.toSlice()[range.first until range.first + range.count])
                if Math.abs(stroke.width) > 0.000001
                {
                    for ref value in pen.pattern
                    {
                        deref value /= Math.abs(stroke.width)
                    }
                }

                pen.dashStyle = .Pattern
            }

            if isPattern
            {
                .paintPatternStroke(painter, shape, ref .gradientBrushes[stroke.gradient - 1], textures, ref pen)
                return
            }

            let paths = .materializeShape(shape)
            if not painter.tryRecordMergedStroke(paths, pen, cancellable)
            {
                painter.drawPathList(paths, pen, .Separate, cancellable: cancellable)
            }
        }
    }

    // Returns a texture of the tile at the size it has on the target, or null when it cannot be painted.
    private mtd patternTexture(painter: *Painter, index: u64, textures: *PatternTextures)->maybe *const Texture
    {
        const MaxTileSide   = 4096.0_f32
        const MaxTileWork   = 64_u64 * 1024 * 1024
        const MaxKeptTile   = 1024_u64 * 1024
        const MaxKeptPixels = 32_u64 * 1024 * 1024

        let pattern   = ref .patterns[index]
        var toSurface = pattern.transform
        toSurface.multiply(painter.transform())
        let scaleX = Vector2{toSurface.m11, toSurface.m12}.length() * painter.contentScale()
        let scaleY = Vector2{toSurface.m21, toSurface.m22}.length() * painter.contentScale()
        if not Math.isFinite(pattern.width * scaleX) or not Math.isFinite(pattern.height * scaleY)
        {
            return null
        }

        // The shapes of one paint share the texture of a tile.
        let previous = textures.tryFind(index)
        if previous and previous.value.scaleX == scaleX and previous.value.scaleY == scaleY
        {
            return ref previous.value.texture
        }

        let use = ref .paintUse[0]
        if use.rasterized > MaxTileWork * 2
        {
            return null
        }

        // Many large tiles lose their detail instead of stopping the paint.
        let limit  = use.rasterized <= MaxTileWork ? MaxTileSide : use.rasterized * 2 <= MaxTileWork * 3 ? MaxTileSide / 4 : MaxTileSide / 32
        let width  = Math.clamp(Math.ceil(pattern.width * scaleX - 0.001), 1.0_f32, limit)
        let height = Math.clamp(Math.ceil(pattern.height * scaleY - 0.001), 1.0_f32, limit)
        let pixels = cast(u64, width) * cast(u64, height)
        var tile: Image
        var kept   = ref tile
        if pattern.tile.isValid() and
           pattern.tile.width == cast(s32, width) and
           pattern.tile.height == cast(s32, height)
        {
            kept = ref pattern.tile
        }
        else
        {
            let toRaster = Transform2.createScale(width / pattern.width, height / pattern.height, 0, 0)
            use.rasterized += pixels
            tile = .rasterizeSvgFilterSource(cast(s32, width), cast(s32, height), toRaster, pattern.content)
            if not tile.isValid()
            {
                return null
            }

            if pattern.tile.isValid()
            {
                use.kept     -= cast(u64, pattern.tile.width) * cast(u64, pattern.tile.height)
                pattern.tile = {}
            }

            if pixels <= MaxKeptTile and use.kept + pixels <= MaxKeptPixels
            {
                use.kept     += pixels
                pattern.tile = #move tile
                kept         = ref pattern.tile
            }
        }

        if previous
        {
            painter.releaseTexture(previous.value.texture)
        }

        let entry = textures.findOrAdd(index)
        entry.value = {painter.renderer().addImage(deref kept), scaleX, scaleY}
        return ref entry.value.texture
    }

    // Fills or strokes `paths`, given in the space of the drawing, with the repeated tile.
    private mtd paintPatternPaths(painter: *Painter, paths: *const LinePathList, entry: *const SvgGradientBrush, textures: *PatternTextures, evenOdd: bool, pen: maybe *Pen)
    {
        let pattern = ref .patterns[entry.pattern - 1]
        let texture = .patternTexture(painter, entry.pattern - 1, textures)
        if not texture
        {
            return
        }

        // The brush repeats its tile along the axes of the path, so the path moves to the space of the tile.
        var local: LinePathList
        let toLocal = GroupState{transform: pattern.transform.inverse()}
        copyContours(ref local, paths, ref toLocal)

        let original      = painter.transform()
        let interpolation = painter.interpolationMode()
        var toSurface     = pattern.transform
        toSurface.multiply(original)
        painter.setTransform(toSurface)
        painter.setInterpolationMode(.Linear)
        defer
        {
            painter.setInterpolationMode(interpolation)
            painter.setTransform(original)
        }

        var brush = Brush.createTiled(deref texture)
        brush.setTint(entry.brush.color)
        brush.tileSize = {pattern.width, pattern.height}
        brush.mapOver({0, 0, pattern.width, pattern.height})
        if pen
        {
            pen.brush = brush
            painter.drawPathList(ref local, deref pen, .Separate)
        }
        else
        {
            painter.fillPath(ref local, brush, evenOdd ? .EvenOdd : .NonZero)
        }
    }

    private mtd paintPatternStroke(painter: *Painter, shape: *Shape, entry: *const SvgGradientBrush, textures: *PatternTextures, pen: *Pen)
    {
        // A pen keeps its shape in the space of the tile when that space is only moved, turned or mirrored.
        let placed  = .patterns[entry.pattern - 1].transform
        let axisX   = Vector2{placed.m11, placed.m12}
        let axisY   = Vector2{placed.m21, placed.m22}
        let isRigid = Math.abs(axisX.x * axisY.x + axisX.y * axisY.y) < 0.001 and
                      Math.abs(axisX.lengthSquared() - axisY.lengthSquared()) < 0.001
        if isRigid
        {
            .paintPatternPaths(painter, .materializeShape(shape), entry, textures, false, pen)
            return
        }

        // Otherwise the stroke samples a picture of the tiles that covers it.
        var area      = .shapeInkBounds(shape, materialized: true)
        let toSurface = painter.transform()
        if painter.hasClippingRect()
        {
            var visible = toSurface.inverse().transformBounds(painter.clippingRect())
            visible.inflate(InkFringeMargin)
            area.intersect(visible)
        }

        const MaxPictureSide = 4096.0_f32
        let scaleX = Vector2{toSurface.m11, toSurface.m12}.length() * painter.contentScale()
        let scaleY = Vector2{toSurface.m21, toSurface.m22}.length() * painter.contentScale()
        if area.isEmpty() or
           not Math.isFinite(area.width * scaleX) or
           not Math.isFinite(area.height * scaleY)
        {
            return
        }

        let width  = Math.clamp(Math.ceil(area.width * scaleX), 1.0_f32, MaxPictureSide)
        let height = Math.clamp(Math.ceil(area.height * scaleY), 1.0_f32, MaxPictureSide)
        var cpu:      RenderCpu
        let renderer: IRenderer = ref cpu
        cpu.begin(cast(s32, width), cast(s32, height))

        // The picture is painted over nothing, so its soft edges have to build its alpha.
        cpu.setRenderTargetAlphaCompositing(true)
        var target  = renderer.createRenderTarget(cast(s32, width), cast(s32, height))
        var picture = Painter.create(renderer)
        picture.begin()
        picture.bindRenderTarget(ref target, paintAlpha: false)
        picture.setColorMaskFull()
        picture.clear(Color.fromArgb(Argb.Zero))
        picture.setTransform(Transform2{width / area.width, 0, 0, height / area.height, -area.x * width / area.width, -area.y * height / area.height})

        var margin = area
        margin.inflate(1)
        var rect: LinePathList
        rect.newPath().setRectRaw(margin.x, margin.y, margin.width, margin.height)
        var pictureTextures: PatternTextures
        .paintPatternPaths(ref picture, ref rect, entry, ref pictureTextures, false, null)
        releaseTextures(ref picture, ref pictureTextures)
        picture.unbindRenderTarget()
        picture.end()
        expect renderer.draw(ref picture)

        let image = renderer.readRenderTarget(ref target, 0, 0, cast(s32, width), cast(s32, height))
        renderer.deleteRenderTarget(ref target)
        renderer.end()

        let texture = painter.renderer().addImage(image)
        pen.brush = Brush.createTexture(texture)
        pen.brush.mapOver(area)
        painter.drawPathList(.materializeShape(shape), deref pen, .Separate)
        painter.releaseTexture(texture)
    }

    // Shapes a run with its font and its spacing. The width includes the length that its element asks for.
    private func shapeTextRun(fonts: *FontCache, run: *const SvgTextRun, shaped: *ShapedRun)->struct { font: *Font, width: f32 }
    {
        let size = cast(u32, Math.max(Math.round(run.fontSize), 1.0_f32))
        let font = fonts.createFont(run.typeFace, size, forceBold: run.forceBold, forceItalic: run.forceItalic)
        Painter.shapeRunInto(shaped, run.text.toString(), font, letterSpacing: run.letterSpacing, wordSpacing: run.wordSpacing)
        return {font, run.textLength ? run.textLength : Painter.measureString(shaped).width}
    }

    // Paints the runs of a `textPath` element, one glyph at a time, and returns the rectangle that they cover.
    //
    // The middle of a glyph stands on the path. A glyph whose middle falls outside the path is not drawn.
    // Without a painter, the boxes of the glyphs go to `cells`.
    private mtd const paintPathRuns(painter: maybe *Painter, fonts: *FontCache, cells: maybe *Array!{SvgTextCell}, runs: [..] const SvgTextRun, scratch: *SvgTextScratch, visible: Rectangle, clipRuns: bool)->Rectangle
    {
        var result: #returntype
        if runs[0].path > .textPaths.count
        {
            return result
        }

        let path   = ref .textPaths[runs[0].path - 1]
        let length = path.length()
        if not (length > 0) or not Math.isFinite(length)
        {
            return result
        }

        var count = 0_u64
        while count < runs.count and runs[count].path == runs[0].path
        {
            count += 1
        }

        var position = path.offset
        var across: f32
        if runs[0].anchor != .Start
        {
            var total = 0.0_f32
            for run, index in runs[0 until count]
            {
                total += (index ? run.dx : 0) + shapeTextRun(fonts, run, ref scratch.shaped).width
            }

            position -= runs[0].anchor == .Middle ? total * 0.5 : total
        }

        let outer = painter ? painter.transform() : Transform2.Identity
        if painter
        {
            painter.pushState()
        }

        defer if painter
        {
            painter.popState()
        }

        for run, index in runs[0 until count]
        {
            position += run.dx
            across   += run.dy
            if run.hasX and (index or run.x != 0)
            {
                position = index ? path.offset + run.x : position + run.x
            }

            let {font} = shapeTextRun(fonts, run, ref scratch.shaped)
            let brush  = Brush.createSolid(run.color.withAlphaF32(run.opacity))
            scratch.next.glyphs.clear()
            Painter.shapeRunInto(ref scratch.next, " ", font)
            for glyph in scratch.shaped.glyphs
            {
                let advance = glyph.advanceX * font.scale()
                let middle  = position + glyph.offsetX * font.scale() + advance * 0.5
                position = middle + advance * 0.5
                if middle < 0 or middle > length
                {
                    continue
                }

                let {point, direction} = path.locate(middle)
                let reach = Math.max(run.fontSize, advance) * 1.5 + Math.abs(across)
                let box   = Rectangle{point.x - reach, point.y - reach, reach * 2, reach * 2}
                if result.isEmpty()
                {
                    result = box
                }
                else
                {
                    result.expandToInclude(box)
                }

                if clipRuns and not visible.intersects(outer.transformBounds(box))
                {
                    continue
                }

                var placement = Transform2{direction.x, direction.y, -direction.y, direction.x, point.x, point.y}
                if cells
                {
                    cells.add({{-advance * 0.5, across - font.ascent, advance, font.ascent - font.descent}, placement})
                }

                if not painter
                {
                    continue
                }

                placement.multiply(outer)
                painter.setTransform(placement)
                scratch.next.glyphs.clear()
                scratch.next.glyphs.add(glyph)
                scratch.next.glyphs[0].offsetX = 0
                painter.drawShapedRun(-advance * 0.5, across - font.ascent, ref scratch.next, font, brush)
            }
        }

        return result
    }

    // Paints one text block and returns the drawing-space rectangle its runs covered.
    //
    // Without a painter, the boxes of the runs go to `cells`.
    private mtd const paintText(painter: maybe *Painter, fonts: *FontCache, cells: maybe *Array!{SvgTextCell}, text: *const SvgText, scratch: *SvgTextScratch, visible: Rectangle, clipRuns: bool)->Rectangle
    {
        // The pen is a point plus a distance along the baseline, because a rotated element
        // runs its text along a direction rather than along the drawing's x axis. With no
        // rotation the direction is the x axis and this is the ordinary running position.
        var origin:  Vector2
        var advance: f32

        var inked:    #returntype
        var hasInked: bool

        // An anchor moves all the runs up to the next absolute position.
        var anchorShift: f32
        var leavesPath:  bool
        for run, index in text.runs
        {
            if run.path
            {
                if run.startsPath
                {
                    // Text after the element starts at the end of the path.
                    let path = ref .textPaths[run.path - 1]
                    if not path.points.isEmpty()
                    {
                        origin     = path.points.back()
                        advance    = 0
                        leavesPath = true
                    }

                    let pathBox = .paintPathRuns(painter, fonts, cells, text.runs.toSlice()[index to], scratch, visible, clipRuns)
                    if not pathBox.isEmpty()
                    {
                        if hasInked
                        {
                            inked.expandToInclude(pathBox)
                        }
                        else
                        {
                            inked    = pathBox
                            hasInked = true
                        }
                    }
                }

                continue
            }

            if run.hasX
            {
                origin.x = run.x
                advance  = 0
            }

            let startsChunk = index == 0 or run.hasX or leavesPath
            leavesPath = false

            if run.hasY
            {
                origin.y = run.y
            }

            origin.x += run.dx
            origin.y += run.dy

            let size = cast(u32, Math.max(Math.round(run.fontSize), 1.0_f32))
            let font = fonts.createFont(run.typeFace, size, forceBold: run.forceBold, forceItalic: run.forceItalic)

            // Repeated labels can be measured without shaping their glyphs again. The cache
            // lives for this paint and only keeps runs which use one font for every glyph.
            let authored      = run.text.toString()
            let canCache      = clipRuns and not run.textLength and scratch.remainingLookups and authored.count <= 96
            let letterSpacing = cast #bit(u32, run.letterSpacing)
            let wordSpacing   = cast #bit(u32, run.wordSpacing)
            let cached        = canCache ? scratch.measurements.tryFind(authored) : null
            let reuse         = cached and
                                cached.value.font == font and
                                cached.value.letterSpacing == letterSpacing and
                                cached.value.wordSpacing == wordSpacing

            // Stop probing after a long run of labels with no reusable measurements.
            if canCache
            {
                scratch.remainingLookups = reuse ? TextMeasureCacheSize : scratch.remainingLookups - 1
            }

            var metrics: StringMetrics
            if reuse
            {
                metrics = cached!.value.metrics
            }
            else
            {
                Painter.shapeRunInto(ref scratch.shaped, authored, font, letterSpacing: run.letterSpacing, wordSpacing: run.wordSpacing)
                metrics = Painter.measureString(ref scratch.shaped)
                if canCache and (cached or scratch.measurements.count < TextMeasureCacheSize)
                {
                    var primary = true
                    for glyph in scratch.shaped.glyphs where glyph.font and glyph.font != font
                    {
                        primary = false
                        break
                    }

                    if primary
                    {
                        scratch.measurements.add(authored, SvgTextMeasure{font, metrics, letterSpacing, wordSpacing})
                    }
                }
            }

            var horizontalScale = 1.0_f32
            if run.textLength
            {
                if run.stretchGlyphs and metrics.width > 0
                {
                    let scale = run.textLength / metrics.width
                    if scale > 0 and Math.isFinite(scale)
                    {
                        horizontalScale = scale
                        metrics.width   = run.textLength
                    }
                }
                else if not run.stretchGlyphs and scratch.shaped.glyphs.count > 1
                {
                    let gaps    = cast(f32, scratch.shaped.glyphs.count - 1)
                    let spacing = run.letterSpacing + (run.textLength - metrics.width) / gaps
                    if Math.isFinite(spacing)
                    {
                        Painter.shapeRunInto(ref scratch.shaped, authored, font, letterSpacing: spacing, wordSpacing: run.wordSpacing)
                        metrics.width = run.textLength
                    }
                }
            }

            if startsChunk
            {
                anchorShift = 0
                if run.anchor != .Start
                {
                    var total = metrics.width
                    for next in text.runs.toSlice()[index + 1 to]
                    {
                        if next.hasX or next.path
                        {
                            break
                        }

                        total += next.dx + shapeTextRun(fonts, next, ref scratch.next).width
                    }

                    anchorShift = run.anchor == .Middle ? total * 0.5 : total
                }
            }

            let offset = advance - anchorShift

            // The run is drawn from `font.ascent` above the baseline; its glyphs can reach a
            // little past the recommended extents either way, so the box takes the larger of
            // the two and a margin of its own.
            let above   = Math.max(font.ascent, metrics.ascent)
            let below   = Math.max(font.descent, metrics.descent)
            let rotated = Math.abs(run.rotation) > 0.0001
            var runBox  = Rectangle{origin.x + offset, origin.y - above, metrics.width, above + below}
            if run.textLength and scratch.shaped.hasInk
            {
                let ink    = scratch.shaped.inkBounds
                let fitted = Rectangle{origin.x + offset + ink.x * horizontalScale,
                                       origin.y + ink.y, ink.width * horizontalScale, ink.height}
                runBox.expandToInclude(fitted)
            }

            runBox.inflate(run.fontSize * 0.5)
            var rotation: Transform2
            if rotated
            {
                rotation = Transform2.createRotation(run.rotation, origin.x, origin.y)
                runBox   = rotation.transformBounds(runBox)
            }

            if not hasInked
            {
                inked    = runBox
                hasInked = true
            }
            else
            {
                inked.expandToInclude(runBox)
            }

            advance += metrics.width
            if cells
            {
                cells.add({{origin.x + offset, origin.y - font.ascent, metrics.width, font.ascent - font.descent}, rotated ? rotation : Transform2.Identity})
            }

            if not painter
            {
                continue
            }

            if clipRuns
            {
                var painted = painter.transform().transformBounds(runBox)
                painted.inflate(InkFringeMargin)
                if not visible.intersects(painted)
                {
                    continue
                }
            }

            let transformed = rotated or horizontalScale != 1
            if transformed
            {
                // Stretch the upright glyphs along the baseline before turning the run.
                var placement = rotation
                if horizontalScale != 1
                {
                    placement = Transform2.createScale(horizontalScale, 1, origin.x + offset, origin.y)
                    if rotated
                    {
                        placement.multiply(rotation)
                    }
                }

                painter.pushState()
                placement.multiply(painter.transform())
                painter.setTransform(placement)
            }

            let color = run.color.withAlphaF32(run.opacity)
            if reuse
            {
                Painter.shapeRunInto(ref scratch.shaped, authored, font, letterSpacing: run.letterSpacing, wordSpacing: run.wordSpacing)
            }

            painter.drawShapedRun(origin.x + offset, origin.y - font.ascent, ref scratch.shaped, font, Brush.createSolid(color))
            if transformed
            {
                painter.popState()
            }
        }

        return inked
    }

    private mtd const paintImage(painter: *Painter, image: *const SvgImage)
    {
        // Embedded pictures follow the SVG transform, so nearest-neighbor sampling loses
        // their antialiased detail when the document scales them to its viewport.
        let interpolation = painter.interpolationMode()
        painter.setInterpolationMode(.Linear)
        defer painter.setInterpolationMode(interpolation)

        let drawingToSurface = painter.transform()
        var placed = image.transform
        placed.multiply(drawingToSurface)
        painter.setTransform(placed)
        defer painter.setTransform(drawingToSurface)

        let texture = painter.renderer().addImage(.rasterImages[image.rasterIndex])
        let tint    = Color.fromArgb(Argb.White).withAlphaF32(image.opacity)
        if image.paintRect.isEmpty()
        {
            painter.drawTexture(image.rect, texture, tint)
        }
        else
        {
            // Paint through the viewport while sampling the full fitted raster in user space.
            var brush = Brush.createTexture(texture)
            brush.setTint(tint)
            brush.mapOver(image.paintRect)
            painter.fillRect(image.rect, brush)
        }

        painter.releaseTexture(texture)
    }

    internal mtd paintImpl(painter: *Painter, x, y: f32, scale: f32, cancellable = false, filterScope: u64 = 0)
    {
        #[Swag.Inline]
        func transformAxisAlignedBounds(transform: Transform2, rect: Rectangle)->Rectangle
        {
            // Under an axis-aligned transform, two opposite corners give the full extent.
            let first = transform.transformPoint(Vector2{rect.x, rect.y})
            let last  = transform.transformPoint(Vector2{rect.right(), rect.bottom()})
            if not finitePoint(first) or not finitePoint(last)
            {
                return transform.transformBounds(rect)
            }

            let minimum = Vector2.min(first, last)
            let size    = Vector2.max(first, last) - minimum
            return Rectangle{minimum.x, minimum.y, size.x, size.y}
        }

        #[Swag.Inline]
        func missesPaintViewport(bounds: Rectangle, transform: Transform2, visible: Rectangle, axisAligned: bool)->bool
        {
            var painted = axisAligned ? transformAxisAlignedBounds(transform, bounds) : transform.transformBounds(bounds)
            painted.inflate(InkFringeMargin)
            return not visible.intersects(painted)
        }

        // A drawing is mostly stroke, and a stroke is mostly the bands extruded along it, so its
        // coverage is measured from the centre line instead: two triangles a segment rather than
        // eighteen vertices. On a 1724 by 15036 document fitted to a 4K window that is 4.53
        // million vertices down to 1.76, the frame from 112 ms to 74, and the adapter's share of
        // it from 18 ms to half of one, for the same weight of ink to a third of a percent.
        //
        // Both ways in run through here, which is what keeps them the same picture: a viewport
        // painted small and the same drawing rasterized whole are compared against each other.
        let previousDistanceStrokes = painter.params() & .DistanceStrokes
        painter.setDistanceStrokes(true)
        defer painter.setDistanceStrokes(previousDistanceStrokes != 0)

        painter.pushState()
        defer painter.popState()
        defer painter.resetClippingRegion()

        // The tiles of a pattern are painted by nested calls.
        if not filterScope and not .paintUse.isEmpty()
        {
            .paintUse[0].rasterized = 0
            .paintUse[0].effects    = 0
        }

        // Local drawing space: scale then translate, applied before the current transform.
        let outerTransform = painter.transform()
        var tr = Math.Transform2.createScale(scale, scale, 0, 0)
        tr.multiply(Math.Transform2.createTranslation(x, y))
        tr.multiply(outerTransform)
        painter.setTransform(tr)

        // Keep the clipping region across consecutive items that share it.
        var activeClip: s64

        // What the painter can still reach, in surface space. An item landing outside it is
        // not drawn, and does not stamp its clip either: a document is normally much larger
        // than the window showing it, and a rejected item costs a rectangle test instead of
        // all of its geometry.
        let visible = painter.clippingRect()

        let axisAligned = tr.m12 == 0 and tr.m21 == 0
        let useBlocks   = not filterScope and
                          .filterStarts.isEmpty() and
                          .paintBlocks.count and
                          painter.hasClippingRect()
        let sourceFirst  = filterScope ? .filterScopes[filterScope - 1].first : 0_u64
        let sourceEnd    = filterScope ? .filterScopes[filterScope - 1].end : .visibleItems
        var skipUntil    = sourceFirst
        var candidates:  Array!{u32}
        let useBins      = useBlocks and .collectPaintCandidates(tr, visible, axisAligned, ref candidates)
        let useRuns      = useBlocks and not useBins
        var textScratch: SvgTextScratch
        var measuredText = false
        var textures:    PatternTextures
        defer releaseTextures(painter, ref textures)

        // A cancelled paint can still complete text measurements before it stops.
        defer if measuredText
        {
            for ref block, index in .paintBlocks where not block.bounded
            {
                deref block = .measurePaintBlock(index * PaintBlockSize)
            }

            if .paintIndex.count and .paintIndex[0].bins.isEmpty()
            {
                .measurePaintBins(ref .paintIndex[0].bins, measuredText: true)
            }
        }

        for blockIndex in (useRuns ? .paintBlocks.count : 1_u64)
        {
            var first = sourceFirst
            var end   = useBins ? candidates.count : sourceEnd
            if useRuns
            {
                if .paintBlocks[blockIndex].misses(tr, visible, axisAligned)
                {
                    continue
                }

                first = blockIndex * PaintBlockSize
                end   = first + Math.min(PaintBlockSize, .visibleItems - first)
            }

            for i in first until end
            {
                if cancellable and (i & 63) == 0 and Swag.isCancelled()
                {
                    return
                }

                let itemIndex = useBins ? cast(u64, candidates[i]) : i
                if not .filterStarts.isEmpty()
                {
                    if itemIndex < skipUntil
                    {
                        continue
                    }

                    let graphScope = .filterScopeAt(itemIndex, filterScope)
                    if graphScope
                    {
                        let effectRange = ref .filterScopes[graphScope - 1]
                        let scopeClip   = effectRange.mask ? 0_s64 : effectRange.clip
                        if activeClip != scopeClip
                        {
                            .setPaintClip(painter, scopeClip)
                            activeClip = scopeClip
                        }

                        var painted = true
                        if effectRange.mask
                        {
                            painted = .paintSvgMaskScope(painter, graphScope, tr, visible, cancellable)
                        }
                        else
                        {
                            .paintSvgFilterScope(painter, graphScope, tr, visible, cancellable)
                        }

                        if painted
                        {
                            skipUntil = effectRange.end
                            continue
                        }
                    }
                }

                let item = ref .items[itemIndex]
                if item.hasBounds
                {
                    if missesPaintViewport(item.bounds, tr, visible, useBlocks and axisAligned)
                    {
                        continue
                    }

                    // A conservative bound can make an offscreen reference exchange the active
                    // clip. Use the bounds of an eager contour copy before changing the clip.
                    if item.refineBounds
                    {
                        item.bounds = .shapeInkBounds(ref .shapes[item.index], materialized: true)
                        if item.clip
                        {
                            item.bounds.intersect(.clipRangeBounds(item.clip))
                        }

                        item.refineBounds = false
                        if missesPaintViewport(item.bounds, tr, visible, useBlocks and axisAligned)
                        {
                            continue
                        }
                    }
                }

                if not .sameClip(item.clip, activeClip)
                {
                    .setPaintClip(painter, item.clip)
                    activeClip = item.clip
                }

                switch item.kind
                {
                case .Shape:
                    .paintShapeCore(painter, ref .shapes[item.index], ref textures, cancellable)

                case .Text:
                    let inked = .paintText(painter, painter.renderer().fontCache(), null, ref .texts[item.index], ref textScratch, visible, painter.hasClippingRect())

                    // Where the runs landed is what the block covers, and it is the same at every
                    // scale because a run is shaped in its own upright space.
                    if not item.hasBounds
                    {
                        item.bounds = inked
                        if item.clip
                        {
                            item.bounds.intersect(.clipRangeBounds(item.clip))
                        }

                        item.hasBounds = true
                        measuredText   = true
                    }

                case .Image:
                    .paintImage(painter, ref .images[item.index])
                }
            }
        }
    }

    // Starting a region clears the previous mask. Resetting disables it.
    private mtd setPaintClip(painter: *Painter, incoming: s64)
    {
        if not incoming
        {
            painter.resetClippingRegion()
            return
        }

        let white = Brush.createSolid(Color.fromArgb(Argb.White))
        let range = .clipRange(incoming)
        painter.startClippingRegion(.Set)
        for i in range.count
        {
            let shape = ref .shapes[range.first + i]
            let paths = .pathsFor(shape)
            painter.fillPath(paths, white, shape.evenOdd ? .EvenOdd : .NonZero)
        }

        painter.endClippingRegion()
    }

    // Rasterizes the drawing into an owned image of exactly `width` by `height` pixels.
    //
    // A root view box with `preserveAspectRatio` or differing authored proportions is fitted
    // to the output viewport. In other cases `width` determines the uniform drawing scale.
    // Rasterization is antialiased in software on a transparent ground.
    //
    // `supersample` renders that many samples per axis and box-filters them down,
    // replacing the renderer's screen-space edge feather with near-exact coverage.
    // The default doubles sampling, a good balance for icon and atlas work.
    //
    // An application that already owns a renderer should pass it to the overload
    // below instead: filling the supersampled buffer is the whole cost here, and a
    // GPU backend does it in a fraction of the time.
    mtd rasterize(width, height: s32, supersample: u8 = 2)->Image
        where ends any LinePathList.paths
        where ends any LinePath.polygon.points
    {
        Swag.assert(width > 0 and height > 0)

        var cpu:      RenderCpu
        let renderer: IRenderer = ref cpu
        renderer.init()
        var result = .rasterizeWithSampleTileSide(renderer, width, height, supersample, RasterSampleTileSide, ref cpu)
        renderer.end()
        return result
    }

    // Rasterizes the drawing through `renderer` into an owned image of exactly `width` by `height` pixels.
    //
    // The result is identical whichever backend produces it, up to the raster-edge
    // tolerance the two backends already carry elsewhere. Supersampled work is split
    // into aligned tiles, so the renderer never retains a target larger than 1024 by
    // 1024 samples; only the finished image crosses back to the caller.
    //
    // The renderer must be ready to draw — its context selected and [[Pixel.IRenderer.init]]
    // called — because this records a complete painter submission and executes it.
    // Returns an invalid image when the backend cannot allocate, draw, or read a tile.
    mtd rasterize(renderer: IRenderer, width, height: s32, supersample: u8 = 2)->Image
        where ends any LinePathList.paths
        where ends any LinePath.polygon.points
        where ends renderer
    {
        Swag.assert(width > 0 and height > 0)
        return .rasterizeWithSampleTileSide(renderer, width, height, supersample, RasterSampleTileSide)
    }

    // Rasterizes a region of the drawing into an owned, transparent image.
    //
    // `x` and `y` are pixel offsets from the top left of the scaled view box.
    // `scale` is the number of pixels per view-box unit.
    // Adjacent regions at the same scale share a pixel grid when their offsets differ
    // by whole pixels. Returns an invalid image for invalid dimensions, allocation failure,
    // or when it observes task cancellation through [[Swag.isCancelled]].
    mtd rasterizeRegion(x, y: f32, width, height: s32, scale: f32)->Image
        where ends any LinePathList.paths
        where ends any LinePath.polygon.points
    {
        return .rasterizeRegionTransformed(width, height, {m11: scale, m22: scale, tx: -x, ty: -y})
    }

    // Rasterizes a region of the image that [[Pixel.Svg.Drawing.rasterize]] would produce
    // at `viewport` dimensions, in pixels, including the root SVG aspect rule.
    //
    // `x` and `y` locate the region within the full image. Returns an invalid image for invalid
    // dimensions, allocation failure, or when it observes task cancellation.
    mtd rasterizeRegion(x, y: f32, width, height: s32, viewport: Vector2)->Image
        where ends any LinePathList.paths
        where ends any LinePath.polygon.points
    {
        if viewport.x <= 0 or
           viewport.y <= 0 or
           not Math.isFinite(viewport.x) or
           not Math.isFinite(viewport.y)
        {
            return {}
        }

        var transform = .rasterViewBoxTransform(viewport.x, viewport.y)
        transform.tx -= x
        transform.ty -= y
        return .rasterizeRegionTransformed(width, height, transform)
    }

    private mtd rasterizeRegionTransformed(width, height: s32, transform: Transform2)->Image
    {
        if width <= 0 or
           height <= 0 or
           Swag.isCancelled() or
           transform.m11 <= 0 or
           transform.m22 <= 0 or
           not Math.isFinite(transform.tx) or
           not Math.isFinite(transform.ty) or
           not Math.isFinite(transform.m11) or
           not Math.isFinite(transform.m22)
        {
            return {}
        }

        if .filterStarts.isEmpty() and .scanInk != Swag.U32.Max
        {
            // A scanline uses rows of scratch, independent of the width of the whole view box.
            // Scan the requested region together so a contour is collected only once.
            return .rasterizeScanFills(width, height, Math.max(width, height), transform, cancellable: true)
        }

        var cpu:      RenderCpu
        let renderer: IRenderer = ref cpu
        renderer.init()
        defer renderer.end()
        return .rasterizeTransformed(renderer, width, height, 1, RasterSampleTileSide, ref cpu, transform, viewport: true)
    }

    internal mtd rasterizeSvgFilterSource(width, height: s32, transform: Transform2, rangeIndex: u64)->Image
    {
        var cpu:      RenderCpu
        let renderer: IRenderer = ref cpu
        renderer.init()
        defer renderer.end()
        return .rasterizeTransformed(renderer, width, height, 1, RasterSampleTileSide, ref cpu, transform, viewport: true, filterScope: rangeIndex)
    }

    private mtd const rasterViewBoxTransform(width, height: f32)->Transform2
    {
        if not .hasRasterAspect or cast(f64, width) * cast(f64, .height) == cast(f64, height) * cast(f64, .width)
        {
            let scale = width / .width
            return Transform2.createScale(scale, scale, 0, 0)
        }

        let viewport = Rectangle{0, 0, width, height}
        let fit      = fitViewBox(viewport, cast(f64, .width), cast(f64, .height), .rasterAspect)
        return Transform2{fit.scaleX, 0, 0, fit.scaleY, fit.rect.x, fit.rect.y}
    }

    // Rasterizes with an explicit sampled-tile bound for module tests.
    internal mtd rasterizeWithSampleTileSide(renderer: IRenderer, width, height: s32, supersample: u8, sampleTileSide: s32, cpu: maybe *RenderCpu = null)->Image
    {
        Swag.assert(width > 0 and height > 0)
        Swag.assert(sampleTileSide > 0)

        let ss        = cast(s32, Math.max(supersample, 1_u8))
        let transform = .rasterViewBoxTransform(cast(f32, width) * cast(f32, ss), cast(f32, height) * cast(f32, ss))
        return .rasterizeTransformed(renderer, width, height, ss, sampleTileSide, cpu, transform)
    }

    private mtd rasterizeTransformed(renderer: IRenderer, width, height, ss, sampleTileSide: s32, cpu: maybe *RenderCpu, transform: Transform2, viewport = false, filterScope: u64 = 0)->Image
    {
        if cpu and
           not filterScope and
           .filterStarts.isEmpty() and
           .scanInk != Swag.U32.Max and
           (ss == 1 or
            (width <= sampleTileSide / ss and height <= sampleTileSide / ss))
        {
            let samples = .rasterizeScanFills(width * ss, height * ss, sampleTileSide, transform)
            if ss == 1 or not samples.isValid()
            {
                return samples
            }

            return resolveScanFillSamples(ref samples, width, height, ss, .scanInk)
        }

        let tileWidth     = Math.min(width, Math.max(sampleTileSide / ss, 1))
        let tileHeight    = Math.min(height, Math.max(sampleTileSide / ss, 1))
        let sampledWidth  = tileWidth * ss
        let sampledHeight = tileHeight * ss
        let mask          = .rasterMask()
        let paired        = cpu != null and ss <= 8 and mask == .Color and .canShareMatteCoverage()
        let pairedResolve = paired and ss > 1

        // Strokes use destination alpha as scratch. Recover source-over coverage from two
        // opaque mattes instead: white minus black is the uncovered fraction. Each matte
        // preserves the authored colors and clips, including translucent overlaps.
        var result = Image.create(width, height, .BGRA8)

        // Targets are created at the exact size instead of acquired from the pool, which
        // rounds up to a power of two: the resolve reads the sampled target as a whole,
        // and padding would land inside the box filter. Every tile reuses these same two
        // target sizes, including a partial tile at the right or bottom edge.
        var sampled = renderer.createRenderTarget(sampledWidth, sampledHeight)
        defer renderer.deleteRenderTarget(ref sampled)
        if not sampled.colorBuffer.isValid()
        {
            return {}
        }

        var resolved: RenderTarget
        if ss > 1
        {
            resolved = renderer.createRenderTarget(tileWidth, tileHeight)
        }

        defer if ss > 1
        {
            renderer.deleteRenderTarget(ref resolved)
        }

        if ss > 1 and not resolved.colorBuffer.isValid()
        {
            return {}
        }

        var whiteMatte: RenderTarget
        if paired
        {
            whiteMatte = renderer.createRenderTarget(sampledWidth, sampledHeight)
        }

        defer if paired
        {
            renderer.deleteRenderTarget(ref whiteMatte)
        }

        if paired and not whiteMatte.colorBuffer.isValid()
        {
            return {}
        }

        var whiteResolved: RenderTarget
        if pairedResolve
        {
            whiteResolved = renderer.createRenderTarget(tileWidth, tileHeight)
        }

        defer if pairedResolve
        {
            renderer.deleteRenderTarget(ref whiteResolved)
        }

        if pairedResolve and not whiteResolved.colorBuffer.isValid()
        {
            return {}
        }

        var tileY = 0
        while tileY < height
        {
            let copyHeight = Math.min(tileHeight, height - tileY)
            var tileX      = 0
            while tileX < width
            {
                let copyWidth  = Math.min(tileWidth, width - tileX)
                var mattes: [2] Image
                let matteCount = mask != .Color or paired ? 1_u64 : 2_u64
                let readTarget = ss == 1 ? ref sampled : ref resolved
                for matte in matteCount
                {
                    var painter = Painter.create(renderer)
                    painter.useScanlineFills = cpu != null and .preferScanFills and ss == 1
                    painter.begin()
                    painter.bindRenderTarget(ref sampled)
                    painter.setColorMaskFull()
                    painter.clear(Color.fromArgb(matte == 0 and mask != .Black ? Argb.Black : Argb.White))
                    painter.setColorMaskColor()
                    let clipWidth  = viewport ? copyWidth * ss : sampledWidth
                    let clipHeight = viewport ? copyHeight * ss : sampledHeight
                    painter.pushClippingSurfaceRect({0, 0, cast(f32, clipWidth), cast(f32, clipHeight)})
                    let isUpright = transform.m12 == 0 and
                                    transform.m21 == 0 and
                                    transform.m11 > 0 and
                                    transform.m22 > 0
                    let axes = isUpright ? Vector2{transform.m11, transform.m22} : transform.axisScale()
                    if viewport
                    {
                        painter.setFlattenScale(Math.max(axes.x, axes.y, 1.0_f32 / 64))
                    }

                    let x = transform.tx - cast(f32, tileX * ss)
                    let y = transform.ty - cast(f32, tileY * ss)
                    if not isUpright
                    {
                        painter.setTransform(Transform2{transform.m11, transform.m12, transform.m21, transform.m22, x, y})
                        .paintImpl(ref painter, 0, 0, 1, cancellable: viewport, filterScope: filterScope)
                        painter.setTransform(Transform2.Identity)
                    }
                    else if transform.m11 == transform.m22
                    {
                        .paintImpl(ref painter, x, y, transform.m11, cancellable: viewport, filterScope: filterScope)
                    }
                    else
                    {
                        // `paintImpl` uses one scale for its vector and filter layers. Apply
                        // the remaining vertical scale and tile offset when composing them.
                        painter.setTransform(Transform2{1, 0, 0, transform.m22 / transform.m11, x, y})
                        .paintImpl(ref painter, 0, 0, transform.m11, cancellable: viewport, filterScope: filterScope)
                        painter.setTransform(Transform2.Identity)
                    }

                    painter.popClippingRect()

                    if ss > 1
                    {
                        // The resolve needs opaque samples after strokes use alpha as scratch.
                        // Direct readback consumes only the matte's color channels.
                        painter.setColorMaskAlpha()
                        painter.setBlendingMode(.Copy)
                        painter.fillRect(Rectangle{0, 0, cast(f32, sampledWidth), cast(f32, sampledHeight)}, Argb.White)
                    }

                    painter.unbindRenderTarget()

                    // Average each matte before recovering straight RGB; averaging straight
                    // translucent colors would introduce a fringe along antialiased contours.
                    if ss > 1 and not paired
                    {
                        let dstRect = Math.Rectangle{0, 0, cast(f32, tileWidth), cast(f32, tileHeight)}
                        let srcRect = Math.Rectangle{0, 0, cast(f32, sampledWidth), cast(f32, sampledHeight)}
                        painter.bindRenderTarget(ref resolved)
                        painter.setResolveShader(ss)
                        painter.setColorMaskFull()
                        painter.setBlendingMode(.Copy)
                        painter.clear(Color.fromArgb(Argb.Zero))
                        painter.drawTexture(dstRect, srcRect, sampled.colorBuffer)
                        painter.setDefaultShader()
                        painter.unbindRenderTarget()
                    }

                    painter.end()
                    if viewport and Swag.isCancelled()
                    {
                        painter.discardPendingSubmission()
                        return {}
                    }

                    if paired
                    {
                        cpu!.beginSvgMattes(whiteMatte.colorBuffer)
                    }

                    defer if paired
                    {
                        cpu!.endSvgMattes()
                    }

                    catch renderer.draw(ref painter) { return {} }
                    if viewport and Swag.isCancelled()
                    {
                        return {}
                    }

                    // Preserve a snapshot when the next draw will overwrite this target.
                    if not cpu or matte + 1 < matteCount
                    {
                        mattes[matte] = renderer.readRenderTarget(readTarget, 0, 0, copyWidth, copyHeight)
                        if not mattes[matte].isValid()
                        {
                            return {}
                        }
                    }
                }

                if pairedResolve
                {
                    // Both mattes are complete before either target is sampled.
                    let software = unwrap cpu
                    software.resolveSvgTarget(ref sampled, ref resolved, ss)
                    software.resolveSvgTarget(ref whiteMatte, ref whiteResolved, ss)
                }

                var first:  *const Image = ref mattes[0]
                var second: *const Image = ref mattes[1]
                if cpu
                {
                    // Both borrowed images are consumed before the next renderer operation.
                    let target = cpu.renderTargetImage(readTarget)
                    if not target or not target.isValid()
                    {
                        return {}
                    }

                    if matteCount == 1
                    {
                        first = target
                    }
                    else
                    {
                        second = target
                    }

                    if paired
                    {
                        let white = cpu.renderTargetImage(pairedResolve ? ref whiteResolved : ref whiteMatte)
                        if not white or not white.isValid()
                        {
                            return {}
                        }

                        second = white
                    }
                }

                // A borrowed target is stored bottom-up and can extend below the tile.
                let firstBottom = first.height - copyHeight
                for row in copyHeight
                {
                    let firstMatte  = first.pixels.storage() + cast(u64, firstBottom + cast(s32, row)) * cast(u64, first.rowStride)
                    let resultRow   = result.height - tileY - copyHeight + row
                    let destination = result.pixels.storage() + cast(u64, resultRow) * cast(u64, result.rowStride) + cast(u64, tileX) * result.bytesPerPixel
                    let output      = cast([*] u32, destination)

                    // A monochrome matte keeps its color in a single byte. Expand
                    // four coverage values to straight-alpha pixels together.
                    if mask != .Color
                    {
                        let firstWords = cast([*] const u32, firstMatte)
                        let whiteRgb   = Math.Simd.splat(0x00FF_FFFF_u32)
                        let full       = Math.Simd.splat(255_u32)
                        var column     = 0_s32
                        while copyWidth - column >= 4
                        {
                            let values = Math.Simd.load(firstWords + column) & full
                            let packed = mask == .White ? whiteRgb | (values << 24) :
                                         Math.Simd.select(values == full, whiteRgb, (full - values) << 24)
                            Math.Simd.store(output + column, packed)
                            column += 4
                        }

                        for index in column until copyWidth
                        {
                            let value = cast(u32, firstMatte[index * 4])
                            let alpha = mask == .White ? value : 255 - value
                            let rgb   = mask == .White or not alpha ? 0x00FF_FFFF_u32 : 0_u32
                            output[index] = rgb | (alpha << 24)
                        }

                        continue
                    }

                    let black      = firstMatte
                    let white      = second.pixels.storage() + cast(u64, second.height - copyHeight + cast(s32, row)) * cast(u64, second.rowStride)
                    let blackWords = cast([*] const u32, black)
                    let whiteWords = cast([*] const u32, white)
                    var start      = 0_s32
                    while copyWidth - start >= 4
                    {
                        let a = Math.Simd.load(blackWords + start)
                        let b = Math.Simd.load(whiteWords + start)
                        Math.Simd.store(output + start, resolveMatte4(a, b))
                        start += 4
                    }

                    for column in start until copyWidth
                    {
                        // Identical matte colors have full coverage. Strokes may have
                        // used the black matte's alpha byte as scratch.
                        let blackRgb = blackWords[column] & 0x00FF_FFFF
                        let whiteRgb = whiteWords[column] & 0x00FF_FFFF
                        if blackRgb == whiteRgb
                        {
                            output[column] = blackRgb | 0xFF00_0000
                            continue
                        }

                        if blackRgb == 0 and whiteRgb == 0x00FF_FFFF
                        {
                            output[column] = 0x00FF_FFFF
                            continue
                        }

                        let offset = cast(u64, column) * 4
                        var uncovered: s32
                        for channel in 3_u32
                        {
                            uncovered += cast(s32, white[offset + channel]) - cast(s32, black[offset + channel])
                        }

                        let alpha = Math.clamp(255 - (uncovered + 1) / 3, 0, 255)
                        destination[offset + 3] = cast(u8, alpha)
                        for channel in 3_u32
                        {
                            destination[offset + channel] = alpha == 0 ? 255_u8 : cast(u8, Math.min((cast(s32, black[offset + channel]) * 255 + alpha / 2) / alpha, 255))
                        }
                    }
                }

                tileX += tileWidth
            }

            tileY += tileHeight
        }

        return result
    }

    #[Swag.Inline]
    func resolveMatte4(black, white: Math.Simd.U32x4)->Math.Simd.U32x4
    {
        #[Swag.Inline]
        func smallFloat(value: Math.Simd.U32x4)->Math.Simd.F32x4
        {
            return cast #bit(Math.Simd.F32x4, value | 0x4B00_0000_u32) - 8_388_608.0
        }

        #[Swag.Inline]
        func recoverChannel(premultiplied, alpha: Math.Simd.U32x4, divisor: Math.Simd.F32x4)->Math.Simd.U32x4
        {
            // The smallest nonzero fraction is 1/255, wider than the float
            // rounding at these quotients, so truncating gives the integer division.
            let amount  = smallFloat(premultiplied * 255_u32 + (alpha >> 1)) / divisor
            let limited = Math.min(amount, Math.Simd.splat(255.0_f32))
            return cast #bit(Math.Simd.U32x4, Math.Simd.truncateToS32(limited))
        }

        let rgb   = Math.Simd.splat(0x00FF_FFFF_u32)
        let a     = black & rgb
        let b     = white & rgb
        let solid = a == b
        let empty = (a == Math.Simd.splat(0_u32)) & (b == rgb)
        if Math.Simd.bitwiseAnd(solid | empty)
        {
            return Math.Simd.select(solid, a | 0xFF00_0000_u32, rgb)
        }

        let blue     = a & 255_u32
        let green    = (a >> 8) & 255_u32
        let red      = a >> 16
        let blackSum = blue + green + red
        let whiteSum = (b & 255_u32) + ((b >> 8) & 255_u32) + (b >> 16)

        // The signed difference fits in the float mantissa after adding 1024.
        let uncovered = smallFloat(whiteSum + 1025_u32 - blackSum) - 1024.0
        let rounded   = Math.Simd.truncateToS32(uncovered / 3.0)
        let opacity   = 255_s32 - rounded
        let limited   = Math.Simd.select(opacity > Math.Simd.splat(255_s32), Math.Simd.splat(255_s32), opacity)
        let alpha     = cast #bit(Math.Simd.U32x4, limited)
        let visible   = alpha > Math.Simd.splat(0_u32)
        let divisor   = smallFloat(Math.Simd.select(visible, alpha, Math.Simd.splat(1_u32)))
        let outBlue   = recoverChannel(blue, alpha, divisor)
        let outGreen  = recoverChannel(green, alpha, divisor)
        let outRed    = recoverChannel(red, alpha, divisor)
        return Math.Simd.select(visible, outBlue | (outGreen << 8) | (outRed << 16) | (alpha << 24), rgb)
    }

    // All visible items must be unclipped scan fills of the same solid color.
    private mtd const monochromeScanInk()->u32
    {
        var ink = Swag.U32.Max
        for item in .items
        {
            if item.kind != .Shape or item.clip
            {
                return Swag.U32.Max
            }

            let shape = ref .shapes[item.index]
            if not shape.scanFill or shape.stroke or shape.fillPaintId
            {
                return Swag.U32.Max
            }

            let rgb = shape.fillColor.argb & 0x00FF_FFFF
            if ink != Swag.U32.Max and ink != rgb
            {
                return Swag.U32.Max
            }

            ink = rgb
        }

        return ink
    }

    struct ScanFillWork
    {
        scan:    *const ScanFill
        paths:   *LinePathList
        tile:    Rectangle
        color:   Color
        evenOdd: bool
    }

    private mtd blendScanShapesInRows(result: *Image, transform: Transform2, tileSide: s32, items: [..] const DrawingItem)->bool
    {
        let workers = Math.min(cast(u64, Swag.workerCount()), 8_u64)
        if workers < 2 or
           items.count < 512 or
           result.height < 64 or
           result.width > 16_777_216 or
           result.height > 16_777_216
        {
            return false
        }

        let allocator = Memory.workerAllocator()
        if not allocator
        {
            return false
        }

        var work: Array!{ScanFillWork}
        work.reserve(items.count)
        let imageBounds = Rectangle{0, 0, cast(f32, result.width), cast(f32, result.height)}
        var previous: u64
        for item in items
        {
            let shape = ref .shapes[item.index]

            // Each geometry list belongs to a single shape preparation job.
            if shape.deferred != .None or shape.geometry <= previous
            {
                return false
            }

            previous = shape.geometry
            if not shape.fillColor.a
            {
                continue
            }

            let scan = ref .scanFills[shape.scanFill - 1]
            var area = transform.transformBounds(scan.bounds)
            area.intersect(imageBounds)
            if area.isEmpty()
            {
                continue
            }

            let left   = Math.floor(area.x)
            let top    = Math.floor(area.y)
            let right  = Math.ceil(area.right())
            let bottom = Math.ceil(area.bottom())
            if not Math.isFinite(left) or
               not Math.isFinite(top) or
               not Math.isFinite(right) or
               not Math.isFinite(bottom)
            {
                return false
            }

            if right - left > cast(f32, tileSide) or bottom - top > cast(f32, tileSide)
            {
                return false
            }

            let paths = .pathsFor(shape)
            if paths.paths.count >= 1024
            {
                return false
            }

            for ref owner in paths.paths
            {
                let path = owner.get()
                if path.polygon.points.allocator and path.polygon.points.allocator != allocator
                {
                    return false
                }
            }

            work.add({scan, paths, {left, top, right - left, bottom - top}, shape.fillColor, shape.evenOdd})
        }

        if work.count < 256
        {
            return false
        }

        let height     = result.height
        let bandHeight = Math.max(16, (height - 1) / cast(s32, workers * 4) + 1)
        let count      = cast(u64, (height - 1) / bandHeight + 1)
        var indices:    [32] Array!{u32}
        var references: u64
        for ref item, index in work
        {
            let first = cast(s32, item.tile.y) / bandHeight
            let last  = (cast(s32, item.tile.bottom()) - 1) / bandHeight
            references += cast(u64, last - first + 1)
            if references > work.count * 4
            {
                return false
            }

            for band in first to last
            {
                indices[band].add(cast(u32, index))
            }
        }

        const ShapeBatch = 128_u64
        let workItems = work.toSlice()
        let scale     = transform.m11
        parallel for |workItems, allocator, scale| batch in (workItems.count - 1) / ShapeBatch + 1
        {
            let first = batch * ShapeBatch
            for index in first until Math.min(first + ShapeBatch, workItems.count)
            {
                for ref owner in workItems[index].paths.paths
                {
                    let path = owner.getMutable()
                    if not path.polygon.points.allocator
                    {
                        path.polygon.points.setAllocator(allocator)
                    }

                    path.flattenPoints(.Normal, scale)
                }
            }
        }

        // Each row range consumes the prepared geometry in the drawing's order.
        var state = {result: result, transform: transform, height: height, bandHeight: bandHeight}
        parallel for |ref state, ref work, ref indices| band in count
        {
            var scratch: ScanScratch
            let top    = cast(s32, band) * state.bandHeight
            let bottom = top + Math.min(state.bandHeight, state.height - top)
            for index in indices[band]
            {
                let item  = ref work[index]
                let y     = cast(s32, item.tile.y)
                let first = Math.max(0, top - y)
                let end   = Math.min(cast(s32, item.tile.height), bottom - y)
                item.scan.blendPreparedRows(item.paths, state.transform, state.result, ref scratch, item.tile, item.color, item.evenOdd, first, end)
            }
        }

        return true
    }

    private mtd rasterizeScanFills(width, height, sampleTileSide: s32, transform: Transform2, cancellable = false)->Image
    {
        var result = Image.create(width, height, .BGRA8)
        if not result.isValid()
        {
            return result
        }

        // Keep the raster API's transparent white in pixels untouched by any fill.
        result.fill(Color.fromArgb(0x00FF_FFFF))
        let visible = Rectangle{0, 0, cast(f32, width), cast(f32, height)}
        var candidates: Array!{u32}
        var selected:   Array!{DrawingItem}
        var items   = .items.toSlice()
        if .collectPaintCandidates(transform, visible, true, ref candidates)
        {
            selected.reserve(candidates.count)
            for index in candidates
            {
                selected.add(.items[index])
            }

            items = selected.toSlice()
        }

        var scratch: ScanScratch
        if items.count < 512 or Swag.workerCount() <= 1
        {
            for item, index in items
            {
                if cancellable and (index & 127) == 0 and Swag.isCancelled()
                {
                    return {}
                }

                .blendScanShape(ref result, ref scratch, transform, sampleTileSide, item.index)
            }

            return cancellable and Swag.isCancelled() ? Image{} : #move result
        }

        var first = 0_u64
        while first < items.count
        {
            if cancellable and Swag.isCancelled()
            {
                return {}
            }

            let shape = ref .shapes[items[first].index]
            if .pathsFor(shape).paths.count >= 1024
            {
                .blendScanShape(ref result, ref scratch, transform, sampleTileSide, items[first].index)
                first += 1
                continue
            }

            var end   = first + 1
            let limit = Math.min(first + 65_536, items.count)
            while end < limit and .pathsFor(ref .shapes[items[end].index]).paths.count < 1024
            {
                end += 1
            }

            let span = items[first until end]
            if not .blendScanShapesInRows(ref result, transform, sampleTileSide, span)
            {
                for item, index in span
                {
                    if cancellable and (index & 127) == 0 and Swag.isCancelled()
                    {
                        return {}
                    }

                    .blendScanShape(ref result, ref scratch, transform, sampleTileSide, item.index)
                }
            }

            first = end
        }

        return cancellable and Swag.isCancelled() ? Image{} : #move result
    }

    private mtd blendScanShape(result: *Image, scratch: *ScanScratch, transform: Transform2, tileSide: s32, index: u64)
    {
        let shape = ref .shapes[index]
        .scanFills[shape.scanFill - 1].blend(.pathsFor(shape), transform, result, scratch, tileSide, shape.fillColor, shape.evenOdd)
    }

    // Match the sampled grid's box resolve after the ordered fills have composed.
    private func resolveScanFillSamples(samples: *const Image, width, height, factor: s32, ink: u32)->Image
    {
        var result = Image.create(width, height, .BGRA8)
        if not result.isValid()
        {
            return result
        }

        let count = cast(u32, factor * factor)
        for y in height
        {
            let target = result.pixels.storage() + cast(u64, y) * cast(u64, result.rowStride)
            let output = cast([*] u32, target)
            for x in width
            {
                var alpha = 0_u32
                for row in factor
                {
                    let source = samples.pixels.storage() + cast(u64, y * factor + row) * cast(u64, samples.rowStride)
                    let block  = source + cast(u64, x * factor) * 4
                    for column in factor
                    {
                        alpha += block[column * 4 + 3]
                    }
                }

                alpha     = (alpha + count / 2) / count
                output[x] = alpha ? ink | (alpha << 24) : 0x00FF_FFFF
            }
        }

        return result
    }

    // Geometry and bitmap images share their coverage when the mattes use one submission.
    private mtd const canShareMatteCoverage()->bool
    {
        if .filters.count or .patterns.count
        {
            return false
        }

        for item in .items where item.kind == .Text
        {
            return false
        }

        return true
    }

    // Detects shapes whose color can be recovered from one matte.
    private mtd const rasterMask()->RasterMask
    {
        var white = true
        var black = true
        for item in .items
        {
            if item.kind != .Shape
            {
                return .Color
            }

            let shape = ref .shapes[item.index]
            if shape.fillPaintId
            {
                return .Color
            }

            if shape.hasFill
            {
                let rgb = shape.fillColor.argb & 0x00FF_FFFF
                white = white and rgb == 0x00FF_FFFF
                black = black and rgb == 0
            }

            let stroke = .strokeFor(shape)
            if stroke
            {
                if stroke.paintId
                {
                    return .Color
                }

                if stroke.enabled
                {
                    let rgb = stroke.color.argb & 0x00FF_FFFF
                    white = white and rgb == 0x00FF_FFFF
                    black = black and rgb == 0
                }
            }

            if not white and not black
            {
                return .Color
            }
        }

        return white ? .White : .Black
    }
}
