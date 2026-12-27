#global public

using Swag, Core, Core.Math

// Executes [[Pixel.Painter]] command streams into deterministic CPU-owned pixel buffers.
//
// A CPU renderer owns its texture descriptors and render targets. It needs no native
// window, graphics context, or GPU driver. Call [[Pixel.RenderCpu.begin]], record and submit a painter,
// then read the surface or an off-screen target back as an [[Pixel.Image]].
//
// Every renderer-independent painter operation, including MSDF font effects, blur, and
// supersampling resolve, is interpreted directly. Custom OpenGL shaders remain specific to
// [[Pixel.RenderOgl]] and are a programmer error when submitted to this backend.
#[Swag.NoCopy, Swag.ReflectPublic]
struct RenderCpu
{
    // Glyph storage and font views owned by this renderer.
    public fonts: FontCache

    internal backdropCache: [2] CpuBackdropCache

    private
    {
        nextHandle: u64 = 1
        generation: TextureGeneration
        textures:   Array!{CpuTexture}

        hdrDisplay:  HdrDisplay
        surface:     Image
        scanScratch: ScanScratch
        areaScratch: AreaScratch
        scanClip:    ScanIntersection

        #[Swag.Owns]
        stackReleasedRT: Array!{maybe *RenderTarget}
        stackRT:         Array!{maybe *RenderTarget}
        curRT:           maybe *RenderTarget

        worldTransform: Transform2 = Transform2.Identity
        modelTransform: Transform2 = Transform2.Identity

        scissorOn:   bool
        scissorRect: Math.Rectangle

        paint:                BrushBinding
        gradientStops:        maybe [..] const GradientStop
        orderedGradientStops: bool
        paintOn:              bool

        // The clipping region is a coverage plane, one byte per device pixel of the target: a
        // region cut along a curve keeps the fraction of each pixel its edge covers, so what is
        // painted through it keeps a smooth edge.
        surfaceStencil: CpuStencil
        stackStencilOn: Array!{bool}     // Regions suspended by the render targets bound inside them.

        font:           maybe *Font
        fontAtlasIndex: s32 = -1
        overlapAlpha:   Array!{u8}
        overlapWritten: Array!{u8}
        overlapRows:    Array!{OverlapRow}
        whiteMatte:     maybe [*] u8
        blurRadius:     f32 = 4

        using raster: RasterState
    }
}

// Two source/result pairs fit a full 4K backdrop without retaining pooled texture padding.
internal struct CpuBackdropCache
{
    source: Image
    result: Image
    key:    CpuBackdropCacheKey
    valid:  bool
    used:   bool
    hits:   u64
}

internal struct CpuBackdropCacheKey
{
    radius, scale: f32
    sourceWidth, sourceHeight, targetWidth, targetHeight: s32
    textureRect, boundRect: Vector4
    transform:     Transform2
}

internal impl CpuBackdropCache
{
    // Each of the two passes owns at most 64 MiB, counting both retained images.
    const MaxBytes = 64_u64 * 1024 * 1024

    func acceptsSize(width, height: s32)->bool => width > 0 and height > 0 and cast(u64, width) <= MaxBytes / 8 / cast(u64, height)

    mtd const retainedBytes()->u64 => .source.pixels.count + .result.pixels.count
}

// A texture of [[Pixel.RenderCpu]], held in system memory.
#[Swag.Opaque]
internal struct CpuTexture
{
    public
    {
        handle:     TextureHandle
        image:      Image
        borrowed:   maybe *const Image
        stencil:    CpuStencil
        planar:     CpuPlanarTexture
        uniformRgb: u32     // Verified constant RGB in BGRA order, with a nonzero marker in the high byte.
    }
}

internal impl CpuTexture
{
    mtd const sourceImage()->*const Image => .borrowed ? .borrowed : ref .image

    func borrowedUniformRgb(image: *const Image)->u32
    {
        #static if Core.BIG_ENDIAN
        {
            return 0
        }

        if (image.pixelFormat != .RGBA8 and image.pixelFormat != .BGRA8) or
           image.byteCount > 16 * 1024
        {
            return 0
        }

        // The borrowed-image contract keeps these straight texels stable until removal.
        let input  = image.pixels.storage()
        let count  = image.byteCount / 4
        let rgb    = cast([*] const u32, input)[0] & 0x00FF_FFFF_u32
        let wanted = Math.Simd.splat(rgb)
        var i      = 0_u64
        while count - i >= 4
        {
            let group = cast #bit(Math.Simd.U32x4, Math.Simd.load(input + i * 4)) & 0x00FF_FFFF_u32
            if not Math.Simd.allTrue(group == wanted)
            {
                return 0
            }

            i += 4
        }

        for index in i until count
        {
            if (cast([*] const u32, input)[index] & 0x00FF_FFFF_u32) != rgb
            {
                return 0
            }
        }

        let bgra = image.pixelFormat == .RGBA8 ? (rgb & 0x0000_FF00_u32) | ((rgb & 255) << 16) | (rgb >> 16) : rgb
        return bgra | 0xFF00_0000_u32
    }
}

// CPU-owned copies of the source planes, sampled before RGB conversion like the GPU shader.
private struct CpuPlanarTexture
{
    luma, chromaB, chromaR: Array!{u8}
    alpha:       Array!{u8}     // Empty for an opaque picture.
    width, height, chromaWidth, chromaHeight: s32 = 0
    matrix:      YuvMatrix = .Bt601
    studioRange: bool      = false
}

// Inclusive device-pixel rectangle a draw batch can touch inside its target.
private struct PixelBounds
{
    minX: s32
    minY: s32
    maxX: s32
    maxY: s32
}

private impl PixelBounds
{
    const Empty = PixelBounds{0, 0, -1, -1}

    // Reports whether the rectangle covers no pixel at all.
    mtd const isEmpty()->bool => .minX > .maxX or .minY > .maxY

    // Returns the number of pixel rows the rectangle spans.
    mtd const rows()->s32 => .maxY - .minY + 1

    // Returns the number of pixels the rectangle spans.
    mtd const area()->u64 => cast(u64, (.maxX - .minX + 1)) * cast(u64, .rows())
}

private struct CpuStencil
{
    pixels: Array!{u8}
    width:  s32
    dirty:  PixelBounds = PixelBounds.Empty
}

private struct OverlapRow
{
    first: s32 = Swag.S32.Max
    last:  s32 = -1
}

private
{
    // Pixel area below which splitting a batch into bands costs more than the rasterization saves.
    const CpuBandPixelThreshold: u64 = 64 * 1024

    // Smallest gradient, which costs more per pixel, that is worth splitting into bands.
    const CpuGradientBandPixelThreshold: u64 = 4096

    // Smallest command stream that can hold a group of draws worth sharing between workers.
    const CpuMinGroupCommands: u64 = 64

    // Rows per raster block, amortizing triangle setup without tying blocks to worker count.
    const CpuBandRows: s32 = 16

    const CpuProgram_Default:  u8 = 0
    const CpuProgram_Simple:   u8 = 1
    const CpuProgram_Font:     u8 = 2
    const CpuProgram_Msdf:     u8 = 3
    const CpuProgram_Blur:     u8 = 4
    const CpuProgram_Resolve:  u8 = 5
    const CpuProgram_Backdrop: u8 = 6

    // Four BGRA pixels share these byte masks in the packed span kernels.
    const CpuBgraRgbMask     = cast(Math.Simd.U8x16, [255_u8, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0])
    const CpuBgraAlphaMask   = cast(Math.Simd.U8x16, [0_u8, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255])
    const CpuBgraRgbMaskWide = cast(Math.Simd.U8x32, [255_u8, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0,
                                                      255_u8, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0])
    const CpuBgraAlphaMaskWide = cast(Math.Simd.U8x32, [0_u8, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255,
                                                        0_u8, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255])

    // Alpha factor of the bitmap font shader per atlas byte: pow(byte / 255, FontGamma).
    //
    // Filled on first use with the exact expression the per-pixel path evaluated, so a lookup
    // returns bit-identical factors. The mutex protects concurrent renderer initialization.
    var g_FontGammaLut:      [256] f32
    var g_FontGammaOpaque:   [256] u8
    var g_FontGammaLutReady: bool
    var g_FontGammaLutMutex: Swag.Mutex
}

// Returns the nearest pixel of a row or a column, for a coordinate that can exceed any integer.
#[Swag.Inline]
private func pixelIndex(coordinate: f32, last: s32)->s32 =>
    coordinate > 0 ? cast(s32, Math.min(coordinate, cast(f32, last))) : 0

private func ensureFontGammaLut()
{
    g_FontGammaLutMutex.lock()
    defer g_FontGammaLutMutex.unlock()

    if g_FontGammaLutReady
    {
        return
    }

    for i in 256
    {
        let gamma = Math.pow(cast(f32, i) / 255.0, FontGamma)
        g_FontGammaLut[i]    = gamma
        g_FontGammaOpaque[i] = cast(u8, Math.clamp(Math.round(255.0 * gamma), 0.0, 255.0))
    }

    g_FontGammaLutReady = true
}

// The settings of the renderer that the pixel loops read. The bands of a draw share them, and nobody changes them meanwhile.
internal struct RasterState
{
    contentScale: f32 = 1     // Device pixels per unit of the painter stream being drawn.

    blendingMode: BlendingMode = Alpha
    colorMask:    ColorMask    = {true, true, true, false}
    program:      u8

    stencilOn:    bool
    stencilWrite: bool
    stencilMode:  ClippingMode = Set

    fontEffect:           FontEffectParams
    overlapMode:          bool
    overlapPass:          u8
    alphaResolve:         bool
    compositeTargetAlpha: bool

    blurAxis:      s32
    resolveFactor: s32 = 1
    backdropPass:  BackdropPass
}

// The rows that a draw can write: all the ones of its target, or the ones of a band. A band writes nothing else.
//
// Every plane has its rows in the order of an image, from the last one to the first one. A plane that the draw does not use is empty.
private struct TargetPlanes
{
    pixels:   [..] u8             // Pixels of the target
    matte:    [..] u8             // The target that is drawn over white at the same time
    stencil:  [..] u8             // Clipping coverage, while it is tested or written
    coverage: [..] u8             // Greatest coverage of each pixel of an overlapping draw
    written:  [..] u8             // Pixels that an overlapping draw has already composited
    spans:    [..] OverlapRow     // Columns that a solid overlapping draw touched

    last:   s32     // Device row that the planes start with
    layout: TargetLayout
}

// What the bands of a range of triangles read.
private struct BandWork
{
    state: *const RasterState
    batch: *const RasterBatch
    bins:  [..] const Array!{u32}     // Triangles of each band, or nothing when each band looks at all of them
    top:   s32
}

private impl BandWork
{
    mtd const drawBand(planes: *const TargetPlanes, first: s32)
    {
        if not .bins.count
        {
            .state.drawTriangleRange(.batch, planes, first, planes.last)
            return
        }

        let vertices = .batch.vertices + .batch.start
        for triangle in .bins[(first - .top) / CpuBandRows]
        {
            .state.drawTriangleBatch(.batch, planes, vertices + triangle, first, planes.last)
        }
    }
}

// How a draw is cut in bands.
private struct BandFrame
{
    layout: *const TargetLayout
    last:   s32     // Device row that the planes start with
    bounds: PixelBounds
    rows:   s32     // Rows of a band
}

// The contours that a painter recorded for its scan fills.
private struct ScanContours
{
    points: [..] const Vector2
    ends:   [..] const u64     // End of each contour in the points
}

// What every band of a target needs to know about it.
private struct TargetLayout
{
    width, height: s32
    rowStride:     s32
    bytesPerPixel: u32
    pixelFormat:   PixelFormat
    alphaMode:     AlphaMode
    colorEncoding: ColorEncoding
}

private impl TargetPlanes
{
    // Draws the device rows of `bounds` in bands of `rows` rows, which the workers share.
    //
    // `work` draws one band in `drawBand`, which receives the planes of this band and its first device row.
    mtd const drawBands!{W}(work: *const W, bounds: PixelBounds, rows: s32)
    {
        let frame = BandFrame{layout: ref .layout, last: .last, bounds: bounds, rows: rows}
        drawParts(work, ref frame, .pixels, .matte, .stencil, .coverage, .written, .spans)
    }

    // The planes are apart from each other, and each one is split alone: a band has its rows of each plane, and no others.
    func drawParts!{W}(work: *const W, frame: *const BandFrame, pixels, matte, stencil, coverage, written: [..] u8, spans: [..] OverlapRow)
    {
        let ownPixels   = bandsOf(pixels, frame, cast(u64, frame.layout.rowStride))
        let ownMatte    = bandsOf(matte, frame, cast(u64, frame.layout.rowStride))
        let ownStencil  = bandsOf(stencil, frame, cast(u64, frame.layout.width))
        let ownCoverage = bandsOf(coverage, frame, cast(u64, frame.layout.width))
        let ownWritten  = bandsOf(written, frame, cast(u64, frame.layout.width))
        let ownSpans    = bandsOf(spans, frame, 1)
        parallel for |const work, const frame, const ownPixels, const ownMatte, const ownStencil, const ownCoverage, const ownWritten, const ownSpans| index in ownPixels.count()
        {
            let first = frame.bounds.minY + cast(s32, ownPixels.count() - 1 - index) * frame.rows
            let own   = TargetPlanes{
                pixels: ownPixels[index],
                matte: ownMatte.count() ? ownMatte[index] : [],
                stencil: ownStencil.count() ? ownStencil[index] : [],
                coverage: ownCoverage.count() ? ownCoverage[index] : [],
                written: ownWritten.count() ? ownWritten[index] : [],
                spans: ownSpans.count() ? ownSpans[index] : [],
                last: Math.min(first + frame.rows - 1, frame.bounds.maxY),
                layout: deref frame.layout}
            work.drawBand(ref own, first)
        }
    }

    // Returns the bands of a plane that has `unit` values for each row.
    //
    // The bands are counted from the last one, as the rows are stored. The rows that are left go to this one, which is the part 0.
    func bandsOf!{T}(plane: [..] T, frame: *const BandFrame, unit: u64)->Swag.Parts!{T}
        where result from plane
    {
        let size = cast(u64, frame.rows) * unit
        if not plane.count
        {
            return Swag.partsOf(plane, size)
        }

        let used = plane[cast(u64, frame.last - frame.bounds.maxY) * unit until cast(u64, frame.last - frame.bounds.minY + 1) * unit]
        return Swag.partsOf(used, size, cast(u64, frame.bounds.rows() % frame.rows) * unit)
    }

    // Returns the place of the first pixel of a device row in the planes of pixels.
    #[Swag.Inline]
    mtd const pixelRow(y: s32)->u64 => cast(u64, .last - y) * cast(u64, .layout.rowStride)

    // Returns the place of the first value of a device row in the planes that have a value for each pixel.
    #[Swag.Inline]
    mtd const maskRow(y: s32)->u64 => cast(u64, .last - y) * cast(u64, .layout.width)

    // Reads the color of a pixel as [[Pixel.Image.pixelColor]] does.
    mtd const color(x, y: s32)->Color
    {
        let format = .layout.pixelFormat
        let pixel  = .pixels[.pixelRow(y) + cast(u64, x) * .layout.bytesPerPixel to][until .layout.bytesPerPixel]
        if .layout.alphaMode == .Straight
        {
            switch format
            {
            case .BGRA8: return {a: pixel[3], r: pixel[2], g: pixel[1], b: pixel[0]}
            case .RGBA8: return {a: pixel[3], r: pixel[0], g: pixel[1], b: pixel[2]}
            case .BGR8:  return {a: 255, r: pixel[2], g: pixel[1], b: pixel[0]}
            case .RGB8:  return {a: 255, r: pixel[0], g: pixel[1], b: pixel[2]}
            default:     break
            }
        }

        return logicalColorAt(pixel, format, .layout.alphaMode, .layout.colorEncoding)
    }

    mtd const setColor(x, y: s32, color: Color)
    {
        writeColor(.pixels[.pixelRow(y) + cast(u64, x) * .layout.bytesPerPixel to][until .layout.bytesPerPixel], .layout.pixelFormat, .layout.alphaMode, color)
    }
}

// Everything a triangle range resolves once, so the pixel loops read plain locals instead of
// re-deriving transforms, clips, formats, paint textures, and font atlases per pixel.
private struct RasterBatch
{
    late vertices: [*] const VertexLayout     // Vertices of the painter
    start:         u32
    count:         u32
    transform:     Transform2
    scanlineFills: bool     // Whether the painter fills with scan lines

    rowStride:   s32
    width:       s32
    height:      s32
    pixelFormat: PixelFormat
    alphaMode:   AlphaMode

    // Device clip, target bounds and scissor folded into one inclusive pixel rectangle.
    clipMinX: s32
    clipMinY: s32
    clipMaxX: s32
    clipMaxY: s32

    solidPaint:        bool     // The paint multiplies by opaque white, which is the identity.
    paint:             maybe *const BrushBinding
    paintStops:        [..] const GradientStop = []
    orderedPaintStops: bool
    paintImage:        maybe *const Image     // Storage of a bound texture paint, resolved once.
    uniformRgb:        u32
    paintPlanar:       maybe *const CpuPlanarTexture     // Source planes for video textures.
    atlas:             maybe *const GlyphAtlas           // Glyph atlas of the bound font, resolved once.
    subRect:           SubRectSampler
    atlasMaxX:         s32
    atlasMaxY:         s32

    blurTaps:        maybe [*] const BlurTap     // Texture blur taps owned by the active draw call.
    blurTapCount:    u64
    blurWeights:     maybe [*] const f32     // Backdrop weights owned by the active draw call.
    blurWeightCount: u64
    backdropPixels:  maybe [*] const Math.Simd.F32x4     // Logical top-down samples prepared once for a Gaussian pass.
}

private struct SubRectSampler
{
    origin, size, span, sharpWidth: Vector2
    minX, minY, maxX, maxY:         s32
    nearest, sharp:                 bool
}

private struct BlurTap
{
    offset: f32
    weight: f32
}

private struct FontLinearAxis
{
    first, second: s32
    fraction:      f32
}

// A position in a glyph atlas, kept as a whole texel and an offset from it in texels.
//
// Where a glyph lands in its atlas depends on the text its font drew before. A normalized
// coordinate rounds at the magnitude of that placement, so the same glyph would shade an
// antialiased pixel a step lighter or darker depending on draw order. The offset from a whole
// texel near the glyph keeps the precision of every sample independent of where the glyph lies.
private struct AtlasPoint
{
    baseX, baseY: s32
    offset:       Vector2
}

private impl AtlasPoint
{
    mtd const moved(delta: Vector2)->AtlasPoint => {.baseX, .baseY, .offset + delta}
}

// How one triangle maps target pixels onto the glyph atlas, in texels from its first vertex.
//
// The vertices of a glyph quad sit on whole texels of its cell, so the differences between
// them, and every interpolated offset, are computed alike wherever the cell lies in the page.
private struct FontFrame
{
    baseX, baseY: s32
    origin:       Vector2     // First vertex, as an offset from the base texel.
    edge1:        Vector2     // Second vertex minus the first, in texels.
    edge2:        Vector2     // Third vertex minus the first, in texels.
    dx:           Vector2     // Texel step of one target pixel to the right.
    dy:           Vector2     // Texel step of one target pixel down.

    tapOffset:   Vector2
    screenRange: f32
}

private impl FontFrame
{
    func from(atlas: *const GlyphAtlas, uv0, uv1, uv2, p0, p1, p2: Vector2, invArea: f32)->FontFrame
    {
        let size  = Vector2{cast(f32, (atlas.width / atlas.bytesPerPixel)), cast(f32, atlas.height)}
        let first = uv0 * size
        var result: FontFrame
        result.baseX  = cast(s32, Math.floor(first.x))
        result.baseY  = cast(s32, Math.floor(first.y))
        result.origin = first - Vector2{cast(f32, result.baseX), cast(f32, result.baseY)}
        result.edge1  = (uv1 - uv0) * size
        result.edge2  = (uv2 - uv0) * size
        result.dx     = (result.edge1 * (p2.y - p0.y) + result.edge2 * (p0.y - p1.y)) * invArea
        result.dy     = (result.edge1 * (p0.x - p2.x) + result.edge2 * (p1.x - p0.x)) * invArea
        return result
    }

    // The texel steps are constant over the entire triangle.
    mtd prepareMsdf()
    {
        let fwX     = Math.abs(.dx.x) + Math.abs(.dy.x)
        let fwY     = Math.abs(.dx.y) + Math.abs(.dy.y)
        let screenX = fwX > 0.000001 ? MsdfRange / fwX : 0.0
        let screenY = fwY > 0.000001 ? MsdfRange / fwY : 0.0
        .screenRange = Math.max(0.5 * (screenX + screenY), 1.0)
        .tapOffset   = {fwX * 0.25, fwY * 0.25}
    }

    // Returns the atlas position of the fragment with barycentric weights `w1` and `w2`.
    #[Swag.Inline]
    mtd const at(w1, w2: f32)->AtlasPoint => {.baseX, .baseY, .origin + .edge1 * w1 + .edge2 * w2}
}

// Writes a color in a pixel of any packed format.
private func writeColor(pixel: [..] u8, format: PixelFormat, alphaMode: AlphaMode, color: Color)
{
    switch #complete format
    {
    case .Yuv420, .Yuv422, .Yuv444:

        // A surface is always packed: this backend converts a planar picture on upload.
        Swag.assert(false, "cannot write one pixel of a planar picture")

    case .Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .GrayF16, .GrayAlphaF16, .GrayF32,
         .GrayAlphaF32, .RGB16, .RGBA16, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32:
        writeLogicalPixelValue(pixel, format, alphaMode, PixelValue{cast(f32, color.r) / 255.0, cast(f32, color.g) / 255.0, cast(f32, color.b) / 255.0, cast(f32, color.a) / 255.0})

    case .BGRA8:
        pixel[0] = color.b
        pixel[1] = color.g
        pixel[2] = color.r
        pixel[3] = color.a

    case .RGBA8:
        pixel[0] = color.r
        pixel[1] = color.g
        pixel[2] = color.b
        pixel[3] = color.a

    case .BGR8:
        pixel[0] = color.b
        pixel[1] = color.g
        pixel[2] = color.r

    case .RGB8:
        pixel[0] = color.r
        pixel[1] = color.g
        pixel[2] = color.b
    }
}

private impl RenderCpu
{
    mtd ensureGeneration()->bool
    {
        if .generation.tag
        {
            return true
        }

        var generation: TextureGeneration
        var outcome:    Swag.Error
        catch { generation = try TextureGeneration.claim() } into outcome
        if outcome.value() != null
        {
            return false
        }

        .generation = generation
        return true
    }

    mtd findTexture(handle: TextureHandle)->maybe *CpuTexture
    {
        if .textures.count
        {
            // Resources created together usually occupy consecutive handles and slots.
            let first = .textures[0].handle
            if handle >= first and handle - first < .textures.count
            {
                let texture = .textures.storage() + (handle - first)
                if texture.handle == handle
                {
                    return texture
                }
            }
        }

        for ref texture in .textures where texture.handle == handle
        {
            return texture
        }

        return null
    }

    mtd removeTextureStorage(handle: TextureHandle)
    {
        for texture, idx in .textures where texture.handle == handle
        {
            .textures.removeAt(idx)
            return
        }
    }

    mtd currentImage()->maybe *Image
    {
        if .curRT
        {
            let texture = .findTexture(.curRT.colorBuffer.handle)
            if texture
            {
                return ref texture.image
            }

            return null
        }

        if .surface.isValid()
        {
            return ref .surface
        }

        return null
    }

    mtd currentStencil()->*CpuStencil
    {
        if .curRT
        {
            let texture = unwrap .findTexture(.curRT.colorBuffer.handle)
            return ref texture.stencil
        }

        return ref .surfaceStencil
    }

    mtd ensureSurface(width, height: s32, background: maybe *const Color = null)
    {
        if width <= 0 or height <= 0
        {
            return
        }

        let reuse = .surface.isValid() and .surface.width == width and .surface.height == height
        if not reuse
        {
            .surface = Image.create(width, height, .BGRA8)
        }

        if let color = background
        {
            .surface.fill(deref color)
            .surfaceStencil = {}
        }
        else if not reuse
        {
            .surface.clear()
            .surfaceStencil = {}
        }
    }

    mtd ensureStencil(width, height: s32)
    {
        let count   = cast(u64, width) * cast(u64, height)
        let stencil = .currentStencil()
        if stencil.width == width and stencil.pixels.count == count
        {
            return
        }

        stencil.pixels.resize(count)
        Memory.clear(stencil.pixels.storage(), count)
        stencil.width = width
        stencil.dirty = PixelBounds.Empty
    }

    mtd clearStencil()
    {
        let stencil = .currentStencil()
        if stencil.dirty.isEmpty()
        {
            return
        }

        RasterState.clearScratchRows(stencil.pixels.storage(), stencil.width, cast(s32, stencil.pixels.count / cast(u64, stencil.width)) - 1, stencil.dirty)
        stencil.dirty = PixelBounds.Empty
    }

    // Returns the transform mapping painter-stream positions to device pixels.
    //
    // The content scale is applied last, so positions and translations scale alike
    // (see RenderOgl.buildModelMatrix).
    mtd deviceTransform()->Transform2
    {
        var result = .worldTransform
        result.multiply(.modelTransform)
        if .contentScale != 1
        {
            result.multiply(Transform2.createScale(.contentScale, .contentScale, 0, 0))
        }

        return result
    }

    // Returns the pixels a triangle range can touch, clipped to the target and the scissor.
    //
    // Rounding matches drawTriangleBatch. The result bounds scratch resets and band splits.
    mtd triangleRangeBounds(image: *Image, painter: *Painter, triangles: *const TriangleBatch, transform: Transform2)->PixelBounds
    {
        var lowest  = Vector2.Max
        var highest = Vector2.Min

        // Each output axis depends on one input axis, so transforming the recorded
        // extrema gives exactly the same bounds as transforming every vertex.
        let axisAligned = (transform.m12 == 0 and transform.m21 == 0) or
                          (transform.m11 == 0 and transform.m22 == 0)
        if axisAligned
        {
            let first = transform.transformPoint(triangles.bbMin)
            let last  = transform.transformPoint(triangles.bbMax)
            lowest  = {Math.min(first.x, last.x), Math.min(first.y, last.y)}
            highest = {Math.max(first.x, last.x), Math.max(first.y, last.y)}
        }
        else
        {
            let start = triangles.start
            let end   = start + triangles.count
            for var i = start; i < end; i += 1
            {
                let p = transform.transformPoint(painter.vertexBuffer[i].pos)
                lowest.x  = Math.min(lowest.x, p.x)
                lowest.y  = Math.min(lowest.y, p.y)
                highest.x = Math.max(highest.x, p.x)
                highest.y = Math.max(highest.y, p.y)
            }
        }

        var result: #returntype
        result.minX = pixelIndex(Math.floor(lowest.x), image.width - 1)
        result.minY = pixelIndex(Math.floor(lowest.y), image.height - 1)
        result.maxX = pixelIndex(Math.ceil(highest.x) - 1, image.width - 1)
        result.maxY = pixelIndex(Math.ceil(highest.y) - 1, image.height - 1)

        if .scissorOn
        {
            result.minX = Math.max(result.minX, cast(s32, .scissorRect.x))
            result.minY = Math.max(result.minY, cast(s32, .scissorRect.y))
            result.maxX = Math.min(result.maxX, cast(s32, .scissorRect.right()) - 1)
            result.maxY = Math.min(result.maxY, cast(s32, .scissorRect.bottom()) - 1)
        }

        return result
    }

    mtd fontAtlas()->maybe *GlyphAtlas
    {
        if not .font or .fontAtlasIndex < 0
        {
            return null
        }

        let cache = .font.cache
        if cast(u64, .fontAtlasIndex) >= cache.atlases.count
        {
            return null
        }

        return ref cache.atlases[cast(u64, .fontAtlasIndex)]
    }
}

private impl RasterState
{
    // Returns an interpolated coverage attribute as a signed distance from the contour.
    //
    // A band carries its ramp in zero to one, and subtracting the contour signs it. A measured
    // stroke carries a signed distance around [[Pixel.StrokeCoverageBias]] instead, because one
    // quad has to describe both of its sides; the two travel in the same batch and are told apart
    // by range. This is the OpenGL fragment program's rule, and the two have to agree to the
    // pixel — see `render.parity.swg`.
    #[Swag.Inline]
    func signedCoverage(raw: f32)->f32
    {
        if raw > StrokeCoverageBias * 0.5
        {
            return 0.5 - Math.abs(raw - StrokeCoverageBias)
        }

        return raw - 0.5
    }

    // Zeroes `bounds` inside a per-pixel plane that starts with the device row `last`.
    func clearScratchRows(plane: [*] u8, width, last: s32, bounds: PixelBounds)
    {
        let runWidth = cast(u64, (bounds.maxX - bounds.minX + 1))
        for var y = bounds.maxY; y >= bounds.minY; y -= 1
        {
            Memory.clear(plane + cast(u64, last - y) * cast(u64, width) + cast(u64, bounds.minX), runWidth)
        }
    }

    func edge(a, b, p: Vector2)->f32 => Math.mulAdd(-(b.y - a.y), p.x - a.x, (b.x - a.x) * (p.y - a.y))

    // Says whether the edge from `a` to `b` owns the pixel centres lying exactly on it.
    //
    // A left edge does, and of the two horizontal edges the lower one does. That is the fill rule
    // of a GPU seen from this top-down surface: OpenGL applies its top-left rule in a window
    // whose rows run upward, so the edge it calls the top one is the lower one here. A one-pixel
    // rule drawn on a whole coordinate therefore lands on the same row on both renderers.
    func isTopLeft(a, b: Vector2)->bool
    {
        let dx = b.x - a.x
        let dy = b.y - a.y
        return dy < 0 or (dy == 0 and dx < 0)
    }

    // Classify the rounded edge bits so the shared-edge tie survives inlining.
    #[Swag.Inline]
    func insideEdge(value: f32, topLeft: bool)->bool
    {
        let bits      = cast #bit(u32, value)
        let magnitude = bits & 0x7FFF_FFFF
        if not magnitude
        {
            return topLeft
        }

        return bits <= 0x7F80_0000
    }

    // A rounded edge test is monotonic along a row. Once its outside columns are
    // trimmed, every interior pixel can use the same coverage without rechecking it.
    #[Swag.Inline]
    func trimEdgeSpan(x0, x1: *s32, a, c, origin: f32, topLeft: bool)
    {
        if a == 0
        {
            if not insideEdge(c, topLeft)
            {
                deref x1 = deref x0 - 1
            }
        }
        else if a > 0
        {
            while deref x0 <= deref x1 and not insideEdge(Math.mulAdd(a, cast(f32, deref x0) + 0.5 - origin, c), topLeft)
            {
                deref x0 += 1
            }
        }
        else
        {
            while deref x0 <= deref x1 and not insideEdge(Math.mulAdd(a, cast(f32, deref x1) + 0.5 - origin, c), topLeft)
            {
                deref x1 -= 1
            }
        }
    }

    // Narrows the columns `x0` to `x1` of one row to those that can pass one edge test.
    //
    // The edge value at pixel centre `sx` is `a * (sx - originX) + c`. A long thin triangle — a
    // stroke band on a diagonal, a spoke of a fan — covers a sliver of its bounding box, and a walk
    // over the box tests mostly pixels outside it. Where `a` is not zero the edge crosses the row
    // once, and every centre on its outer side tests outside, so the row starts or ends there. The
    // bound is moved past that crossing by more than the rounding of the per-pixel test: the
    // narrowed walk skips only pixels the test rejects, and paints the image the box walk paints.
    func narrowEdgeSpan(x0, x1: *s32, a, c, originX: f32)
    {
        // The value is the same across the row, so one negative value rejects all of it.
        if a == 0
        {
            if c < 0
            {
                deref x1 = deref x0 - 1
            }

            return
        }

        let root = originX - c / a
        if not Math.isFinite(root)
        {
            return
        }

        let margin = 1 + 0.000001 * (Math.abs(root - originX) + Math.abs(cast(f32, deref x0) - originX) + Math.abs(cast(f32, deref x1) - originX))
        if a > 0
        {
            let first = root - 0.5 - margin
            if first > cast(f32, deref x1)
            {
                deref x0 = deref x1 + 1
            }
            else if first > cast(f32, deref x0)
            {
                deref x0 = cast(s32, first)
            }
        }
        else
        {
            let last = root - 0.5 + margin
            if last < cast(f32, deref x0)
            {
                deref x1 = deref x0 - 1
            }
            else if last < cast(f32, deref x1)
            {
                deref x1 = cast(s32, last) + 1
            }
        }
    }

    func lerpColor(c0, c1: Color, t: f32)->Color
    {
        let u = Math.saturate(t)
        return Color.fromArgbF32((cast(f32, c0.a) + (cast(f32, c1.a) - c0.a) * u) / 255.0,
                                 (cast(f32, c0.r) + (cast(f32, c1.r) - c0.r) * u) / 255.0,
                                 (cast(f32, c0.g) + (cast(f32, c1.g) - c0.g) * u) / 255.0,
                                 (cast(f32, c0.b) + (cast(f32, c1.b) - c0.b) * u) / 255.0)
    }

    // Bilinear texture filtering keeps the two byte-quantizing lerps of the former float path,
    // but evaluates their weights as 16.16 integers instead of converting twelve intermediate
    // colors through normalized floats for every sampled pixel.
    func lerpByte(c0, c1: u8, weight: u32)->u8
    {
        const One = 65536_u32
        return cast(u8, ((cast(u32, c0) * (One - weight) + cast(u32, c1) * weight) >> 16))
    }

    func bilinearColor(c00, c10, c01, c11: Color, tx, ty: f32)->Color
    {
        let wx = bilinearWeight(tx)
        let wy = bilinearWeight(ty)

        var top, bottom, result: Color
        top.a    = lerpByte(c00.a, c10.a, wx)
        top.r    = lerpByte(c00.r, c10.r, wx)
        top.g    = lerpByte(c00.g, c10.g, wx)
        top.b    = lerpByte(c00.b, c10.b, wx)
        bottom.a = lerpByte(c01.a, c11.a, wx)
        bottom.r = lerpByte(c01.r, c11.r, wx)
        bottom.g = lerpByte(c01.g, c11.g, wx)
        bottom.b = lerpByte(c01.b, c11.b, wx)
        result.a = lerpByte(top.a, bottom.a, wy)
        result.r = lerpByte(top.r, bottom.r, wy)
        result.g = lerpByte(top.g, bottom.g, wy)
        result.b = lerpByte(top.b, bottom.b, wy)
        return result
    }

    #[Swag.Inline]
    func lerpBgra8(c0, c1, weight: u32)->u32
    {
        const Lanes = 0x000000FF000000FF_u64
        const Pair  = 0x00FF00FF_u64
        let a       = cast(u64, c0)
        let b       = cast(u64, c1)
        let inverse = 65536 - cast(u64, weight)

        // Keep the two 16.16 products in separate 32-bit lanes so neither carries into the other.
        let blueRed0    = (a | (a << 16)) & Lanes
        let blueRed1    = (b | (b << 16)) & Lanes
        let greenAlpha0 = ((a >> 8) | (a << 8)) & Lanes
        let greenAlpha1 = ((b >> 8) | (b << 8)) & Lanes
        let blueRed     = ((blueRed0 * inverse + blueRed1 * weight) >> 16) & Lanes
        let greenAlpha  = ((greenAlpha0 * inverse + greenAlpha1 * weight) >> 16) & Lanes
        return cast(u32,
                    ((blueRed | (blueRed >> 16)) & Pair) |
                    (((greenAlpha | (greenAlpha >> 16)) & Pair) << 8))
    }

    // The sign bit of the unsigned weight contributes one whole source difference
    // after the multiply-high. Select that source as the starting value before adding
    // the signed product, including the exact weight of 65536 at the upper endpoint.
    #[Swag.Inline]
    func lerpChannels8(a, b: Math.Simd.U16x8, weight: Math.Simd.S16x8, upper: bool)->Math.Simd.S16x8
    {
        let delta = cast #bit(Math.Simd.S16x8, b - a)
        let start = cast #bit(Math.Simd.S16x8, upper ? b : a)
        return start + Math.Simd.mulHigh(delta, weight)
    }

    #[Swag.Inline]
    internal func lerpBgra8x4(a, b: Math.Simd.U8x16, weight: Math.Simd.S16x8, upper: bool)->Math.Simd.U8x16
    {
        let low  = lerpChannels8(Math.Simd.widenLow(a), Math.Simd.widenLow(b), weight, upper)
        let high = lerpChannels8(Math.Simd.widenHigh(a), Math.Simd.widenHigh(b), weight, upper)
        return Math.Simd.packUnsigned(low, high)
    }

    #[Swag.Inline]
    func lerpChannels16(a, b: Math.Simd.U16x16, weight: Math.Simd.S16x16, upper: bool)->Math.Simd.S16x16
    {
        let delta = cast #bit(Math.Simd.S16x16, b - a)
        let start = cast #bit(Math.Simd.S16x16, upper ? b : a)
        return start + Math.Simd.mulHigh(delta, weight)
    }

    // The eight-pixel form of 'lerpBgra8x4'. Widening and packing both work per half.
    #[Swag.Inline]
    func lerpBgra8x8(a, b: Math.Simd.U8x32, weight: Math.Simd.S16x16, upper: bool)->Math.Simd.U8x32
    {
        let low  = lerpChannels16(Math.Simd.widenLow(a), Math.Simd.widenLow(b), weight, upper)
        let high = lerpChannels16(Math.Simd.widenHigh(a), Math.Simd.widenHigh(b), weight, upper)
        return Math.Simd.packUnsigned(low, high)
    }

    #[Swag.Inline]
    func bilinearWeight(fraction: f32)->u32 => cast(u32, (Math.saturate(fraction) * 65536.0))

    #[Swag.Inline]
    func loadBgra8(row: [*] const u8, x: s32)->u32
    {
        let pixel = cast([*] const u32, row)[x]
        #static if Core.BIG_ENDIAN
        {
            return Swag.byteSwap(pixel)
        }
        else
        {
            return pixel
        }
    }

    #[Swag.Inline]
    func loadColor8!{Format: PixelFormat}(row: [*] const u8, x: s32)->u32
    {
        #static if Format == .BGRA8
        {
            return loadBgra8(row, x)
        }
        else if Format == .Gray8
        {
            return (cast(u32, row[x]) * 0x0001_0101_u32) | 0xFF00_0000_u32
        }
        else if Format == .RGB16 or Format == .RGBA16
        {
            #[Swag.Inline]
            func normalizedWord(value: u16)->u8 => cast(u8, (cast(u32, value) + 128) / 257)

            const Components = Format == .RGBA16 ? 4 : 3
            let samples = cast([*] const u16, row) + cast(u64, x) * Components
            let alpha   = Format == .RGBA16 ? normalizedWord(samples[3]) : 255_u8
            return Color.fromArgb(alpha, normalizedWord(samples[0]), normalizedWord(samples[1]), normalizedWord(samples[2])).argb
        }

        else
        {
            // Three-byte pixels cannot be read with a four-byte load at the end of a row.
            const Bytes = Format == .RGBA8 ? 4 : 3
            let texel = row + cast(u64, x) * Bytes
            #static if Format == .BGR8
            {
                return Color.fromArgb(255_u8, texel[2], texel[1], texel[0]).argb
            }
            else if Format == .RGB8
            {
                return Color.fromArgb(255_u8, texel[0], texel[1], texel[2]).argb
            }
            else
            {
                return Color.fromArgb(texel[3], texel[0], texel[1], texel[2]).argb
            }
        }
    }

    #[Swag.Inline]
    func sampleColor8Bilinear!{Format: PixelFormat}(image: *const Image, x0, x1, y0, y1: s32, wx, wy: u32)->Color
    {
        let pixels = image.pixels.storage()
        let stride = cast(u64, image.rowStride)
        let top    = pixels + cast(u64, (image.height - y0 - 1)) * stride
        let c0     = lerpBgra8(loadColor8!{Format}(top, x0), loadColor8!{Format}(top, x1), wx)
        if wy == 0 or y0 == y1
        {
            return Color.fromArgb(c0)
        }

        let bottom = pixels + cast(u64, (image.height - y1 - 1)) * stride
        let c1     = lerpBgra8(loadColor8!{Format}(bottom, x0), loadColor8!{Format}(bottom, x1), wx)
        return Color.fromArgb(lerpBgra8(c0, c1, wy))
    }

    // The caller has clamped the coordinates. Straight integer colors use the same
    // two quantized lerps as the generic sampler after converting texels to bytes.
    #[Swag.Inline]
    func bilinearTexels(image: *const Image, x0, x1, y0, y1: s32, tx, ty: f32)->Color
    {
        let wx = bilinearWeight(tx)
        let wy = bilinearWeight(ty)
        if image.alphaMode == .Straight
        {
            switch image.pixelFormat
            {
            case .BGRA8:  return sampleColor8Bilinear!{.BGRA8}(image, x0, x1, y0, y1, wx, wy)
            case .RGBA8:  return sampleColor8Bilinear!{.RGBA8}(image, x0, x1, y0, y1, wx, wy)
            case .BGR8:   return sampleColor8Bilinear!{.BGR8}(image, x0, x1, y0, y1, wx, wy)
            case .RGB8:   return sampleColor8Bilinear!{.RGB8}(image, x0, x1, y0, y1, wx, wy)
            case .Gray8:  return sampleColor8Bilinear!{.Gray8}(image, x0, x1, y0, y1, wx, wy)
            case .RGB16:  return sampleColor8Bilinear!{.RGB16}(image, x0, x1, y0, y1, wx, wy)
            case .RGBA16: return sampleColor8Bilinear!{.RGBA16}(image, x0, x1, y0, y1, wx, wy)
            default:      break
            }
        }

        let c00 = readPixel(image, x0, y0)
        let c10 = readPixel(image, x1, y0)
        let c01 = readPixel(image, x0, y1)
        let c11 = readPixel(image, x1, y1)
        return bilinearColor(c00, c10, c01, c11, tx, ty)
    }

    func modFloor(value, divisor: s32)->s32
    {
        var result = value % divisor
        if result < 0
        {
            result += divisor
        }

        return result
    }

    func readPixel(image: *const Image, x, y: s32)->Color => image.pixelColor(x, y)

    // Reads one clamped BGRA8 pixel: the exact bytes [[readPixel]] returns for that format,
    // without the per-pixel format dispatch. The sampling helpers call this on every fetch of
    // a texture paint, which is most of what a themed frame rasterizes.
    #[Swag.Inline]
    func fetchBgra8(image: *const Image, x, y: s32)->Color
    {
        let cx  = Math.clamp(x, 0, image.width - 1)
        let cy  = image.height - Math.clamp(y, 0, image.height - 1) - 1
        let pix = image.pixels.storage() + cast(u64, (cx * 4)) + cast(u64, cy) * cast(u64, image.width) * 4

        var result: Color
        result.b = pix[0]
        result.g = pix[1]
        result.r = pix[2]
        result.a = pix[3]
        return result
    }

    func writePixel(image: *Image, x, y: s32, color: Color)
    {
        let storageY = image.height - y - 1
        let pixel    = image.pixels.toSlice()[cast(u64, (storageY * image.rowStride + x * image.bytesPerPixel)) to][until image.bytesPerPixel]
        writeColor(pixel, image.pixelFormat, image.alphaMode, color)
    }

    func blendSeparable(src, dst: f32, mode: BlendingMode)->f32
    {
        switch mode
        {
        case .Multiply:
            return src * dst

        case .Screen:
            return src + dst - src * dst

        case .Overlay:
            return dst <= 0.5 ? 2.0 * src * dst : 1.0 - 2.0 * (1.0 - src) * (1.0 - dst)

        case .Darken:
            return Math.min(src, dst)

        case .Lighten:
            return Math.max(src, dst)

        case .ColorDodge:
            return dst == 0 ? 0 : (src == 1 ? 1 : Math.min(1.0, dst / (1.0 - src)))

        case .ColorBurn:
            return dst == 1 ? 1 : (src == 0 ? 0 : 1.0 - Math.min(1.0, (1.0 - dst) / src))

        case .HardLight:
            return src <= 0.5 ? 2.0 * src * dst : 1.0 - 2.0 * (1.0 - src) * (1.0 - dst)

        case .SoftLight:
            if src <= 0.5
            {
                return dst - (1.0 - 2.0 * src) * dst * (1.0 - dst)
            }

            let d = dst <= 0.25 ? ((16.0 * dst - 12.0) * dst + 4.0) * dst : Math.sqrt(dst)
            return dst + (2.0 * src - 1.0) * (d - dst)

        case .Difference:
            return Math.abs(dst - src)

        case .Exclusion:
            return dst + src - 2.0 * dst * src

        default:
            return src
        }
    }

    func blendLuminosity(color: Math.Vector3)->f32 => 0.3 * color.x + 0.59 * color.y + 0.11 * color.z

    func blendSaturation(color: Math.Vector3)->f32 => Math.max(color.x, color.y, color.z) - Math.min(color.x, color.y, color.z)

    func clipBlendColor(color: Math.Vector3)->Math.Vector3
    {
        let luminosity = blendLuminosity(color)
        let minValue   = Math.min(color.x, color.y, color.z)
        let maxValue   = Math.max(color.x, color.y, color.z)
        var result     = color

        if minValue < 0
        {
            result = luminosity + (result - luminosity) * luminosity / (luminosity - minValue)
        }

        if maxValue > 1
        {
            result = luminosity + (result - luminosity) * (1.0 - luminosity) / (maxValue - luminosity)
        }

        return result
    }

    func setBlendLuminosity(color: Math.Vector3, luminosity: f32)->Math.Vector3 => clipBlendColor(color + luminosity - blendLuminosity(color))

    func setBlendSaturation(color: Math.Vector3, saturation: f32)->Math.Vector3
    {
        let currentSaturation = blendSaturation(color)
        if currentSaturation == 0
        {
            return Math.Vector3.Zero
        }

        let minValue = Math.min(color.x, color.y, color.z)
        return (color - minValue) * saturation / currentSaturation
    }

    func blendNonSeparable(src, dst: Math.Vector3, mode: BlendingMode)->Math.Vector3
    {
        switch mode
        {
        case .Hue:        return setBlendLuminosity(setBlendSaturation(src, blendSaturation(dst)), blendLuminosity(dst))
        case .Saturation: return setBlendLuminosity(setBlendSaturation(dst, blendSaturation(src)), blendLuminosity(dst))
        case .Color:      return setBlendLuminosity(src, blendLuminosity(dst))
        case .Luminosity: return setBlendLuminosity(dst, blendLuminosity(src))
        default:          return src
        }
    }

    func blendRgb(src, dst: Math.Vector3, mode: BlendingMode)->Math.Vector3
    {
        if mode.isSeparable()
        {
            return {blendSeparable(src.x, dst.x, mode), blendSeparable(src.y, dst.y, mode), blendSeparable(src.z, dst.z, mode)}
        }

        return blendNonSeparable(src, dst, mode)
    }

    func blendAdvanced(src, dst: Math.Vector3, srcAlpha, dstAlpha: f32, mode: BlendingMode)->Math.Vector3
    {
        // Render targets accumulate premultiplied color under source-over blending. Recover the
        // backdrop color for the blend function, then combine the overlap, source-only, and
        // backdrop-only coverage exactly as the advanced OpenGL equations do.
        let backdrop = dstAlpha > 0 ? Math.Vector3{Math.clamp(dst.x / dstAlpha, 0.0, 1.0),
                                                   Math.clamp(dst.y / dstAlpha, 0.0, 1.0),
                                                   Math.clamp(dst.z / dstAlpha, 0.0, 1.0)} : Math.Vector3.Zero
        let blended = blendRgb(src, backdrop, mode)
        return blended * srcAlpha * dstAlpha + src * srcAlpha * (1.0 - dstAlpha) + dst * (1.0 - srcAlpha)
    }

    func blendChannel(src, dst, srcAlpha, _: f32, mode: BlendingMode)->f32
    {
        switch #complete mode
        {
        case .Copy:   return src
        case .Alpha:  return src * srcAlpha + dst * (1.0 - srcAlpha)
        case .Add:    return Math.min(src + dst, 1.0)
        case .Sub:    return Math.max(src - dst, 0.0)
        case .SubDst: return Math.max(dst - src, 0.0)
        case .Min:    return Math.min(src, dst)
        case .Max:    return Math.max(src, dst)
        case .DstIn:  return dst * srcAlpha

        // The source carries its coverage in its colour already, so only the destination is
        // weighted: an off-screen layer cleared to transparent stores exactly that colour.
        case .Premultiplied: return Math.min(src + dst * (1.0 - srcAlpha), 1.0)

        case .Multiply, .Screen, .Overlay, .Darken, .Lighten, .ColorDodge, .ColorBurn, .HardLight,
             .SoftLight, .Difference, .Exclusion, .Hue, .Saturation, .Color, .Luminosity:
            return src
        }
    }

    // Applies byte alpha with one exact division, truncating the final channel toward zero.
    //
    // Both weights sum to 255, so the numerator fits in 16 bits and equal colors stay equal.
    // Keeping the weights integral makes quantization independent of floating-point contraction.
    #[Swag.Inline]
    func blendAlphaByte(src, dst, alpha: u8)->u8 => cast(u8, ((cast(u32, src) * alpha + cast(u32, dst) * (255_u32 - alpha)) / 255))

    // Alpha-blends one BGRA8 pixel under the default color mask, preserving its alpha byte.
    #[Swag.Inline]
    func blendAlphaBgra8(pixel: [*] u8, src: Color)
    {
        if src.a == 255
        {
            pixel[0] = src.b
            pixel[1] = src.g
            pixel[2] = src.r
            return
        }

        pixel[0] = blendAlphaByte(src.b, pixel[0], src.a)
        pixel[1] = blendAlphaByte(src.g, pixel[1], src.a)
        pixel[2] = blendAlphaByte(src.r, pixel[2], src.a)
    }

    // Composites four BGRA pixels, preserving the destination alpha bytes.
    #[Swag.Inline]
    func blendAlphaBgra8x4(src, dst, alpha: Math.Simd.U8x16)->Math.Simd.U8x16
    {
        #[Swag.Inline]
        func blendChannels(src, dst, alpha: Math.Simd.U16x8)->Math.Simd.S16x8
        {
            // The numerator is at most 255 * 255. This is the exact floor of n / 255.
            let n = src * alpha + dst * (255_u16 - alpha) + 1_u16
            return cast #bit(Math.Simd.S16x8, (n + (n >> 8)) >> 8)
        }

        let low  = blendChannels(Math.Simd.widenLow(src), Math.Simd.widenLow(dst), Math.Simd.widenLow(alpha))
        let high = blendChannels(Math.Simd.widenHigh(src), Math.Simd.widenHigh(dst), Math.Simd.widenHigh(alpha))
        return Math.Simd.select(CpuBgraRgbMask, Math.Simd.packUnsigned(low, high), dst)
    }

    // Composites eight BGRA pixels. Widening and packing both work per half, so every pixel
    // returns to its own place.
    #[Swag.Inline]
    func blendAlphaBgra8x8(src, dst, alpha: Math.Simd.U8x32)->Math.Simd.U8x32
    {
        #[Swag.Inline]
        func blendChannels(src, dst, alpha: Math.Simd.U16x16)->Math.Simd.S16x16
        {
            let n = src * alpha + dst * (255_u16 - alpha) + 1_u16
            return cast #bit(Math.Simd.S16x16, (n + (n >> 8)) >> 8)
        }

        let low  = blendChannels(Math.Simd.widenLow(src), Math.Simd.widenLow(dst), Math.Simd.widenLow(alpha))
        let high = blendChannels(Math.Simd.widenHigh(src), Math.Simd.widenHigh(dst), Math.Simd.widenHigh(alpha))
        return Math.Simd.select(CpuBgraRgbMaskWide, Math.Simd.packUnsigned(low, high), dst)
    }

    #[Swag.Inline]
    func coverageAlpha(alpha: u8, coverage: f32)->u8 => cast(u8, Math.clamp(Math.round(cast(f32, alpha) * coverage), 0.0, 255.0))

    #[Swag.Inline]
    func blendAdvancedBgra8(target: [*] u8, src: Color, mode: BlendingMode)
    {
        let foreground = Math.Vector3{cast(f32, src.r) / 255.0, cast(f32, src.g) / 255.0, cast(f32, src.b) / 255.0}
        let backdrop   = Math.Vector3{cast(f32, target[2]) / 255.0, cast(f32, target[1]) / 255.0, cast(f32, target[0]) / 255.0}
        let weight     = cast(f32, src.a) / 255.0
        let value      = blendAdvanced(foreground, backdrop, weight, 1.0, mode)
        let color      = Color.fromArgbF32(0, value.x, value.y, value.z)
        target[0] = color.b
        target[1] = color.g
        target[2] = color.r
    }

    #[Swag.Inline]
    func blendSeparableLanes(source, target: Math.Simd.F32x4, mode: BlendingMode)->Math.Simd.F32x4
    {
        using Math.Simd
        let zero = splat(0.0_f32)
        let one  = splat(1.0_f32)
        switch mode
        {
        case .Multiply:
            return source * target

        case .Screen:
            return source + target - source * target

        case .Darken:
            return Math.min(source, target)

        case .Lighten:
            return Math.max(source, target)

        case .Difference:
            return Math.abs(target - source)

        case .Overlay, .HardLight:
            let axis = mode == .Overlay ? target : source
            let low  = 2.0 * source * target
            let high = one - 2.0 * (one - source) * (one - target)
            return select(axis <= splat(0.5_f32), low, high)

        case .ColorDodge:
            let ratio = Math.min(one, target / (one - source))
            return select(target == zero, zero, select(source == one, one, ratio))

        case .ColorBurn:
            let ratio = one - Math.min(one, (one - target) / source)
            return select(target == one, one, select(source == zero, zero, ratio))

        default:
            return source
        }
    }

    #[Swag.Inline]
    func blendQuantizationRisk(scaled: Math.Simd.F32x4)->Math.Simd.U32x4
    {
        // Scalar and vector instructions may contract in a different order. Recompute
        // pixels near an integer so their truncation uses the scalar result.
        const Margin = 0.02_f32
        let fraction = scaled - Math.floor(scaled)
        return (fraction < Math.Simd.splat(Margin)) | (fraction > Math.Simd.splat(1.0_f32 - Margin))
    }

    #[Swag.Inline]
    func finishAdvancedGroup(destination: [*] u8, source, target, alpha: Math.Simd.U32x4, red, green, blue: Math.Simd.F32x4, mode: BlendingMode, span: bool)
    {
        using Math.Simd
        let b          = cast #bit(U32x4, truncateToS32(blue))
        let g          = cast #bit(U32x4, truncateToS32(green)) << 8
        let r          = cast #bit(U32x4, truncateToS32(red)) << 16
        let mixed      = (target & 0xFF00_0000_u32) | r | g | b
        let risks      = blendQuantizationRisk(red) | blendQuantizationRisk(green) | blendQuantizationRisk(blue)
        let riskyLanes = bitmask(risks & (alpha != splat(0_u32)))
        let packed     = select(alpha == splat(0_u32), target, mixed)
        if not riskyLanes
        {
            store(destination, cast #bit(U8x16, packed))
            return
        }

        var pixels   = cast #bit([4] u32, packed)
        let samples  = cast #bit([4] u32, source)
        let previous = cast #bit([4] u32, target)
        for blendLane in 4 where riskyLanes & (1_u32 << blendLane)
        {
            pixels[blendLane] = previous[blendLane]
            let dest = cast([*] u8, ref pixels[blendLane])
            let ink  = Color.fromArgb(samples[blendLane])
            if span
            {
                let fg       = Math.Vector3{cast(f32, ink.r) / 255.0, cast(f32, ink.g) / 255.0, cast(f32, ink.b) / 255.0}
                let bg       = Math.Vector3{cast(f32, dest[2]) / 255.0, cast(f32, dest[1]) / 255.0, cast(f32, dest[0]) / 255.0}
                let coverage = cast(f32, ink.a) / 255.0
                let value    = blendRgb(fg, bg, mode) * coverage + bg * (1.0 - coverage)
                let color    = Color.fromArgbF32(0, value.x, value.y, value.z)
                dest[0] = color.b
                dest[1] = color.g
                dest[2] = color.r
            }
            else
            {
                blendAdvancedBgra8(dest, ink, mode)
            }
        }

        store(destination, cast #bit(U8x16, pixels))
    }

    #[Swag.Inline]
    func blendSeparableByteLanes!{Shift: u32}(source, target: Math.Simd.U32x4, opacity, remaining: Math.Simd.F32x4, mode: BlendingMode)->Math.Simd.F32x4
    {
        using Math.Simd
        let mask = splat(255_u32)
        let fg   = normalizedByteLanes((source >> Shift) & mask)
        let bg   = normalizedByteLanes((target >> Shift) & mask)
        let mix  = blendSeparableLanes(fg, bg, mode) * opacity + fg * opacity * 0.0 + bg * remaining
        return Math.saturate(mix) * 255.0
    }

    #[Swag.Inline]
    func blendSeparableBgra8x4(destination: [*] u8, sample: Math.Simd.U8x16, mode: BlendingMode, span = false)
    {
        using Math.Simd
        let source    = cast #bit(U32x4, sample)
        let target    = cast #bit(U32x4, load(destination))
        let alpha     = source >> 24
        let opacity   = normalizedByteLanes(alpha)
        let remaining = 1.0 - opacity
        let b         = blendSeparableByteLanes!{0}(source, target, opacity, remaining, mode)
        let g         = blendSeparableByteLanes!{8}(source, target, opacity, remaining, mode)
        let r         = blendSeparableByteLanes!{16}(source, target, opacity, remaining, mode)
        finishAdvancedGroup(destination, source, target, alpha, r, g, b, mode, span)
    }

    struct BlendRgbLanes
    {
        r, g, b: Math.Simd.F32x4
    }

    #[Swag.Inline]
    func blendRgbLanes(pixels: Math.Simd.U32x4)->BlendRgbLanes
    {
        return {normalizedByteLanes((pixels >> 16) & 255_u32),
                normalizedByteLanes((pixels >> 8) & 255_u32),
                normalizedByteLanes(pixels & 255_u32)}
    }

    #[Swag.Inline]
    func blendLuminance4(color: BlendRgbLanes)->Math.Simd.F32x4 => 0.3 * color.r + 0.59 * color.g + 0.11 * color.b

    #[Swag.Inline]
    func blendSaturation4(color: BlendRgbLanes)->Math.Simd.F32x4 =>
        Math.max(Math.max(color.r, color.g), color.b) - Math.min(Math.min(color.r, color.g), color.b)

    #[Swag.Inline]
    func blendSatChannel4(value, smallest, desired, saturation: Math.Simd.F32x4)->Math.Simd.F32x4
    {
        using Math.Simd
        let empty = saturation == splat(0.0_f32)
        return select(empty, splat(0.0_f32), (value - smallest) * desired / saturation)
    }

    #[Swag.Inline]
    func setBlendSaturation4(color: BlendRgbLanes, desired: Math.Simd.F32x4)->BlendRgbLanes
    {
        let smallest = Math.min(Math.min(color.r, color.g), color.b)
        let current  = Math.max(Math.max(color.r, color.g), color.b) - smallest
        return {blendSatChannel4(color.r, smallest, desired, current),
                blendSatChannel4(color.g, smallest, desired, current),
                blendSatChannel4(color.b, smallest, desired, current)}
    }

    #[Swag.Inline]
    func clipBlendChannel4(value, luminosity, minimum, maximum: Math.Simd.F32x4)->Math.Simd.F32x4
    {
        using Math.Simd
        let one         = splat(1.0_f32)
        let adjustedLow = select(minimum < splat(0.0_f32),
                                 luminosity + (value - luminosity) * luminosity / (luminosity - minimum),
                                 value)
        return select(maximum > one,
                      luminosity + (adjustedLow - luminosity) * (one - luminosity) / (maximum - luminosity),
                      adjustedLow)
    }

    #[Swag.Inline]
    func setBlendLuminosity4(color: BlendRgbLanes, change: Math.Simd.F32x4)->BlendRgbLanes
    {
        let prior     = blendLuminance4(color)
        let r         = color.r + change - prior
        let g         = color.g + change - prior
        let b         = color.b + change - prior
        let luminance = blendLuminance4({r, g, b})
        let low       = Math.min(Math.min(r, g), b)
        let high      = Math.max(Math.max(r, g), b)
        return {clipBlendChannel4(r, luminance, low, high),
                clipBlendChannel4(g, luminance, low, high),
                clipBlendChannel4(b, luminance, low, high)}
    }

    #[Swag.Inline]
    func blendHsl4(source, target: BlendRgbLanes, mode: BlendingMode)->BlendRgbLanes
    {
        switch mode
        {
        case .Hue:        return setBlendLuminosity4(setBlendSaturation4(source, blendSaturation4(target)), blendLuminance4(target))
        case .Saturation: return setBlendLuminosity4(setBlendSaturation4(target, blendSaturation4(source)), blendLuminance4(target))
        case .Color:      return setBlendLuminosity4(source, blendLuminance4(target))
        case .Luminosity: return setBlendLuminosity4(target, blendLuminance4(source))
        default:          return source
        }
    }

    #[Swag.Inline]
    func compositeAdvancedChannel4(source, behind, mixed, opacity, remaining: Math.Simd.F32x4)->Math.Simd.F32x4
    {
        using Math.Simd
        let value = mixed * opacity + source * opacity * 0.0 + behind * remaining
        return Math.saturate(value) * 255.0
    }

    #[Swag.Inline]
    func blendHslBgra8x4(destination: [*] u8, sample: Math.Simd.U8x16, mode: BlendingMode, span = false)
    {
        using Math.Simd
        let source    = cast #bit(U32x4, sample)
        let target    = cast #bit(U32x4, load(destination))
        let alpha     = source >> 24
        let opacity   = normalizedByteLanes(alpha)
        let remaining = 1.0 - opacity
        let fg        = blendRgbLanes(source)
        let bg        = blendRgbLanes(target)
        let hsl       = blendHsl4(fg, bg, mode)
        let r         = compositeAdvancedChannel4(fg.r, bg.r, hsl.r, opacity, remaining)
        let g         = compositeAdvancedChannel4(fg.g, bg.g, hsl.g, opacity, remaining)
        let b         = compositeAdvancedChannel4(fg.b, bg.b, hsl.b, opacity, remaining)
        finishAdvancedGroup(destination, source, target, alpha, r, g, b, mode, span)
    }

    mtd const blendPixel(planes: *const TargetPlanes, x, y: s32, src: Color)
    {
        // A zero-alpha source is coverage, not ink: the OpenGL shader discards it under
        // every mode except 'Copy', where a transparent write is the erase operation.
        if src.a == 0 and .blendingMode != .Copy
        {
            return
        }

        // GL_MAX ignores blend factors: alpha replay keeps the greatest source coverage.
        if .alphaResolve
        {
            var out = planes.color(x, y)
            out.a = Math.max(out.a, src.a)
            planes.setColor(x, y, out)
            return
        }

        let pixelIdx = planes.maskRow(y) + cast(u64, x)

        // The mark pass keeps the coverage a pixel is most covered by, so the draw pass can
        // composite it once. It is the alpha itself, not the alpha weighted by itself: squaring
        // it here made every antialiased fringe and every translucent stroke light by its own
        // opacity a second time, so a stroke at 50% covered a quarter of what it should.
        if .overlapPass == 1
        {
            planes.coverage.buffer[pixelIdx] = Math.max(planes.coverage.buffer[pixelIdx], src.a)
            return
        }

        if .overlapPass == 2
        {
            if planes.written.buffer[pixelIdx] != 0
            {
                return
            }

            planes.written.buffer[pixelIdx] = 1

            // The first fragment consumes the maximum alpha accumulated by the mark pass;
            // subsequent overlapping fragments see zero destination alpha and contribute nothing.
            let alpha = planes.coverage.buffer[pixelIdx]
            if planes.layout.pixelFormat == .BGRA8 and planes.layout.alphaMode == .Straight
            {
                let offset = planes.pixelRow(y) + cast(u64, x) * 4
                let pixel  = planes.pixels.buffer + offset
                let color  = Color.fromArgb(alpha, src.r, src.g, src.b)
                blendAlphaBgra8(pixel, color)
                if planes.matte.count
                {
                    blendAlphaBgra8(planes.matte.buffer + offset, color)
                }

                pixel[3] = .compositeTargetAlpha and .colorMask.a ? blendAlphaByte(255, pixel[3], alpha) : 0
                return
            }

            let dst = planes.color(x, y)
            let out = Color.fromArgb(.compositeTargetAlpha and .colorMask.a ? blendAlphaByte(255, dst.a, alpha) : 0_u8,
                                     blendAlphaByte(src.r, dst.r, alpha),
                                     blendAlphaByte(src.g, dst.g, alpha),
                                     blendAlphaByte(src.b, dst.b, alpha))
            planes.setColor(x, y, out)
            return
        }

        let dst = planes.color(x, y)
        if .blendingMode == .Alpha
        {
            var out = dst
            if .colorMask.r
            {
                out.r = blendAlphaByte(src.r, dst.r, src.a)
            }

            if .colorMask.g
            {
                out.g = blendAlphaByte(src.g, dst.g, src.a)
            }

            if .colorMask.b
            {
                out.b = blendAlphaByte(src.b, dst.b, src.a)
            }

            if .colorMask.a
            {
                out.a = blendAlphaByte(255, dst.a, src.a)
            }

            planes.setColor(x, y, out)
            return
        }

        let sa = cast(f32, src.a) / 255.0
        let da = cast(f32, dst.a) / 255.0

        // The alpha channel composites with a source factor of one, not with the source alpha the
        // colour channels use: weighting it by itself accumulates coverage as a square, so a stack
        // of faint layers reaches almost no opacity at all. This matches the separate blend
        // function the OpenGL renderer sets, so a CPU render and a GPU render cover the same.
        var outA = blendChannel(sa, da, sa, da, .blendingMode)
        if .blendingMode.usesAdvancedBlending()
        {
            outA = sa + da * (1.0 - sa)
        }

        let srcColor = Math.Vector3{cast(f32, src.r) / 255.0, cast(f32, src.g) / 255.0, cast(f32, src.b) / 255.0}
        let dstColor = Math.Vector3{cast(f32, dst.r) / 255.0, cast(f32, dst.g) / 255.0, cast(f32, dst.b) / 255.0}
        var outColor = Math.Vector3{blendChannel(srcColor.x, dstColor.x, sa, da, .blendingMode),
                                    blendChannel(srcColor.y, dstColor.y, sa, da, .blendingMode),
                                    blendChannel(srcColor.z, dstColor.z, sa, da, .blendingMode)}

        // An advanced equation weighs the backdrop by the destination alpha. When alpha is not
        // being written, that plane is scratch — the window's is never written at all — and a
        // backdrop read as transparent would lose the effect: the stored colour is the backdrop,
        // and it is opaque by definition.
        if .blendingMode.usesAdvancedBlending()
        {
            outColor = blendAdvanced(srcColor, dstColor, sa, .colorMask.a ? da : 1.0, .blendingMode)
        }

        var out = Color.fromArgbF32(outA, outColor.x, outColor.y, outColor.z)

        if not .colorMask.r
        {
            out.r = dst.r
        }

        if not .colorMask.g
        {
            out.g = dst.g
        }

        if not .colorMask.b
        {
            out.b = dst.b
        }

        if not .colorMask.a
        {
            out.a = dst.a
        }

        planes.setColor(x, y, out)
    }

    func sampleNearest(image: *const Image, u, v: f32, repeat: bool)->Color
    {
        var uu = u
        var vv = v
        if repeat
        {
            uu = Math.fract(uu)
            vv = Math.fract(vv)
            if uu < 0
            {
                uu += 1
            }

            if vv < 0
            {
                vv += 1
            }
        }
        else
        {
            uu = Math.saturate(uu)
            vv = Math.saturate(vv)
        }

        let x = Math.clamp(nearestTexel(uu * image.width), 0, image.width - 1)
        let y = Math.clamp(nearestTexel((1.0 - vv) * image.height), 0, image.height - 1)
        if image.pixelFormat == .BGRA8
        {
            return fetchBgra8(image, x, y)
        }

        return readPixel(image, x, y)
    }

    func sampleLinear(image: *const Image, u, v: f32, repeat: bool)->Color
    {
        var uu = u
        var vv = v
        if repeat
        {
            uu = Math.fract(uu)
            vv = Math.fract(vv)
            if uu < 0
            {
                uu += 1
            }

            if vv < 0
            {
                vv += 1
            }
        }
        else
        {
            uu = Math.saturate(uu)
            vv = Math.saturate(vv)
        }

        let fx     = uu * image.width - 0.5
        let fy     = (1.0 - vv) * image.height - 0.5
        let floorX = Math.floor(fx)
        let floorY = Math.floor(fy)
        let tx     = fx - floorX
        let ty     = fy - floorY

        func coord(value, size: s32, wrap: bool)->s32
        {
            if wrap
            {
                return modFloor(value, size)
            }

            return Math.clamp(value, 0, size - 1)
        }

        let baseX = cast(s32, floorX)
        let baseY = cast(s32, floorY)
        let x0    = coord(baseX, image.width, repeat)
        let x1    = coord(baseX + 1, image.width, repeat)
        let y0    = coord(baseY, image.height, repeat)
        let y1    = coord(baseY + 1, image.height, repeat)
        return bilinearTexels(image, x0, x1, y0, y1, tx, ty)
    }

    // Returns the texel a nearest sampler picks for `coordinate`, in texels.
    //
    // The coordinate is first snapped to the 1/256 grid a GPU carries it on. A pixel centre that
    // maps exactly onto a texel boundary then falls on the same side on every row; left to the
    // rounding of the interpolation, each pixel would pick its own side and tear the edge.
    #[Swag.Inline]
    func nearestTexel(coordinate: f32)->s32
    {
        return cast(s32, Math.floor(Math.round(coordinate * 256.0) / 256.0))
    }

    // Reads the texel of a top-down byte plane nearest to the normalized coordinates.
    func fetchPlanarPlane(plane: *const Array!{u8}, width, height: s32, u, v: f32, repeat: bool)->f32
    {
        var x = nearestTexel(u * width)
        var y = nearestTexel((1.0 - v) * height)
        if repeat
        {
            x = modFloor(x, width)
            y = modFloor(y, height)
        }
        else
        {
            x = Math.clamp(x, 0, width - 1)
            y = Math.clamp(y, 0, height - 1)
        }

        return cast(f32, plane.storage()[cast(u64, (y * width + x))])
    }

    // Samples a top-down byte plane at the normalized coordinates used by a GPU texture.
    func samplePlanarPlane(plane: *const Array!{u8}, width, height: s32, u, v: f32, repeat: bool)->f32
    {
        var x = u * width - 0.5
        var y = (1.0 - v) * height - 0.5
        if not repeat
        {
            x = Math.clamp(x, 0.0, cast(f32, width - 1))
            y = Math.clamp(y, 0.0, cast(f32, height - 1))
        }

        let x0 = cast(s32, Math.floor(x))
        let y0 = cast(s32, Math.floor(y))
        var x1 = x0 + 1
        var y1 = y0 + 1
        if repeat
        {
            x1 = modFloor(x1, width)
            y1 = modFloor(y1, height)
        }
        else
        {
            x1 = Math.min(x1, width - 1)
            y1 = Math.min(y1, height - 1)
        }

        let readX0 = repeat ? modFloor(x0, width) : x0
        let readY0 = repeat ? modFloor(y0, height) : y0
        let tx     = x - x0
        let ty     = y - y0
        let pixels = plane.storage()
        let c00    = cast(f32, pixels[cast(u64, (readY0 * width + readX0))])
        let c10    = cast(f32, pixels[cast(u64, (readY0 * width + x1))])
        let c01    = cast(f32, pixels[cast(u64, (y1 * width + readX0))])
        let c11    = cast(f32, pixels[cast(u64, (y1 * width + x1))])
        let top    = c00 + (c10 - c00) * tx
        let bot    = c01 + (c11 - c01) * tx
        return top + (bot - top) * ty
    }

    // Reads a plane with a sample per pixel as the sampling mode of the brush asks.
    func readPlanarPlane(plane: *const Array!{u8}, width, height: s32, u, v: f32, mode: InterpolationMode, repeat: bool)->f32
    {
        return mode == .Pixel ? RasterState.fetchPlanarPlane(plane, width, height, u, v, repeat) :
               RasterState.samplePlanarPlane(plane, width, height, u, v, repeat)
    }

    // Samples all source planes at the draw coordinate and applies the color matrix afterward.
    //
    // Pixel mode reads the nearest luma sample and still filters the two chroma planes: the
    // sampling mode of a brush governs its own texture, which is the luma plane, while the chroma
    // planes are half-size companions that are always interpolated up to it.
    func samplePlanar(texture: *const CpuPlanarTexture, u, v: f32, mode: InterpolationMode, repeat: bool)->Color
    {
        let y = RasterState.readPlanarPlane(ref texture.luma, texture.width, texture.height, u, v, mode, repeat)
        let a = texture.alpha.isEmpty() ? 255.0_f32 :
                RasterState.readPlanarPlane(ref texture.alpha, texture.width, texture.height, u, v, mode, repeat)

        // A subsampled chroma texel covers two luma texels, and the last one of an odd size goes
        // past the picture.
        let coveredWidth  = texture.chromaWidth < texture.width ? 2 * texture.chromaWidth : texture.width
        let coveredHeight = texture.chromaHeight < texture.height ? 2 * texture.chromaHeight : texture.height
        let chromaU       = u * texture.width / coveredWidth
        let chromaV       = 1.0 - (1.0 - v) * texture.height / coveredHeight
        let d             = RasterState.samplePlanarPlane(ref texture.chromaB, texture.chromaWidth, texture.chromaHeight, chromaU, chromaV, repeat) - 128.0
        let e             = RasterState.samplePlanarPlane(ref texture.chromaR, texture.chromaWidth, texture.chromaHeight, chromaU, chromaV, repeat) - 128.0
        let factors       = yuvConversionFactors(texture.matrix, texture.studioRange)
        let c             = Math.max(y - cast(f32, factors.lumaOffset), 0.0) * cast(f32, factors.lumaScale)
        let side          = c * cast(f32, factors.sideLuma) + cast(f32, factors.sideBias)
        let r             = (side + cast(f32, factors.redCr) * e) / 256.0
        let g             = (c + cast(f32, factors.greenCb) * d + cast(f32, factors.greenCr) * e + 128.0) / 256.0
        let b             = (side + cast(f32, factors.blueCb) * d) / 256.0
        return Color{a: cast(u8, Math.round(a)),
                     r: cast(u8, Math.round(Math.clamp(r, 0.0, 255.0))),
                     g: cast(u8, Math.round(Math.clamp(g, 0.0, 255.0))),
                     b: cast(u8, Math.round(Math.clamp(b, 0.0, 255.0)))}
    }

    func sampleSubRect(image: *const Image, paintPos: Vector2, sampler: *const SubRectSampler)->Color
    {
        let tx = Math.saturate((paintPos.x - sampler.origin.x) / sampler.size.x)
        let ty = Math.saturate((paintPos.y - sampler.origin.y) / sampler.size.y)
        var px = cast(f32, sampler.minX) + tx * sampler.span.x - 0.5
        var py = cast(f32, sampler.minY) + ty * sampler.span.y - 0.5

        if sampler.nearest
        {
            let x = Math.clamp(nearestTexel(px + 0.5), sampler.minX, sampler.maxX)
            let y = Math.clamp(nearestTexel(py + 0.5), sampler.minY, sampler.maxY)

            // The presentation blit runs through here for every surface pixel.
            if image.pixelFormat == .BGRA8
            {
                return fetchBgra8(image, x, y)
            }

            return readPixel(image, x, y)
        }

        px = Math.clamp(px, cast(f32, sampler.minX), cast(f32, sampler.maxX))
        py = Math.clamp(py, cast(f32, sampler.minY), cast(f32, sampler.maxY))
        let floorX = Math.floor(px)
        let floorY = Math.floor(py)
        let x0     = cast(s32, floorX)
        let y0     = cast(s32, floorY)
        let x1     = Math.min(x0 + 1, sampler.maxX)
        let y1     = Math.min(y0 + 1, sampler.maxY)
        var fx     = px - floorX
        var fy     = py - floorY

        // Sharp bilinear (see the OpenGL base shader): pixel mode at a fractional
        // content scale keeps one device pixel of smoothing at each texel boundary
        // instead of dropping texels or smearing one-texel tile borders.
        if sampler.sharp
        {
            fx = Math.saturate((fx - 0.5) / sampler.sharpWidth.x + 0.5)
            fy = Math.saturate((fy - 0.5) / sampler.sharpWidth.y + 0.5)
        }

        return bilinearTexels(image,
                              Math.clamp(x0, 0, image.width - 1),
                              Math.clamp(x1, 0, image.width - 1),
                              Math.clamp(y0, 0, image.height - 1),
                              Math.clamp(y1, 0, image.height - 1),
                              fx,
                              fy)
    }

    // Inline the sampler and byte reads into the convolution: a captured callback here
    // otherwise adds an indirect call for every tap of every blurred pixel.
    #[Swag.Inline]
    func normalizedChannels(color: Color)->Math.Simd.F32x4
    {
        return cast(Math.Simd.F32x4, [cast(f32, color.r), cast(f32, color.g), cast(f32, color.b), cast(f32, color.a)]) / 255.0
    }

    #[Swag.Inline]
    func backdropTexel(image: *const Image, params: *const BackdropPass, pixels: maybe [*] const Math.Simd.F32x4, x, y: s32)->Math.Simd.F32x4
    {
        if pixels
        {
            return pixels[cast(u64, y) * cast(u64, params.width) + cast(u64, x)]
        }

        return normalizedChannels(fetchBgra8(image, x, y))
    }

    #[Swag.Inline]
    func sampleBackdropLinear(image: *const Image, params: *const BackdropPass, pixels: maybe [*] const Math.Simd.F32x4, su, sv: f32)->Math.Simd.F32x4
    {
        // Keep interpolation in float until the pass is complete. Quantizing each of the
        // two bilinear lerps loses brightness repeatedly on the reconstruction pyramid.
        let x   = Math.clamp(su * image.width - 0.5, 0.0, cast(f32, params.width - 1))
        let y   = Math.clamp((1 - sv) * image.height - 0.5, 0.0, cast(f32, params.height - 1))
        let x0  = cast(s32, Math.floor(x))
        let y0  = cast(s32, Math.floor(y))
        let x1  = Math.min(x0 + 1, params.width - 1)
        let y1  = Math.min(y0 + 1, params.height - 1)
        let c00 = backdropTexel(image, params, pixels, x0, y0)

        // Aligned texel centers need no interpolation. Keep fractional coordinates on
        // the same bilinear path, without an epsilon that could change edge pixels.
        if x == x0 and y == y0
        {
            return c00
        }

        let c10    = backdropTexel(image, params, pixels, x1, y0)
        let c01    = backdropTexel(image, params, pixels, x0, y1)
        let c11    = backdropTexel(image, params, pixels, x1, y1)
        let top    = c00 + (c10 - c00) * (x - x0)
        let bottom = c01 + (c11 - c01) * (x - x0)
        return top + (bottom - top) * (y - y0)
    }

    mtd const sampleBackdrop(batch: *const RasterBatch, image: *const Image, u, v: f32)->Color
    {
        let params  = ref .backdropPass
        let sourceU = u * params.width / image.width
        let sourceV = 1 - (1 - v) * params.height / image.height

        var sum: Math.Simd.F32x4
        if params.mode < 2
        {
            let reach = Math.ceil(params.radius)
            for i in batch.blurWeightCount
            {
                let offset = cast(f32, i) - reach
                let su     = params.mode == 0 ? sourceU + offset / image.width : sourceU
                let sv     = params.mode == 1 ? sourceV + offset / image.height : sourceV
                sum += sampleBackdropLinear(image, params, batch.backdropPixels, su, sv) * batch.blurWeights![i]
            }
        }
        else if params.mode < 4
        {
            let dx       = params.radius / image.width
            let dy       = params.radius / image.height
            let diagonal = sampleBackdropLinear(image, params, batch.backdropPixels, sourceU + dx, sourceV + dy) +
                           sampleBackdropLinear(image, params, batch.backdropPixels, sourceU - dx, sourceV - dy) +
                           sampleBackdropLinear(image, params, batch.backdropPixels, sourceU + dx, sourceV - dy) +
                           sampleBackdropLinear(image, params, batch.backdropPixels, sourceU - dx, sourceV + dy)
            if params.mode == 2
            {
                sum = (sampleBackdropLinear(image, params, batch.backdropPixels, sourceU, sourceV) * 4 + diagonal) / 8
            }
            else
            {
                sum = sampleBackdropLinear(image, params, batch.backdropPixels, sourceU - 2 * dx, sourceV) +
                      sampleBackdropLinear(image, params, batch.backdropPixels, sourceU + 2 * dx, sourceV) +
                      sampleBackdropLinear(image, params, batch.backdropPixels, sourceU, sourceV - 2 * dy) +
                      sampleBackdropLinear(image, params, batch.backdropPixels, sourceU, sourceV + 2 * dy)
                sum = (sum + diagonal * 2) / 12
            }
        }
        else
        {
            sum = sampleBackdropLinear(image, params, batch.backdropPixels, sourceU, sourceV)
            let luminance = sum[0] * 0.2126 + sum[1] * 0.7152 + sum[2] * 0.0722
            let gray      = cast(Math.Simd.F32x4, [luminance, luminance, luminance, 1.0])
            sum = gray + (sum - gray) * params.saturation
            let tint = normalizedChannels(params.tint)
            sum = sum * (1 - tint[3]) + tint * tint[3]
        }

        return Color.fromArgb(255_u8,
                              cast(u8, Math.round(Math.saturate(sum[0]) * 255)),
                              cast(u8, Math.round(Math.saturate(sum[1]) * 255)),
                              cast(u8, Math.round(Math.saturate(sum[2]) * 255)))
    }

    mtd const sampleBlur(batch: *const RasterBatch, image: *const Image, u, v: f32)->Color
    {
        if batch.blurTapCount == 0
        {
            return sampleLinear(image, u, v, false)
        }

        var sum: Math.Simd.F32x4
        let horizontal = .blurAxis == 0
        for i in batch.blurTapCount
        {
            let tap = batch.blurTaps![i]
            let su  = horizontal ? u + tap.offset : u
            let sv  = horizontal ? v : v + tap.offset
            sum += normalizedChannels(sampleLinear(image, su, sv, false)) * tap.weight
        }

        return Color.fromArgbF32(sum[3], sum[0], sum[1], sum[2])
    }

    mtd const sampleResolve(image: *const Image, u, v: f32)->Color
    {
        let factor = Math.clamp(.resolveFactor, 1, 8)

        // Resolve blocks follow source texels, not a truncated quotient of the padded allocation.
        let sourceX = Math.clamp(u, 0.0, 0.999999) * image.width
        let sourceY = Math.clamp(1.0 - v, 0.0, 0.999999) * image.height
        let baseX   = cast(s32, Math.floor(sourceX / factor)) * factor
        let baseY   = cast(s32, Math.floor(sourceY / factor)) * factor

        var sumA, sumR, sumG, sumB: f32
        for var y: s32; y < factor; y += 1
        {
            for var x: s32; x < factor; x += 1
            {
                let sample = readPixel(image, Math.clamp(baseX + x, 0, image.width - 1), Math.clamp(baseY + y, 0, image.height - 1))
                sumA += cast(f32, sample.a) / 255.0
                sumR += cast(f32, sample.r) / 255.0
                sumG += cast(f32, sample.g) / 255.0
                sumB += cast(f32, sample.b) / 255.0
            }
        }

        let count = cast(f32, (factor * factor))
        let alpha = sumA / count
        if sumA <= 0.00001
        {
            return Color.fromArgbF32(alpha, 0, 0, 0)
        }

        return Color.fromArgbF32(alpha, sumR / sumA, sumG / sumA, sumB / sumA)
    }

    // Solve the circle equation at the sample. With the start point outside the end
    // circle, two positive roots can cover a sample; the larger one is painted last.
    func radialFocalPosition(point: Vector2, radius: f32, focus: Vector3)->f32
    {
        let x = point.x / radius - focus.x
        let y = point.y / radius - focus.y
        let c = x * x + y * y
        if c == 0
        {
            return 0
        }

        let a = focus.z
        let b = x * focus.x + y * focus.y
        if a <= 0 and b >= 0
        {
            return -1
        }

        if a == 0
        {
            return -0.5 * c / b
        }

        let perpendicular = x * focus.y - y * focus.x
        let discriminant  = c - perpendicular * perpendicular
        if discriminant < 0
        {
            return -1
        }

        let root = Math.sqrt(discriminant)
        if a < 0
        {
            return (b - root) / a
        }

        // Rationalize the positive root when its numerator subtracts nearly equal values.
        return b < 0 ? c / (root - b) : (b + root) / a
    }

    // Radius over which the stops of concentric circles spread, negative towards a smaller outer one.
    #[Swag.Inline]
    func radialSpan(inner, outer: f32)->f32
    {
        let span = outer - inner
        return Math.abs(span) < 0.000001 ? 0.000001 : span
    }

    // Finds the last circle painted over a sample when both circles have a radius. `inner` and
    // `focus` are in outer radii. Reports false where the cone of circles leaves no coverage.
    func radialConePosition(point: Vector2, inner: f32, focus: Vector3)->{position: f32, isCovered: bool}
    {
        let x      = point.x - focus.x
        let y      = point.y - focus.y
        let growth = 1 - inner
        let a      = focus.x * focus.x + focus.y * focus.y - growth * growth
        let b      = inner * growth - x * focus.x - y * focus.y
        let c      = x * x + y * y - inner * inner

        // The circles touch the same line: only one of them passes through the sample.
        if Math.abs(a) < 0.000001
        {
            let position = b != 0 ? 0.5 * c / b : 0.0_f32
            return {position, b != 0 and inner + position * growth >= 0}
        }

        let discriminant = b * b - a * c
        if discriminant < 0
        {
            return {0, false}
        }

        let root   = Math.sqrt(discriminant)
        let first  = (b + root) / a
        let second = (b - root) / a
        let last   = Math.max(first, second)
        if inner + last * growth >= 0
        {
            return {last, true}
        }

        let previous = Math.min(first, second)
        return {previous, inner + previous * growth >= 0}
    }

    mtd const sampleGradient(batch: *const RasterBatch, paintPos: Vector2)->Color
    {
        let p = unwrap batch.paint
        if p.gradientStopCount == 0
        {
            return Color.fromArgb(Argb.White)
        }

        var t: f32
        switch p.type
        {
        case .LinearGradient:
            let dx   = p.gradientEnd.x - p.gradientStart.x
            let dy   = p.gradientEnd.y - p.gradientStart.y
            let len2 = dx * dx + dy * dy
            if len2 <= 0.000001
            {
                t = 0
            }
            else
            {
                t = ((paintPos.x - p.gradientStart.x) * dx + (paintPos.y - p.gradientStart.y) * dy) / len2
            }

        case .RadialGradient:
            let offset   = paintPos - p.gradientStart
            let map      = p.radialTransform
            let dx       = offset.x * map.x + offset.y * map.y
            let dy       = offset.x * map.z + offset.y * map.w
            let isOffset = p.radialFocus.x != 0 or p.radialFocus.y != 0
            if isOffset and p.gradientRadius0 > 0
            {
                let radius = p.gradientRadius1
                let cone   = radialConePosition({dx / radius, dy / radius}, p.gradientRadius0 / radius, p.radialFocus)
                if not cone.isCovered
                {
                    return Color.fromArgb(Argb.Zero)
                }

                t = cone.position
            }
            else if isOffset
            {
                t = radialFocalPosition({dx, dy}, p.gradientRadius1, p.radialFocus)
                if t < 0
                {
                    return Color.fromArgb(Argb.Zero)
                }
            }
            else
            {
                let radius = radialSpan(p.gradientRadius0, p.gradientRadius1)
                t = (Math.sqrt(dx * dx + dy * dy) - p.gradientRadius0) / radius
            }

        case .SweepGradient:
            var span = p.gradientAngle1 - p.gradientAngle0
            if Math.abs(span) <= 0.000001
            {
                span = ConstF32.TwoPi
            }

            let angle = Math.atan2(paintPos.y - p.gradientStart.y, paintPos.x - p.gradientStart.x)
            t = (angle - p.gradientAngle0) / span

        default:
            return Color.fromArgb(Argb.White)
        }

        return .sampleGradientStops(batch, t)
    }

    #[Swag.Inline]
    mtd const sampleGradientStops(batch: *const RasterBatch, position: f32)->Color
    {
        let p     = unwrap batch.paint
        let stops = batch.paintStops
        var t     = position
        switch #complete p.gradientSpread
        {
        case .Clamp:
            t = Math.saturate(t)

        case .Repeat:
            t = Math.fract(t)
            if t < 0
            {
                t += 1
            }

        case .Mirror:
            var u = Math.fract(t * 0.5) * 2.0
            if u < 0
            {
                u += 2
            }

            t = u <= 1.0 ? u : 2.0 - u
        }

        if p.gradientStopCount == 2
        {
            if t <= stops[0].offset
            {
                return stops[0].color
            }

            if t >= stops[1].offset
            {
                return stops[1].color
            }

            let u = (t - stops[0].offset) / (stops[1].offset - stops[0].offset)
            return lerpColor(stops[0].color, stops[1].color, u)
        }

        if t <= stops[0].offset
        {
            return stops[0].color
        }

        var i = 1_u64

        // Find the first stop at or above t, including the first of any coincident stops.
        if batch.orderedPaintStops
        {
            var end = p.gradientStopCount
            while i < end
            {
                let middle = i + (end - i) / 2
                if t > stops[middle].offset
                {
                    i = middle + 1
                }
                else
                {
                    end = middle
                }
            }
        }
        else
        {
            while i < p.gradientStopCount and t > stops[i].offset
            {
                i += 1
            }
        }

        if i == p.gradientStopCount
        {
            return stops[i - 1].color
        }

        let lo = stops[i - 1].offset
        let hi = stops[i].offset
        let u  = hi == lo ? 1.0 : Math.saturate((t - lo) / (hi - lo))
        return lerpColor(stops[i - 1].color, stops[i].color, u)
    }

    // Samples the bound paint like the general path did, with the texture storage resolved once
    // per batch instead of once per pixel. Solid paints never reach this: the shader short-circuits
    // them through [[RasterBatch.solidPaint]], because multiplying by opaque white is the identity.
    mtd const samplePaintBatch(batch: *const RasterBatch, paintPos: Vector2)->Color
    {
        let p = unwrap batch.paint
        switch #complete p.type
        {
        case .SolidColor:
            return Color.fromArgb(Argb.White)

        case .Texture:
            let image = batch.paintImage
            if not image
            {
                return Color.fromArgb(Argb.Zero)
            }

            if p.uvMode == .FillSubRect and
               .program != CpuProgram_Blur and
               .program != CpuProgram_Resolve and
               .program != CpuProgram_Backdrop
            {
                if batch.paintPlanar
                {
                    let dstW = Math.max(p.boundRect.z - p.boundRect.x, 0.000001)
                    let dstH = Math.max(p.boundRect.w - p.boundRect.y, 0.000001)
                    let tx   = (paintPos.x - p.boundRect.x) / dstW
                    let ty   = (paintPos.y - p.boundRect.y) / dstH
                    let u    = p.textureRect.x + tx * (p.textureRect.z - p.textureRect.x)
                    let v    = 1.0 - (p.textureRect.y + ty * (p.textureRect.w - p.textureRect.y))
                    return RasterState.samplePlanar(batch.paintPlanar, u, v, p.interpolationMode, false)
                }

                return sampleSubRect(image, paintPos, ref batch.subRect)
            }

            let w      = Math.max(p.boundRect.z - p.boundRect.x, 0.000001)
            let h      = Math.max(p.boundRect.w - p.boundRect.y, 0.000001)
            var u      = (paintPos.x - p.boundRect.x) / w
            var v      = 1.0 - (paintPos.y - p.boundRect.y) / h
            let repeat = p.uvMode == .Tile

            if p.uvMode == .FillSubRect
            {
                u = p.textureRect.x + u * (p.textureRect.z - p.textureRect.x)
                v = 1.0 - (p.textureRect.y + (1.0 - v) * (p.textureRect.w - p.textureRect.y))
            }
            else if p.uvMode == .Tile
            {
                u = (paintPos.x - p.boundRect.x) / Math.max(p.textureRect.z, 0.000001)
                v = 1.0 - (paintPos.y - p.boundRect.y) / Math.max(p.textureRect.w, 0.000001)
            }

            if batch.paintPlanar
            {
                return RasterState.samplePlanar(batch.paintPlanar, u, v, p.interpolationMode, repeat)
            }

            if .program == CpuProgram_Blur
            {
                return .sampleBlur(batch, image, u, v)
            }

            if .program == CpuProgram_Resolve
            {
                return .sampleResolve(image, u, v)
            }

            if .program == CpuProgram_Backdrop
            {
                return .sampleBackdrop(batch, image, u, v)
            }

            if p.interpolationMode == .Linear
            {
                return sampleLinear(image, u, v, repeat)
            }

            return sampleNearest(image, u, v, repeat)

        case .Hatch:
            let x = modFloor(cast(s32, Math.floor(paintPos.x - p.boundRect.x)), 8)
            let y = modFloor(cast(s32, Math.floor(paintPos.y - p.boundRect.y)), 8)
            return hatchPixel(p.hatch, x, y) ? Color.fromArgb(Argb.White) : Color.fromArgb(Argb.Zero)

        case .LinearGradient, .RadialGradient, .SweepGradient:
            return .sampleGradient(batch, paintPos)
        }
    }

    func hatchPixel(style: HatchStyle, x, y: s32)->bool
    {
        let idx = cast(u64, (y * 8 + x))
        switch #complete style
        {
        case .Dot:                   return Hatch.Dot[idx] != 0
        case .Horizontal:            return Hatch.Horizontal[idx] != 0
        case .HorizontalLight:       return Hatch.HorizontalLight[idx] != 0
        case .HorizontalNarrow:      return Hatch.HorizontalNarrow[idx] != 0
        case .Vertical:              return Hatch.Vertical[idx] != 0
        case .VerticalLight:         return Hatch.VerticalLight[idx] != 0
        case .VerticalNarrow:        return Hatch.VerticalNarrow[idx] != 0
        case .SolidDiamond:          return Hatch.SolidDiamond[idx] != 0
        case .OutlinedDiamond:       return Hatch.OutlinedDiamond[idx] != 0
        case .HorizontalDark:        return Hatch.HorizontalDark[idx] != 0
        case .VerticalDark:          return Hatch.VerticalDark[idx] != 0
        case .Grid:                  return Hatch.Grid[idx] != 0
        case .GridLarge:             return Hatch.GridLarge[idx] != 0
        case .GridDotted:            return Hatch.GridDotted[idx] != 0
        case .Cross:                 return Hatch.Cross[idx] != 0
        case .CrossLarge:            return Hatch.CrossLarge[idx] != 0
        case .Percent5:              return Hatch.Percent5[idx] != 0
        case .Percent10:             return Hatch.Percent10[idx] != 0
        case .Percent20:             return Hatch.Percent20[idx] != 0
        case .Percent25:             return Hatch.Percent25[idx] != 0
        case .Percent30:             return Hatch.Percent30[idx] != 0
        case .Percent40:             return Hatch.Percent40[idx] != 0
        case .Percent50:             return Hatch.Percent50[idx] != 0
        case .Percent60:             return Hatch.Percent60[idx] != 0
        case .Percent70:             return Hatch.Percent70[idx] != 0
        case .Percent75:             return Hatch.Percent75[idx] != 0
        case .Percent80:             return Hatch.Percent80[idx] != 0
        case .Percent90:             return Hatch.Percent90[idx] != 0
        case .CheckBoard:            return Hatch.CheckBoard[idx] != 0
        case .CheckBoardLarge:       return Hatch.CheckBoardLarge[idx] != 0
        case .Weave:                 return Hatch.Weave[idx] != 0
        case .DiagonalForward:       return Hatch.DiagonalForward[idx] != 0
        case .DiagonalForwardLight:  return Hatch.DiagonalForwardLight[idx] != 0
        case .DiagonalBackward:      return Hatch.DiagonalBackward[idx] != 0
        case .DiagonalBackwardLight: return Hatch.DiagonalBackwardLight[idx] != 0
        case .DiagonalCross:         return Hatch.DiagonalCross[idx] != 0
        }
    }

    func smoothStep(edge0, edge1, value: f32)->f32
    {
        if edge1 <= edge0
        {
            return value < edge0 ? 0.0 : 1.0
        }

        let t = Math.saturate((value - edge0) / (edge1 - edge0))
        return t * t * (3.0 - 2.0 * t)
    }

    func median(a, b, c: f32)->f32 => Math.max(Math.min(a, b), Math.min(Math.max(a, b), c))

    func readFontAtlas(atlas: *const GlyphAtlas, x, y: s32)->Vector4
    {
        let pixelWidth = cast(s32, (atlas.width / atlas.bytesPerPixel))
        let xx         = Math.clamp(x, 0, pixelWidth - 1)
        let yy         = Math.clamp(y, 0, cast(s32, atlas.height) - 1)
        let row        = cast(s32, atlas.height) - yy - 1
        let ptr        = atlas.data.storage() + cast(u64, row) * atlas.width + cast(u64, xx) * atlas.bytesPerPixel

        if atlas.bytesPerPixel == 1
        {
            let value = cast(f32, ptr[0]) / 255.0
            return Vector4{value, value, value, value}
        }

        return Vector4{cast(f32, ptr[0]) / 255.0,
                       cast(f32, ptr[1]) / 255.0,
                       cast(f32, ptr[2]) / 255.0,
                       cast(f32, ptr[3]) / 255.0}
    }

    // Keep the interpolation rounded before quantizing font coverage and effect colors.
    func lerpFontSample(src, dst: Vector4, factor: f32)->Vector4
    {
        return Vector4{Math.mulAdd(factor, dst.x - src.x, src.x),
                       Math.mulAdd(factor, dst.y - src.y, src.y),
                       Math.mulAdd(factor, dst.z - src.z, src.z),
                       Math.mulAdd(factor, dst.w - src.w, src.w)}
    }

    // Samples the atlas bilinearly; a texel outside the page reads as the nearest edge texel.
    func sampleFontAtlas(atlas: *const GlyphAtlas, pos: AtlasPoint)->Vector4
    {
        let width  = cast(s32, (atlas.width / atlas.bytesPerPixel))
        let height = cast(s32, atlas.height)
        let px     = pos.offset.x - 0.5
        let py     = pos.offset.y - 0.5
        let x0     = pos.baseX + cast(s32, Math.floor(px))
        let y0     = pos.baseY + cast(s32, Math.floor(py))
        let x1     = Math.min(x0 + 1, width - 1)
        let y1     = Math.min(y0 + 1, height - 1)
        let tx     = px - Math.floor(px)
        let ty     = py - Math.floor(py)

        // The MSDF shader takes four of these per shaded pixel; branching on the atlas layout
        // once, the four fetches then read the exact values [[readFontAtlas]] returns.
        if atlas.bytesPerPixel == 4
        {
            func fetch(atlas: *const GlyphAtlas, width, height, x, y: s32)->Vector4
            {
                let xx  = Math.clamp(x, 0, width - 1)
                let yy  = Math.clamp(y, 0, height - 1)
                let row = height - yy - 1
                let ptr = atlas.data.storage() + cast(u64, row) * atlas.width + cast(u64, xx) * atlas.bytesPerPixel
                return Vector4{cast(f32, ptr[0]) / 255.0,
                               cast(f32, ptr[1]) / 255.0,
                               cast(f32, ptr[2]) / 255.0,
                               cast(f32, ptr[3]) / 255.0}
            }

            let f00 = fetch(atlas, width, height, x0, y0)
            let f10 = fetch(atlas, width, height, x1, y0)
            let f01 = fetch(atlas, width, height, x0, y1)
            let f11 = fetch(atlas, width, height, x1, y1)
            return lerpFontSample(lerpFontSample(f00, f10, tx), lerpFontSample(f01, f11, tx), ty)
        }

        let c00 = readFontAtlas(atlas, x0, y0)
        let c10 = readFontAtlas(atlas, x1, y0)
        let c01 = readFontAtlas(atlas, x0, y1)
        let c11 = readFontAtlas(atlas, x1, y1)
        return lerpFontSample(lerpFontSample(c00, c10, tx), lerpFontSample(c01, c11, tx), ty)
    }

    func msdfCoverage(atlas: *const GlyphAtlas, pos: AtlasPoint, screenPxRange, edge, aa: f32)->f32
    {
        let sample = sampleFontAtlas(atlas, pos)
        let sd     = median(sample.x, sample.y, sample.z)
        return Math.saturate((sd - edge) * screenPxRange / aa + 0.5)
    }

    #[Swag.Inline]
    func fontLinearAxis(base, size: s32, position, floor: f32)->FontLinearAxis
    {
        let first = base + cast(s32, floor)
        return {Math.clamp(first, 0, size - 1), Math.clamp(first + 1, 0, size - 1), position - floor}
    }

    #[Swag.Inline]
    func msdfTexel(row: [*] const u8, x: s32)->Math.Simd.F32x4
    {
        #static if Core.BIG_ENDIAN
        {
            let pixel = row + cast(u64, x) * 4
            return cast(Math.Simd.F32x4, [cast(f32, pixel[0]), cast(f32, pixel[1]), cast(f32, pixel[2]), cast(f32, pixel[3])]) / 255.0
        }
        else
        {
            // Each widened byte fits in the mantissa of 2^23. Subtracting 2^23
            // converts all four lanes exactly, including the last texel of a row.
            let pixel = cast #bit(Math.Simd.U8x16, Math.Simd.splat(loadBgra8(row, x)))
            let lanes = Math.Simd.widenLow(Math.Simd.widenLow(pixel)) | 0x4B00_0000_u32
            return (cast #bit(Math.Simd.F32x4, lanes) - 8388608.0) / 255.0
        }
    }

    #[Swag.Inline]
    func lerpMsdf(first, second: Math.Simd.F32x4, fraction: f32)->Math.Simd.F32x4
    {
        return Math.mulAdd(Math.Simd.splat(fraction), second - first, first)
    }

    // Both taps on this row interpolate the same texel when their footprints meet.
    #[Swag.Inline]
    func msdfRow(atlas: *const GlyphAtlas, y: s32, left, right: FontLinearAxis)->{left, right: Math.Simd.F32x4}
    {
        let row   = atlas.data.storage() + (atlas.height - 1 - cast(u64, y)) * atlas.width
        let first = msdfTexel(row, left.first)
        let next  = left.first == left.second ? first : msdfTexel(row, left.second)
        let other = right.first == left.second ? next : msdfTexel(row, right.first)
        let last  = right.first == right.second ? other : msdfTexel(row, right.second)
        return {lerpMsdf(first, next, left.fraction), lerpMsdf(other, last, right.fraction)}
    }

    #[Swag.Inline]
    func msdfTap(top, bottom: Math.Simd.F32x4, fraction, screenPxRange: f32)->f32
    {
        let value = lerpMsdf(top, bottom, fraction)
        let sd    = median(value[0], value[1], value[2])
        return Math.saturate((sd - 0.5) * screenPxRange + 0.5)
    }

    // The four quarter-pixel taps form a rectangle. Resolve each axis once and reuse
    // horizontally interpolated rows when the two vertical footprints overlap.
    func msdfCoverage4(atlas: *const GlyphAtlas, pos: AtlasPoint, offset: Vector2, screenPxRange: f32)->f32
    {
        if atlas.bytesPerPixel != 4
        {
            var fallback = msdfCoverage(atlas, pos.moved({-offset.x, -offset.y}), screenPxRange, 0.5, 1.0)
            fallback += msdfCoverage(atlas, pos.moved({offset.x, -offset.y}), screenPxRange, 0.5, 1.0)
            fallback += msdfCoverage(atlas, pos.moved({-offset.x, offset.y}), screenPxRange, 0.5, 1.0)
            return fallback + msdfCoverage(atlas, pos.moved(offset), screenPxRange, 0.5, 1.0)
        }

        let width    = cast(s32, (atlas.width / 4))
        let height   = cast(s32, atlas.height)
        let position = cast(Math.Simd.F32x4, [pos.offset.x - offset.x, pos.offset.x + offset.x,
                                              pos.offset.y - offset.y, pos.offset.y + offset.y]) - 0.5
        let floors = Math.floor(position)
        let left   = fontLinearAxis(pos.baseX, width, position[0], floors[0])
        let right  = fontLinearAxis(pos.baseX, width, position[1], floors[1])
        let top    = fontLinearAxis(pos.baseY, height, position[2], floors[2])
        let bottom = fontLinearAxis(pos.baseY, height, position[3], floors[3])

        let first = msdfRow(atlas, top.first, left, right)
        let next  = top.first == top.second ? first : msdfRow(atlas, top.second, left, right)
        let other = bottom.first == top.second ? next : msdfRow(atlas, bottom.first, left, right)
        let last  = bottom.first == bottom.second ? other : msdfRow(atlas, bottom.second, left, right)

        var result = msdfTap(first.left, next.left, top.fraction, screenPxRange)
        result += msdfTap(first.right, next.right, top.fraction, screenPxRange)
        result += msdfTap(other.left, last.left, bottom.fraction, screenPxRange)
        result += msdfTap(other.right, last.right, bottom.fraction, screenPxRange)
        return result
    }

    mtd const shadeMsdf(faceColor: Color, pos: AtlasPoint, frame: *const FontFrame, safeAtlas: *const GlyphAtlas)->Color
    {
        let screenPxRange = frame.screenRange
        if .fontEffect.enabled < 0.5
        {
            let coverage = msdfCoverage4(safeAtlas, pos, frame.tapOffset, screenPxRange) * 0.25
            let alpha    = coverage == 0 or coverage == 1 ? coverage : Math.pow(coverage, FontGamma)
            return faceColor.withAlphaF32(cast(f32, faceColor.a) / 255.0 * alpha)
        }

        let p           = ref .fontEffect
        let aa          = Math.max(1.0, p.faceSoftness * screenPxRange)
        let sample      = sampleFontAtlas(safeAtlas, pos)
        let sdMedian    = median(sample.x, sample.y, sample.z)
        let sdTrue      = sample.w
        let faceEdge    = 0.5 - p.faceDilate
        let outlineEdge = faceEdge - p.outlineWidth
        let useTrue     = Math.saturate(p.faceSoftness * screenPxRange - 1.0)
        let sdFace      = sdMedian + (sdTrue - sdMedian) * useTrue
        let faceCov     = Math.saturate((sdFace - faceEdge) * screenPxRange / aa + 0.5)
        let outerCov    = Math.saturate((sdTrue - outlineEdge) * screenPxRange / aa + 0.5)

        let face  = faceColor.toVector4()
        var faceR = face.x
        var faceG = face.y
        var faceB = face.z
        if p.bevel > 0
        {
            let gradX     = sampleFontAtlas(safeAtlas, pos.moved(frame.dx)).w - sdTrue
            let gradY     = sampleFontAtlas(safeAtlas, pos.moved(frame.dy)).w - sdTrue
            let magnitude = Math.sqrt(gradX * gradX + gradY * gradY)
            let reference = 1.0 / screenPxRange
            let strength  = smoothStep(0.0, 0.6 * reference, magnitude)
            var lit: f32
            if magnitude > 0.000001
            {
                lit = (-gradX - gradY) / (magnitude * ConstF32.Sqrt2)
            }

            let light = Math.clamp(1.0 + p.bevel * lit * strength, 0.25, 1.75)
            faceR, faceG, faceB *= light
        }

        let outline      = p.outlineColor.toVector4()
        let faceAlpha    = faceCov * face.w
        let outlineAlpha = outerCov * outline.w
        let shapeAlpha   = faceAlpha + outlineAlpha * (1.0 - faceAlpha)
        var shapeR       = faceR
        var shapeG       = faceG
        var shapeB       = faceB
        if shapeAlpha > 0.0001
        {
            shapeR = (faceR * faceAlpha + outline.x * outlineAlpha * (1.0 - faceAlpha)) / shapeAlpha
            shapeG = (faceG * faceAlpha + outline.y * outlineAlpha * (1.0 - faceAlpha)) / shapeAlpha
            shapeB = (faceB * faceAlpha + outline.z * outlineAlpha * (1.0 - faceAlpha)) / shapeAlpha
        }

        let glow = p.glowColor.toVector4()
        var glowAlpha: f32
        if glow.w > 0
        {
            let distance  = Math.abs(sdTrue - (0.5 - p.glowOffset))
            let intensity = 1.0 - smoothStep(p.glowInner, p.glowOuter, distance)
            glowAlpha = Math.pow(Math.saturate(intensity), Math.max(p.glowPower, 0.0001)) * glow.w
        }

        // A fragment containing only glow keeps its authored straight-alpha color.
        if shapeAlpha == 0 and glowAlpha > 0
        {
            return p.glowColor.withAlphaF32(glowAlpha)
        }

        let resultAlpha = shapeAlpha + glowAlpha * (1.0 - shapeAlpha)
        var resultR     = shapeR
        var resultG     = shapeG
        var resultB     = shapeB
        if resultAlpha > 0.0001
        {
            resultR = (shapeR * shapeAlpha + glow.x * glowAlpha * (1.0 - shapeAlpha)) / resultAlpha
            resultG = (shapeG * shapeAlpha + glow.y * glowAlpha * (1.0 - shapeAlpha)) / resultAlpha
            resultB = (shapeB * shapeAlpha + glow.z * glowAlpha * (1.0 - shapeAlpha)) / resultAlpha
        }

        return Color.fromArgbF32(resultAlpha, resultR, resultG, resultB)
    }

    // Shades one fragment like the general path did, with the paint, the atlas, and the font
    // gamma resolved per batch. Every arithmetic step keeps the general path's exact expression,
    // so the shaded color is bit-identical.
    mtd const shadeBatch(batch: *const RasterBatch, paintPos: Vector2, fontPos: AtlasPoint, fontFrame: *const FontFrame, vertexColor: Color, coverage: f32)->Color
    {
        var result = vertexColor
        if not batch.solidPaint
        {
            let paintColor = .samplePaintBatch(batch, paintPos)
            result = vertexColor.argb == Color.fromArgb(Argb.White).argb ? paintColor : Color.multiply(vertexColor, paintColor)
        }

        if .program == CpuProgram_Font
        {
            // With no atlas bound the font program covers the whole primitive, the way a white
            // texture does: a text decoration is drawn between two glyph runs in that state.
            let atlas = batch.atlas
            if not atlas
            {
                return result
            }

            // Nearest atlas fetch, inlined: the sample value only feeds the gamma power, so the
            // lookup table replaces the per-pixel pow with the factor it would have computed.
            let x     = Math.clamp(fontPos.baseX + cast(s32, Math.floor(fontPos.offset.x)), 0, batch.atlasMaxX)
            let y     = Math.clamp(fontPos.baseY + cast(s32, Math.floor(fontPos.offset.y)), 0, batch.atlasMaxY)
            let row   = batch.atlasMaxY - y
            let value = atlas.data.storage()[cast(u64, row) * atlas.width + cast(u64, x) * atlas.bytesPerPixel]
            result.a = result.a == 255 ? g_FontGammaOpaque[value] :
                       cast(u8, Math.clamp(Math.round(cast(f32, result.a) * g_FontGammaLut[value]), 0.0, 255.0))
        }
        else if .program == CpuProgram_Msdf
        {
            let atlas = batch.atlas
            if not atlas
            {
                return result
            }

            result = .shadeMsdf(result, fontPos, fontFrame, atlas)
        }
        else if .program == CpuProgram_Default
        {
            result.a = coverageAlpha(result.a, coverage)
        }

        return result
    }

    // Rasterizes one triangle, restricted to the rows of `[bandMinY, bandMaxY]`.
    //
    // A band is a row range of the target, never a clip: it selects which worker owns the
    // pixel, so a band-restricted sweep of the whole range produces exactly the pixels the
    // unrestricted sweep would. The scissor is folded into the loop bounds, and the loops pick
    // the cheapest body that still stores the exact bytes the general path stored.
    mtd const drawTriangleBatch(batch: *const RasterBatch, planes: *const TargetPlanes, vertices: [*] const VertexLayout, bandMinY, bandMaxY: s32)
    {
        var v0 = vertices[0]
        var v1 = vertices[1]
        var v2 = vertices[2]
        var p0 = batch.transform.transformPoint(v0.pos)
        var p1 = batch.transform.transformPoint(v1.pos)
        var p2 = batch.transform.transformPoint(v2.pos)

        var area = edge(p0, p1, p2)
        if area == 0
        {
            return
        }

        if area < 0
        {
            swap(ref v1, ref v2)
            swap(ref p1, ref p2)
            area = -area
        }

        let minX = Math.max(pixelIndex(Math.floor(Math.min(p0.x, p1.x, p2.x)), batch.width - 1), batch.clipMinX)
        let minY = Math.max(pixelIndex(Math.floor(Math.min(p0.y, p1.y, p2.y)), batch.height - 1), bandMinY, batch.clipMinY)
        let maxX = Math.min(pixelIndex(Math.ceil(Math.max(p0.x, p1.x, p2.x)) - 1, batch.width - 1), batch.clipMaxX)
        let maxY = Math.min(pixelIndex(Math.ceil(Math.max(p0.y, p1.y, p2.y)) - 1, batch.height - 1), bandMaxY, batch.clipMaxY)
        if minX > maxX or minY > maxY
        {
            return
        }

        let edge0TopLeft = isTopLeft(p1, p2)
        let edge1TopLeft = isTopLeft(p2, p0)
        let edge2TopLeft = isTopLeft(p0, p1)
        let edge0Origin  = edge0TopLeft ? p1 : p2
        let edge1Origin  = edge1TopLeft ? p2 : p0
        let edge2Origin  = edge2TopLeft ? p0 : p1
        let invArea      = 1.0 / area

        // Opposite orientations of a shared edge use one endpoint as their common origin.
        // The same rounded equation in scalar and packed paths makes the two edge values
        // exact opposites, even when one triangle ends with a scalar tail.
        let dx0 = p2.x - p1.x
        let dy0 = p2.y - p1.y
        let dx1 = p0.x - p2.x
        let dy1 = p0.y - p2.y
        let dx2 = p1.x - p0.x
        let dy2 = p1.y - p0.y

        // Narrowing costs three divisions a row, which a triangle a few pixels wide never repays.
        let narrowRows = maxX - minX >= 8

        let dcDx     = (v0.cov * (p1.y - p2.y) + v1.cov * (p2.y - p0.y) + v2.cov * (p0.y - p1.y)) * invArea
        let dcDy     = (v0.cov * (p2.x - p1.x) + v1.cov * (p0.x - p2.x) + v2.cov * (p1.x - p0.x)) * invArea
        let covWidth = Math.max(Math.abs(dcDx) + Math.abs(dcDy), 0.00001)

        if planes.spans.count
        {
            var bounds = PixelBounds{minX: minX, minY: minY, maxX: maxX, maxY: maxY}

            // The sides of an axis-aligned stroke triangle can reject whole columns and
            // rows. Subpixel dashes often have no pixel centre between those sides.
            // Boundary samples still go through the normal edge tie rule.
            if (maxX - minX < 2 or maxY - minY < 2) and
               (p0.x == p1.x or p0.x == p2.x or p1.x == p2.x) and
               (p0.y == p1.y or p0.y == p2.y or p1.y == p2.y)
            {
                if cast(f32, minX) + 0.5 < Math.min(p0.x, p1.x, p2.x)
                {
                    bounds.minX += 1
                }

                if cast(f32, maxX) + 0.5 > Math.max(p0.x, p1.x, p2.x)
                {
                    bounds.maxX -= 1
                }

                if cast(f32, minY) + 0.5 < Math.min(p0.y, p1.y, p2.y)
                {
                    bounds.minY += 1
                }

                if cast(f32, maxY) + 0.5 > Math.max(p0.y, p1.y, p2.y)
                {
                    bounds.maxY -= 1
                }

                if bounds.isEmpty()
                {
                    return
                }
            }

            let triangle = TriangleSpan{
                bounds: bounds,
                origin: [edge0Origin, edge1Origin, edge2Origin],
                dx: [dx0, dx1, dx2], dy: [dy0, dy1, dy2],
                topLeft: [edge0TopLeft, edge1TopLeft, edge2TopLeft], invArea: invArea}
            .accumulateSolidStroke(planes, ref triangle, Color.fromArgb(v0.color).a, [v0.cov, v1.cov, v2.cov], covWidth)
            return
        }

        // Font fragments are located in texels from the first vertex, never in normalized atlas
        // coordinates, so a glyph shades alike wherever earlier text placed it; see AtlasPoint.
        let needFontPos = (.program == CpuProgram_Font or .program == CpuProgram_Msdf) and batch.atlas != null
        var fontFrame   = needFontPos ? FontFrame.from(unwrap batch.atlas, v0.uv, v1.uv, v2.uv, p0, p1, p2, invArea) : {}
        if needFontPos and .program == CpuProgram_Msdf
        {
            fontFrame.prepareMsdf()
        }

        let c0 = Color.fromArgb(v0.color)
        let c1 = Color.fromArgb(v1.color)
        let c2 = Color.fromArgb(v2.color)
        let constantColor = c0 == c1 and c1 == c2

        let stencilTest = .stencilOn
        let maskColor   = .colorMask.r and .colorMask.g and .colorMask.b and not .colorMask.a
        let maskFull    = .colorMask.r and .colorMask.g and .colorMask.b and .colorMask.a
        let maskAlpha   = not .colorMask.r and not .colorMask.g and not .colorMask.b and .colorMask.a
        let plainBgra8  = not .alphaResolve and .overlapPass == 0 and batch.pixelFormat == .BGRA8
        let fastAlpha   = plainBgra8 and .blendingMode == .Alpha and maskColor
        let fastCopy    = plainBgra8 and .blendingMode == .Copy and (maskColor or maskFull)
        let whiteMatte  = planes.matte.count ? planes.matte.buffer : null

        // Packed column centres stay exact below the last representable half-integer.
        if fastAlpha and
           constantColor and
           c0.a == 255 and
           batch.solidPaint and
           .program == CpuProgram_Font and
           batch.atlas and
           batch.atlas.bytesPerPixel == 1 and
           not stencilTest and
           not .stencilWrite and
           not whiteMatte and
           batch.atlas.data.count <= Swag.S32.Max and
           maxX < 8_388_608
        {
            let triangle = TriangleSpan{
                bounds: {minX, minY, maxX, maxY},
                origin: [edge0Origin, edge1Origin, edge2Origin],
                dx: [dx0, dx1, dx2], dy: [dy0, dy1, dy2],
                topLeft: [edge0TopLeft, edge1TopLeft, edge2TopLeft], invArea: invArea}
            drawAffineBitmapTriangle(batch, planes, ref triangle, ref fontFrame, c0)
            return
        }

        // A triangle whose vertices agree on color and coverage shades one constant fragment
        // under a solid paint, and the frequent blend states then collapse per pixel.
        var constShade = constantColor and
                         batch.solidPaint and
                         (.program == CpuProgram_Simple or .program == CpuProgram_Default)
        var constColor = c0
        if constShade and .program == CpuProgram_Default
        {
            // Away from the 0.5 threshold a uniform coverage saturates to exactly zero or one
            // for every pixel, whatever noise the barycentric interpolation adds; near it, the
            // general loop below keeps the per-pixel decision.
            if v0.cov == v1.cov and v1.cov == v2.cov and (v0.cov < 0.49 or v0.cov > 0.51)
            {
                if v0.cov < 0.5
                {
                    constColor.a = 0
                }
            }
            else
            {
                constShade = false
            }
        }

        // Writing a region shades nothing and takes the general loop below, which is the one that
        // computes the coverage each pixel contributes to it.
        if constShade and plainBgra8 and not .stencilWrite
        {
            // Multiplying the destination by an opaque coverage returns every channel's own
            // byte, masked or not, so the whole triangle leaves the target untouched.
            if .blendingMode == .DstIn and constColor.a == 255
            {
                return
            }

            // 'Alpha' blending never writes a transparent source.
            if .blendingMode == .Alpha and (maskColor or maskAlpha) and constColor.a == 0
            {
                return
            }

            // Writing only the alpha channel is the same store under both blend modes that
            // reach it: 'Copy' replaces the byte, and 'Alpha' with an opaque source replaces
            // it too. Restoring an opaque ground after antialiased content is a whole-target
            // rectangle, so leaving that to the general shading loop costs a paint evaluation
            // and a Color round trip per pixel to write one byte.
            let alphaMaskStore = maskAlpha and (.blendingMode == .Copy or (.blendingMode == .Alpha and constColor.a == 255))
            if fastAlpha or fastCopy or alphaMaskStore
            {
                let copyAll = fastCopy and maskFull
                let fill    = cast(Math.Simd.U8x16, [constColor.b, constColor.g, constColor.r, constColor.a,
                                                     constColor.b, constColor.g, constColor.r, constColor.a,
                                                     constColor.b, constColor.g, constColor.r, constColor.a,
                                                     constColor.b, constColor.g, constColor.r, constColor.a])
                let alpha     = Math.Simd.splat(constColor.a)
                let fillWide  = Math.Simd.join(fill, fill)
                let alphaWide = Math.Simd.splatWide(constColor.a)
                for var y = minY; y <= maxY; y += 1
                {
                    let sy         = cast(f32, y) + 0.5
                    let rowDy0     = sy - edge0Origin.y
                    let rowDy1     = sy - edge1Origin.y
                    let rowDy2     = sy - edge2Origin.y
                    let rowOffset  = planes.pixelRow(y)
                    let rowPixels  = planes.pixels.buffer + rowOffset
                    let rowStencil = planes.stencil.count ? planes.stencil.buffer + planes.maskRow(y) : null
                    var x0         = minX
                    var x1         = maxX
                    let rowEdge0   = dx0 * rowDy0
                    let rowEdge1   = dx1 * rowDy1
                    let rowEdge2   = dx2 * rowDy2
                    if narrowRows
                    {
                        narrowEdgeSpan(ref x0, ref x1, -dy0, rowEdge0, edge0Origin.x)
                        narrowEdgeSpan(ref x0, ref x1, -dy1, rowEdge1, edge1Origin.x)
                        narrowEdgeSpan(ref x0, ref x1, -dy2, rowEdge2, edge2Origin.x)
                    }

                    trimEdgeSpan(ref x0, ref x1, -dy0, rowEdge0, edge0Origin.x, edge0TopLeft)
                    trimEdgeSpan(ref x0, ref x1, -dy1, rowEdge1, edge1Origin.x, edge1TopLeft)
                    trimEdgeSpan(ref x0, ref x1, -dy2, rowEdge2, edge2Origin.x, edge2TopLeft)

                    var x = x0
                    if not rowStencil
                    {
                        while x1 - x >= 7
                        {
                            let pixel = rowPixels + cast(u64, x) * 4
                            if copyAll
                            {
                                Math.Simd.store(pixel, fillWide)
                            }
                            else if alphaMaskStore
                            {
                                Math.Simd.store(pixel, Math.Simd.select(CpuBgraAlphaMaskWide, fillWide, Math.Simd.loadWide(pixel)))
                            }
                            else if fastAlpha and constColor.a != 255
                            {
                                Math.Simd.store(pixel, blendAlphaBgra8x8(fillWide, Math.Simd.loadWide(pixel), alphaWide))
                            }
                            else
                            {
                                Math.Simd.store(pixel, Math.Simd.select(CpuBgraRgbMaskWide, fillWide, Math.Simd.loadWide(pixel)))
                            }

                            if fastAlpha and whiteMatte
                            {
                                let target = whiteMatte + rowOffset + cast(u64, x) * 4
                                Math.Simd.store(target, blendAlphaBgra8x8(fillWide, Math.Simd.loadWide(target), alphaWide))
                            }

                            x += 8
                        }

                        while x1 - x >= 3
                        {
                            let pixel = rowPixels + cast(u64, x) * 4
                            if copyAll
                            {
                                Math.Simd.store(pixel, fill)
                            }
                            else if alphaMaskStore
                            {
                                Math.Simd.store(pixel, Math.Simd.select(CpuBgraAlphaMask, fill, Math.Simd.load(pixel)))
                            }
                            else if fastAlpha and constColor.a != 255
                            {
                                Math.Simd.store(pixel, blendAlphaBgra8x4(fill, Math.Simd.load(pixel), alpha))
                            }
                            else
                            {
                                Math.Simd.store(pixel, Math.Simd.select(CpuBgraRgbMask, fill, Math.Simd.load(pixel)))
                            }

                            // Alpha restoration and copy operations affect only the current target.
                            if fastAlpha and whiteMatte
                            {
                                let target = whiteMatte + rowOffset + cast(u64, x) * 4
                                Math.Simd.store(target, blendAlphaBgra8x4(fill, Math.Simd.load(target), alpha))
                            }

                            x += 4
                        }
                    }

                    for pixelX in x until x1 + 1
                    {
                        // The region cuts the coverage. A copy has no coverage to cut, so the
                        // region decides alone whether the pixel is written.
                        var laneColor = constColor
                        if rowStencil
                        {
                            let clip = rowStencil[pixelX]
                            if clip == 0
                            {
                                continue
                            }

                            if clip != 255
                            {
                                if .blendingMode == .Copy
                                {
                                    if clip < 128
                                    {
                                        continue
                                    }
                                }
                                else
                                {
                                    laneColor.a = cast(u8, ((cast(u32, laneColor.a) * clip) / 255))
                                    if laneColor.a == 0
                                    {
                                        continue
                                    }
                                }
                            }
                        }

                        let lanePixel = rowPixels + cast(u64, pixelX) * 4
                        if fastAlpha
                        {
                            blendAlphaBgra8(lanePixel, laneColor)
                            if let matte = whiteMatte
                            {
                                blendAlphaBgra8(matte + rowOffset + cast(u64, pixelX) * 4, laneColor)
                            }
                        }
                        else if alphaMaskStore
                        {
                            // A cut alpha no longer stores as it is: it composites.
                            if laneColor.a == constColor.a
                            {
                                lanePixel[3] = laneColor.a
                            }
                            else
                            {
                                .blendPixel(planes, pixelX, y, laneColor)
                            }
                        }
                        else
                        {
                            lanePixel[0] = laneColor.b
                            lanePixel[1] = laneColor.g
                            lanePixel[2] = laneColor.r
                            if copyAll
                            {
                                lanePixel[3] = laneColor.a
                            }
                        }
                    }
                }

                return
            }
        }

        // A texture read one texel per device pixel, blended over an opaque destination, is
        // the whole of what drawing a page image, a photograph, or a presented surface costs.
        // Reaching it through the loop below spends a call into the sampler, a switch on the
        // paint kind, a switch on the pixel format, a multiply by opaque white and a Color
        // round trip on every pixel, to move three bytes. The address arithmetic is the same
        // expression the sampler evaluates, so the bytes stored are the same bytes.
        let paint = unwrap batch.paint
        let white = Color.fromArgb(Argb.White).argb
        if fastAlpha and
           whiteMatte == null and
           not batch.solidPaint and
           not stencilTest and
           batch.paintImage != null and
           v0.color == white and
           v1.color == white and
           v2.color == white and
           paint.type == .Texture and
           paint.uvMode == .FillSubRect and
           paint.interpolationMode == .Pixel and
           .contentScale == 1 and
           (.program == CpuProgram_Simple or
            (.program == CpuProgram_Default and
             v0.cov == v1.cov and
             v1.cov == v2.cov and
             v0.cov > 0.51))
        {
            let source       = batch.paintImage
            let directFormat = source.pixelFormat == .BGR8 or
                               source.pixelFormat == .BGRA8 or
                               source.pixelFormat == .RGB8 or
                               source.pixelFormat == .RGBA8
            if directFormat and source.alphaMode == .Straight
            {
                // Everything the sampler recomputes per pixel from the paint command is
                // constant over the triangle.
                let texMinX = cast(s32, paint.texturePixelBounds.x)
                let texMinY = cast(s32, paint.texturePixelBounds.y)
                let texMaxX = cast(s32, paint.texturePixelBounds.z)
                let texMaxY = cast(s32, paint.texturePixelBounds.w)
                let spanX   = cast(f32, (texMaxX - texMinX + 1))
                let spanY   = cast(f32, (texMaxY - texMinY + 1))
                let dstW    = Math.max(paint.boundRect.z - paint.boundRect.x, 0.000001)
                let dstH    = Math.max(paint.boundRect.w - paint.boundRect.y, 0.000001)
                let originX = paint.boundRect.x
                let originY = paint.boundRect.y

                let hasAlpha    = source.pixelFormat == .RGBA8 or source.pixelFormat == .BGRA8
                let swapRedBlue = source.pixelFormat == .RGBA8 or source.pixelFormat == .RGB8
                let texelBytes  = cast(u64, (hasAlpha ? 4 : 3))
                let texelRow    = texelBytes * cast(u64, source.width)
                let texels      = source.pixels.storage()
                let lastTexelX  = source.width - 1
                let lastTexelY  = source.height - 1

                for var y = minY; y <= maxY; y += 1
                {
                    let sy        = cast(f32, y) + 0.5
                    let rowDy0    = sy - edge0Origin.y
                    let rowDy1    = sy - edge1Origin.y
                    let rowDy2    = sy - edge2Origin.y
                    let rowPixels = planes.pixels.buffer + planes.pixelRow(y)
                    var x0        = minX
                    var x1        = maxX
                    if narrowRows
                    {
                        narrowEdgeSpan(ref x0, ref x1, -dy0, dx0 * rowDy0, edge0Origin.x)
                        narrowEdgeSpan(ref x0, ref x1, -dy1, dx1 * rowDy1, edge1Origin.x)
                        narrowEdgeSpan(ref x0, ref x1, -dy2, dx2 * rowDy2, edge2Origin.x)
                    }

                    for var x = x0; x <= x1; x += 1
                    {
                        let sx = cast(f32, x) + 0.5
                        let e0 = Math.mulAdd(-dy0, sx - edge0Origin.x, dx0 * rowDy0)
                        let e1 = Math.mulAdd(-dy1, sx - edge1Origin.x, dx1 * rowDy1)
                        let e2 = Math.mulAdd(-dy2, sx - edge2Origin.x, dx2 * rowDy2)
                        if not insideEdge(e0, edge0TopLeft) or
                           not insideEdge(e1, edge1TopLeft) or
                           not insideEdge(e2, edge2TopLeft)
                        {
                            continue
                        }

                        let w0 = e0 * invArea
                        let w1 = e1 * invArea
                        let w2 = e2 * invArea
                        let tx = Math.saturate((v0.pos.x * w0 + v1.pos.x * w1 + v2.pos.x * w2 - originX) / dstW)
                        let ty = Math.saturate((v0.pos.y * w0 + v1.pos.y * w1 + v2.pos.y * w2 - originY) / dstH)
                        let px = cast(f32, texMinX) + tx * spanX - 0.5
                        let py = cast(f32, texMinY) + ty * spanY - 0.5

                        let texelX = Math.clamp(Math.clamp(nearestTexel(px + 0.5), texMinX, texMaxX), 0, lastTexelX)
                        let texelY = Math.clamp(Math.clamp(nearestTexel(py + 0.5), texMinY, texMaxY), 0, lastTexelY)
                        let texel  = texels + cast(u64, texelX) * texelBytes + cast(u64, (lastTexelY - texelY)) * texelRow

                        let pixel = rowPixels + cast(u64, x) * 4
                        if hasAlpha
                        {
                            var src: Color
                            src.b = texel[swapRedBlue ? 2 : 0]
                            src.g = texel[1]
                            src.r = texel[swapRedBlue ? 0 : 2]
                            src.a = texel[3]

                            // A transparent texel is coverage, not ink; the general loop skips it
                            // before it can round the destination down by one.
                            if src.a == 0
                            {
                                continue
                            }

                            blendAlphaBgra8(pixel, src)
                            continue
                        }

                        pixel[0] = texel[swapRedBlue ? 2 : 0]
                        pixel[1] = texel[1]
                        pixel[2] = texel[swapRedBlue ? 0 : 2]
                    }
                }

                return
            }
        }

        // Nearest sampling uses the same barycentric coverage and coordinate
        // quantization as the general texture shader.
        if fastAlpha and
           not stencilTest and
           not .stencilWrite and
           not whiteMatte and
           batch.scanlineFills and
           not batch.paintPlanar and
           batch.transform.m12 == 0 and
           batch.transform.m21 == 0 and
           batch.transform.m11 > 0 and
           batch.transform.m22 > 0 and
           paint.type == .Texture and
           paint.uvMode == .Fill and
           paint.interpolationMode == .Pixel and
           (.program == CpuProgram_Default or .program == CpuProgram_Simple) and
           v0.color == white and
           v1.color == white and
           v2.color == white
        {
            if let source = batch.paintImage where source.alphaMode == .Straight and
                                                   source.width <= 4096 and
                                                   source.height <= 4096
            {
                let span = TriangleSpan{
                    bounds: {minX: minX, minY: minY, maxX: maxX, maxY: maxY},
                    origin: [edge0Origin, edge1Origin, edge2Origin],
                    dx: [dx0, dx1, dx2], dy: [dy0, dy1, dy2],
                    topLeft: [edge0TopLeft, edge1TopLeft, edge2TopLeft],
                    pos: [v0.pos, v1.pos, v2.pos], invArea: invArea}
                let coverage = [v0.cov, v1.cov, v2.cov]
                let fringe   = .program == CpuProgram_Default and (v0.cov != 1 or v1.cov != 1 or v2.cov != 1)
                switch source.pixelFormat
                {
                case .Gray8: drawOpaquePointTriangle!{.Gray8}(batch, planes, source, ref span, paint.boundRect, fringe, coverage, covWidth)
                    return

                case .BGR8: drawOpaquePointTriangle!{.BGR8}(batch, planes, source, ref span, paint.boundRect, fringe, coverage, covWidth)
                    return

                case .RGB8: drawOpaquePointTriangle!{.RGB8}(batch, planes, source, ref span, paint.boundRect, fringe, coverage, covWidth)
                    return

                default: break
                }
            }
        }

        // Image fringes use the general coverage rule with the format bound once.
        if fastAlpha and
           not stencilTest and
           not .stencilWrite and
           not whiteMatte and
           batch.scanlineFills and
           batch.transform.m12 == 0 and
           batch.transform.m21 == 0 and
           not batch.paintPlanar and
           paint.type == .Texture and
           paint.uvMode == .Fill and
           paint.interpolationMode == .Linear and
           .program == CpuProgram_Default and
           v0.color == white and
           v1.color == white and
           v2.color == white and
           (v0.cov != 1 or v1.cov != 1 or v2.cov != 1)
        {
            if let source = batch.paintImage where source.alphaMode == .Straight
            {
                let span = TriangleSpan{
                    bounds: {minX: minX, minY: minY, maxX: maxX, maxY: maxY},
                    origin: [edge0Origin, edge1Origin, edge2Origin],
                    dx: [dx0, dx1, dx2], dy: [dy0, dy1, dy2],
                    topLeft: [edge0TopLeft, edge1TopLeft, edge2TopLeft],
                    pos: [v0.pos, v1.pos, v2.pos], invArea: invArea}
                let coverage = [v0.cov, v1.cov, v2.cov]
                switch source.pixelFormat
                {
                case .Gray8: drawTextureSpan!{.Gray8, false, false, LinearTextureGeometry.Fringe, false}(batch, planes, source, ref span, paint.boundRect, null, .Alpha, coverage, covWidth)
                    return

                case .BGR8: drawTextureSpan!{.BGR8, false, false, LinearTextureGeometry.Fringe, false}(batch, planes, source, ref span, paint.boundRect, null, .Alpha, coverage, covWidth)
                    return

                case .RGB8: drawTextureSpan!{.RGB8, false, false, LinearTextureGeometry.Fringe, false}(batch, planes, source, ref span, paint.boundRect, null, .Alpha, coverage, covWidth)
                    return

                case .BGRA8: drawTextureSpan!{.BGRA8, false, false, LinearTextureGeometry.Fringe, false}(batch, planes, source, ref span, paint.boundRect, null, .Alpha, coverage, covWidth)
                    return

                case .RGBA8: drawTextureSpan!{.RGBA8, false, false, LinearTextureGeometry.Fringe, false}(batch, planes, source, ref span, paint.boundRect, null, .Alpha, coverage, covWidth)
                    return

                default: break
                }
            }
        }

        // Interior texture spans only need bilinear sampling and compositing, including
        // through a stencil. Coverage fringes and other paint use the general shader.
        let advancedTexture = plainBgra8 and
                              maskColor and
                              not whiteMatte and
                              not stencilTest and
                              batch.alphaMode == .Straight and
                              .blendingMode.usesAdvancedBlending()
        if (fastAlpha or advancedTexture) and
           narrowRows and
           not .stencilWrite and
           not batch.solidPaint and
           not batch.paintPlanar and
           paint.type == .Texture and
           paint.uvMode == .Fill and
           paint.interpolationMode == .Linear and
           v0.color == white and
           v1.color == white and
           v2.color == white and
           (.program == CpuProgram_Simple or (.program == CpuProgram_Default and v0.cov == 1 and v1.cov == 1 and v2.cov == 1))
        {
            if let source = batch.paintImage where source.alphaMode == .Straight
            {
                let triangle = TriangleSpan{
                    bounds: {minX: minX, minY: minY, maxX: maxX, maxY: maxY},
                    origin: [edge0Origin, edge1Origin, edge2Origin],
                    dx: [dx0, dx1, dx2], dy: [dy0, dy1, dy2],
                    topLeft: [edge0TopLeft, edge1TopLeft, edge2TopLeft],
                    pos: [v0.pos, v1.pos, v2.pos], invArea: invArea}
                switch source.pixelFormat
                {
                case .BGRA8: drawLinearImageTriangle!{.BGRA8}(batch, planes, source, ref triangle, paint.boundRect, whiteMatte, stencilTest, .blendingMode)
                    return

                case .RGBA8: drawLinearImageTriangle!{.RGBA8}(batch, planes, source, ref triangle, paint.boundRect, whiteMatte, stencilTest, .blendingMode)
                    return

                case .BGR8: drawLinearImageTriangle!{.BGR8}(batch, planes, source, ref triangle, paint.boundRect, whiteMatte, stencilTest, .blendingMode)
                    return

                case .RGB8: drawLinearImageTriangle!{.RGB8}(batch, planes, source, ref triangle, paint.boundRect, whiteMatte, stencilTest, .blendingMode)
                    return

                case .Gray8: drawLinearImageTriangle!{.Gray8}(batch, planes, source, ref triangle, paint.boundRect, whiteMatte, stencilTest, .blendingMode)
                    return

                case .RGB16: drawLinearImageTriangle!{.RGB16}(batch, planes, source, ref triangle, paint.boundRect, whiteMatte, stencilTest, .blendingMode)
                    return

                case .RGBA16: drawLinearImageTriangle!{.RGBA16}(batch, planes, source, ref triangle, paint.boundRect, whiteMatte, stencilTest, .blendingMode)
                    return

                default: break
                }
            }
        }

        if fastAlpha and
           not batch.solidPaint and
           not stencilTest and
           not .stencilWrite and
           constantColor and
           (paint.type == .LinearGradient or
            paint.type == .RadialGradient or
            paint.type == .SweepGradient) and
           (.program == CpuProgram_Simple or .program == CpuProgram_Default) and
           maxX - minX >= 8 and
           Math.isFinite(invArea) and
           p0.isFinite() and
           p1.isFinite() and
           p2.isFinite() and
           Math.max(Math.abs(p0.x), Math.abs(p1.x), Math.abs(p2.x)) <= 1_048_576 and
           Math.max(Math.abs(p0.y), Math.abs(p1.y), Math.abs(p2.y)) <= 1_048_576
        {
            let triangle = TriangleSpan{
                bounds: {minX, minY, maxX, maxY},
                origin: [edge0Origin, edge1Origin, edge2Origin],
                dx: [dx0, dx1, dx2], dy: [dy0, dy1, dy2],
                topLeft: [edge0TopLeft, edge1TopLeft, edge2TopLeft],
                pos: [v0.pos, v1.pos, v2.pos], invArea: invArea}
            .drawGradientTriangle(batch, planes, ref triangle, c0, [v0.cov, v1.cov, v2.cov], covWidth)
            return
        }

        let needPaintPos = not batch.solidPaint
        let needCoverage = .program == CpuProgram_Default
        let copyAll      = fastCopy and maskFull

        for var y = minY; y <= maxY; y += 1
        {
            let sy         = cast(f32, y) + 0.5
            let rowDy0     = sy - edge0Origin.y
            let rowDy1     = sy - edge1Origin.y
            let rowDy2     = sy - edge2Origin.y
            let rowOffset  = planes.pixelRow(y)
            let rowPixels  = planes.pixels.buffer + rowOffset
            let rowStencil = planes.stencil.count ? planes.stencil.buffer + planes.maskRow(y) : null
            var x0         = minX
            var x1         = maxX
            if narrowRows
            {
                narrowEdgeSpan(ref x0, ref x1, -dy0, dx0 * rowDy0, edge0Origin.x)
                narrowEdgeSpan(ref x0, ref x1, -dy1, dx1 * rowDy1, edge1Origin.x)
                narrowEdgeSpan(ref x0, ref x1, -dy2, dx2 * rowDy2, edge2Origin.x)
            }

            for var x = x0; x <= x1; x += 1
            {
                let sx = cast(f32, x) + 0.5
                let e0 = Math.mulAdd(-dy0, sx - edge0Origin.x, dx0 * rowDy0)
                let e1 = Math.mulAdd(-dy1, sx - edge1Origin.x, dx1 * rowDy1)
                let e2 = Math.mulAdd(-dy2, sx - edge2Origin.x, dx2 * rowDy2)
                if not insideEdge(e0, edge0TopLeft) or
                   not insideEdge(e1, edge1TopLeft) or
                   not insideEdge(e2, edge2TopLeft)
                {
                    continue
                }

                var clip = 255_u8
                if rowStencil
                {
                    clip = rowStencil[x]
                    if clip == 0 and not .stencilWrite
                    {
                        continue
                    }
                }

                let w0          = e0 * invArea
                let w1          = e1 * invArea
                let w2          = e2 * invArea
                let cov         = needCoverage ? Math.saturate(signedCoverage(v0.cov * w0 + v1.cov * w1 + v2.cov * w2) / covWidth + 0.5) : 0.0
                let paintPos    = needPaintPos ? v0.pos * w0 + v1.pos * w1 + v2.pos * w2 : {}
                let fontPos     = needFontPos ? fontFrame.at(w1, w2) : {}
                let vertexColor = constantColor ? c0 : Color.fromArgbF32((c0.a * w0 + c1.a * w1 + c2.a * w2) / 255.0,
                                                                         (c0.r * w0 + c1.r * w1 + c2.r * w2) / 255.0,
                                                                         (c0.g * w0 + c1.g * w1 + c2.g * w2) / 255.0,
                                                                         (c0.b * w0 + c1.b * w1 + c2.b * w2) / 255.0)
                var src = .shadeBatch(batch, paintPos, fontPos, ref fontFrame, vertexColor, cov)

                // Writing the region: the fragment's coverage — its antialiased edge, the alpha of
                // its texture, the transparency of its colour — joins the mask and shades nothing.
                if .stencilWrite
                {
                    let stencil = unwrap rowStencil
                    if .stencilMode == .Set
                    {
                        stencil[x] = Math.max(stencil[x], src.a)
                    }
                    else
                    {
                        stencil[x] = cast(u8, ((cast(u32, stencil[x]) * (255 - cast(u32, src.a))) / 255))
                    }

                    continue
                }

                // Painting through one: the region cuts the coverage. A copy has no coverage to
                // cut, so the region decides alone whether the pixel is written.
                if clip != 255
                {
                    if .blendingMode == .Copy
                    {
                        if clip < 128
                        {
                            continue
                        }
                    }
                    else
                    {
                        src.a = cast(u8, ((cast(u32, src.a) * clip) / 255))
                    }
                }

                if fastAlpha
                {
                    // The zero-alpha skip mirrors the general blend's coverage early-out.
                    if src.a == 0
                    {
                        continue
                    }

                    blendAlphaBgra8(rowPixels + cast(u64, x) * 4, src)
                    if let matte = whiteMatte
                    {
                        blendAlphaBgra8(matte + rowOffset + cast(u64, x) * 4, src)
                    }
                }
                else if fastCopy
                {
                    // 'Copy' writes transparent sources too, which is the erase operation.
                    let pixel = rowPixels + cast(u64, x) * 4
                    pixel[0] = src.b
                    pixel[1] = src.g
                    pixel[2] = src.r
                    if copyAll
                    {
                        pixel[3] = src.a
                    }

                    continue
                }
                else
                {
                    .blendPixel(planes, x, y, src)
                }
            }
        }
    }

    // The gradient shade and its matte coverage are shared by the two targets.
    mtd const drawGradientTriangle(batch: *const RasterBatch, planes: *const TargetPlanes, triangle: *const TriangleSpan, ink: Color, coverage: [3] f32, covWidth: f32)
    {
        let bounds   = triangle.bounds
        let origin   = triangle.origin
        let dx       = triangle.dx
        let dy       = triangle.dy
        let pos      = triangle.pos
        let invArea  = triangle.invArea
        let cov      = .program == CpuProgram_Default
        let tinted   = (ink.argb & 0x00FF_FFFF) != 0x00FF_FFFF
        let matte    = planes.matte.count ? planes.matte.buffer : null
        let opacity  = not tinted and ink.a != 255
        let bgra     = cast #bit(Math.Simd.U8x16, Math.Simd.splat(ink.argb))
        let tint     = Math.Simd.widenLow(bgra)
        let base0    = Math.Simd.splat(coverage[0])
        let base1    = Math.Simd.splat(coverage[1])
        let base2    = Math.Simd.splat(coverage[2])
        let zero     = Math.Simd.splat(0_f32)
        let one      = Math.Simd.splat(1_f32)
        let half     = Math.Simd.splat(0.5_f32)
        let bias     = Math.Simd.splat(StrokeCoverageBias)
        let thresh   = bias * 0.5
        let paint    = unwrap batch.paint
        let centered = paint.type == .RadialGradient and paint.radialFocus.x == 0 and paint.radialFocus.y == 0
        let packed   = paint.gradientStopCount and (paint.type == .LinearGradient or centered)
        let linear   = paint.type == .LinearGradient
        let start    = paint.gradientStart
        let vecDx    = Math.Simd.splat(paint.gradientEnd.x - start.x)
        let vecDy    = Math.Simd.splat(paint.gradientEnd.y - start.y)
        let dx2      = vecDx * vecDx
        let len2     = (vecDy * vecDy + dx2)[0]
        let radius   = radialSpan(paint.gradientRadius0, paint.gradientRadius1)
        let radial   = paint.radialTransform
        let affine   = radial != Vector4{1, 0, 0, 1}
        const ExpandAlpha = cast(Math.Simd.U8x16, [3, 3, 3, 3, 7, 7, 7, 7, 11, 11, 11, 11, 15, 15, 15, 15])
        for y in bounds.minY until bounds.maxY + 1
        {
            let sy     = cast(f32, y) + 0.5
            let c0     = dx[0] * (sy - origin[0].y)
            let c1     = dx[1] * (sy - origin[1].y)
            let c2     = dx[2] * (sy - origin[2].y)
            let offset = planes.pixelRow(y)
            let row    = planes.pixels.buffer + offset
            var first  = bounds.minX
            var last   = bounds.maxX
            narrowEdgeSpan(ref first, ref last, -dy[0], c0, origin[0].x)
            narrowEdgeSpan(ref first, ref last, -dy[1], c1, origin[1].x)
            narrowEdgeSpan(ref first, ref last, -dy[2], c2, origin[2].x)
            trimEdgeSpan(ref first, ref last, -dy[0], c0, origin[0].x, triangle.topLeft[0])
            trimEdgeSpan(ref first, ref last, -dy[1], c1, origin[1].x, triangle.topLeft[1])
            trimEdgeSpan(ref first, ref last, -dy[2], c2, origin[2].x, triangle.topLeft[2])

            var x = first
            while x <= last
            {
                var colors: [4] u32
                let count = Math.min(4, last - x + 1)
                let sx    = Math.Simd.splat(cast(f32, x)) + cast(Math.Simd.F32x4, [0.5_f32, 1.5, 2.5, 3.5])
                let ws0   = Math.mulAdd(Math.Simd.splat(-dy[0]), sx - origin[0].x, Math.Simd.splat(c0)) * invArea
                let ws1   = Math.mulAdd(Math.Simd.splat(-dy[1]), sx - origin[1].x, Math.Simd.splat(c1)) * invArea
                let ws2   = Math.mulAdd(Math.Simd.splat(-dy[2]), sx - origin[2].x, Math.Simd.splat(c2)) * invArea

                // The scalar evaluation rounds each product before adding the positions.
                let xs = Math.mulAdd(ws2, Math.Simd.splat(pos[2].x), Math.mulAdd(ws1, Math.Simd.splat(pos[1].x), ws0 * pos[0].x))
                let ys = Math.mulAdd(ws2, Math.Simd.splat(pos[2].y), Math.mulAdd(ws1, Math.Simd.splat(pos[1].y), ws0 * pos[0].y))
                var coordinates: Math.Simd.F32x4
                if packed
                {
                    let px = xs - start.x
                    let py = ys - start.y
                    if linear
                    {
                        if len2 > 0.000001 or Math.isNaN(len2)
                        {
                            let yPart = py * vecDy
                            coordinates = (px * vecDx + yPart) / len2
                        }
                    }
                    else
                    {
                        let gx    = affine ? px * radial.x + py * radial.y : px
                        let gy    = affine ? px * radial.z + py * radial.w : py
                        let yPart = gy * gy
                        coordinates = (Math.sqrt(gx * gx + yPart) - paint.gradientRadius0) / radius
                    }
                }

                for lane in count
                {
                    let color = packed ? .sampleGradientStops(batch, coordinates[lane]) :
                                .sampleGradient(batch, {xs[lane], ys[lane]})
                    colors[lane] = color.argb
                }

                var pixels = Math.Simd.load(cast([*] const u8, ref colors[0]))
                if tinted
                {
                    // Apply the same byte-truncating tint to both halves.
                    let lo = Math.Simd.widenLow(pixels) * tint + 1_u16
                    let hi = Math.Simd.widenHigh(pixels) * tint + 1_u16
                    pixels = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, (lo + (lo >> 8)) >> 8),
                                                    cast #bit(Math.Simd.S16x8, (hi + (hi >> 8)) >> 8))
                }

                if cov or opacity
                {
                    let packed = cast #bit(Math.Simd.U32x4, pixels)
                    var alpha  = packed >> 24
                    if opacity
                    {
                        let scaled = alpha * cast(u32, ink.a) + 1_u32
                        alpha = (scaled + (scaled >> 8)) >> 8
                    }

                    if cov
                    {
                        let first    = base0 * ws0
                        let firstTwo = base1 * ws1 + first
                        let sum      = Math.mulAdd(base2, ws2, firstTwo)
                        let distance = Math.Simd.select(sum > thresh, half - Math.abs(sum - bias), sum - half)
                        let amount   = Math.clamp(distance / covWidth + half, zero, one)

                        // Each alpha fits exactly into the f32 mantissa at 2^23.
                        let alphaF = cast #bit(Math.Simd.F32x4, alpha + 0x4B00_0000_u32) - 8_388_608.0_f32
                        alpha = roundScanAlpha4(alphaF * amount)
                    }

                    pixels = cast #bit(Math.Simd.U8x16, (packed & 0x00FF_FFFF_u32) | (alpha << 24))
                }

                if count == 4
                {
                    let src   = pixels
                    let alpha = Math.Simd.shuffle(src, ExpandAlpha)
                    let dest  = row + x * 4
                    Math.Simd.store(dest, blendAlphaBgra8x4(src, Math.Simd.load(dest), alpha))
                    if matte
                    {
                        let white = matte + offset + x * 4
                        Math.Simd.store(white, blendAlphaBgra8x4(src, Math.Simd.load(white), alpha))
                    }
                }
                else
                {
                    let shaded = cast #bit(Math.Simd.U32x4, pixels)
                    for lane in count
                    {
                        let pixel = (x + cast(s32, lane)) * 4
                        let color = Color.fromArgb(shaded[lane])
                        blendAlphaBgra8(row + pixel, color)
                        if matte
                        {
                            blendAlphaBgra8(matte + offset + pixel, color)
                        }
                    }
                }

                x += count
            }
        }
    }

    // A solid batch with identical vertex colors needs only the greatest coverage.
    // Paint that varies across a batch still needs the first contributing fragment.
    mtd const solidOverlapColor(batch: *const RasterBatch)->{valid: bool, color: Color}
    {
        if not batch.solidPaint or
           .stencilWrite or
           .blendingMode != .Alpha or
           batch.pixelFormat != .BGRA8 or
           batch.alphaMode != .Straight or
           (.program != CpuProgram_Default and .program != CpuProgram_Simple)
        {
            return {false, {}}
        }

        let vertices = batch.vertices + batch.start
        let color    = vertices[0].color
        for i in batch.count where vertices[i].color != color
        {
            return {false, {}}
        }

        return {true, Color.fromArgb(color)}
    }

    func compositeSolidOverlap(planes: *const TargetPlanes, bounds: PixelBounds, color: Color)
    {
        for y in bounds.minY until bounds.maxY + 1
        {
            let span = planes.spans.buffer[cast(u64, planes.last - y)]
            if span.first > span.last
            {
                continue
            }

            let rowOffset = planes.pixelRow(y)
            let maskRow   = planes.coverage.buffer + planes.maskRow(y)
            for x in span.first until span.last + 1
            {
                let coverage = maskRow[x]
                if not coverage
                {
                    continue
                }

                let offset = rowOffset + cast(u64, x) * 4
                let ink    = Color.fromArgb(coverage, color.r, color.g, color.b)
                blendAlphaBgra8(planes.pixels.buffer + offset, ink)
                if planes.matte.count
                {
                    blendAlphaBgra8(planes.matte.buffer + offset, ink)
                }
            }
        }
    }

    struct TriangleSpan
    {
        bounds:  PixelBounds
        origin:  [3] Vector2
        dx, dy:  [3] f32
        topLeft: [3] bool
        pos:     [3] Vector2
        invArea: f32
    }

    // The overlap mark pass stores only the greatest coverage of a solid stroke.
    // It has no color, texture, destination or font work to do.
    mtd const accumulateSolidStroke(planes: *const TargetPlanes, triangle: *const TriangleSpan, alpha: u8, coverage: [3] f32, covWidth: f32)
    {
        let bounds       = triangle.bounds
        let origin       = triangle.origin
        let dx           = triangle.dx
        let dy           = triangle.dy
        let topLeft      = triangle.topLeft
        let invArea      = triangle.invArea
        let needCoverage = .program == CpuProgram_Default
        let trim         = bounds.maxX - bounds.minX >= 4
        for y in bounds.minY until bounds.maxY + 1
        {
            let sy = cast(f32, y) + 0.5
            let c0 = dx[0] * (sy - origin[0].y)
            let c1 = dx[1] * (sy - origin[1].y)
            let c2 = dx[2] * (sy - origin[2].y)
            var x0 = bounds.minX
            var x1 = bounds.maxX
            if x1 - x0 >= 8
            {
                narrowEdgeSpan(ref x0, ref x1, -dy[0], c0, origin[0].x)
                narrowEdgeSpan(ref x0, ref x1, -dy[1], c1, origin[1].x)
                narrowEdgeSpan(ref x0, ref x1, -dy[2], c2, origin[2].x)
            }

            if trim
            {
                trimEdgeSpan(ref x0, ref x1, -dy[0], c0, origin[0].x, topLeft[0])
                trimEdgeSpan(ref x0, ref x1, -dy[1], c1, origin[1].x, topLeft[1])
                trimEdgeSpan(ref x0, ref x1, -dy[2], c2, origin[2].x, topLeft[2])
            }

            if x0 > x1
            {
                continue
            }

            let span = planes.spans.buffer + cast(u64, planes.last - y)
            span[0].first = Math.min(span[0].first, x0)
            span[0].last  = Math.max(span[0].last, x1)

            let offset  = planes.maskRow(y)
            let row     = planes.coverage.buffer + offset
            let clipRow = planes.stencil.count ? planes.stencil.buffer + offset : null
            for x in x0 until x1 + 1
            {
                let clip = clipRow ? clipRow[x] : 255_u8
                if clip == 0 or row[x] >= alpha
                {
                    continue
                }

                var ink = alpha
                if needCoverage or not trim
                {
                    let sx = cast(f32, x) + 0.5
                    let e0 = Math.mulAdd(-dy[0], sx - origin[0].x, c0)
                    let e1 = Math.mulAdd(-dy[1], sx - origin[1].x, c1)
                    let e2 = Math.mulAdd(-dy[2], sx - origin[2].x, c2)
                    if not trim and
                       (not insideEdge(e0, topLeft[0]) or
                        not insideEdge(e1, topLeft[1]) or
                        not insideEdge(e2, topLeft[2]))
                    {
                        continue
                    }

                    if needCoverage
                    {
                        let w0  = e0 * invArea
                        let w1  = e1 * invArea
                        let w2  = e2 * invArea
                        let cov = Math.saturate(signedCoverage(coverage[0] * w0 + coverage[1] * w1 + coverage[2] * w2) / covWidth + 0.5)
                        ink = coverageAlpha(alpha, cov)
                    }
                }

                let clipped = cast(u8, (cast(u32, ink) * clip / 255))
                row[x] = Math.max(row[x], clipped)
            }
        }
    }

    struct LinearSample
    {
        low, high: s32
        weight:    u32
    }

    // One group of four columns shares its indices and horizontal weights across the rows.
    struct LinearSamples4
    {
        low, high:          Math.Simd.U32x4
        weights:            Math.Simd.U32x4
        weights0, weights1: Math.Simd.S16x8
        upper0, upper1:     Math.Simd.U16x8
    }

    func packLinearSamples(samples: [..] const LinearSample)->Array!{LinearSamples4}
    {
        #[Swag.Inline]
        func pairWeights(a, b: u32)->Math.Simd.S16x8
        {
            let first  = cast(u16, a)
            let second = cast(u16, b)
            return cast #bit(Math.Simd.S16x8, cast(Math.Simd.U16x8, [first, first, first, first, second, second, second, second]))
        }

        #[Swag.Inline]
        func pairMask(a, b: u32)->Math.Simd.U16x8
        {
            let first  = a >= 32768 ? 65535_u16 : 0_u16
            let second = b >= 32768 ? 65535_u16 : 0_u16
            return cast(Math.Simd.U16x8, [first, first, first, first, second, second, second, second])
        }

        var result: #returntype
        result.resize(samples.count / 4)
        for ref group, index in result
        {
            let src = samples.buffer + index * 4
            group.low      = cast(Math.Simd.U32x4, [cast(u32, src[0].low), cast(u32, src[1].low), cast(u32, src[2].low), cast(u32, src[3].low)])
            group.high     = cast(Math.Simd.U32x4, [cast(u32, src[0].high), cast(u32, src[1].high), cast(u32, src[2].high), cast(u32, src[3].high)])
            group.weights  = cast(Math.Simd.U32x4, [src[0].weight, src[1].weight, src[2].weight, src[3].weight])
            group.weights0 = pairWeights(src[0].weight, src[1].weight)
            group.weights1 = pairWeights(src[2].weight, src[3].weight)
            group.upper0   = pairMask(src[0].weight, src[1].weight)
            group.upper1   = pairMask(src[2].weight, src[3].weight)
        }

        return result
    }

    #[Swag.Inline]
    func loadLinearTexel24(row: [*] const u8, index: u32)->u32
    {
        let texel = row + cast(u64, index) * 3

        // Read exactly three bytes, including when the texel ends the row.
        return cast(u32, cast([*] const u16, texel)[0]) | (cast(u32, texel[2]) << 16)
    }

    #[Swag.Inline]
    func gatherLinearTexels24(row: [*] const u8, indices: Math.Simd.U32x4)->Math.Simd.U8x16
    {
        let texels = cast(Math.Simd.U32x4, [loadLinearTexel24(row, indices[0]), loadLinearTexel24(row, indices[1]),
                                            loadLinearTexel24(row, indices[2]), loadLinearTexel24(row, indices[3])])
        return cast #bit(Math.Simd.U8x16, texels)
    }

    #[Swag.Inline]
    func gatherLinearSamples!{Format: PixelFormat}(row: [*] const u8, group: *const LinearSamples4)->Math.Simd.U8x16
    {
        #[Swag.Inline]
        func blend(lowTexels, highTexels: Math.Simd.U16x8, weight: Math.Simd.S16x8, upper: Math.Simd.U16x8)->Math.Simd.S16x8
        {
            let difference = cast #bit(Math.Simd.S16x8, highTexels - lowTexels)
            let base       = cast #bit(Math.Simd.S16x8, Math.Simd.select(upper, highTexels, lowTexels))
            return base + Math.Simd.mulHigh(difference, weight)
        }

        #static if Format == .BGR8 or Format == .RGB8
        {
            let gatheredLow  = gatherLinearTexels24(row, group.low)
            let gatheredHigh = gatherLinearTexels24(row, group.high)
        }
        else
        {
            let pixels       = cast([*] const s32, row)
            let gatheredLow  = cast #bit(Math.Simd.U8x16, Math.Simd.gather(pixels, group.low))
            let gatheredHigh = cast #bit(Math.Simd.U8x16, Math.Simd.gather(pixels, group.high))
        }

        let lo = blend(Math.Simd.widenLow(gatheredLow), Math.Simd.widenLow(gatheredHigh), group.weights0, group.upper0)
        let hi = blend(Math.Simd.widenHigh(gatheredLow), Math.Simd.widenHigh(gatheredHigh), group.weights1, group.upper1)
        return Math.Simd.packUnsigned(lo, hi)
    }

    #[Swag.Inline]
    func lerpGray4(a, b: Math.Simd.S32x4, weight: Math.Simd.U32x4)->Math.Simd.S32x4
    {
        let difference = (b - a) * cast #bit(Math.Simd.S32x4, weight)
        return a + (difference >> 16)
    }

    #[Swag.Inline]
    func gatherGrayRow4(row: [*] const u8, group: *const LinearSamples4)->Math.Simd.S32x4
    {
        let lo    = group.low
        let hi    = group.high
        let first = cast(Math.Simd.S32x4, [cast(s32, row[lo[0]]), cast(s32, row[lo[1]]), cast(s32, row[lo[2]]), cast(s32, row[lo[3]])])
        let last  = cast(Math.Simd.S32x4, [cast(s32, row[hi[0]]), cast(s32, row[hi[1]]), cast(s32, row[hi[2]]), cast(s32, row[hi[3]])])
        return lerpGray4(first, last, group.weights)
    }

    #[Swag.Inline]
    func gatherAlphaRow4(row: [*] const u8, group: *const LinearSamples4)->Math.Simd.S32x4
    {
        let source = cast([*] const s32, row)
        let low    = cast #bit(Math.Simd.U32x4, Math.Simd.gather(source, group.low)) >> 24
        let high   = cast #bit(Math.Simd.U32x4, Math.Simd.gather(source, group.high)) >> 24
        return lerpGray4(cast #bit(Math.Simd.S32x4, low), cast #bit(Math.Simd.S32x4, high), group.weights)
    }

    #[Swag.Inline]
    func linearSample(coordinate: f32, size: s32)->LinearSample
    {
        let whole = Math.floor(coordinate)
        let low   = cast(s32, whole)
        return {Math.clamp(low, 0, size - 1), Math.clamp(low + 1, 0, size - 1), bilinearWeight(coordinate - whole)}
    }

    #[Swag.Inline]
    func writeLinearTexturePixel!{Format: PixelFormat}(pixel: [*] u8, ink: Color)
    {
        #static if Format == .Gray8 or Format == .BGR8 or Format == .RGB8 or Format == .RGB16
        {
            pixel[0] = ink.b
            pixel[1] = ink.g
            pixel[2] = ink.r
        }
        else
        {
            blendAlphaBgra8(pixel, ink)
        }
    }

    struct FilteredTextureRow
    {
        sourceY: s32 = -1
        colors:  Array!{u32}
    }

    func filterTextureRow!{Format: PixelFormat}(cached: *FilteredTextureRow, pixels: [*] const u8, samples: [..] const LinearSample, groups: [..] const LinearSamples4, sourceY: s32, uniformRgb = 0_u32)
    {
        if sourceY == cached.sourceY
        {
            return
        }

        cached.sourceY = sourceY
        cached.colors.resize(samples.count)
        var packedColumns: u64
        #static if Format == .Gray8 or (not Core.BIG_ENDIAN and (Format == .BGR8 or Format == .RGB8))
        {
            for ref group in groups
            {
                #static if Format == .Gray8
                {
                    let gray = cast #bit(Math.Simd.U32x4, gatherGrayRow4(pixels, group))
                    let ink  = cast #bit(Math.Simd.U8x16, gray * 0x0001_0101_u32)
                }
                else
                {
                    var ink = gatherLinearSamples!{Format}(pixels, group)
                    #static if Format == .RGB8
                    {
                        const SwapRgb = cast(Math.Simd.U8x16, [2_u8, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15])
                        ink = Math.Simd.shuffle(ink, SwapRgb)
                    }
                }

                Math.Simd.store(cast([*] u8, cached.colors.storage() + packedColumns), ink)
                packedColumns += 4
            }
        }

        #static if Format == .RGBA8 or Format == .BGRA8
        {
            if uniformRgb
            {
                let rgb = uniformRgb & 0x00FF_FFFF_u32
                for ref group in groups
                {
                    let alpha = cast #bit(Math.Simd.U32x4, gatherAlphaRow4(pixels, group)) << 24
                    Math.Simd.store(cast([*] u32, cached.colors.storage()) + packedColumns, alpha | rgb)
                    packedColumns += 4
                }
            }
        }

        for index in packedColumns until samples.count
        {
            let sample = samples[index]
            cached.colors[index] = lerpBgra8(loadColor8!{Format}(pixels, sample.low), loadColor8!{Format}(pixels, sample.high), sample.weight)
        }
    }

    enum LinearTextureGeometry
    {
        Triangle
        Rectangle
        Fringe
    }

    func drawOpaquePointTriangle!{Format: PixelFormat}(batch: *const RasterBatch, planes: *const TargetPlanes, source: *const Image, triangle: *const TriangleSpan, paintRect: Vector4, fringe: bool, coverage: [3] f32, covWidth: f32)
    {
        if fringe
        {
            drawTextureSpan!{Format, false, false, LinearTextureGeometry.Fringe, true}(batch, planes, source, triangle, paintRect, null, .Alpha, coverage, covWidth)
        }
        else
        {
            drawTextureSpan!{Format, false, false, LinearTextureGeometry.Triangle, true}(batch, planes, source, triangle, paintRect, null, .Alpha)
        }
    }

    func drawLinearImageTriangle!{Format: PixelFormat}(batch: *const RasterBatch, planes: *const TargetPlanes, source: *const Image, triangle: *const TriangleSpan, paintRect: Vector4, matte: maybe [*] u8, stenciled: bool, mode: BlendingMode)
    {
        // The advanced span writes RGB over an opaque backdrop.
        if mode.usesAdvancedBlending()
        {
            drawTextureSpan!{Format, false, true, LinearTextureGeometry.Triangle, false}(batch, planes, source, triangle, paintRect, null, mode)
        }
        else if stenciled
        {
            drawTextureSpan!{Format, true, false, LinearTextureGeometry.Triangle, false}(batch, planes, source, triangle, paintRect, matte, .Alpha)
        }
        else
        {
            drawTextureSpan!{Format, false, false, LinearTextureGeometry.Triangle, false}(batch, planes, source, triangle, paintRect, matte, .Alpha)
        }
    }

    #[Swag.Inline]
    func lerpTexturePixels(a, b: Math.Simd.U8x16, weights: Math.Simd.U32x4)->Math.Simd.U8x16
    {
        #[Swag.Inline]
        func pair(x, y: Math.Simd.U16x8, weights, mask: Math.Simd.U8x16)->Math.Simd.S16x8
        {
            let difference = cast #bit(Math.Simd.S16x8, y - x)
            let base       = cast #bit(Math.Simd.S16x8, Math.Simd.select(cast #bit(Math.Simd.U16x8, mask), y, x))
            return base + Math.Simd.mulHigh(difference, cast #bit(Math.Simd.S16x8, weights))
        }

        const Low  = cast(Math.Simd.U8x16, [0_u8, 1, 0, 1, 0, 1, 0, 1, 4, 5, 4, 5, 4, 5, 4, 5])
        const High = cast(Math.Simd.U8x16, [8_u8, 9, 8, 9, 8, 9, 8, 9, 12, 13, 12, 13, 12, 13, 12, 13])
        let packed = cast #bit(Math.Simd.U8x16, weights)
        let masks  = cast #bit(Math.Simd.U8x16, weights >= Math.Simd.splat(32768_u32))
        let low    = pair(Math.Simd.widenLow(a), Math.Simd.widenLow(b), Math.Simd.shuffle(packed, Low), Math.Simd.shuffle(masks, Low))
        let high   = pair(Math.Simd.widenHigh(a), Math.Simd.widenHigh(b), Math.Simd.shuffle(packed, High), Math.Simd.shuffle(masks, High))
        return Math.Simd.packUnsigned(low, high)
    }

    #[Swag.Inline]
    func samplePackedBilinearTexels4!{Format: PixelFormat}(source: *const Image, texelX, texelY: Math.Simd.F32x4)->Math.Simd.U8x16
    {
        let ix           = Math.floor(texelX)
        let iy           = Math.floor(texelY)
        let texelColumns = Math.Simd.truncateToS32(ix)
        let texelRows    = Math.Simd.truncateToS32(iy)
        let maxX         = Math.Simd.splat(source.width - 1)
        let maxY         = Math.Simd.splat(source.height - 1)
        let zero         = Math.Simd.splat(0_s32)
        let texelX0      = Math.clamp(texelColumns, zero, maxX)
        let texelX1      = Math.clamp(texelColumns + 1, zero, maxX)
        let texelTop     = (maxY - Math.clamp(texelRows, zero, maxY)) * source.width
        let texelBottom  = (maxY - Math.clamp(texelRows + 1, zero, maxY)) * source.width

        #[Swag.Inline]
        func gather(pixels: [*] const u8, indices: Math.Simd.U32x4)->Math.Simd.U8x16
        {
            #static if Format == .Gray8
            {
                let a      = cast(u32, pixels[indices[0]])
                let b      = cast(u32, pixels[indices[1]])
                let c      = cast(u32, pixels[indices[2]])
                let d      = cast(u32, pixels[indices[3]])
                let values = (cast(Math.Simd.U32x4, [a, b, c, d]) * 0x0001_0101_u32) | 0xFF00_0000_u32
                return cast #bit(Math.Simd.U8x16, values)
            }
            else if Format == .BGR8 or Format == .RGB8
            {
                let values = cast #bit(Math.Simd.U32x4, gatherLinearTexels24(pixels, indices)) | 0xFF00_0000_u32
                return cast #bit(Math.Simd.U8x16, values)
            }
            else
            {
                return cast #bit(Math.Simd.U8x16, Math.Simd.gather(cast([*] const s32, pixels), indices))
            }
        }

        let texelPixels  = source.pixels.storage()
        let t0           = gather(texelPixels, cast #bit(Math.Simd.U32x4, texelTop + texelX0))
        let t1           = gather(texelPixels, cast #bit(Math.Simd.U32x4, texelTop + texelX1))
        let b0           = gather(texelPixels, cast #bit(Math.Simd.U32x4, texelBottom + texelX0))
        let b1           = gather(texelPixels, cast #bit(Math.Simd.U32x4, texelBottom + texelX1))
        let texelWeightX = cast #bit(Math.Simd.U32x4, Math.Simd.truncateToS32(Math.saturate(texelX - ix) * 65536))
        let texelWeightY = cast #bit(Math.Simd.U32x4, Math.Simd.truncateToS32(Math.saturate(texelY - iy) * 65536))
        return lerpTexturePixels(lerpTexturePixels(t0, t1, texelWeightX), lerpTexturePixels(b0, b1, texelWeightX), texelWeightY)
    }

    #[Swag.Inline]
    func samplePointTexels4!{Format: PixelFormat}(source: *const Image, texelX, texelY: Math.Simd.F32x4)->Math.Simd.U8x16
    {
        // The scalar sampler rounds on a 1/256-texel grid before taking the integer
        // coordinate. Positive 4096-pixel dimensions keep these scaled values exact.
        let maxX    = Math.Simd.splat(cast(u32, source.width - 1))
        let maxY    = Math.Simd.splat(cast(u32, source.height - 1))
        let x       = Math.min(roundScanAlpha4(texelX * 256.0) >> 8, maxX)
        let y       = Math.min(roundScanAlpha4(texelY * 256.0) >> 8, maxY)
        let indices = (maxY - y) * cast(u32, source.width) + x
        let pixels  = source.pixels.storage()
        #static if Format == .Gray8
        {
            let a    = cast(u32, pixels[indices[0]])
            let b    = cast(u32, pixels[indices[1]])
            let c    = cast(u32, pixels[indices[2]])
            let d    = cast(u32, pixels[indices[3]])
            let gray = cast(Math.Simd.U32x4, [a, b, c, d]) * 0x0001_0101_u32
            return cast #bit(Math.Simd.U8x16, gray | 0xFF00_0000_u32)
        }
        else
        {
            let colors = cast #bit(Math.Simd.U32x4, gatherLinearTexels24(pixels, indices))
            return cast #bit(Math.Simd.U8x16, colors | 0xFF00_0000_u32)
        }
    }

    #[Swag.Inline]
    internal func sampleBilinearTexels4(source: *const Image, texelX, texelY: Math.Simd.F32x4)->Math.Simd.U8x16 =>
        samplePackedBilinearTexels4!{PixelFormat.BGRA8}(source, texelX, texelY)

    // Interpolate local coordinates in the same order as the packed texture sampler.
    #[Swag.Inline]
    func texturePoint(p0, p1, p2: Vector2, w0, w1, w2: f32)->Vector2
    {
        return {Math.mulAdd(w2, p2.x, Math.mulAdd(w1, p1.x, w0 * p0.x)),
                Math.mulAdd(w2, p2.y, Math.mulAdd(w1, p1.y, w0 * p0.y))}
    }

    func drawTextureSpan!{Format: PixelFormat, Stenciled: bool, Advanced: bool, Geometry: LinearTextureGeometry, PointSample: bool}(batch: *const RasterBatch, planes: *const TargetPlanes, source: *const Image, triangle: *const TriangleSpan, paintRect: Vector4, matte: maybe [*] u8, blend: BlendingMode, coverageWeights: [3] f32 = [1_f32, 1, 1], covWidth = 1.0_f32)
    {
        let paintWidth  = Math.max(paintRect.z - paintRect.x, 0.000001)
        let paintHeight = Math.max(paintRect.w - paintRect.y, 0.000001)
        let origin      = triangle.origin
        let dx          = triangle.dx
        let dy          = triangle.dy
        let topLeft     = triangle.topLeft
        let p0          = triangle.pos[0]
        let p1          = triangle.pos[1]
        let p2          = triangle.pos[2]
        let invArea     = triangle.invArea

        const CanFilterRows = not PointSample and
                              (Geometry == .Rectangle or (Geometry != .Fringe and not Advanced and not Stenciled))

        // A transformed rectangle has a separable mapping when its axes are preserved.
        // Its samples can share column weights even when the triangle's covered span moves.
        let t        = batch.transform
        let paintMin = t.transformPoint({paintRect.x, paintRect.y})
        let deviceW  = t.m11 * paintWidth
        let deviceH  = t.m22 * paintHeight

        // Short image spans can keep their sample columns on the stack.
        var localColumns: [128] LinearSample
        var ownedColumns: Array!{LinearSample}
        var columns:      [..] LinearSample = []
        let width  = cast(u64, triangle.bounds.maxX - triangle.bounds.minX + 1)
        let height = cast(u64, triangle.bounds.maxY - triangle.bounds.minY + 1)

        // Stenciled and advanced blending paths keep the general sampler's barycentric rounding.
        if not PointSample and
           (Geometry == .Rectangle or
            (Geometry != .Fringe and
             not Advanced and
             not Stenciled and
             batch.scanlineFills and
             t.m12 == 0 and
             t.m21 == 0 and
             paintMin.isFinite() and
             Math.isFinite(deviceW) and
             Math.isFinite(deviceH) and
             deviceW != 0 and
             deviceH != 0 and
             width * height >= (width <= localColumns.count ? 64 : 4096)))
        {
            if width <= localColumns.count
            {
                columns = localColumns[until width]
            }
            else
            {
                ownedColumns.resize(width)
                columns = ownedColumns.toSlice()
            }

            for index in columns.count
            {
                let center = cast(f32, triangle.bounds.minX + cast(s32, index)) + 0.5
                let u      = Math.saturate((center - paintMin.x) / deviceW)
                columns[index] = linearSample(u * source.width - 0.5, source.width)
            }
        }

        let cacheRows  = columns.count and Math.abs(deviceH) >= 1.25 * source.height
        let uniformRgb = Geometry == .Rectangle and (Format == .RGBA8 or Format == .BGRA8) ? batch.uniformRgb : 0_u32
        var groups: Array!{LinearSamples4}
        #static if Format == .Gray8 or
                   Format == .BGRA8 or
                   Format == .RGBA8 or
                   (not Core.BIG_ENDIAN and (Format == .BGR8 or Format == .RGB8))
        {
            const PackedOpaque = Format == .Gray8 or Format == .BGR8 or Format == .RGB8
            if (PackedOpaque or not cacheRows or uniformRgb) and columns.count >= 16
            {
                groups = #move packLinearSamples(columns)
            }
        }

        var filteredTop, filteredBottom: FilteredTextureRow
        for y in triangle.bounds.minY until triangle.bounds.maxY + 1
        {
            let sy = cast(f32, y) + 0.5
            let c0 = dx[0] * (sy - origin[0].y)
            let c1 = dx[1] * (sy - origin[1].y)
            let c2 = dx[2] * (sy - origin[2].y)
            var x0 = triangle.bounds.minX
            var x1 = triangle.bounds.maxX
            #static if Geometry != .Rectangle
            {
                if Geometry != .Fringe or x1 - x0 >= 8
                {
                    narrowEdgeSpan(ref x0, ref x1, -dy[0], c0, origin[0].x)
                    narrowEdgeSpan(ref x0, ref x1, -dy[1], c1, origin[1].x)
                    narrowEdgeSpan(ref x0, ref x1, -dy[2], c2, origin[2].x)
                }

                trimEdgeSpan(ref x0, ref x1, -dy[0], c0, origin[0].x, topLeft[0])
                trimEdgeSpan(ref x0, ref x1, -dy[1], c1, origin[1].x, topLeft[1])
                trimEdgeSpan(ref x0, ref x1, -dy[2], c2, origin[2].x, topLeft[2])
            }

            let rowOffset = planes.pixelRow(y)
            let row       = planes.pixels.buffer + rowOffset
            let white     = matte ? matte + rowOffset : null
            #static if CanFilterRows
            {
                if columns.count
                {
                    let v       = 1.0 - (sy - paintMin.y) / deviceH
                    let sampleY = linearSample((1.0 - Math.saturate(v)) * source.height - 0.5, source.height)
                    let pixels  = source.pixels.storage()
                    let top     = pixels + cast(u64, source.height - 1 - sampleY.low) * cast(u64, source.rowStride)
                    let bottom  = pixels + cast(u64, source.height - 1 - sampleY.high) * cast(u64, source.rowStride)
                    let twoRows = sampleY.weight and top != bottom
                    if cacheRows and x0 <= x1
                    {
                        // Upscaling revisits the same horizontal samples on consecutive rows.
                        if sampleY.low == filteredBottom.sourceY or (twoRows and sampleY.high == filteredTop.sourceY)
                        {
                            swap(ref filteredTop, ref filteredBottom)
                        }

                        filterTextureRow!{Format}(ref filteredTop, top, columns, groups.toSlice(), sampleY.low, uniformRgb)
                        if twoRows
                        {
                            filterTextureRow!{Format}(ref filteredBottom, bottom, columns, groups.toSlice(), sampleY.high, uniformRgb)
                        }

                        let firstColumn = cast(u64, x0 - triangle.bounds.minX)
                        let savedA      = cast([*] const u8, filteredTop.colors.storage() + firstColumn)
                        let savedB      = twoRows ? cast([*] const u8, filteredBottom.colors.storage() + firstColumn) : savedA
                        let weight      = Math.Simd.splat(cast #bit(s16, cast(u16, sampleY.weight)))
                        let upper       = sampleY.weight >= 32768
                        var x           = x0
                        if x1 - x >= 7
                        {
                            let weightWide = Math.Simd.splatWide(cast #bit(s16, cast(u16, sampleY.weight)))
                            while x1 - x >= 7
                            {
                                let offset = (x - x0) * 4
                                let a      = Math.Simd.loadWide(savedA + offset)
                                let ink    = twoRows ? lerpBgra8x8(a, Math.Simd.loadWide(savedB + offset), weightWide, upper) : a
                                let target = row + cast(u64, x) * 4
                                let old    = Math.Simd.loadWide(target)
                                #static if Format == .Gray8 or
                                           Format == .BGR8 or
                                           Format == .RGB8 or
                                           Format == .RGB16
                                {
                                    Math.Simd.store(target, Math.Simd.select(CpuBgraRgbMaskWide, ink, old))
                                    if white
                                    {
                                        let other = white + cast(u64, x) * 4
                                        Math.Simd.store(other, Math.Simd.select(CpuBgraRgbMaskWide, ink, Math.Simd.loadWide(other)))
                                    }
                                }
                                else
                                {
                                    let alpha   = (cast #bit(Math.Simd.U32x8, ink) >> 24) * 0x0101_0101_u32
                                    let weights = cast #bit(Math.Simd.U8x32, alpha)
                                    Math.Simd.store(target, blendAlphaBgra8x8(ink, old, weights))
                                    if white
                                    {
                                        let other = white + cast(u64, x) * 4
                                        Math.Simd.store(other, blendAlphaBgra8x8(ink, Math.Simd.loadWide(other), weights))
                                    }
                                }

                                x += 8
                            }
                        }

                        while x1 - x >= 3
                        {
                            let offset = (x - x0) * 4
                            let a      = Math.Simd.load(savedA + offset)
                            let ink    = twoRows ? lerpBgra8x4(a, Math.Simd.load(savedB + offset), weight, upper) : a
                            let target = row + cast(u64, x) * 4
                            let old    = Math.Simd.load(target)
                            #static if Format == .Gray8 or
                                       Format == .BGR8 or
                                       Format == .RGB8 or
                                       Format == .RGB16
                            {
                                Math.Simd.store(target, Math.Simd.select(CpuBgraRgbMask, ink, old))
                                if white
                                {
                                    let other = white + cast(u64, x) * 4
                                    Math.Simd.store(other, Math.Simd.select(CpuBgraRgbMask, ink, Math.Simd.load(other)))
                                }
                            }
                            else
                            {
                                let alpha   = (cast #bit(Math.Simd.U32x4, ink) >> 24) * 0x0101_0101_u32
                                let weights = cast #bit(Math.Simd.U8x16, alpha)
                                Math.Simd.store(target, blendAlphaBgra8x4(ink, old, weights))
                                if white
                                {
                                    let other = white + cast(u64, x) * 4
                                    Math.Simd.store(other, blendAlphaBgra8x4(ink, Math.Simd.load(other), weights))
                                }
                            }

                            x += 4
                        }

                        for x in x until x1 + 1
                        {
                            let index = cast(u64, x - triangle.bounds.minX)
                            let a     = filteredTop.colors[index]
                            let value = twoRows ? lerpBgra8(a, filteredBottom.colors[index], sampleY.weight) : a
                            writeLinearTexturePixel!{Format}(row + cast(u64, x) * 4, Color.fromArgb(value))
                            if white
                            {
                                writeLinearTexturePixel!{Format}(white + cast(u64, x) * 4, Color.fromArgb(value))
                            }
                        }

                        continue
                    }

                    var x = x0
                    while x <= x1
                    {
                        let column = cast(u64, x - triangle.bounds.minX)
                        #static if Format == .Gray8 or
                                   Format == .BGRA8 or
                                   Format == .RGBA8 or
                                   (not Core.BIG_ENDIAN and (Format == .BGR8 or Format == .RGB8))
                        {
                            if groups.count and (column & 3) == 0 and x1 - x >= 3
                            {
                                let group = ref groups[column / 4]
                                #static if Format == .Gray8
                                {
                                    var gray = gatherGrayRow4(top, group)
                                    if twoRows
                                    {
                                        gray = lerpGray4(gray, gatherGrayRow4(bottom, group), Math.Simd.splat(sampleY.weight))
                                    }

                                    let fill   = cast #bit(Math.Simd.U8x16, cast #bit(Math.Simd.U32x4, gray) * 0x0001_0101_u32)
                                    let target = row + cast(u64, x) * 4
                                    Math.Simd.store(target, Math.Simd.select(CpuBgraRgbMask, fill, Math.Simd.load(target)))
                                    if white
                                    {
                                        let other = white + cast(u64, x) * 4
                                        Math.Simd.store(other, Math.Simd.select(CpuBgraRgbMask, fill, Math.Simd.load(other)))
                                    }
                                }
                                else
                                {
                                    var ink: Math.Simd.U8x16
                                    if uniformRgb
                                    {
                                        var coverage = gatherAlphaRow4(top, group)
                                        if twoRows
                                        {
                                            coverage = lerpGray4(coverage, gatherAlphaRow4(bottom, group), Math.Simd.splat(sampleY.weight))
                                        }

                                        let alpha = cast #bit(Math.Simd.U32x4, coverage) << 24
                                        ink = cast #bit(Math.Simd.U8x16, alpha | (uniformRgb & 0x00FF_FFFF_u32))
                                    }
                                    else
                                    {
                                        ink = gatherLinearSamples!{Format}(top, group)
                                        if twoRows
                                        {
                                            let weight = Math.Simd.splat(cast #bit(s16, cast(u16, sampleY.weight)))
                                            ink = lerpBgra8x4(ink, gatherLinearSamples!{Format}(bottom, group), weight, sampleY.weight >= 32768)
                                        }

                                        #static if Format == .RGBA8 or Format == .RGB8
                                        {
                                            const SwapRGB = cast(Math.Simd.U8x16, [2_u8, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15])
                                            ink = Math.Simd.shuffle(ink, SwapRGB)
                                        }
                                    }

                                    let target = row + cast(u64, x) * 4
                                    #static if Format == .BGR8 or Format == .RGB8
                                    {
                                        Math.Simd.store(target, Math.Simd.select(CpuBgraRgbMask, ink, Math.Simd.load(target)))
                                        if white
                                        {
                                            let other = white + cast(u64, x) * 4
                                            Math.Simd.store(other, Math.Simd.select(CpuBgraRgbMask, ink, Math.Simd.load(other)))
                                        }
                                    }
                                    else
                                    {
                                        let alpha   = (cast #bit(Math.Simd.U32x4, ink) >> 24) * 0x0101_0101_u32
                                        let weights = cast #bit(Math.Simd.U8x16, alpha)
                                        Math.Simd.store(target, blendAlphaBgra8x4(ink, Math.Simd.load(target), weights))
                                        if white
                                        {
                                            let other = white + cast(u64, x) * 4
                                            Math.Simd.store(other, blendAlphaBgra8x4(ink, Math.Simd.load(other), weights))
                                        }
                                    }
                                }

                                x += 4
                                continue
                            }
                        }

                        let sampleX = columns[column]
                        let a       = lerpBgra8(loadColor8!{Format}(top, sampleX.low), loadColor8!{Format}(top, sampleX.high), sampleX.weight)
                        var value   = a
                        if twoRows
                        {
                            let b = lerpBgra8(loadColor8!{Format}(bottom, sampleX.low), loadColor8!{Format}(bottom, sampleX.high), sampleX.weight)
                            value = lerpBgra8(a, b, sampleY.weight)
                        }

                        writeLinearTexturePixel!{Format}(row + cast(u64, x) * 4, Color.fromArgb(value))
                        if white
                        {
                            writeLinearTexturePixel!{Format}(white + cast(u64, x) * 4, Color.fromArgb(value))
                        }

                        x += 1
                    }

                    continue
                }
            }

            let maskOffset = planes.maskRow(y)
            var first      = x0
            #static if (Stenciled or Advanced) and
                       (Format == .BGRA8 or Format == .RGBA8) and
                       not Core.BIG_ENDIAN
            {
                if source.byteCount <= 0x1_FFFF_FFFC_u64
                {
                    while x1 - first >= 3
                    {
                        var lanes = 0xFFFF_FFFF_u32
                        #static if Stenciled
                        {
                            let mask = planes.stencil.buffer + maskOffset
                            lanes = cast([*] const u32, mask + first)[0]
                        }

                        if lanes
                        {
                            // Keep the existing barycentric sampling order in four adjacent lanes.
                            var texelU, texelV: Math.Simd.F32x4
                            if Advanced and x1 < 8_388_608
                            {
                                let centers = Math.Simd.splat(cast(f32, first)) + cast(Math.Simd.F32x4, [0.5_f32, 1.5, 2.5, 3.5])
                                let w0      = Math.mulAdd(Math.Simd.splat(-dy[0]), centers - origin[0].x, Math.Simd.splat(c0)) * invArea
                                let w1      = Math.mulAdd(Math.Simd.splat(-dy[1]), centers - origin[1].x, Math.Simd.splat(c1)) * invArea
                                let w2      = Math.mulAdd(Math.Simd.splat(-dy[2]), centers - origin[2].x, Math.Simd.splat(c2)) * invArea
                                let px      = Math.mulAdd(w2, Math.Simd.splat(p2.x), Math.mulAdd(w1, Math.Simd.splat(p1.x), w0 * p0.x))
                                let py      = Math.mulAdd(w2, Math.Simd.splat(p2.y), Math.mulAdd(w1, Math.Simd.splat(p1.y), w0 * p0.y))
                                let u       = (px - paintRect.x) / paintWidth
                                let v       = Math.Simd.splat(1.0_f32) - (py - paintRect.y) / paintHeight
                                texelU = Math.saturate(u) * cast(f32, source.width) - 0.5
                                texelV = (Math.Simd.splat(1.0_f32) - Math.saturate(v)) * cast(f32, source.height) - 0.5
                            }
                            else
                            {
                                var fxs, fys: [4] f32
                                for lane in 4
                                {
                                    let center = cast(f32, first + cast(s32, lane)) + 0.5
                                    let bary0  = Math.mulAdd(-dy[0], center - origin[0].x, c0) * invArea
                                    let bary1  = Math.mulAdd(-dy[1], center - origin[1].x, c1) * invArea
                                    let bary2  = Math.mulAdd(-dy[2], center - origin[2].x, c2) * invArea
                                    let local  = texturePoint(p0, p1, p2, bary0, bary1, bary2)
                                    let localU = (local.x - paintRect.x) / paintWidth
                                    let localV = 1.0 - (local.y - paintRect.y) / paintHeight
                                    fxs[lane] = Math.mulAdd(Math.saturate(localU), cast(f32, source.width), -0.5)
                                    fys[lane] = Math.mulAdd(1.0 - Math.saturate(localV), cast(f32, source.height), -0.5)
                                }

                                texelU = Math.Simd.load(fxs.buffer)
                                texelV = Math.Simd.load(fys.buffer)
                            }

                            var ink = sampleBilinearTexels4(source, texelU, texelV)
                            #static if Format == .RGBA8
                            {
                                const SwapRGB = cast(Math.Simd.U8x16, [2_u8, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15])
                                ink = Math.Simd.shuffle(ink, SwapRGB)
                            }

                            #static if Advanced
                            {
                                let target = row + cast(u64, first) * 4
                                if not blend.isSeparable() and blend != .Hue
                                {
                                    blendHslBgra8x4(target, ink, blend)
                                }
                                else if blend.isSeparable() and blend != .SoftLight and blend != .Exclusion
                                {
                                    blendSeparableBgra8x4(target, ink, blend)
                                }
                                else
                                {
                                    let colors = cast #bit([4] u32, ink)
                                    for lane in 4
                                    {
                                        let color = Color.fromArgb(colors[lane])
                                        if color.a
                                        {
                                            blendAdvancedBgra8(target + lane * 4, color, blend)
                                        }
                                    }
                                }
                            }
                            else
                            {
                                let maskBytes = cast #bit(Math.Simd.U8x16, cast(Math.Simd.U32x4, [lanes, 0, 0, 0]))
                                let coverage  = Math.Simd.widenLow(Math.Simd.widenLow(maskBytes))
                                let alpha     = cast #bit(Math.Simd.U32x4, ink) >> 24
                                let product   = alpha * coverage + 1_u32
                                let weights   = cast #bit(Math.Simd.U8x16, (((product + (product >> 8)) >> 8) * 0x0101_0101_u32))
                                let target    = row + cast(u64, first) * 4
                                Math.Simd.store(target, blendAlphaBgra8x4(ink, Math.Simd.load(target), weights))
                                if white
                                {
                                    let other = white + cast(u64, first) * 4
                                    Math.Simd.store(other, blendAlphaBgra8x4(ink, Math.Simd.load(other), weights))
                                }
                            }
                        }

                        first += 4
                    }
                }
            }

            // The same barycentric mapping supplies four adjacent interior or fringe samples.
            // Some packed samplers use signed texel indices and exact half-pixel centers.
            #static if not Core.BIG_ENDIAN and
                       (Geometry == .Fringe or
                        (Geometry == .Triangle and
                         not Stenciled and
                         not Advanced and
                         (Format == .Gray8 or
                          Format == .BGR8 or
                          Format == .RGB8 or
                          Format == .BGRA8 or
                          Format == .RGBA8)))
            {
                if x1 < 8_388_608 and cast(u64, source.width) * cast(u64, source.height) <= Swag.S32.Max
                {
                    while x1 - first >= 3
                    {
                        let centers = Math.Simd.splat(cast(f32, first)) + cast(Math.Simd.F32x4, [0.5_f32, 1.5, 2.5, 3.5])
                        let w0      = Math.mulAdd(Math.Simd.splat(-dy[0]), centers - origin[0].x, Math.Simd.splat(c0)) * invArea
                        let w1      = Math.mulAdd(Math.Simd.splat(-dy[1]), centers - origin[1].x, Math.Simd.splat(c1)) * invArea
                        let w2      = Math.mulAdd(Math.Simd.splat(-dy[2]), centers - origin[2].x, Math.Simd.splat(c2)) * invArea
                        let px      = Math.mulAdd(w2, Math.Simd.splat(p2.x), Math.mulAdd(w1, Math.Simd.splat(p1.x), w0 * p0.x))
                        let py      = Math.mulAdd(w2, Math.Simd.splat(p2.y), Math.mulAdd(w1, Math.Simd.splat(p1.y), w0 * p0.y))
                        let u       = (px - paintRect.x) / paintWidth
                        let v       = Math.Simd.splat(1.0_f32) - (py - paintRect.y) / paintHeight
                        let x       = Math.saturate(u) * cast(f32, source.width)
                        let y       = (Math.Simd.splat(1.0_f32) - Math.saturate(v)) * cast(f32, source.height)
                        #static if PointSample
                        {
                            var ink = samplePointTexels4!{Format}(source, x, y)
                        }
                        else
                        {
                            var ink = samplePackedBilinearTexels4!{Format}(source, x - 0.5, y - 0.5)
                        }

                        #static if Format == .RGB8 or Format == .RGBA8
                        {
                            const SwapRgb = cast(Math.Simd.U8x16, [2_u8, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15])
                            ink = Math.Simd.shuffle(ink, SwapRgb)
                        }

                        let target = row + cast(u64, first) * 4
                        #static if Geometry == .Fringe
                        {
                            let coverage = Math.mulAdd(w2, Math.Simd.splat(coverageWeights[2]), Math.mulAdd(w1, Math.Simd.splat(coverageWeights[1]), w0 * coverageWeights[0]))
                            let bias     = Math.Simd.splat(StrokeCoverageBias)
                            let half     = Math.Simd.splat(0.5_f32)
                            let distance = Math.Simd.select(coverage > bias * 0.5, half - Math.abs(coverage - bias), coverage - half)
                            let amount   = Math.saturate(distance / covWidth + half)
                            let alpha    = cast #bit(Math.Simd.U32x4, ink) >> 24
                            let values   = cast #bit(Math.Simd.F32x4, alpha + 0x4B00_0000_u32) - 8_388_608.0_f32
                            let packed   = cast #bit(Math.Simd.U8x16, roundScanAlpha4(values * amount) * 0x0101_0101_u32)
                            Math.Simd.store(target, blendAlphaBgra8x4(ink, Math.Simd.load(target), packed))
                        }
                        else if Format == .Gray8 or Format == .BGR8 or Format == .RGB8
                        {
                            Math.Simd.store(target, Math.Simd.select(CpuBgraRgbMask, ink, Math.Simd.load(target)))
                            if white
                            {
                                let other = white + cast(u64, first) * 4
                                Math.Simd.store(other, Math.Simd.select(CpuBgraRgbMask, ink, Math.Simd.load(other)))
                            }
                        }
                        else
                        {
                            let alpha   = cast #bit(Math.Simd.U32x4, ink) >> 24
                            let weights = cast #bit(Math.Simd.U8x16, alpha * 0x0101_0101_u32)
                            Math.Simd.store(target, blendAlphaBgra8x4(ink, Math.Simd.load(target), weights))
                            if white
                            {
                                let other = white + cast(u64, first) * 4
                                Math.Simd.store(other, blendAlphaBgra8x4(ink, Math.Simd.load(other), weights))
                            }
                        }

                        first += 4
                    }
                }
            }

            for x in first until x1 + 1
            {
                let clip = Stenciled ? planes.stencil.buffer[maskOffset + cast(u64, x)] : 255_u8
                if not clip
                {
                    continue
                }

                let sx = cast(f32, x) + 0.5
                let w0 = Math.mulAdd(-dy[0], sx - origin[0].x, c0) * invArea
                let w1 = Math.mulAdd(-dy[1], sx - origin[1].x, c1) * invArea
                let w2 = Math.mulAdd(-dy[2], sx - origin[2].x, c2) * invArea

                #static if Geometry == .Fringe
                {
                    let cov   = Math.saturate(signedCoverage(coverageWeights[0] * w0 + coverageWeights[1] * w1 + coverageWeights[2] * w2) / covWidth + 0.5)
                    let alpha = coverageAlpha(255, cov)
                    if not alpha
                    {
                        continue
                    }
                }

                // Keep the general sampler's barycentric and normalized coordinates, including
                // their rounding. The only difference is resolving paint and format once.
                let pos = texturePoint(p0, p1, p2, w0, w1, w2)
                let u   = (pos.x - paintRect.x) / paintWidth
                let v   = 1.0 - (pos.y - paintRect.y) / paintHeight
                #static if PointSample
                {
                    let col       = Math.clamp(nearestTexel(Math.saturate(u) * source.width), 0, source.width - 1)
                    let src       = Math.clamp(nearestTexel((1.0 - Math.saturate(v)) * source.height), 0, source.height - 1)
                    let sourceRow = source.pixels.storage() + cast(u64, source.height - 1 - src) * cast(u64, source.rowStride)
                    var ink       = Color.fromArgb(loadColor8!{Format}(sourceRow, col))
                }
                else
                {
                    let fx  = Math.mulAdd(Math.saturate(u), cast(f32, source.width), -0.5)
                    let fy  = Math.mulAdd(1.0 - Math.saturate(v), cast(f32, source.height), -0.5)
                    let ix  = Math.floor(fx)
                    let iy  = Math.floor(fy)
                    let col = cast(s32, ix)
                    let src = cast(s32, iy)
                    let xLo = Math.clamp(col, 0, source.width - 1)
                    let xHi = Math.clamp(col + 1, 0, source.width - 1)
                    let yLo = Math.clamp(src, 0, source.height - 1)
                    let yHi = Math.clamp(src + 1, 0, source.height - 1)
                    var ink = sampleColor8Bilinear!{Format}(source, xLo, xHi, yLo, yHi, bilinearWeight(fx - ix), bilinearWeight(fy - iy))
                }

                #static if Geometry == .Fringe
                {
                    #static if Format == .BGRA8 or Format == .RGBA8
                    {
                        ink.a = coverageAlpha(ink.a, cov)
                    }
                    else
                    {
                        ink.a = alpha
                    }

                    if ink.a
                    {
                        blendAlphaBgra8(row + cast(u64, x) * 4, ink)
                    }
                }
                else if Stenciled
                {
                    ink.a = cast(u8, (cast(u32, ink.a) * clip) / 255)
                    if not ink.a
                    {
                        continue
                    }

                    blendAlphaBgra8(row + cast(u64, x) * 4, ink)
                    if white
                    {
                        blendAlphaBgra8(white + cast(u64, x) * 4, ink)
                    }
                }
                else if Advanced
                {
                    if ink.a
                    {
                        blendAdvancedBgra8(row + cast(u64, x) * 4, ink, blend)
                    }
                }
                else
                {
                    writeLinearTexturePixel!{Format}(row + cast(u64, x) * 4, ink)
                    if white
                    {
                        writeLinearTexturePixel!{Format}(white + cast(u64, x) * 4, ink)
                    }
                }
            }
        }
    }

    // Samples opaque bitmap text in packed groups with the same rounded edge equations.
    func drawAffineBitmapTriangle(batch: *const RasterBatch, planes: *const TargetPlanes, triangle: *const TriangleSpan, frame: *const FontFrame, color: Color)
    {
        let atlas   = unwrap batch.atlas
        let pixels  = atlas.data.storage()
        let tint    = cast #bit(Math.Simd.U8x16, Math.Simd.splat(color.argb))
        let atlasWx = cast(s32, atlas.width)
        let bounds  = triangle.bounds
        let xMax    = Math.Simd.splat(batch.atlasMaxX)
        let yMax    = Math.Simd.splat(batch.atlasMaxY)
        let zero    = Math.Simd.splat(0_s32)
        let inverse = Math.Simd.splat(triangle.invArea)
        const Lanes = cast(Math.Simd.F32x4, [0.0, 1.0, 2.0, 3.0])
        for y in bounds.minY until bounds.maxY + 1
        {
            let centerY = cast(f32, y) + 0.5
            let c0      = triangle.dx[0] * (centerY - triangle.origin[0].y)
            let c1      = triangle.dx[1] * (centerY - triangle.origin[1].y)
            let c2      = triangle.dx[2] * (centerY - triangle.origin[2].y)
            let row     = planes.pixels.buffer + planes.pixelRow(y)
            var x       = bounds.minX
            var end     = bounds.maxX
            if end - x >= 8
            {
                narrowEdgeSpan(ref x, ref end, -triangle.dy[0], c0, triangle.origin[0].x)
                narrowEdgeSpan(ref x, ref end, -triangle.dy[1], c1, triangle.origin[1].x)
                narrowEdgeSpan(ref x, ref end, -triangle.dy[2], c2, triangle.origin[2].x)
            }

            trimEdgeSpan(ref x, ref end, -triangle.dy[0], c0, triangle.origin[0].x, triangle.topLeft[0])
            trimEdgeSpan(ref x, ref end, -triangle.dy[1], c1, triangle.origin[1].x, triangle.topLeft[1])
            trimEdgeSpan(ref x, ref end, -triangle.dy[2], c2, triangle.origin[2].x, triangle.topLeft[2])
            while end - x >= 3
            {
                let center = Math.Simd.splat(cast(f32, x) + 0.5) + Lanes
                let e1     = Math.mulAdd(Math.Simd.splat(-triangle.dy[1]), center - triangle.origin[1].x, Math.Simd.splat(c1))
                let e2     = Math.mulAdd(Math.Simd.splat(-triangle.dy[2]), center - triangle.origin[2].x, Math.Simd.splat(c2))
                let w1     = e1 * inverse
                let w2     = e2 * inverse
                let u      = (Math.Simd.splat(frame.origin.x) + w1 * frame.edge1.x) + w2 * frame.edge2.x
                let v      = (Math.Simd.splat(frame.origin.y) + w1 * frame.edge1.y) + w2 * frame.edge2.y
                let tx     = Math.clamp(Math.Simd.truncateToS32(Math.floor(u)) + frame.baseX, zero, xMax)
                let ty     = yMax - Math.clamp(Math.Simd.truncateToS32(Math.floor(v)) + frame.baseY, zero, yMax)
                let index  = cast #bit(Math.Simd.U32x4, ty * atlasWx + tx)
                let alpha  = cast(Math.Simd.U32x4, [cast(u32, g_FontGammaOpaque[pixels[index[0]]]), cast(u32, g_FontGammaOpaque[pixels[index[1]]]),
                                                    cast(u32, g_FontGammaOpaque[pixels[index[2]]]), cast(u32, g_FontGammaOpaque[pixels[index[3]]])])
                let weights = cast #bit(Math.Simd.U8x16, alpha * 0x0101_0101_u32)
                let target  = row + cast(u64, x) * 4
                Math.Simd.store(target, blendAlphaBgra8x4(tint, Math.Simd.load(target), weights))

                x += 4
            }

            for column in x until end + 1
            {
                let center   = cast(f32, column) + 0.5
                let e1       = Math.mulAdd(-triangle.dy[1], center - triangle.origin[1].x, c1)
                let e2       = Math.mulAdd(-triangle.dy[2], center - triangle.origin[2].x, c2)
                let position = frame.at(e1 * triangle.invArea, e2 * triangle.invArea)
                let tx       = Math.clamp(position.baseX + cast(s32, Math.floor(position.offset.x)), 0, batch.atlasMaxX)
                let ty       = batch.atlasMaxY - Math.clamp(position.baseY + cast(s32, Math.floor(position.offset.y)), 0, batch.atlasMaxY)
                var ink      = color
                ink.a = g_FontGammaOpaque[pixels[ty * atlasWx + tx]]
                if ink.a
                {
                    blendAlphaBgra8(row + cast(u64, column) * 4, ink)
                }
            }
        }
    }

    // A bitmap glyph at its raster size has one atlas byte per destination pixel. Its triangles
    // are only a transport for the quad, so composite the mask as rows without interpolating.
    mtd const tryDrawBitmapGlyph(batch: *const RasterBatch, planes: *const TargetPlanes, vertices: [*] const VertexLayout, bandMinY, bandMaxY: s32)->bool
    {
        let first   = vertices[0]
        let last    = vertices[5]
        let right   = Vector2{last.pos.x, first.pos.y}
        let lower   = Vector2{first.pos.x, last.pos.y}
        let uvRight = Vector2{last.uv.x, first.uv.y}
        let uvLower = Vector2{first.uv.x, last.uv.y}
        if vertices[1].pos != right or
           vertices[2].pos != lower or
           vertices[3].pos != lower or
           vertices[4].pos != right or
           vertices[1].uv != uvRight or
           vertices[2].uv != uvLower or
           vertices[3].uv != uvLower or
           vertices[4].uv != uvRight
        {
            return false
        }

        for vertex in Swag.makeSlice(vertices, 6) where vertex.color != first.color
        {
            return false
        }

        // Limit the input range of both mappings so interpolation error stays within a texel.
        func bounded(value: f32)->bool => Math.abs(value) <= 16384
        func aligned(value, rounded: f32)->bool => bounded(rounded) and Math.abs(value - rounded) <= 0.001

        let p0 = batch.transform.transformPoint(first.pos)
        let p1 = batch.transform.transformPoint(last.pos)
        if not bounded(p0.x) or not bounded(p0.y) or not bounded(p1.x) or not bounded(p1.y)
        {
            return false
        }

        let size = Vector2{cast(f32, batch.atlasMaxX + 1), cast(f32, batch.atlasMaxY + 1)}
        let uv0  = first.uv * size
        let uv1  = last.uv * size
        let u0   = Math.round(uv0.x)
        let v0   = Math.round(uv0.y)
        let u1   = Math.round(uv1.x)
        let v1   = Math.round(uv1.y)
        if u0 < 0 or
           v0 < 0 or
           u1 > size.x or
           v1 > size.y or
           u1 <= u0 or
           v1 <= v0 or
           Math.abs((u1 - u0) - (p1.x - p0.x)) > 0.002 or
           Math.abs((v1 - v0) - (p1.y - p0.y)) > 0.002 or
           not aligned(uv0.x, u0) or
           not aligned(uv0.y, v0) or
           not aligned(uv1.x, u1) or
           not aligned(uv1.y, v1)
        {
            return false
        }

        let x0 = Math.ceil(p0.x - 0.5)
        let y0 = Math.ceil(p0.y - 0.5)
        let x1 = x0 + u1 - u0
        let y1 = y0 + v1 - v0

        // If the pixel centers approach either edge of a texel, keep the original
        // triangle coverage and sampling. Otherwise the fractional phase is irrelevant.
        let phaseX = x0 + 0.5 - p0.x
        let phaseY = y0 + 0.5 - p0.y
        if phaseX < 0.01 or phaseX > 0.99 or phaseY < 0.01 or phaseY > 0.99
        {
            return false
        }

        var ink = Color.fromArgb(first.color)
        if ink.a == 0
        {
            return true
        }

        let left   = Math.max(cast(s32, x0), batch.clipMinX)
        let rightX = Math.min(cast(s32, x1), batch.clipMaxX + 1)
        let top    = Math.max(cast(s32, y0), batch.clipMinY, bandMinY)
        let bottom = Math.min(cast(s32, y1), batch.clipMaxY + 1, bandMaxY + 1)
        if left >= rightX or top >= bottom
        {
            return true
        }

        let atlas  = unwrap batch.atlas
        let srcX   = cast(s32, u0) + left - cast(s32, x0)
        let srcY   = cast(s32, v0) + top - cast(s32, y0)
        let width  = rightX - left
        let alpha  = ink.a
        let fill   = cast #bit(Math.Simd.U8x16, Math.Simd.splat(first.color))
        let pixels = atlas.data.storage()
        for y in top until bottom
        {
            let row    = batch.atlasMaxY - (srcY + y - top)
            let mask   = pixels + cast(u64, row) * atlas.width + cast(u64, srcX)
            let target = planes.pixels.buffer + planes.pixelRow(y) + cast(u64, left) * 4
            var x      = 0_s32
            if alpha == 255 and not .stencilOn
            {
                while width - x >= 4
                {
                    let weight = cast(Math.Simd.U32x4, [cast(u32, g_FontGammaOpaque[mask[x]]), cast(u32, g_FontGammaOpaque[mask[x + 1]]),
                                                        cast(u32, g_FontGammaOpaque[mask[x + 2]]), cast(u32, g_FontGammaOpaque[mask[x + 3]])])
                    let weights = cast #bit(Math.Simd.U8x16, weight * 0x0101_0101_u32)
                    let dst     = target + x * 4
                    Math.Simd.store(dst, blendAlphaBgra8x4(fill, Math.Simd.load(dst), weights))
                    x += 4
                }
            }

            for column in x until width
            {
                let value = mask[column]
                ink.a = alpha == 255 ? g_FontGammaOpaque[value] :
                        cast(u8, Math.clamp(Math.round(cast(f32, alpha) * g_FontGammaLut[value]), 0.0, 255.0))
                if planes.stencil.count
                {
                    let clip = planes.stencil.buffer[planes.maskRow(y) + cast(u64, left + column)]
                    ink.a = cast(u8, (cast(u32, ink.a) * clip) / 255)
                }

                blendAlphaBgra8(target + column * 4, ink)
            }
        }

        return true
    }

    // Project the covered pixel centers through the two rectangle endpoints that
    // the triangles use. Close to a quantization boundary the original barycentric
    // arithmetic can choose a different texel, so leave those rectangles to it.
    func pointRectangleIndices(output: [..] s32, start: s32, device, local: Vector2, paintExtent: f32, sourceSize: s32, yAxis = false)->bool
    {
        let scale  = device.y - device.x
        let extent = local.y - local.x

        // Axis-aligned right triangles have a non-cancelling area product. The
        // edge products are each bounded by that area and the local coordinates
        // are nonnegative and bounded by paintExtent. This margin covers 256
        // binary32 rounding units through the projection and interpolation.
        let margin = cast(f32, sourceSize) / 65536.0
        for index in output.count
        {
            let center     = cast(f32, start + cast(s32, index)) + 0.5
            let localValue = local.x + ((center - device.x) / scale) * extent
            let unit       = localValue / paintExtent
            let texel      = (yAxis ? 1.0 - Math.saturate(1.0 - unit) : Math.saturate(unit)) * sourceSize
            if Math.abs((texel - Math.floor(texel)) - (1.0 - 1.0 / 512.0)) <= margin
            {
                return false
            }

            output[index] = Math.clamp(nearestTexel(texel), 0, sourceSize - 1)
        }

        return true
    }

    func drawPointTextureRows!{Format: PixelFormat}(batch: *const RasterBatch, planes: *const TargetPlanes, source: *const Image, rect: PixelBounds, columns, rows: [..] const s32)
    {
        var colors:     [128] u32
        var wideColors: Array!{u32}
        var packed = colors[until colors.count]
        if columns.count > colors.count
        {
            wideColors.resize(columns.count)
            packed = wideColors.toSlice()
        }

        var cachedRow = -1_s32
        for sourceY, index in rows
        {
            if sourceY != cachedRow
            {
                let pixels = source.pixels.storage() + cast(u64, source.height - 1 - sourceY) * cast(u64, source.rowStride)
                for sourceX, x in columns
                {
                    packed[x] = loadColor8!{Format}(pixels, sourceX)
                }

                cachedRow = sourceY
            }

            let y      = rect.minY + cast(s32, index)
            let row    = planes.pixels.buffer + planes.pixelRow(y) + cast(u64, rect.minX) * 4
            var column = 0_u64
            while columns.count - column >= 4
            {
                let target = row + column * 4
                let pixels = Math.Simd.load(cast([*] const u8, ref packed[column]))
                Math.Simd.store(target, Math.Simd.select(CpuBgraRgbMask, pixels, Math.Simd.load(target)))
                column += 4
            }

            for x in column until columns.count
            {
                writeLinearTexturePixel!{Format}(row + x * 4, Color.fromArgb(packed[x]))
            }
        }
    }

    func tryDrawOpaquePointRectangle(batch: *const RasterBatch, planes: *const TargetPlanes, source: *const Image, rect: PixelBounds, first, last, a, b: Vector2, paint: Vector4)->bool
    {
        #static if Core.BIG_ENDIAN
        {
            return false
        }

        let width  = rect.maxX - rect.minX + 1
        let height = rect.maxY - rect.minY + 1
        let minX   = Math.min(first.x, last.x)
        let maxX   = Math.max(first.x, last.x)
        let minY   = Math.min(first.y, last.y)
        let maxY   = Math.max(first.y, last.y)
        let left   = Math.min(a.x, b.x)
        let right  = Math.max(a.x, b.x)
        let top    = Math.min(a.y, b.y)
        let bottom = Math.max(a.y, b.y)
        if width > 8192 or
           height > 8192 or
           paint.x != 0 or
           paint.y != 0 or
           minX < 0 or
           minY < 0 or
           maxX > paint.z or
           maxY > paint.w or
           right - left < 1 or
           bottom - top < 1 or
           source.width > 4096 or
           source.height > 4096
        {
            return false
        }

        var columns, rows: [128] s32
        var wideColumns:   Array!{s32}
        var columnIndices = columns[until Math.min(width, 128)]
        if width > 128
        {
            wideColumns.resize(cast(u64, width))
            columnIndices = wideColumns.toSlice()
        }

        var wideRows: Array!{s32}
        var rowIndices = rows[until Math.min(height, 128)]
        if height > 128
        {
            wideRows.resize(cast(u64, height))
            rowIndices = wideRows.toSlice()
        }

        if not pointRectangleIndices(columnIndices, rect.minX, {left, right}, {minX, maxX}, paint.z, source.width) or
           not pointRectangleIndices(rowIndices, rect.minY, {top, bottom}, {minY, maxY}, paint.w, source.height, true)
        {
            return false
        }

        switch source.pixelFormat
        {
        case .Gray8: drawPointTextureRows!{.Gray8}(batch, planes, source, rect, columnIndices, rowIndices)
        case .BGR8:  drawPointTextureRows!{.BGR8}(batch, planes, source, rect, columnIndices, rowIndices)
        case .RGB8:  drawPointTextureRows!{.RGB8}(batch, planes, source, rect, columnIndices, rowIndices)
        default:     return false
        }

        return true
    }

    // The pair of interior triangles of an axis-aligned image shares one sample grid.
    // Keep the surrounding antialiased fringe in the normal triangle pass.
    mtd const tryDrawTextureRect(batch: *const RasterBatch, planes: *const TargetPlanes, vertices: [*] const VertexLayout, bandMinY, bandMaxY: s32)->bool
    {
        let first = vertices[0].pos
        let last  = vertices[2].pos
        let sideA = Vector2{last.x, first.y}
        let sideB = Vector2{first.x, last.y}
        if vertices[3].pos != first or
           vertices[4].pos != last or
           (not (vertices[1].pos == sideA and vertices[5].pos == sideB) and
            not (vertices[1].pos == sideB and vertices[5].pos == sideA))
        {
            return false
        }

        for vertex in Swag.makeSlice(vertices, 6) where vertex.cov != 1 or vertex.color != Argb.White
        {
            return false
        }

        let a      = batch.transform.transformPoint(first)
        let b      = batch.transform.transformPoint(last)
        let left   = Math.min(a.x, b.x)
        let top    = Math.min(a.y, b.y)
        let right  = Math.max(a.x, b.x)
        let bottom = Math.max(a.y, b.y)
        if not a.isFinite() or
           not b.isFinite() or
           Math.max(Math.abs(left), Math.abs(top), Math.abs(right), Math.abs(bottom)) > 16384
        {
            return false
        }

        let bboxMinX = Math.max(pixelIndex(Math.floor(left), batch.width - 1), batch.clipMinX)
        let bboxMaxX = Math.min(pixelIndex(Math.ceil(right) - 1, batch.width - 1), batch.clipMaxX)
        let bboxMinY = Math.max(pixelIndex(Math.floor(top), batch.height - 1), bandMinY, batch.clipMinY)
        let bboxMaxY = Math.min(pixelIndex(Math.ceil(bottom) - 1, batch.height - 1), bandMaxY, batch.clipMaxY)
        let width    = bboxMaxX - bboxMinX + 1
        let height   = bboxMaxY - bboxMinY + 1

        // Both triangles must already use the separable grid at their clipped extent.
        if width < 9 or height <= 0 or cast(s64, width) * height < (width <= 128 ? 64 : 4096)
        {
            return false
        }

        // The triangle tie rule includes the left and lower edge on a top-down surface.
        let rect = PixelBounds{minX: Math.max(bboxMinX, cast(s32, Math.ceil(left - 0.5))),
                               minY: Math.max(bboxMinY, cast(s32, Math.floor(top - 0.5)) + 1),
                               maxX: Math.min(bboxMaxX, cast(s32, Math.ceil(right - 0.5)) - 1),
                               maxY: Math.min(bboxMaxY, cast(s32, Math.floor(bottom - 0.5)))}
        if rect.isEmpty()
        {
            return true
        }

        let paint   = unwrap batch.paint
        let ext     = paint.boundRect
        let origin  = batch.transform.transformPoint({ext.x, ext.y})
        let deviceW = batch.transform.m11 * Math.max(ext.z - ext.x, 0.000001)
        let deviceH = batch.transform.m22 * Math.max(ext.w - ext.y, 0.000001)
        if not origin.isFinite() or
           not Math.isFinite(deviceW) or
           not Math.isFinite(deviceH) or
           deviceW <= 0 or
           deviceH <= 0
        {
            return false
        }

        let source = unwrap batch.paintImage
        if paint.interpolationMode == .Pixel
        {
            return tryDrawOpaquePointRectangle(batch, planes, source, rect, first, last, a, b, ext)
        }

        let span = TriangleSpan{bounds: rect}
        switch source.pixelFormat
        {
        case .Gray8: drawTextureSpan!{.Gray8, false, false, LinearTextureGeometry.Rectangle, false}(batch, planes, source, ref span, ext, null, .Alpha)
        case .BGR8:  drawTextureSpan!{.BGR8, false, false, LinearTextureGeometry.Rectangle, false}(batch, planes, source, ref span, ext, null, .Alpha)
        case .RGB8:  drawTextureSpan!{.RGB8, false, false, LinearTextureGeometry.Rectangle, false}(batch, planes, source, ref span, ext, null, .Alpha)
        case .BGRA8: drawTextureSpan!{.BGRA8, false, false, LinearTextureGeometry.Rectangle, false}(batch, planes, source, ref span, ext, null, .Alpha)
        case .RGBA8: drawTextureSpan!{.RGBA8, false, false, LinearTextureGeometry.Rectangle, false}(batch, planes, source, ref span, ext, null, .Alpha)
        default:     return false
        }

        return true
    }

    mtd const drawTriangleRange(batch: *const RasterBatch, planes: *const TargetPlanes, bandMinY, bandMaxY: s32)
    {
        let vertices = batch.vertices
        var i        = batch.start
        let end      = batch.start + batch.count
        let bitmap   = .program == CpuProgram_Font and
                       batch.solidPaint and
                       batch.atlas and
                       batch.atlas.bytesPerPixel == 1 and
                       batch.pixelFormat == .BGRA8 and
                       .blendingMode == .Alpha and
                       .colorMask.r and
                       .colorMask.g and
                       .colorMask.b and
                       not .colorMask.a and
                       not .stencilWrite and
                       .overlapPass == 0 and
                       not .alphaResolve and
                       planes.matte.count == 0 and
                       batch.transform.m12 == 0 and
                       batch.transform.m21 == 0 and
                       batch.transform.m11 > 0 and
                       batch.transform.m22 > 0

        let image       = batch.paintImage
        let textureRect = image and
                          image.alphaMode == .Straight and
                          (image.pixelFormat == .BGR8 or
                           image.pixelFormat == .RGB8 or
                           image.pixelFormat == .Gray8 or
                           image.pixelFormat == .BGRA8 or
                           image.pixelFormat == .RGBA8) and
                          batch.pixelFormat == .BGRA8 and
                          batch.scanlineFills and
                          not batch.paintPlanar and
                          not batch.solidPaint and
                          (.program == CpuProgram_Default or .program == CpuProgram_Simple) and
                          batch.paint!.uvMode == .Fill and
                          (batch.paint!.interpolationMode == .Linear or
                           image.pixelFormat == .BGR8 or
                           image.pixelFormat == .RGB8 or
                           image.pixelFormat == .Gray8) and
                          .blendingMode == .Alpha and
                          .colorMask.r and
                          .colorMask.g and
                          .colorMask.b and
                          not .colorMask.a and
                          not .stencilOn and
                          not .stencilWrite and
                          .overlapPass == 0 and
                          not .overlapMode and
                          not .alphaResolve and
                          planes.matte.count == 0 and
                          batch.transform.m12 == 0 and
                          batch.transform.m21 == 0 and
                          batch.transform.m11 > 0 and
                          batch.transform.m22 > 0

        if textureRect and
           i + 5 < end and
           .tryDrawTextureRect(batch, planes, vertices + i, bandMinY, bandMaxY)
        {
            i += 6
        }

        while i + 2 < end
        {
            if bitmap and
               i + 5 < end and
               .tryDrawBitmapGlyph(batch, planes, vertices + i, bandMinY, bandMaxY)
            {
                i += 6
                continue
            }

            .drawTriangleBatch(batch, planes, vertices + i, bandMinY, bandMaxY)
            i += 3
        }
    }

    // Rasterizes a triangle range over `bounds`, across the job pool when it is large enough.
    //
    // Bands partition the rows, so each pixel — color, stencil, and overlap scratch alike — is
    // owned by exactly one worker and the triangles of a pixel keep their submission order. The
    // rasterized image is therefore identical to the serial one, band split or not.
    mtd const rasterizeRange(batch: *const RasterBatch, planes: *const TargetPlanes, bounds: PixelBounds)
    {
        func binTriangles(batch: *const RasterBatch, bounds: PixelBounds, bandCount: s32)->Array!{Array!{u32}}
        {
            var bins: #returntype
            bins.resize(cast(u64, bandCount))
            let vertices      = batch.vertices + batch.start
            let triangleCount = batch.count / 3
            var references    = 0_u64
            for triangle in triangleCount
            {
                let index = triangle * 3
                let y0    = batch.transform.transformPoint(vertices[index].pos).y
                let y1    = batch.transform.transformPoint(vertices[index + 1].pos).y
                let y2    = batch.transform.transformPoint(vertices[index + 2].pos).y
                let low   = Math.min(y0, y1, y2)
                let high  = Math.max(y0, y1, y2)
                if not Math.isFinite(y0) or
                   not Math.isFinite(y1) or
                   not Math.isFinite(y2) or
                   low < -2_000_000_000.0 or
                   high > 2_000_000_000.0
                {
                    return {}
                }

                // Use the same rounded, target-clamped range as drawTriangleBatch.
                let firstY = Math.max(bounds.minY, pixelIndex(Math.floor(low), batch.height - 1))
                let lastY  = Math.min(bounds.maxY, pixelIndex(Math.ceil(high) - 1, batch.height - 1))
                if firstY > lastY
                {
                    continue
                }

                let first = (firstY - bounds.minY) / CpuBandRows
                let last  = (lastY - bounds.minY) / CpuBandRows
                references += cast(u64, last - first + 1)
                if references > cast(u64, triangleCount) * 8
                {
                    return {}
                }

                for band in first until last + 1
                {
                    bins[band].add(cast(u32, index))
                }
            }

            return bins
        }

        // Interpolated paint has more work per pixel than a constant-color range.
        let gradient = not batch.solidPaint and
                       batch.pixelFormat == .BGRA8 and
                       not .stencilOn and
                       not .stencilWrite and
                       not .overlapMode and
                       not .alphaResolve and
                       (batch.paint!.type == .LinearGradient or
                        batch.paint.type == .RadialGradient or
                        batch.paint.type == .SweepGradient) and
                       (.program == CpuProgram_Simple or .program == CpuProgram_Default) and
                       .blendingMode == .Alpha and
                       .colorMask.r and
                       .colorMask.g and
                       .colorMask.b and
                       not .colorMask.a
        let threshold = gradient ? CpuGradientBandPixelThreshold : CpuBandPixelThreshold
        if bounds.area() < threshold or
           bounds.rows() <= CpuBandRows or
           Swag.workerCount() <= 1
        {
            .drawTriangleRange(batch, planes, bounds.minY, bounds.maxY)
            return
        }

        // More blocks than workers let the runtime balance localized overdraw. Whole blocks
        // keep triangle order and exclusive row ownership; the final block may be shorter.
        let bandCount = (bounds.rows() - 1) / CpuBandRows + 1
        let bins      = bandCount >= 4 and batch.count >= 384 ? binTriangles(batch, bounds, bandCount) : {}
        let work      = BandWork{state: me, batch: batch, bins: bins.toSlice(), top: bounds.minY}
        planes.drawBands(ref work, bounds, CpuBandRows)
    }

    // Zeroes the destination alpha over `bounds`, the scratch channel of the overlap resolve.
    //
    // OpenGL does this with an alpha-masked `glClear` bounded by the scissor, which it narrows to
    // the same range for the same reason: the scratch only has to start from zero where the batch
    // can write, and zeroing the whole clipping rectangle instead costs its area once per batch
    // and destroys alpha the batch never touches. The two backends narrow identically, so the
    // alpha they leave behind stays comparable.
    //
    // The alpha byte is written in place: routing a single-channel reset through a `Color` round
    // trip made this the dominant cost of rasterizing a vector atlas.
    func clearAlpha(planes: *const TargetPlanes, bounds: PixelBounds)
    {
        if not planes.layout.pixelFormat.hasAlpha()
        {
            return
        }

        let minX = Math.clamp(bounds.minX, 0, planes.layout.width)
        let minY = Math.clamp(bounds.minY, 0, planes.layout.height)
        let maxX = Math.clamp(bounds.maxX + 1, 0, planes.layout.width)
        let maxY = Math.clamp(bounds.maxY + 1, 0, planes.layout.height)

        // Every format carrying alpha stores it in the fourth byte, and rows are stored bottom-up.
        let pixels = planes.pixels.buffer
        let stride = cast(u64, planes.layout.bytesPerPixel)
        let zero   = Math.Simd.splat(0_u8)
        for var y = minY; y < maxY; y += 1
        {
            let row    = pixels + planes.pixelRow(y) + cast(u64, minX) * stride
            var offset = 3_u64
            var x      = minX
            while maxX - x >= 4
            {
                let block = row + offset - 3
                Math.Simd.store(block, Math.Simd.select(CpuBgraAlphaMask, zero, Math.Simd.load(block)))
                offset += 4 * stride
                x      += 4
            }

            while x < maxX
            {
                row[offset] = 0
                offset      += stride
                x           += 1
            }
        }
    }
}

private impl RenderCpu
{
    // Resolves everything a triangle range needs exactly once: transform, clip, target bytes,
    // stencil plane, paint texture, and font atlas. Command state cannot change inside a range,
    // so per-pixel work then reads plain locals.
    mtd setupBatch(batch: *RasterBatch, image: *const Image, painter: *Painter, triangles: *const TriangleBatch, transform: Transform2, gradient: maybe *const BrushBinding = null)
    {
        batch.vertices      = painter.vertexBuffer.storage()
        batch.scanlineFills = painter.useScanlineFills
        batch.start         = triangles.start
        batch.count         = triangles.count
        batch.transform     = transform
        batch.rowStride     = image.rowStride
        batch.width         = image.width
        batch.height        = image.height
        batch.pixelFormat   = image.pixelFormat
        batch.alphaMode     = image.alphaMode

        // The general path skipped a pixel whose integer coordinate fell outside the float
        // scissor; folding the scissor with a ceiling keeps exactly that pixel set.
        batch.clipMinX = 0
        batch.clipMinY = 0
        batch.clipMaxX = image.width - 1
        batch.clipMaxY = image.height - 1
        if .scissorOn
        {
            batch.clipMinX = Math.max(batch.clipMinX, cast(s32, Math.ceil(.scissorRect.x)))
            batch.clipMinY = Math.max(batch.clipMinY, cast(s32, Math.ceil(.scissorRect.y)))
            batch.clipMaxX = Math.min(batch.clipMaxX, cast(s32, Math.ceil(.scissorRect.right())) - 1)
            batch.clipMaxY = Math.min(batch.clipMaxY, cast(s32, Math.ceil(.scissorRect.bottom())) - 1)
        }

        batch.paint      = gradient ? gradient : ref .paint
        batch.solidPaint = not gradient and (not .paintOn or .paint.type == .SolidColor)
        if gradient
        {
            if gradient.gradientStopCount
            {
                batch.paintStops = Swag.makeSlice(painter.gradientStops.buffer + gradient.gradientStopStart, gradient.gradientStopCount)
            }

            batch.orderedPaintStops = orderedStops(batch.paintStops)
        }
        else
        {
            batch.paintStops        = .gradientStops ? .gradientStops : []
            batch.orderedPaintStops = .orderedGradientStops
        }

        batch.paintImage      = null
        batch.uniformRgb      = 0
        batch.paintPlanar     = null
        batch.blurTaps        = null
        batch.blurTapCount    = 0
        batch.blurWeights     = null
        batch.blurWeightCount = 0
        if not gradient and .paintOn and .paint.type == .Texture and .paint.texture.isValid()
        {
            let storage = .findTexture(.paint.texture.handle)
            if storage
            {
                batch.paintImage = storage.sourceImage()
                batch.uniformRgb = storage.uniformRgb
                if storage.planar.width > 0
                {
                    batch.paintPlanar = ref storage.planar
                }
            }
        }

        if batch.paintImage and
           not batch.paintPlanar and
           .paint.uvMode == .FillSubRect and
           .program != CpuProgram_Blur and
           .program != CpuProgram_Resolve and
           .program != CpuProgram_Backdrop
        {
            let p       = ref .paint
            let sampler = ref batch.subRect
            sampler.origin  = {p.boundRect.x, p.boundRect.y}
            sampler.size    = {Math.max(p.boundRect.z - p.boundRect.x, 0.000001), Math.max(p.boundRect.w - p.boundRect.y, 0.000001)}
            sampler.minX    = cast(s32, p.texturePixelBounds.x)
            sampler.minY    = cast(s32, p.texturePixelBounds.y)
            sampler.maxX    = cast(s32, p.texturePixelBounds.z)
            sampler.maxY    = cast(s32, p.texturePixelBounds.w)
            sampler.span    = {cast(f32, (sampler.maxX - sampler.minX + 1)), cast(f32, (sampler.maxY - sampler.minY + 1))}
            sampler.nearest = p.interpolationMode == .Pixel and .contentScale == 1
            sampler.sharp   = p.interpolationMode == .Pixel and not sampler.nearest
            if sampler.sharp
            {
                sampler.sharpWidth.x = Math.clamp((sampler.span.x / sampler.size.x) / .contentScale, 0.0001, 1.0)
                sampler.sharpWidth.y = Math.clamp((sampler.span.y / sampler.size.y) / .contentScale, 0.0001, 1.0)
            }
        }

        batch.atlas = .fontAtlas()
        if .program == CpuProgram_Font and batch.atlas
        {
            batch.atlasMaxX = cast(s32, batch.atlas.width / batch.atlas.bytesPerPixel) - 1
            batch.atlasMaxY = cast(s32, batch.atlas.height) - 1
            ensureFontGammaLut()
        }
    }

    // Returns all the rows of a target.
    mtd targetPlanes(image: *Image)->TargetPlanes
    {
        let layout = TargetLayout{
            width: image.width, height: image.height, rowStride: image.rowStride, bytesPerPixel: image.bytesPerPixel,
            pixelFormat: image.pixelFormat, alphaMode: image.alphaMode, colorEncoding: image.colorEncoding}
        return {
            pixels: image.pixels.toSlice()[until image.byteCount],
            matte: .whiteMatte ? Swag.makeSlice(.whiteMatte, image.byteCount) : [],
            stencil: .stencilOn ? .currentStencil().pixels.toSlice() : [],
            coverage: [],
            written: [],
            spans: [],
            last: image.height - 1,
            layout: layout}
    }

    mtd tryDrawHorizontalGradientRect(batch: *const RasterBatch, target: *Image)->bool
    {
        if batch.count != 6 or .program != CpuProgram_Default and .program != CpuProgram_Simple
        {
            return false
        }

        if .contentScale != 1 or
           not batch.transform.isTranslationOnly() or
           .blendingMode != .Alpha or
           not .colorMask.r or
           not .colorMask.g or
           not .colorMask.b or
           .colorMask.a or
           .stencilOn or
           .stencilWrite or
           .overlapMode or
           .alphaResolve
        {
            return false
        }

        let paint = batch.paint
        let horizontalGradient = paint and paint.gradientEnd.y == paint.gradientStart.y
        let verticalGradient   = paint and paint.gradientEnd.x == paint.gradientStart.x
        if target.pixelFormat != .BGRA8 or
           not paint or
           paint.type != .LinearGradient or
           paint.gradientStopCount != 2 or
           horizontalGradient == verticalGradient
        {
            return false
        }

        let vertices    = batch.vertices + batch.start
        let topLeft     = Vector2{paint.boundRect.x, paint.boundRect.y}
        let topRight    = Vector2{paint.boundRect.z, paint.boundRect.y}
        let bottomRight = Vector2{paint.boundRect.z, paint.boundRect.w}
        let bottomLeft  = Vector2{paint.boundRect.x, paint.boundRect.w}
        if vertices[0].pos != topLeft or
           vertices[1].pos != topRight or
           vertices[2].pos != bottomRight or
           vertices[3].pos != topLeft or
           vertices[4].pos != bottomRight or
           vertices[5].pos != bottomLeft
        {
            return false
        }

        let white = Color.fromArgb(Argb.White).argb
        for vertex in Swag.makeSlice(vertices, 6)
        {
            if vertex.color != white or vertex.cov != 1
            {
                return false
            }
        }

        let deviceTopLeft     = batch.transform.transformPoint(topLeft)
        let deviceBottomRight = batch.transform.transformPoint(bottomRight)
        let dstX              = cast(s32, deviceTopLeft.x)
        let dstY              = cast(s32, deviceTopLeft.y)
        let dstRight          = cast(s32, deviceBottomRight.x)
        let dstBottom         = cast(s32, deviceBottomRight.y)
        if cast(f32, dstX) != deviceTopLeft.x or
           cast(f32, dstY) != deviceTopLeft.y or
           cast(f32, dstRight) != deviceBottomRight.x or
           cast(f32, dstBottom) != deviceBottomRight.y
        {
            return false
        }

        let left   = Math.max(dstX, batch.clipMinX)
        let right  = Math.min(dstRight, batch.clipMaxX + 1)
        let top    = Math.max(dstY, batch.clipMinY)
        let bottom = Math.min(dstBottom, batch.clipMaxY + 1)
        if left >= right or top >= bottom
        {
            return true
        }

        const ExpandAlpha = cast(Math.Simd.U8x16, [3, 3, 3, 3, 7, 7, 7, 7, 11, 11, 11, 11, 15, 15, 15, 15])
        let translationX = deviceTopLeft.x - topLeft.x
        let translationY = deviceTopLeft.y - topLeft.y
        if horizontalGradient
        {
            let rowBytes = cast(u64, right - left) * 4
            var localRow:    [512] u8
            var ownedRow:    Array!{u8}
            var gradientRow: [..] u8 = []
            if rowBytes <= localRow.count
            {
                gradientRow = localRow[until rowBytes]
            }
            else
            {
                ownedRow.resize(rowBytes)
                gradientRow = ownedRow.toSlice()
            }

            for column in right - left
            {
                let paintX = cast(f32, left + column) + 0.5 - translationX
                let color  = .sampleGradient(batch, {paintX, paint.gradientStart.y})
                let pixel  = gradientRow.buffer + cast(u64, column) * 4
                pixel[0] = color.b
                pixel[1] = color.g
                pixel[2] = color.r
                pixel[3] = color.a
            }

            for y in top until bottom
            {
                let dstOffset = cast(u64, target.height - y - 1) * cast(u64, target.rowStride) + cast(u64, left) * 4
                let targetRow = target.pixels.storage() + dstOffset
                var column    = 0_s32
                while right - left - column >= 4
                {
                    let sourcePixel = gradientRow.buffer + cast(u64, column) * 4
                    let source      = Math.Simd.load(sourcePixel)
                    let alpha       = Math.Simd.shuffle(source, ExpandAlpha)
                    let pixel       = targetRow + column * 4
                    Math.Simd.store(pixel, RasterState.blendAlphaBgra8x4(source, Math.Simd.load(pixel), alpha))
                    if let matte = .whiteMatte
                    {
                        let mattePixel = matte + dstOffset + column * 4
                        Math.Simd.store(mattePixel, RasterState.blendAlphaBgra8x4(source, Math.Simd.load(mattePixel), alpha))
                    }

                    column += 4
                }

                for column in column until right - left
                {
                    let sourcePixel = gradientRow.buffer + cast(u64, column) * 4
                    let alpha       = sourcePixel[3]
                    if alpha == 0
                    {
                        continue
                    }

                    let color = Color.fromArgb(alpha, sourcePixel[2], sourcePixel[1], sourcePixel[0])
                    RasterState.blendAlphaBgra8(targetRow + column * 4, color)
                    if let matte = .whiteMatte
                    {
                        RasterState.blendAlphaBgra8(matte + dstOffset + column * 4, color)
                    }
                }
            }

            return true
        }

        for y in top until bottom
        {
            let dstOffset = cast(u64, target.height - y - 1) * cast(u64, target.rowStride) + cast(u64, left) * 4
            let targetRow = target.pixels.storage() + dstOffset
            let paintY    = cast(f32, y) + 0.5 - translationY
            let color     = .sampleGradient(batch, {paint.gradientStart.x, paintY})
            if color.a == 0
            {
                continue
            }

            let source = cast #bit(Math.Simd.U8x16, Math.Simd.splat(color.argb))
            let alpha  = Math.Simd.splat(color.a)
            var column = 0_s32
            while right - left - column >= 4
            {
                let pixel = targetRow + column * 4
                Math.Simd.store(pixel, RasterState.blendAlphaBgra8x4(source, Math.Simd.load(pixel), alpha))
                if let matte = .whiteMatte
                {
                    let mattePixel = matte + dstOffset + column * 4
                    Math.Simd.store(mattePixel, RasterState.blendAlphaBgra8x4(source, Math.Simd.load(mattePixel), alpha))
                }

                column += 4
            }

            for column in column until right - left
            {
                RasterState.blendAlphaBgra8(targetRow + column * 4, color)
                if let matte = .whiteMatte
                {
                    RasterState.blendAlphaBgra8(matte + dstOffset + column * 4, color)
                }
            }
        }

        return true
    }

    // Copies or blends an aligned texture rectangle with direct or nearest-pixel mapping.
    // SVG coverage tiles and window presentation use these mappings.
    mtd tryDrawTextureRect(batch: *const RasterBatch, target: *Image)->bool
    {
        if batch.count != 6 or .program != CpuProgram_Default and .program != CpuProgram_Simple
        {
            return false
        }

        if .contentScale != 1 or not batch.transform.isTranslationOnly()
        {
            return false
        }

        if not .colorMask.r or
           not .colorMask.g or
           not .colorMask.b
        {
            return false
        }

        let copy  = .blendingMode == .Copy and .colorMask.a
        let blend = .blendingMode == .Alpha and not .colorMask.a
        if (not copy and not blend) or .stencilOn or .stencilWrite or .overlapMode or .alphaResolve
        {
            return false
        }

        let source = batch.paintImage
        if not source or
           source == target or
           target.pixelFormat != .BGRA8
        {
            return false
        }

        let rgba = source.pixelFormat == .RGBA8
        let rgb  = source.pixelFormat == .RGB8 or source.pixelFormat == .BGR8
        let gray = source.pixelFormat == .Gray8
        if source.pixelFormat != .BGRA8 and
           not rgba and
           not (copy and (rgb or gray))
        {
            return false
        }

        if blend and source.alphaMode != .Straight
        {
            return false
        }

        let params = ref .paint
        if params.type != .Texture or
           params.interpolationMode != .Pixel or
           params.uvMode != (blend ? .Fill : .FillSubRect)
        {
            return false
        }

        let vertices    = batch.vertices + batch.start
        let topLeft     = Vector2{params.boundRect.x, params.boundRect.y}
        let topRight    = Vector2{params.boundRect.z, params.boundRect.y}
        let bottomRight = Vector2{params.boundRect.z, params.boundRect.w}
        let bottomLeft  = Vector2{params.boundRect.x, params.boundRect.w}
        if vertices[0].pos != topLeft or
           vertices[1].pos != topRight or
           vertices[2].pos != bottomRight or
           vertices[3].pos != topLeft or
           vertices[4].pos != bottomRight or
           vertices[5].pos != bottomLeft
        {
            return false
        }

        let white = Color.fromArgb(Argb.White).argb
        for vertex in Swag.makeSlice(vertices, 6)
        {
            if vertex.color != white or vertex.cov != 1
            {
                return false
            }
        }

        let deviceTopLeft     = batch.transform.transformPoint(topLeft)
        let deviceBottomRight = batch.transform.transformPoint(bottomRight)
        let dstX              = cast(s32, deviceTopLeft.x)
        let dstY              = cast(s32, deviceTopLeft.y)
        let dstRight          = cast(s32, deviceBottomRight.x)
        let dstBottom         = cast(s32, deviceBottomRight.y)
        if cast(f32, dstX) != deviceTopLeft.x or
           cast(f32, dstY) != deviceTopLeft.y or
           cast(f32, dstRight) != deviceBottomRight.x or
           cast(f32, dstBottom) != deviceBottomRight.y
        {
            return false
        }

        let srcX             = blend ? 0 : cast(s32, params.texturePixelBounds.x)
        let srcY             = blend ? 0 : cast(s32, params.texturePixelBounds.y)
        let srcRight         = blend ? source.width : cast(s32, params.texturePixelBounds.z) + 1
        let srcBottom        = blend ? source.height : cast(s32, params.texturePixelBounds.w) + 1
        let sourceBytes: u64 = gray ? 1 : (rgb ? 3 : 4)
        let width            = dstRight - dstX
        let height           = dstBottom - dstY
        let sourceWidth      = srcRight - srcX
        let sourceHeight     = srcBottom - srcY
        let sizeMismatch     = sourceWidth != width or sourceHeight != height
        let scaledCopy       = copy and sizeMismatch
        let scaledBlend      = blend and sizeMismatch
        let scaledSample     = scaledCopy or scaledBlend
        let sourceScaleX     = cast(f32, sourceWidth) / cast(f32, width)
        let sourceScaleY     = cast(f32, sourceHeight) / cast(f32, height)
        if width <= 0 or
           height <= 0 or
           sourceWidth <= 0 or
           sourceHeight <= 0 or
           (not copy and sizeMismatch and not scaledBlend)
        {
            return false
        }

        if srcX < 0 or srcY < 0 or srcRight > source.width or srcBottom > source.height
        {
            return false
        }

        // Keep the aligned blend within the range where interpolated f32 pixel centers
        // also select the same texel, including near the diagonal shared by the triangles.
        if blend and (dstRight > 16384 or dstBottom > 16384)
        {
            return false
        }

        let left   = Math.max(dstX, batch.clipMinX)
        let right  = Math.min(dstRight, batch.clipMaxX + 1)
        let top    = Math.max(dstY, batch.clipMinY)
        let bottom = Math.min(dstBottom, batch.clipMaxY + 1)
        if left >= right or top >= bottom
        {
            return true
        }

        let rowBytes = cast(u64, right - left) * 4
        var localColumns:  [128] s32
        var ownedColumns:  Array!{s32}
        var sourceColumns: [..] s32 = []
        if scaledSample
        {
            let columnCount = cast(u64, right - left)
            if columnCount <= localColumns.count
            {
                sourceColumns = localColumns[until columnCount]
            }
            else
            {
                ownedColumns.resize(columnCount)
                sourceColumns = ownedColumns.toSlice()
            }

            for column in sourceColumns.count
            {
                let destinationX = left + cast(s32, column)
                sourceColumns[column] = Math.clamp(RasterState.nearestTexel(cast(f32, srcX) + (cast(f32, destinationX - dstX) + 0.5) * sourceScaleX), srcX, srcRight - 1)
            }
        }

        for y in top until bottom
        {
            let sourceY   = scaledSample ? Math.clamp(RasterState.nearestTexel(cast(f32, srcY) + (cast(f32, y - dstY) + 0.5) * sourceScaleY), srcY, srcBottom - 1) : srcY + y - dstY
            let sourceX   = scaledSample ? 0 : srcX + left - dstX
            let sourceRow = source.pixels.storage() + cast(u64, (source.height - sourceY - 1)) * cast(u64, source.rowStride) + cast(u64, sourceX) * sourceBytes
            let dstOffset = cast(u64, target.height - y - 1) * cast(u64, target.rowStride) + cast(u64, left) * 4
            let targetRow = target.pixels.storage() + dstOffset
            if copy
            {
                if scaledCopy
                {
                    #static if not Core.BIG_ENDIAN
                    {
                        if source.pixelFormat == .BGRA8 or rgba
                        {
                            var column = 0_s32
                            while right - left - column >= 4
                            {
                                let indices = cast(Math.Simd.U32x4, [
                                    cast(u32, sourceColumns[cast(u64, column)]),
                                    cast(u32, sourceColumns[cast(u64, column + 1)]),
                                    cast(u32, sourceColumns[cast(u64, column + 2)]),
                                    cast(u32, sourceColumns[cast(u64, column + 3)])])
                                let gathered = Math.Simd.gather(cast([*] const s32, sourceRow), indices)
                                var pixels   = cast #bit(Math.Simd.U8x16, gathered)
                                if rgba
                                {
                                    const SwapRedBlue = cast(Math.Simd.U8x16, [2_u8, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15])
                                    pixels = Math.Simd.shuffle(pixels, SwapRedBlue)
                                }

                                Math.Simd.store(targetRow + column * 4, pixels)
                                column += 4
                            }

                            for column in column until right - left
                            {
                                let sourcePixel = sourceRow + cast(u64, sourceColumns[cast(u64, column)]) * 4
                                let targetPixel = targetRow + column * 4
                                if rgba
                                {
                                    targetPixel[0] = sourcePixel[2]
                                    targetPixel[1] = sourcePixel[1]
                                    targetPixel[2] = sourcePixel[0]
                                }
                                else
                                {
                                    targetPixel[0] = sourcePixel[0]
                                    targetPixel[1] = sourcePixel[1]
                                    targetPixel[2] = sourcePixel[2]
                                }

                                targetPixel[3] = sourcePixel[3]
                            }

                            continue
                        }
                    }

                    for column in right - left
                    {
                        let sourceColumn = sourceColumns[cast(u64, column)]
                        let sourcePixel  = sourceRow + cast(u64, sourceColumn) * sourceBytes
                        let targetPixel  = targetRow + cast(u64, column) * 4
                        if source.pixelFormat == .BGRA8
                        {
                            targetPixel[0] = sourcePixel[0]
                            targetPixel[1] = sourcePixel[1]
                            targetPixel[2] = sourcePixel[2]
                            targetPixel[3] = sourcePixel[3]
                        }
                        else if rgba
                        {
                            targetPixel[0] = sourcePixel[2]
                            targetPixel[1] = sourcePixel[1]
                            targetPixel[2] = sourcePixel[0]
                            targetPixel[3] = sourcePixel[3]
                        }
                        else if gray
                        {
                            targetPixel[0] = sourcePixel[0]
                            targetPixel[1] = sourcePixel[0]
                            targetPixel[2] = sourcePixel[0]
                            targetPixel[3] = 255
                        }
                        else if source.pixelFormat == .BGR8
                        {
                            targetPixel[0] = sourcePixel[0]
                            targetPixel[1] = sourcePixel[1]
                            targetPixel[2] = sourcePixel[2]
                            targetPixel[3] = 255
                        }
                        else
                        {
                            targetPixel[0] = sourcePixel[2]
                            targetPixel[1] = sourcePixel[1]
                            targetPixel[2] = sourcePixel[0]
                            targetPixel[3] = 255
                        }
                    }

                    continue
                }

                if rgba
                {
                    var x: s32
                    #static if not Core.BIG_ENDIAN
                    {
                        const SwapRedBlue = cast(Math.Simd.U8x16, [2_u8, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15])
                        while right - left - x >= 4
                        {
                            let pixels = Math.Simd.load(sourceRow + x * 4)
                            Math.Simd.store(targetRow + x * 4, Math.Simd.shuffle(pixels, SwapRedBlue))
                            x += 4
                        }
                    }

                    for column in x until right - left
                    {
                        let sourcePixel = sourceRow + column * 4
                        let targetPixel = targetRow + column * 4
                        targetPixel[0] = sourcePixel[2]
                        targetPixel[1] = sourcePixel[1]
                        targetPixel[2] = sourcePixel[0]
                        targetPixel[3] = sourcePixel[3]
                    }
                }
                else if source.pixelFormat == .BGRA8
                {
                    Memory.copy(targetRow, sourceRow, rowBytes)
                }
                else
                {
                    for column in right - left
                    {
                        let sourcePixel = sourceRow + cast(u64, column) * sourceBytes
                        let targetPixel = targetRow + column * 4
                        if gray
                        {
                            targetPixel[0] = sourcePixel[0]
                            targetPixel[1] = sourcePixel[0]
                            targetPixel[2] = sourcePixel[0]
                        }
                        else if source.pixelFormat == .BGR8
                        {
                            targetPixel[0] = sourcePixel[0]
                            targetPixel[1] = sourcePixel[1]
                            targetPixel[2] = sourcePixel[2]
                        }
                        else
                        {
                            targetPixel[0] = sourcePixel[2]
                            targetPixel[1] = sourcePixel[1]
                            targetPixel[2] = sourcePixel[0]
                        }

                        targetPixel[3] = 255
                    }
                }

                continue
            }

            let sourceBlue = rgba ? 2 : 0
            let sourceRed  = rgba ? 0 : 2
            if scaledBlend
            {
                var column = 0_s32
                while right - left - column >= 4
                {
                    var colors: [16] u8
                    var alphas: [16] u8
                    for lane in 4
                    {
                        let sourceColumn = sourceColumns[cast(u64, column) + lane]
                        let sourcePixel  = sourceRow + cast(u64, sourceColumn) * 4
                        let offset       = lane * 4
                        let alpha        = sourcePixel[3]
                        colors[offset]     = sourcePixel[sourceBlue]
                        colors[offset + 1] = sourcePixel[1]
                        colors[offset + 2] = sourcePixel[sourceRed]
                        colors[offset + 3] = alpha
                        alphas[offset]     = alpha
                        alphas[offset + 1] = alpha
                        alphas[offset + 2] = alpha
                        alphas[offset + 3] = alpha
                    }

                    let sourcePixels = Math.Simd.load(cast([*] const u8, ref colors[0]))
                    let weights      = Math.Simd.load(cast([*] const u8, ref alphas[0]))
                    let targetPixel  = targetRow + column * 4
                    Math.Simd.store(targetPixel, RasterState.blendAlphaBgra8x4(sourcePixels, Math.Simd.load(targetPixel), weights))
                    if let matte = .whiteMatte
                    {
                        let mattePixel = matte + dstOffset + column * 4
                        Math.Simd.store(mattePixel, RasterState.blendAlphaBgra8x4(sourcePixels, Math.Simd.load(mattePixel), weights))
                    }

                    column += 4
                }

                for column in column until right - left
                {
                    let sourcePixel = sourceRow + cast(u64, sourceColumns[cast(u64, column)]) * 4
                    let alpha       = sourcePixel[3]
                    if alpha == 0
                    {
                        continue
                    }

                    let color = Color.fromArgb(alpha, sourcePixel[sourceRed], sourcePixel[1], sourcePixel[sourceBlue])
                    RasterState.blendAlphaBgra8(targetRow + column * 4, color)
                    if let matte = .whiteMatte
                    {
                        RasterState.blendAlphaBgra8(matte + dstOffset + column * 4, color)
                    }
                }

                continue
            }

            var x = 0_s32
            while right - left - x >= 4
            {
                let src     = cast #bit(Math.Simd.U32x4, Math.Simd.load(sourceRow + x * 4))
                let alpha   = src >> 24
                let weights = cast #bit(Math.Simd.U8x16, alpha * 0x0101_0101_u32)
                let bgra    = rgba ? ((src & 0x00FF_0000_u32) >> 16) | (src & 0xFF00_FF00_u32) | ((src & 0xFF_u32) << 16) : src
                let pixel   = targetRow + x * 4
                Math.Simd.store(pixel, RasterState.blendAlphaBgra8x4(cast #bit(Math.Simd.U8x16, bgra), Math.Simd.load(pixel), weights))
                if let matte = .whiteMatte
                {
                    let dst = matte + dstOffset + x * 4
                    Math.Simd.store(dst, RasterState.blendAlphaBgra8x4(cast #bit(Math.Simd.U8x16, bgra), Math.Simd.load(dst), weights))
                }

                x += 4
            }

            for column in x until right - left
            {
                let texel = sourceRow + column * 4
                let alpha = texel[3]
                if alpha
                {
                    let color = Color.fromArgb(alpha, texel[sourceRed], texel[1], texel[sourceBlue])
                    RasterState.blendAlphaBgra8(targetRow + column * 4, color)
                    if let matte = .whiteMatte
                    {
                        RasterState.blendAlphaBgra8(matte + dstOffset + column * 4, color)
                    }
                }
            }
        }

        return true
    }

    // An aligned full-target resolve has one source block per destination pixel. Skip the
    // triangle coverage, interpolated paint coordinates and format dispatch for this case.
    // Other mappings and render states keep the general shader path.
    mtd tryResolveTextureRect(batch: *const RasterBatch, target: *Image)->bool
    {
        if batch.count != 6 or .program != CpuProgram_Resolve or not batch.transform.isIdentity()
        {
            return false
        }

        if .blendingMode != .Copy or
           not .colorMask.r or
           not .colorMask.g or
           not .colorMask.b or
           not .colorMask.a or
           .stencilOn or
           .stencilWrite or
           .scissorOn or
           .overlapMode or
           .alphaResolve
        {
            return false
        }

        let source = batch.paintImage
        if not source or
           source == target or
           source.pixelFormat != .BGRA8 or
           target.pixelFormat != .BGRA8
        {
            return false
        }

        let factor = Math.clamp(.resolveFactor, 1, 8)
        if source.width != target.width * factor or source.height != target.height * factor
        {
            return false
        }

        let params = ref .paint
        let insetX = 0.5_f32 / source.width
        let insetY = 0.5_f32 / source.height
        if params.type != .Texture or
           params.uvMode != .FillSubRect or
           params.boundRect != Vector4{0, 0, cast(f32, target.width), cast(f32, target.height)} or
           params.textureRect != Vector4{insetX, insetY, 1 - insetX, 1 - insetY}
        {
            return false
        }

        let vertices = batch.vertices + batch.start
        let corners  = [Vector2{0, 0}, Vector2{target.width, 0}, Vector2{target.width, target.height},
                        Vector2{0, 0}, Vector2{target.width, target.height}, Vector2{0, target.height}]
        for i in 6 where vertices[i].pos != corners[i] or vertices[i].color != Argb.White
        {
            return false
        }

        resolveTexture(source, target, factor)
        return true
    }

    func resolveTexture(source: *const Image, target: *Image, factor: s32)
    {
        // `rows` starts with the row `firstRow` of the target.
        func resolveRows(source: *const Image, rows: [..] u8, width, factor, firstRow: s32)
        {
            let stride = cast(u64, width) * 4
            var previousTop, previousBottom: u64
            var previousColor: u32
            var hasPrevious:   bool

            // Keep the shader's normalized additions in the same top-to-bottom sample order.
            // Integer averaging changes truncation at byte boundaries, even for opaque mattes.
            for row in cast(s32, rows.count / stride)
            {
                let y = firstRow + row
                let destination = rows.buffer + cast(u64, row) * stride
                for x in width
                {
                    let pixel = destination + cast(u64, x) * 4
                    if factor == 2
                    {
                        // SVG mattes and UI grounds repeat many identical 2x2 blocks. Reuse
                        // their exact resolved bytes, including float rounding and straight-alpha
                        // conversion, instead of normalizing the same four samples again.
                        let sourceOffset = cast(u64, y * 2) * cast(u64, source.rowStride) + cast(u64, x) * 8
                        let bottom       = cast([*] const u64, source.pixels.storage() + sourceOffset)[0]
                        let top          = cast([*] const u64, source.pixels.storage() + sourceOffset + cast(u64, source.rowStride))[0]
                        if hasPrevious and top == previousTop and bottom == previousBottom
                        {
                            cast([*] u32, pixel)[0] = previousColor
                            continue
                        }

                        previousTop    = top
                        previousBottom = bottom
                        hasPrevious    = true
                    }

                    var sum: Math.Simd.F32x4
                    for row in factor
                    {
                        let sourceRow = y * factor + factor - row - 1
                        let pixels    = source.pixels.storage() + cast(u64, sourceRow) * cast(u64, source.rowStride) + cast(u64, x * factor) * 4
                        for column in factor
                        {
                            let pixel = pixels + cast(u64, column) * 4
                            sum += cast(Math.Simd.F32x4, [cast(f32, pixel[0]), cast(f32, pixel[1]), cast(f32, pixel[2]), cast(f32, pixel[3])]) / 255.0
                        }
                    }

                    let alpha = sum[3] / cast(f32, factor * factor)
                    let color = sum[3] <= 0.00001 ? Color.fromArgbF32(alpha, 0, 0, 0) : Color.fromArgbF32(alpha, sum[2] / sum[3], sum[1] / sum[3], sum[0] / sum[3])
                    pixel[0]      = color.b
                    pixel[1]      = color.g
                    pixel[2]      = color.r
                    pixel[3]      = color.a
                    previousColor = cast([*] const u32, pixel)[0]
                }
            }
        }

        // Work scales with source samples, not destination pixels. Bands own disjoint rows;
        // the synchronous join keeps both texture buffers alive until every store completes.
        let sampleCount = cast(u64, source.width) * cast(u64, source.height)
        if sampleCount < CpuBandPixelThreshold or
           target.height <= CpuBandRows or
           Swag.workerCount() <= 1
        {
            resolveRows(source, target.pixels.toSlice(), target.width, factor, 0)
        }
        else
        {
            let width = target.width
            let bands = target.storedBands(CpuBandRows)
            parallel for |source, bands, width, factor| index in bands.count()
            {
                resolveRows(source, bands[index], width, factor, cast(s32, index) * CpuBandRows)
            }
        }
    }

    // A solid, device-aligned rectangle shades one color across its full span. Avoid
    // testing both triangles against their shared diagonal before writing that span.
    mtd tryDrawSolidRect(batch: *const RasterBatch, target: *Image, bounds: PixelBounds)->bool
    {
        if batch.count != 6 or
           not batch.solidPaint or
           (.program != CpuProgram_Default and .program != CpuProgram_Simple) or
           .stencilOn or
           .stencilWrite or
           .overlapMode or
           .alphaResolve or
           .whiteMatte != null
        {
            return false
        }

        if target.pixelFormat != .BGRA8
        {
            return false
        }

        let transform = ref batch.transform
        if transform.m12 or transform.m21 or transform.m11 <= 0 or transform.m22 <= 0
        {
            return false
        }

        let vertices   = batch.vertices + batch.start
        let color      = Color.fromArgb(vertices[0].color)
        let copy       = .blendingMode == .Copy
        let alphaBlend = .blendingMode == .Alpha and
                         .colorMask.r and
                         .colorMask.g and
                         .colorMask.b and
                         not .colorMask.a
        if not copy and not alphaBlend
        {
            return false
        }

        for vertex in Swag.makeSlice(vertices, 6) where vertex.color != color.argb or vertex.cov != 1
        {
            return false
        }

        let first = vertices[0].pos
        let last  = vertices[2].pos
        if vertices[1].pos != Vector2{last.x, first.y} or
           vertices[3].pos != first or
           vertices[4].pos != last or
           vertices[5].pos != Vector2{first.x, last.y}
        {
            return false
        }

        // A near-integral edge stays on the same side of every pixel center.
        func aligned(value: f32, rounded: f32)->bool => Math.abs(rounded) <= 16384 and Math.abs(value - rounded) <= 0.001

        let topLeft     = transform.transformPoint(first)
        let bottomRight = transform.transformPoint(last)
        let left        = Math.round(topLeft.x)
        let top         = Math.round(topLeft.y)
        let right       = Math.round(bottomRight.x)
        let bottom      = Math.round(bottomRight.y)
        if left >= right or
           top >= bottom or
           not aligned(topLeft.x, left) or
           not aligned(topLeft.y, top) or
           not aligned(bottomRight.x, right) or
           not aligned(bottomRight.y, bottom)
        {
            return false
        }

        let minX = Math.max(cast(s32, left), batch.clipMinX)
        let minY = Math.max(cast(s32, top), batch.clipMinY, bounds.minY)
        let maxX = Math.min(cast(s32, right), batch.clipMaxX + 1)
        let maxY = Math.min(cast(s32, bottom), batch.clipMaxY + 1, bounds.maxY + 1)
        if minX >= maxX or minY >= maxY
        {
            return true
        }

        let writeBlue  = .colorMask.b
        let writeGreen = .colorMask.g
        let writeRed   = .colorMask.r
        let writeAlpha = .colorMask.a
        let blue       = writeBlue ? 255_u8 : 0_u8
        let green      = writeGreen ? 255_u8 : 0_u8
        let red        = writeRed ? 255_u8 : 0_u8
        let alpha      = writeAlpha ? 255_u8 : 0_u8
        let mask       = cast(Math.Simd.U8x16, [blue, green, red, alpha, blue, green, red, alpha,
                                                blue, green, red, alpha, blue, green, red, alpha])
        let fill = cast(Math.Simd.U8x16, [color.b, color.g, color.r, color.a, color.b, color.g, color.r, color.a,
                                          color.b, color.g, color.r, color.a, color.b, color.g, color.r, color.a])
        if alphaBlend and color.a == 0
        {
            return true
        }

        let alphaWeights = Math.Simd.splat(color.a)
        let width        = maxX - minX

        // The RGB-only Alpha path shares the triangle kernel's exact byte blend for vectors and scalar tails.
        func drawRows(rows: [..] u8, stride: u64, minX, width: s32, alphaBlend, writeBlue, writeGreen, writeRed, writeAlpha: bool, color: Color, mask, fill, alphaWeights: Math.Simd.U8x16)
        {
            for row in rows.count / stride
            {
                var pixel = rows.buffer + row * stride + cast(u64, minX) * 4
                for width / 4
                {
                    if alphaBlend
                    {
                        Math.Simd.store(pixel, RasterState.blendAlphaBgra8x4(fill, Math.Simd.load(pixel), alphaWeights))
                    }
                    else
                    {
                        Math.Simd.store(pixel, Math.Simd.select(mask, fill, Math.Simd.load(pixel)))
                    }

                    pixel += 16
                }

                for width % 4
                {
                    if alphaBlend
                    {
                        RasterState.blendAlphaBgra8(pixel, color)
                    }
                    else if writeBlue
                    {
                        pixel[0] = color.b
                    }

                    if not alphaBlend and writeGreen
                    {
                        pixel[1] = color.g
                    }

                    if not alphaBlend and writeRed
                    {
                        pixel[2] = color.r
                    }

                    if not alphaBlend and writeAlpha
                    {
                        pixel[3] = color.a
                    }

                    pixel += 4
                }
            }
        }

        let stride     = cast(u64, batch.rowStride)
        let rows       = target.pixels.toSlice()[cast(u64, batch.height - maxY) * stride until cast(u64, batch.height - minY) * stride]
        let pixelCount = cast(u64, width) * cast(u64, maxY - minY)
        if pixelCount >= CpuBandPixelThreshold and maxY - minY > CpuBandRows and Swag.workerCount() > 1
        {
            let bands = Swag.partsOf(rows, CpuBandRows * stride)
            parallel for |bands, stride, minX, width, alphaBlend, writeBlue, writeGreen, writeRed, writeAlpha, color| index in bands.count()
            {
                let blue     = writeBlue ? 255_u8 : 0_u8
                let green    = writeGreen ? 255_u8 : 0_u8
                let red      = writeRed ? 255_u8 : 0_u8
                let alpha    = writeAlpha ? 255_u8 : 0_u8
                let bandMask = cast(Math.Simd.U8x16, [blue, green, red, alpha, blue, green, red, alpha,
                                                      blue, green, red, alpha, blue, green, red, alpha])
                let bandFill = cast(Math.Simd.U8x16, [color.b, color.g, color.r, color.a, color.b, color.g, color.r, color.a,
                                                      color.b, color.g, color.r, color.a, color.b, color.g, color.r, color.a])
                let bandWeights = Math.Simd.splat(color.a)
                drawRows(bands[index],
                         stride,
                         minX,
                         width,
                         alphaBlend,
                         writeBlue,
                         writeGreen,
                         writeRed,
                         writeAlpha,
                         color,
                         bandMask,
                         bandFill,
                         bandWeights)
            }
        }
        else
        {
            drawRows(rows, stride, minX, width, alphaBlend, writeBlue, writeGreen, writeRed, writeAlpha, color, mask, fill, alphaWeights)
        }

        return true
    }

    mtd markStencilDirty(bounds: PixelBounds)
    {
        let stencil = .currentStencil()
        if stencil.dirty.isEmpty()
        {
            stencil.dirty = bounds
        }
        else
        {
            stencil.dirty.minX = Math.min(stencil.dirty.minX, bounds.minX)
            stencil.dirty.minY = Math.min(stencil.dirty.minY, bounds.minY)
            stencil.dirty.maxX = Math.max(stencil.dirty.maxX, bounds.maxX)
            stencil.dirty.maxY = Math.max(stencil.dirty.maxY, bounds.maxY)
        }
    }

    mtd scanBounds(image: *Image, fill: *const ScanFillBatch, transform: *const Transform2)->Rectangle
    {
        let local = Rectangle{fill.low.x, fill.low.y, fill.high.x - fill.low.x, fill.high.y - fill.low.y}
        var area  = transform.transformBounds(local)
        if not Math.isFinite(area.x) or
           not Math.isFinite(area.y) or
           not Math.isFinite(area.right()) or
           not Math.isFinite(area.bottom())
        {
            return {}
        }

        area.intersect({0, 0, cast(f32, image.width), cast(f32, image.height)})
        if .scissorOn
        {
            area.intersect(.scissorRect)
        }

        return area
    }
}

private impl RasterState
{
    func firstScanPoint(contours: *const ScanContours, fill: *const ScanFillBatch)->u64
    {
        return fill.first == 0 ? 0_u64 : contours.ends[fill.first - 1]
    }

    const ScanBandCrossingBudget = 1_048_576_u64

    // Limit live crossing storage even for dense paths spanning the entire surface.
    func scanBandHeight(pointCount: u64)->s32
    {
        return cast(s32, Math.clamp(ScanBandCrossingBudget / (pointCount * VerticalSamples), 1, 256))
    }

    // Device-space points and row bounds shared by the bands of a compound fill.
    struct ScanContourBounds
    {
        low, high: f32
        finite:    bool
        outside:   bool
    }

    struct ProjectedContours
    {
        points: Array!{Vector2}
        bounds: Array!{ScanContourBounds}
    }

    func projectContours(projected: *ProjectedContours, contours: *const ScanContours, fill: *const ScanFillBatch, transform: *const Transform2, first, pointCount: u64, left, right: s32)
    {
        const CoordinateLimit = 1_048_576_f32
        let points = contours.points
        let ends   = contours.ends[fill.first until fill.end]
        let mapped = projected.points.emplaceAddress(cast(u32, pointCount))
        projected.bounds.reserve(ends.count)
        var point = first
        for end in ends
        {
            var bounds = ScanContourBounds{Swag.F32.Max, -Swag.F32.Max, true, false}
            var lowX   = Swag.F32.Max
            var highX  = -Swag.F32.Max
            for index in point until end
            {
                let value = fill.snapToGrid ? snapScanPoint(points[index], transform) : transform.transformPoint(points[index])
                bounds.finite         = bounds.finite and value.isFinite()
                bounds.low            = Math.min(bounds.low, value.y)
                bounds.high           = Math.max(bounds.high, value.y)
                lowX                  = Math.min(lowX, value.x)
                highX                 = Math.max(highX, value.x)
                mapped[index - first] = value
            }

            // At one clip boundary the crossings of a closed contour cancel. Leave a pixel
            // for rounding and retain large coordinates for the ordinary interpolation path.
            bounds.outside = bounds.finite and
                             cast(f32, right) <= CoordinateLimit and
                             lowX >= -CoordinateLimit and
                             highX <= CoordinateLimit and
                             (highX < cast(f32, left) - 1 or lowX > cast(f32, right) + 1)
            projected.bounds.add(bounds)
            point = end
        }
    }

    func indexProjectedContours(projected: *const ProjectedContours, top, bottom, bandHeight: s32, count: u64)->Array!{Array!{u32}}
    {
        var bands: #returntype

        // The index relies on every device band origin being representable as f32.
        if bottom > 16_777_216 or count > 4096
        {
            return bands
        }

        bands.resize(count)
        var references = 0_u64
        let y0         = cast(f64, top)
        let y1         = cast(f64, bottom)
        let limit      = cast(f64, bottom - top - 1)
        let rows       = cast(u64, bandHeight)

        // Keep insertion order within each band and abandon the index for mostly tall contours.
        for ref bounds, index in projected.bounds
        {
            if not bounds.finite
            {
                return {}
            }

            if bounds.outside or bounds.high < y0 or bounds.low > y1
            {
                continue
            }

            let first = cast(u64, Math.clamp(cast(f64, bounds.low) - y0, 0.0_f64, limit)) / rows
            let last  = cast(u64, Math.clamp(cast(f64, bounds.high) - y0, 0.0_f64, limit)) / rows
            references += last - first + 1
            if references > projected.bounds.count * 8
            {
                return {}
            }

            for band in first until last + 1
            {
                bands[band].add(cast(u32, index))
            }
        }

        return bands
    }

    func gatherProjectedRows(scratch: *ScanScratch, contours: *const ScanContours, fill: *const ScanFillBatch, projected: *const ProjectedContours, origin: Vector2, minX, maxX: f32, height, firstRow: s32, indices: maybe *const Array!{u32})->[..] ScanSample
    {
        let crossings = scratch.startRows(height)
        let points    = projected.points.toSlice()
        let ends      = contours.ends[fill.first until fill.end]
        let first     = firstScanPoint(contours, fill)
        let identity  = Transform2.Identity
        if indices
        {
            for contour in deref indices
            {
                let start = contour ? ends[contour - 1] - first : 0_u64
                let end   = ends[contour] - first
                addScanContour(crossings, points[start until end], ref identity, 1, origin, true, maxX, minX, firstRow, fill.snapToGrid)
            }

            return crossings
        }

        var point = 0_u64
        for terminal, index in ends
        {
            let end    = terminal - first
            let bounds = ref projected.bounds[index]

            // Use the same tile-local coordinates the edge collector will subtract.
            if not bounds.outside and
               (not bounds.finite or
                (bounds.high - origin.y >= cast(f32, firstRow) and bounds.low - origin.y <= cast(f32, height)))
            {
                addScanContour(crossings, points[point until end], ref identity, 1, origin, true, maxX, minX, firstRow, fill.snapToGrid)
            }

            point = end
        }

        return crossings
    }

    func gatherScanRows(scratch: *ScanScratch, contours: *const ScanContours, fill: *const ScanFillBatch, transform: *const Transform2, origin: Vector2, minX, maxX: f32, height, firstRow: s32)->[..] ScanSample
    {
        let crossings = scratch.startRows(height)
        let points    = contours.points
        let ends      = contours.ends
        var point     = firstScanPoint(contours, fill)
        for end in ends[fill.first until fill.end]
        {
            addScanContour(crossings, points[point until end], transform, 1, origin, false, maxX, minX, firstRow, fill.snapToGrid)
            point = end
        }

        return crossings
    }

    #[Swag.Inline]
    func scanAlpha4(values: [*] const f32, scale: Math.Simd.F32x4)->Math.Simd.U32x4
    {
        let scaled = Math.Simd.load(values) * scale
        return roundScanAlpha4(scaled)
    }

    mtd const tryDrawStrokeIntervalBand(scratch: *ScanScratch, contours: *const ScanContours, fill: *const ScanFillBatch, planes: *const TargetPlanes, transform: *const Transform2, left, y, width, height, firstRow: s32, minX, maxX: f32)->bool
    {
        let direction = cast(f64, transform.m11) * transform.m22 - cast(f64, transform.m12) * transform.m21
        if direction == 0 or not Math.isFinite(direction)
        {
            return false
        }

        let rows   = scratch.startIntervalRows(height)
        let origin = Vector2{cast(f32, left), cast(f32, y)}
        let points = contours.points
        let ends   = contours.ends[fill.first until fill.end]
        var point  = firstScanPoint(contours, fill)
        for end in ends
        {
            if not addStrokeIntervals(rows, points[point until end], transform, origin, direction > 0, firstRow, minX, maxX)
            {
                return false
            }

            point = end
        }

        let color      = fill.color
        let tint       = cast #bit(Math.Simd.U8x16, Math.Simd.splat(color.argb))
        let alphaScale = Math.Simd.splat(cast(f32, color.a) / VerticalSamples)
        for row in firstRow until height
        {
            let deviceY = y + cast(s32, row)
            let {values: coverage, first: firstX, end: endX} = scratch.resolveIntervals(rows, cast(s32, row), width)
            .drawScanCoverageRow(planes, left, deviceY, color, tint, alphaScale, coverage, firstX, endX)
        }

        return true
    }

    mtd const drawScanFillBand(scratch: *ScanScratch, crossings: [..] ScanSample, planes: *const TargetPlanes, fill: *const ScanFillBatch, left, y, width, height, firstRow: s32)
    {
        let color      = fill.color
        let tint       = cast #bit(Math.Simd.U8x16, Math.Simd.splat(color.argb))
        let alphaScale = Math.Simd.splat(cast(f32, color.a) / VerticalSamples)
        let evenOdd    = fill.rule == .EvenOdd
        for row in firstRow until height
        {
            let deviceY = y + cast(s32, row)
            let {values: coverage, first: firstX, end: endX} = scratch.resolveRow(crossings, cast(s32, row), width, evenOdd, false)
            .drawScanCoverageRow(planes, left, deviceY, color, tint, alphaScale, coverage, firstX, endX)
        }
    }

    #[Swag.Inline]
    mtd const drawScanCoverageRow(planes: *const TargetPlanes, left, deviceY: s32, color: Color, tint: Math.Simd.U8x16, alphaScale: Math.Simd.F32x4, coverage: [*] f32, firstX, endX: u64)
    {
        let maskRow = planes.stencil.count ? planes.stencil.buffer + planes.maskRow(deviceY) + left : null
        if .stencilWrite
        {
            let stencilPixels = unwrap maskRow
            for x in firstX until endX where coverage[x] > 0
            {
                let alpha = coverageAlpha(color.a, coverage[x] / VerticalSamples)
                if .stencilMode == .Set
                {
                    stencilPixels[x] = Math.max(stencilPixels[x], alpha)
                }
                else
                {
                    stencilPixels[x] = cast(u8, (cast(u32, stencilPixels[x]) * (255 - cast(u32, alpha))) / 255)
                }
            }

            return
        }

        let mode = .blendingMode
        if mode.usesAdvancedBlending()
        {
            if planes.layout.pixelFormat == .BGRA8 and
               planes.layout.alphaMode == .Straight and
               .colorMask.r and
               .colorMask.g and
               .colorMask.b and
               not .colorMask.a and
               not .alphaResolve and
               not .overlapPass
            {
                let offset    = planes.pixelRow(deviceY) + cast(u64, left) * 4
                let pixels    = planes.pixels.buffer + offset
                let source    = Math.Vector3{cast(f32, color.r) / 255.0, cast(f32, color.g) / 255.0, cast(f32, color.b) / 255.0}
                var column    = firstX
                let separated = mode.isSeparable()
                if not Core.BIG_ENDIAN and (not separated or (mode != .SoftLight and mode != .Exclusion))
                {
                    let rgb = Math.Simd.splat(color.argb & 0x00FF_FFFF)
                    while endX - column >= 4
                    {
                        let area     = coverage[column]
                        let target   = pixels + column * 4
                        let backdrop = cast([*] const u32, target)[0]
                        if Math.Simd.allTrue(Math.Simd.load(coverage + column) == Math.Simd.splat(area)) and
                           (not maskRow or cast([*] const u32, maskRow + column)[0] == cast(u32, maskRow[column]) * 0x0101_0101_u32) and
                           Math.Simd.allTrue(cast #bit(Math.Simd.U32x4, Math.Simd.load(target)) == Math.Simd.splat(backdrop))
                        {
                            var inkAlpha = coverageAlpha(color.a, area / VerticalSamples)
                            if maskRow
                            {
                                inkAlpha = cast(u8, (cast(u32, inkAlpha) * maskRow[column]) / 255)
                            }

                            if inkAlpha
                            {
                                let bg      = Math.Vector3{cast(f32, target[2]) / 255.0, cast(f32, target[1]) / 255.0, cast(f32, target[0]) / 255.0}
                                let weight  = cast(f32, inkAlpha) / 255.0
                                let output  = blendRgb(source, bg, mode) * weight + bg * (1.0 - weight)
                                let pixel   = Color.fromArgbF32(0, output.x, output.y, output.z)
                                let uniform = (backdrop & 0xFF00_0000_u32) | (pixel.argb & 0x00FF_FFFF_u32)
                                Math.Simd.store(target, cast #bit(Math.Simd.U8x16, Math.Simd.splat(uniform)))
                            }

                            column += 4
                            continue
                        }

                        var alpha = scanAlpha4(coverage + column, alphaScale)
                        if maskRow
                        {
                            let clip = cast(Math.Simd.U32x4, [cast(u32, maskRow[column]), cast(u32, maskRow[column + 1]),
                                                              cast(u32, maskRow[column + 2]), cast(u32, maskRow[column + 3])])
                            let product = alpha * clip + 1_u32
                            alpha = (product + (product >> 8)) >> 8
                        }

                        let ink = cast #bit(Math.Simd.U8x16, rgb | (alpha << 24))
                        if separated
                        {
                            blendSeparableBgra8x4(pixels + column * 4, ink, mode, true)
                        }
                        else
                        {
                            blendHslBgra8x4(pixels + column * 4, ink, mode, true)
                        }

                        column += 4
                    }
                }

                let startColumn = column
                for column in startColumn until endX where coverage[column] > 0
                {
                    var alpha = coverageAlpha(color.a, coverage[column] / VerticalSamples)
                    if maskRow
                    {
                        alpha = cast(u8, (cast(u32, alpha) * maskRow[column]) / 255)
                    }

                    if not alpha
                    {
                        continue
                    }

                    let target   = pixels + column * 4
                    let backdrop = Math.Vector3{cast(f32, target[2]) / 255.0, cast(f32, target[1]) / 255.0, cast(f32, target[0]) / 255.0}
                    let weight   = cast(f32, alpha) / 255.0
                    let result   = blendRgb(source, backdrop, mode) * weight + backdrop * (1.0 - weight)
                    let ink      = Color.fromArgbF32(0, result.x, result.y, result.z)
                    target[0] = ink.b
                    target[1] = ink.g
                    target[2] = ink.r
                }

                return
            }

            for column in firstX until endX where coverage[column] > 0
            {
                var ink = color
                ink.a = coverageAlpha(color.a, coverage[column] / VerticalSamples)
                if maskRow
                {
                    ink.a = cast(u8, (cast(u32, ink.a) * maskRow[column]) / 255)
                }

                .blendPixel(planes, left + cast(s32, column), deviceY, ink)
            }

            return
        }

        let dstOffset = planes.pixelRow(deviceY) + cast(u64, left) * 4
        let dst       = planes.pixels.buffer + dstOffset
        var x         = firstX
        while endX - x >= 4
        {
            var weight = scanAlpha4(coverage + x, alphaScale)
            if maskRow
            {
                let clip = cast(Math.Simd.U32x4, [cast(u32, maskRow[x]), cast(u32, maskRow[x + 1]),
                                                  cast(u32, maskRow[x + 2]), cast(u32, maskRow[x + 3])])
                let product = weight * clip + 1_u32
                weight = (product + (product >> 8)) >> 8
            }

            let weights = cast #bit(Math.Simd.U8x16, weight * 0x0101_0101_u32)
            let target  = dst + x * 4
            Math.Simd.store(target, blendAlphaBgra8x4(tint, Math.Simd.load(target), weights))
            if planes.matte.count
            {
                let white = planes.matte.buffer + dstOffset + x * 4
                Math.Simd.store(white, blendAlphaBgra8x4(tint, Math.Simd.load(white), weights))
            }

            x += 4
        }

        for column in x until endX where coverage[column] > 0
        {
            var ink = color
            ink.a = coverageAlpha(color.a, coverage[column] / VerticalSamples)
            if maskRow
            {
                ink.a = cast(u8, (cast(u32, ink.a) * maskRow[column]) / 255)
            }

            if not ink.a
            {
                continue
            }

            blendAlphaBgra8(dst + column * 4, ink)
            if planes.matte.count
            {
                blendAlphaBgra8(planes.matte.buffer + dstOffset + column * 4, ink)
            }
        }
    }

    mtd const rasterScanFill(scratch: *ScanScratch, areaScratch: *AreaScratch, contours: *const ScanContours, fill: *const ScanFillBatch, planes: *const TargetPlanes, transform: *const Transform2, area: Rectangle, stencilDirty: PixelBounds, startRow, endRow: s32, allowParallel: bool)
    {
        // Each row range keeps the same origin and sample grid as the full fill.
        let left          = cast(s32, Math.floor(area.x))
        let top           = cast(s32, Math.floor(area.y))
        let right         = cast(s32, Math.ceil(area.right()))
        let bottom        = cast(s32, Math.ceil(area.bottom()))
        let width         = right - left
        let firstPoint    = firstScanPoint(contours, fill)
        let pointCount    = contours.ends[fill.end - 1] - firstPoint
        let bandHeight    = scanBandHeight(pointCount)
        var visibleLeft   = left
        var visibleRight  = right
        var visibleTop    = Math.max(top, startRow)
        var visibleBottom = Math.min(bottom, endRow)
        if .stencilOn and (not .stencilWrite or .stencilMode == .Clear)
        {
            if stencilDirty.isEmpty() or stencilDirty.maxX < left or stencilDirty.minX >= right
            {
                return
            }

            // Keep a whole pixel representable at either end of the coverage interval.
            if width <= 16_777_216
            {
                visibleLeft  = Math.max(left, stencilDirty.minX)
                visibleRight = Math.min(right, stencilDirty.maxX + 1)
            }

            visibleTop    = Math.max(visibleTop, stencilDirty.minY)
            visibleBottom = Math.min(visibleBottom, stencilDirty.maxY + 1)
        }

        if visibleTop >= visibleBottom
        {
            return
        }

        if not fill.snapToGrid and
           fill.end == fill.first + 1 and
           pointCount >= 3 and
           pointCount <= 32 and
           (cast(u64, width) + cast(u64, bottom - top)) * pointCount <= ScanBandCrossingBudget and
           not .stencilWrite
        {
            var local: [32] Vector2
            let source = contours.points.buffer + firstPoint
            let origin = Vector2{cast(f32, left), cast(f32, top)}
            for i in pointCount
            {
                local[i] = transform.transformPoint(source[i]) - origin
            }

            let final  = local[0] == local[pointCount - 1] ? pointCount - 1 : pointCount
            let points = local[until final]
            if final >= 3 and isSimpleAreaContour(points)
            {
                areaScratch.rasterize(points, width, visibleBottom - top, visibleTop - top)
                let color      = fill.color
                let tint       = cast #bit(Math.Simd.U8x16, Math.Simd.splat(color.argb))
                let alphaScale = Math.Simd.splat(cast(f32, color.a) / VerticalSamples)
                for deviceY in visibleTop until visibleBottom
                {
                    let {values: coverage, first: lo, end: hi} = areaScratch.resolve(deviceY - top, width)
                    .drawScanCoverageRow(planes, left, deviceY, color, tint, alphaScale, coverage, lo, hi)
                }

                return
            }
        }

        // Keep the original subrow origin in the first band touching the stencil.
        let firstBand = top + (visibleTop - top) / bandHeight * bandHeight
        let bandCount = cast(u64, (visibleBottom - firstBand - 1) / bandHeight + 1)

        // Clamp crossings to the stencil in the original tile-local coordinates.
        let minX = cast(f32, visibleLeft - left)
        let maxX = cast(f32, visibleRight - left)

        var projected: ProjectedContours

        // Keep the device-point cache within the same order as a band's crossing storage.
        if fill.end - fill.first >= 128 and
           pointCount <= ScanBandCrossingBudget and
           visibleBottom - firstBand > bandHeight * 2
        {
            projectContours(ref projected, contours, fill, transform, firstPoint, pointCount, visibleLeft, visibleRight)
        }

        let indexed = projected.bounds.count ? indexProjectedContours(ref projected, firstBand, visibleBottom, bandHeight, bandCount) : {}
        if allowParallel and projected.bounds.count and Swag.workerCount() > 1
        {
            // Each worker holds one band's crossings. Bound their total on machines with many workers.
            let bandCapacity = pointCount * VerticalSamples * cast(u64, bandHeight)
            let scratchJobs  = Math.max(1_u64, 4 * ScanBandCrossingBudget / bandCapacity)
            let jobs         = Math.min(bandCount, cast(u64, Swag.workerCount()), scratchJobs)
            if jobs > 1
            {
                // Without a limit on the crossings, more parts than workers balance the localized contours. A part keeps its storage
                // from one of its bands to the next.
                let shares = scratchJobs > jobs ? Math.min(bandCount, jobs * 4) : jobs
                let share  = cast(s32, (bandCount - 1) / shares + 1)
                let work   = ScanWork{
                    state: me, contours: contours, fill: fill, projected: ref projected, indexed: indexed.toSlice(),
                    left: left, top: firstBand, visibleTop: visibleTop, width: width, minX: minX, maxX: maxX, height: bandHeight}

                // A tile row belongs to one worker, and this join keeps fills in submission order.
                planes.drawBands(ref work, {minX: 0, minY: firstBand, maxX: 0, maxY: visibleBottom - 1}, share * bandHeight)
                return
            }
        }

        for band in bandCount
        {
            let y        = firstBand + cast(s32, band) * bandHeight
            let height   = Math.min(bandHeight, visibleBottom - y)
            let firstRow = Math.max(0, visibleTop - y)
            let origin   = Vector2{cast(f32, left), cast(f32, y)}
            if fill.stroke and
               not fill.snapToGrid and
               fill.end - fill.first >= 8 and
               not projected.bounds.count and
               not .stencilWrite and
               .tryDrawStrokeIntervalBand(scratch, contours, fill, planes, transform, left, y, width, height, firstRow, minX, maxX)
            {
                continue
            }

            let indices   = indexed.count ? ref indexed[band] : null
            let crossings = projected.bounds.count ? gatherProjectedRows(scratch, contours, fill, ref projected, origin, minX, maxX, height, firstRow, indices) :
                            gatherScanRows(scratch, contours, fill, transform, origin, minX, maxX, height, firstRow)

            .drawScanFillBand(scratch, crossings, planes, fill, left, y, width, height, firstRow)
        }
    }

    // What the bands of one scan fill read.
    struct ScanWork
    {
        state:      *const RasterState
        contours:   *const ScanContours
        fill:       *const ScanFillBatch
        projected:  *const ProjectedContours
        indexed:    [..] const Array!{u32}     // Contours of each band, or nothing when each band looks at all of them
        left:       s32
        top:        s32     // First row of the first band, above `visibleTop` when this one starts inside
        visibleTop: s32
        width:      s32
        minX, maxX: f32
        height:     s32     // Rows of a band
    }

    impl ScanWork
    {
        // Draws a few bands of the fill, which share their storage.
        mtd const drawBand(planes: *const TargetPlanes, first: s32)
        {
            var scratch: ScanScratch
            for var y = first; y <= planes.last; y += .height
            {
                let height    = Math.min(.height, planes.last + 1 - y)
                let firstRow  = Math.max(0, .visibleTop - y)
                let origin    = Vector2{cast(f32, .left), cast(f32, y)}
                let indices   = .indexed.count ? ref .indexed[(y - .top) / .height] : null
                let crossings = gatherProjectedRows(ref scratch, .contours, .fill, .projected, origin, .minX, .maxX, height, firstRow, indices)
                .state.drawScanFillBand(ref scratch, crossings, planes, .fill, .left, y, .width, height, firstRow)
            }
        }
    }
}

private impl RenderCpu
{
    mtd drawScanFill(painter: *Painter, fill: *const ScanFillBatch)
    {
        let image = .currentImage()
        if not image
        {
            return
        }

        let transform = .deviceTransform()
        let area      = .scanBounds(image, fill, ref transform)
        if not area.isEmpty()
        {
            .markScanFill(area)
            let contours = ScanContours{points: painter.scanPoints.toSlice(), ends: painter.scanContourEnds.toSlice()}
            let planes   = .targetPlanes(image)
            .rasterScanFill(ref .scanScratch, ref .areaScratch, ref contours, fill, ref planes, ref transform, area, .stencilBounds(), 0, image.height, true)
        }
    }

    // Adds the pixels of a fill to the ones that the clipping coverage has, when the fill adds some.
    mtd markScanFill(area: Rectangle)
    {
        if .stencilWrite and .stencilMode == .Set
        {
            .markStencilDirty({cast(s32, Math.floor(area.x)), cast(s32, Math.floor(area.y)),
                               cast(s32, Math.ceil(area.right())) - 1, cast(s32, Math.ceil(area.bottom())) - 1})
        }
    }

    // Returns the pixels that can have a clipping coverage, for a fill that tests or clears it.
    mtd stencilBounds()->PixelBounds => .stencilOn ? .currentStencil().dirty : PixelBounds.Empty

    // Short or custom stop lists still use their authored order.
    func orderedStops(stops: [..] const GradientStop)->bool
    {
        if stops.count < 24 or not Math.isFinite(stops[0].offset)
        {
            return false
        }

        for index in 1 until stops.count
        {
            let offset = stops[index].offset
            if not Math.isFinite(offset) or offset < stops[index - 1].offset
            {
                return false
            }
        }

        return true
    }

    struct GradientWork
    {
        batch:  RasterBatch
        bounds: PixelBounds
    }

    // What the bands of a series of gradient draws read.
    struct GradientGroup
    {
        state: *const RasterState
        plans: [..] const GradientWork
    }

    impl GradientGroup
    {
        mtd const drawBand(planes: *const TargetPlanes, first: s32)
        {
            for ref drawing in .plans where drawing.bounds.maxY >= first and drawing.bounds.minY <= planes.last
            {
                .state.drawTriangleRange(ref drawing.batch, planes, first, planes.last)
            }
        }
    }

    // Consecutive gradient bindings and draws share one raster state. Each band
    // keeps their painter order and owns its target and matte rows.
    mtd tryDrawGradientGroup(painter: *Painter, commands: [..] const Command, first, available: u64)->u64
    {
        if available < 2 or
           .stencilOn or
           .stencilWrite or
           .overlapMode or
           .overlapPass or
           .alphaResolve or
           .program != CpuProgram_Default and
           .program != CpuProgram_Simple or
           .blendingMode != .Alpha or
           not (.colorMask.r and .colorMask.g and .colorMask.b) or
           .colorMask.a
        {
            return 0
        }

        let image = .currentImage()
        if not image or image.pixelFormat != .BGRA8
        {
            return 0
        }

        const MinPairs = 32
        const MaxPairs = 1024
        let limit = Math.min(commands.count, first + 2 * MaxPairs)
        var end   = first
        while end + 1 < limit
        {
            let binding = ref commands[end]
            let draw    = ref commands[end + 1]
            if not (binding.op is .BindTexture0) or not (draw.op is .DrawTriangles)
            {
                break
            }

            let type = binding.texture0.type
            if type != .LinearGradient and type != .RadialGradient and type != .SweepGradient
            {
                break
            }

            end += 2
        }

        if end - first < 2 * MinPairs
        {
            return 0
        }

        let transform = .deviceTransform()
        var plans: Array!{GradientWork}
        plans.reserve((end - first) / 2)
        var top   = image.height
        var bottom: s32
        var index = first
        while index < end
        {
            let binding = ref commands[index]
            let draw    = ref commands[index + 1]
            Swag.assert(binding.op is .BindTexture0)
            Swag.assert(draw.op is .DrawTriangles)
            let brush     = ref binding.texture0
            let triangles = ref draw.drawTriangles
            let bounds    = .triangleRangeBounds(image, painter, triangles, transform)
            if triangles.count >= 3 and not bounds.isEmpty()
            {
                var batch: RasterBatch
                .setupBatch(ref batch, image, painter, triangles, transform, brush)
                plans.emplaceAddress()[0] = {batch, bounds}
                top    = Math.min(top, bounds.minY)
                bottom = Math.max(bottom, bounds.maxY + 1)
            }

            index += 2
        }

        if plans.count
        {
            let bandRows = Math.max(16, (bottom - top - 1) / cast(s32, Math.min(available, 8_u64) * 4) + 1)
            let group    = GradientGroup{state: ref .raster, plans: plans.toSlice()}
            .targetPlanes(image).drawBands(ref group, {minX: 0, minY: top, maxX: 0, maxY: bottom - 1}, bandRows)
        }

        // The next command still sees the last brush bound by the group.
        .executeCommand(painter, ref commands[end - 2], end - 2)
        return end
    }

    struct OverlapWork
    {
        start, count: u32
        bounds:       PixelBounds
        color:        Color
    }

    // What the bands of a series of overlapping draws read.
    struct OverlapGroup
    {
        state: *const RasterState
        batch: *const RasterBatch
        draws: [..] const OverlapWork
    }

    impl OverlapGroup
    {
        mtd const drawBand(planes: *const TargetPlanes, first: s32)
        {
            var local = deref .batch
            for ref drawing in .draws where drawing.bounds.maxY >= first and drawing.bounds.minY <= planes.last
            {
                var bounds = drawing.bounds
                bounds.minY = Math.max(bounds.minY, first)
                bounds.maxY = Math.min(bounds.maxY, planes.last)
                local.start = drawing.start
                local.count = drawing.count

                RasterState.clearScratchRows(planes.coverage.buffer, local.width, planes.last, bounds)
                for row in bounds.minY until bounds.maxY + 1
                {
                    planes.spans[cast(u64, planes.last - row)] = {}
                }

                RasterState.clearAlpha(planes, bounds)
                .state.drawTriangleRange(ref local, planes, bounds.minY, bounds.maxY)
                RasterState.compositeSolidOverlap(planes, bounds, drawing.color)
            }
        }
    }

    // Replays a series of solid overlap draws in row bands. Each band applies the draws in
    // submission order to its own pixels, including the shared alpha and row scratch planes.
    mtd tryDrawOverlapGroup(painter: *Painter, commands: [..] const Command, available: u64)->bool
    {
        if .overlapMode or
           .overlapPass or
           .alphaResolve or
           .stencilWrite or
           .blendingMode != .Alpha or
           (.program != CpuProgram_Default and .program != CpuProgram_Simple) or
           (.paintOn and .paint.type != .SolidColor) or
           not (.colorMask.r and .colorMask.g and .colorMask.b) or
           .colorMask.a
        {
            return false
        }

        let image = .currentImage()
        if not image or image.pixelFormat != .BGRA8 or image.alphaMode != .Straight
        {
            return false
        }

        let transform = .deviceTransform()
        var batch: RasterBatch
        let firstDraw = ref commands[1]
        Swag.assert(firstDraw.op is .DrawTriangles)
        .setupBatch(ref batch, image, painter, ref firstDraw.drawTriangles, transform)
        var work: Array!{OverlapWork}
        work.reserve(commands.count / 3)
        var top    = image.height
        var bottom = 0_s32
        for var at = 1_u64; at < commands.count; at += 3
        {
            let draw = ref commands[at]
            Swag.assert(draw.op is .DrawTriangles)
            let triangles = ref draw.drawTriangles
            if triangles.count < 3
            {
                continue
            }

            let bounds = .triangleRangeBounds(image, painter, triangles, transform)
            if bounds.isEmpty()
            {
                continue
            }

            batch.start = triangles.start
            batch.count = triangles.count
            let solid = .solidOverlapColor(ref batch)
            if not solid.valid
            {
                return false
            }

            work.add({triangles.start, triangles.count, bounds, solid.color})
            top    = Math.min(top, bounds.minY)
            bottom = Math.max(bottom, bounds.maxY + 1)
        }

        if not work.count
        {
            return true
        }

        if bottom - top < 32
        {
            return false
        }

        let bands      = Math.min(available, 8_u64)
        let bandRows   = (bottom - top - 1) / cast(s32, bands) + 1
        let pixelCount = cast(u64, image.width) * cast(u64, image.height)
        if .overlapAlpha.count != pixelCount
        {
            .overlapAlpha.resize(pixelCount)
        }

        .overlapRows.resize(cast(u64, image.height))

        .overlapMode = true
        .overlapPass = 1
        defer
        {
            .overlapPass = 0
            .overlapMode = false
        }

        var planes = .targetPlanes(image)
        planes.coverage = .overlapAlpha.toSlice()
        planes.spans    = .overlapRows.toSlice()

        let group = OverlapGroup{state: ref .raster, batch: ref batch, draws: work.toSlice()}
        planes.drawBands(ref group, {minX: 0, minY: top, maxX: 0, maxY: bottom - 1}, bandRows)
        return true
    }

    struct ScanFillWork
    {
        fill:        *const ScanFillBatch
        area:        Rectangle
        top, bottom: s32
    }

    // What the bands of a series of scan fills read.
    struct ScanGroup
    {
        state:        *const RasterState
        contours:     *const ScanContours
        transform:    *const Transform2
        fills:        [..] const ScanFillWork
        bands:        [..] const Array!{u32}     // Fills of each band, in their order
        top:          s32
        height:       s32     // Rows of a band
        stencilDirty: PixelBounds
    }

    impl ScanGroup
    {
        mtd const drawBand(planes: *const TargetPlanes, first: s32)
        {
            var scratch:     ScanScratch
            var areaScratch: AreaScratch
            for at in .bands[(first - .top) / .height]
            {
                let item = ref .fills[at]
                .state.rasterScanFill(ref scratch, ref areaScratch, .contours, item.fill, planes, .transform, item.area, .stencilDirty, first, planes.last + 1, false)
            }
        }
    }

    mtd tryDrawScanGroup(painter: *Painter, commands: [..] const Command, available: u64)->bool
    {
        let image = .currentImage()
        if not image
        {
            return true
        }

        let transform = .deviceTransform()
        const MaxBands = 8
        let regularWorkers = Math.min(available, commands.count / 128, cast(u64, MaxBands))
        let shortWorkers   = available >= 4 ? Math.min(commands.count / 32, 4_u64) : 0_u64
        let measureArea    = shortWorkers > regularWorkers
        if regularWorkers < 2 and not measureArea
        {
            return false
        }

        var work: Array!{ScanFillWork}
        work.reserve(commands.count)
        var top = image.height
        var bottom:  s32
        var surface: f64
        for ref cmd in commands
        {
            if not (cmd.op is .DrawScanFill)
            {
                return false
            }

            let fill = ref cmd.scanFill
            let area = .scanBounds(image, fill, ref transform)
            if area.isEmpty()
            {
                continue
            }

            let first = cast(s32, Math.floor(area.y))
            let last  = cast(s32, Math.ceil(area.bottom()))
            .markScanFill(area)
            work.add({fill, area, first, last})
            top    = Math.min(top, first)
            bottom = Math.max(bottom, last)
            if measureArea
            {
                surface += cast(f64, area.width) * area.height
            }
        }

        if not work.count
        {
            return true
        }

        let workers = measureArea and surface >= 64 * 1024 ? shortWorkers : regularWorkers
        if bottom - top < 32 or workers < 2
        {
            return false
        }

        let bandHeight = (bottom - top - 1) / cast(s32, workers) + 1
        let bandCount  = cast(u64, (bottom - top - 1) / bandHeight + 1)
        var bands: [MaxBands] Array!{u32}
        var references = 0_u64
        for ref item, index in work
        {
            let first = (item.top - top) / bandHeight
            let last  = (item.bottom - top - 1) / bandHeight
            references += cast(u64, last - first + 1)
            if references > work.count * 4
            {
                return false
            }

            for band in first to last
            {
                bands[band].add(cast(u32, index))
            }
        }

        // Each row job follows the original compositing order for the surface it owns.
        let contours = ScanContours{points: painter.scanPoints.toSlice(), ends: painter.scanContourEnds.toSlice()}
        let group    = ScanGroup{
            state: ref .raster, contours: ref contours, transform: ref transform, fills: work.toSlice(), bands: bands[until bandCount],
            top: top, height: bandHeight, stencilDirty: .stencilBounds()}
        .targetPlanes(image).drawBands(ref group, {minX: 0, minY: top, maxX: 0, maxY: bottom - 1}, bandHeight)
        return true
    }

    mtd drawScanClip(painter: *Painter, first, end: u64)
    {
        let image = .currentImage()
        if not image
        {
            return
        }

        let shapes    = painter.scanClipShapes.toSlice()[first until end]
        let transform = .deviceTransform()
        var area      = .scanBounds(image, ref shapes[0], ref transform)
        for ref shape, index in shapes
        {
            if shape.first == shape.end
            {
                return
            }

            if index
            {
                area.intersect(.scanBounds(image, shape, ref transform))
            }

            if area.isEmpty()
            {
                return
            }
        }

        let left       = cast(s32, Math.floor(area.x))
        let top        = cast(s32, Math.floor(area.y))
        let right      = cast(s32, Math.ceil(area.right()))
        let bottom     = cast(s32, Math.ceil(area.bottom()))
        let width      = right - left
        let contours   = ScanContours{points: painter.scanPoints.toSlice(), ends: painter.scanContourEnds.toSlice()}
        let points     = contours.ends[shapes[shapes.count - 1].end - 1] - RasterState.firstScanPoint(ref contours, ref shapes[0])
        let bandHeight = RasterState.scanBandHeight(points)
        let stencil    = .currentStencil().pixels.storage()
        let alphaScale = Math.Simd.splat(255.0_f32 / VerticalSamples)
        const Pack = cast(Math.Simd.U8x16, [0_u8, 4, 8, 12, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
        .markStencilDirty({left, top, right - 1, bottom - 1})

        // Intersect subrow intervals before resolving fractional coverage. Two shapes can
        // touch the same pixel without sharing any part of it.
        for var y = top; y < bottom; y += bandHeight
        {
            let height      = Math.min(bandHeight, bottom - y)
            let origin      = Vector2{cast(f32, left), cast(f32, y)}
            let sampleCount = cast(u64, height) * VerticalSamples
            .scanClip.startBand(sampleCount)
            var covered = true
            for ref shape, index in shapes
            {
                let crossings = RasterState.gatherScanRows(ref .scanScratch, ref contours, shape, ref transform, origin, 0, cast(f32, width), height, 0)
                covered = .scanClip.intersect(ref .scanScratch, crossings, shape.rule == .EvenOdd, index == 0)
                if not covered
                {
                    break
                }
            }

            if not covered
            {
                continue
            }

            let rows = .scanClip.rows.toSlice()[0 until sampleCount]
            for row in height
            {
                let {values, first: startX, end: endX} = .scanScratch.resolveRow(rows, cast(s32, row), width, false, false, sortedRows: true)
                let dst = stencil + cast(u64, image.height - 1 - y - row) * cast(u64, image.width) + left
                var x   = startX
                while endX - x >= 4
                {
                    let alpha = cast #bit(Math.Simd.U8x16, RasterState.scanAlpha4(values + x, alphaScale))
                    Math.Simd.storeLow4(dst + x, Math.Simd.shuffle(alpha, Pack))
                    x += 4
                }

                for column in x until endX
                {
                    dst[column] = RasterState.coverageAlpha(255, values[column] / VerticalSamples)
                }
            }
        }
    }

    mtd drawTriangles(painter: *Painter, triangles: *const TriangleBatch)
    {
        let image = .currentImage()
        if not image or triangles.count < 3
        {
            return
        }

        // A direct serial draw clips each triangle anyway. A range-wide walk is only needed
        // for scissored ranges, parallel bands, or passes that act on the range as a whole.
        let needsRange = .scissorOn or
                         .stencilWrite or
                         .overlapMode or
                         .program == CpuProgram_Backdrop or
                         cast(u64, image.width) * cast(u64, image.height) >= CpuGradientBandPixelThreshold and
                         image.height > CpuBandRows and
                         Swag.workerCount() > 1
        let transform = .deviceTransform()
        let bounds    = needsRange ? .triangleRangeBounds(image, painter, triangles, transform) :
                        PixelBounds{minX: 0, minY: 0, maxX: image.width - 1, maxY: image.height - 1}
        if bounds.isEmpty()
        {
            return
        }

        if .stencilWrite and .stencilMode == .Set
        {
            .markStencilDirty(bounds)
        }

        var batch: RasterBatch
        .setupBatch(ref batch, image, painter, triangles, transform)
        if .tryDrawSolidRect(ref batch, image, bounds) or
           .tryDrawHorizontalGradientRect(ref batch, image) or
           .tryDrawTextureRect(ref batch, image) or
           .tryResolveTextureRect(ref batch, image)
        {
            return
        }

        // Both the Gaussian weights and the normalized tap offsets are constant over the draw.
        var blurTaps:    Array!{BlurTap}
        var blurWeights: Array!{f32}
        if .program == CpuProgram_Blur and batch.paintImage
        {
            let radius = Math.max(.blurRadius, 0.0)
            if radius > 0.000001
            {
                let rr       = radius * radius
                let w0       = 0.5135 / Math.pow(radius, 0.96)
                let axisSize = .blurAxis == 0 ? batch.paintImage.width : batch.paintImage.height
                var offset   = -radius
                while offset <= radius
                {
                    blurTaps.add({offset / axisSize, w0 * Math.exp((-offset * offset) / (2.0 * rr))})
                    offset += 1.0
                }

                batch.blurTaps     = blurTaps.storage()
                batch.blurTapCount = blurTaps.count
            }
        }

        if .program == CpuProgram_Backdrop and .backdropPass.mode < 2
        {
            let radius = .backdropPass.radius
            let reach  = cast(s32, Math.ceil(radius))
            let sigma  = Math.max(radius / 3, 0.001)
            var total  = 0.0_f32
            for var offset = -reach; offset <= reach; offset += 1
            {
                let weight = Math.exp(-cast(f32, offset * offset) / (2 * sigma * sigma))
                blurWeights.add(weight)
                total += weight
            }

            for ref weight in blurWeights
            {
                deref weight /= total
            }

            batch.blurWeights     = blurWeights.storage()
            batch.blurWeightCount = blurWeights.count
        }

        var planes = .targetPlanes(image)
        if not .overlapMode or .alphaResolve
        {
            if not .rasterizeCachedBackdrop(ref batch, image, bounds)
            {
                .rasterizeRange(ref batch, ref planes, bounds)
            }

            return
        }

        // Both overlap passes only ever reach the pixels the range covers, so the scratch
        // planes are reset over those bounds instead of over the whole target.
        let pixelCount = cast(u64, image.width) * cast(u64, image.height)
        if .overlapAlpha.count != pixelCount
        {
            .overlapAlpha.resize(pixelCount)
        }

        planes.coverage = .overlapAlpha.toSlice()
        RasterState.clearScratchRows(.overlapAlpha.storage(), image.width, planes.last, bounds)
        var solid         = .solidOverlapColor(ref batch)
        let preserveAlpha = .compositeTargetAlpha and .colorMask.a
        if preserveAlpha
        {
            // The fast path leaves scratch alpha at zero. The full-color pass
            // instead uses overlapAlpha and overlapWritten, keeping the target's coverage.
            solid.valid = false
        }

        if solid.valid
        {
            .overlapRows.resize(cast(u64, image.height))
            for y in bounds.minY until bounds.maxY + 1
            {
                .overlapRows[planes.last - y] = {}
            }

            planes.spans = .overlapRows.toSlice()
        }

        // RGB-only draws can leave scratch in alpha. When the caller writes RGBA,
        // the CPU scratch arrays let the new stroke composite over the existing coverage.
        if not preserveAlpha
        {
            RasterState.clearAlpha(ref planes, bounds)
        }

        .overlapPass = 1
        .rasterizeRange(ref batch, ref planes, bounds)
        if solid.valid
        {
            RasterState.compositeSolidOverlap(ref planes, bounds, solid.color)
        }
        else
        {
            if .overlapWritten.count != pixelCount
            {
                .overlapWritten.resize(pixelCount)
            }

            planes.written = .overlapWritten.toSlice()
            RasterState.clearScratchRows(.overlapWritten.storage(), image.width, planes.last, bounds)
            .overlapPass = 2
            .rasterizeRange(ref batch, ref planes, bounds)
        }

        .overlapPass = 0
    }

    // Gaussian intermediates overwrite a complete rectangle. Compare their useful source
    // texels exactly: redraws of an unchanged scene can reuse the convolution, while even a
    // one-byte edit invalidates it. Other drawing states keep the general raster path.
    mtd rasterizeCachedBackdrop(batch: *const RasterBatch, target: *Image, bounds: PixelBounds)->bool
    {
        if .program != CpuProgram_Backdrop or .backdropPass.mode >= 2 or batch.count != 6
        {
            return false
        }

        if .blendingMode != .Copy or
           not .colorMask.r or
           not .colorMask.g or
           not .colorMask.b or
           not .colorMask.a
        {
            return false
        }

        if .stencilOn or .stencilWrite or .scissorOn or .overlapMode or .alphaResolve
        {
            return false
        }

        let source = batch.paintImage
        let width  = .backdropPass.width
        let height = .backdropPass.height
        if not source or
           source == target or
           source.pixelFormat != .BGRA8 or
           target.pixelFormat != .BGRA8 or
           not CpuBackdropCache.acceptsSize(width, height)
        {
            return false
        }

        if source.width < width or
           source.height < height or
           target.width < width or
           target.height < height
        {
            return false
        }

        if .paint.type != .Texture or .paint.uvMode != .Fill
        {
            return false
        }

        let topLeft     = Vector2{.paint.boundRect.x, .paint.boundRect.y}
        let topRight    = Vector2{.paint.boundRect.z, .paint.boundRect.y}
        let bottomRight = Vector2{.paint.boundRect.z, .paint.boundRect.w}
        let bottomLeft  = Vector2{.paint.boundRect.x, .paint.boundRect.w}
        let transform   = ref batch.transform
        if transform.m12 != 0 or
           transform.m21 != 0 or
           transform.m11 <= 0 or
           transform.m22 <= 0 or
           transform.transformPoint(topLeft) != Vector2.Zero or
           transform.transformPoint(bottomRight) != Vector2{width, height}
        {
            return false
        }

        let vertices = batch.vertices + batch.start
        if vertices[0].pos != topLeft or
           vertices[1].pos != topRight or
           vertices[2].pos != bottomRight or
           vertices[3].pos != topLeft or
           vertices[4].pos != bottomRight or
           vertices[5].pos != bottomLeft
        {
            return false
        }

        for vertex in Swag.makeSlice(vertices, 6)
        {
            if vertex.color != Argb.White or vertex.cov != 1
            {
                return false
            }
        }

        // The sampler clamps to the declared useful extent. Mapping and physical texture
        // dimensions also belong in the key because they affect floating-point coordinates.
        let cache = ref .backdropCache[.backdropPass.mode]
        cache.used = true
        let key = CpuBackdropCacheKey{.backdropPass.radius, .contentScale, source.width, source.height,
                                      target.width, target.height, .paint.textureRect, .paint.boundRect, batch.transform}
        let rowBytes = cast(u64, width) * 4
        var same     = cache.valid and
                       cache.source.width == width and
                       cache.source.height == height and
                       Memory.compare(ref cache.key, ref key, #sizeof(CpuBackdropCacheKey)) == 0
        if same
        {
            for y in height
            {
                let input    = source.pixels.storage() + cast(u64, source.height - y - 1) * cast(u64, source.rowStride)
                let previous = cache.source.pixels.storage() + cast(u64, height - y - 1) * rowBytes
                if Memory.compare(input, previous, rowBytes) != 0
                {
                    same = false
                    break
                }
            }
        }

        if same
        {
            for y in height
            {
                let input  = cache.result.pixels.storage() + cast(u64, height - y - 1) * rowBytes
                let output = target.pixels.storage() + cast(u64, target.height - y - 1) * cast(u64, target.rowStride)
                Memory.copy(output, input, rowBytes)
            }

            cache.hits += 1
            return true
        }

        cache.valid = false
        if cache.source.width != width or cache.source.height != height
        {
            cache.source = Image.create(width, height, .BGRA8)
            cache.result = Image.create(width, height, .BGRA8)
        }

        for y in height
        {
            let input  = source.pixels.storage() + cast(u64, source.height - y - 1) * cast(u64, source.rowStride)
            let output = cache.source.pixels.storage() + cast(u64, height - y - 1) * rowBytes
            Memory.copy(output, input, rowBytes)
        }

        // A Gaussian repeatedly fetches the same texels across neighbouring output pixels.
        // Convert each source texel once, with the exact division used by the general sampler.
        // Keep tiny draws allocation-free and bound transient storage independently of the cache.
        var samples: Array!{Math.Simd.F32x4}
        var prepared   = deref batch
        let pixelCount = cast(u64, width) * cast(u64, height)
        if pixelCount >= 4096 and pixelCount <= CpuBackdropCache.MaxBytes / #sizeof(Math.Simd.F32x4)
        {
            samples.resize(pixelCount)
            for y in height
            {
                let row = samples.storage() + cast(u64, y) * cast(u64, width)
                for x in width
                {
                    row[x] = RasterState.normalizedChannels(RasterState.fetchBgra8(source, x, y))
                }
            }

            prepared.backdropPixels = samples.storage()
        }

        let planes = .targetPlanes(target)
        .rasterizeRange(ref prepared, ref planes, bounds)
        for y in height
        {
            let input  = target.pixels.storage() + cast(u64, target.height - y - 1) * cast(u64, target.rowStride)
            let output = cache.result.pixels.storage() + cast(u64, height - y - 1) * rowBytes
            Memory.copy(output, input, rowBytes)
        }

        cache.key   = key
        cache.valid = true
        return true
    }

    // Returns the region the scissor allows, as the bounds an unrestricted pass covers.
    mtd clipBounds(image: *Image)->PixelBounds
    {
        if not .scissorOn
        {
            return PixelBounds{0, 0, image.width - 1, image.height - 1}
        }

        var result: #returntype
        result.minX = Math.clamp(cast(s32, .scissorRect.x), 0, image.width - 1)
        result.minY = Math.clamp(cast(s32, .scissorRect.y), 0, image.height - 1)
        result.maxX = Math.clamp(cast(s32, .scissorRect.right()) - 1, 0, image.width - 1)
        result.maxY = Math.clamp(cast(s32, .scissorRect.bottom()) - 1, 0, image.height - 1)
        return result
    }

    mtd clearCurrent(color: Color, forceColorMask = false)
    {
        let image = .currentImage()
        if not image
        {
            return
        }

        let minX = .scissorOn ? Math.clamp(cast(s32, .scissorRect.x), 0, image.width) : 0
        let minY = .scissorOn ? Math.clamp(cast(s32, .scissorRect.y), 0, image.height) : 0
        let maxX = .scissorOn ? Math.clamp(cast(s32, .scissorRect.right()), 0, image.width) : image.width
        let maxY = .scissorOn ? Math.clamp(cast(s32, .scissorRect.bottom()), 0, image.height) : image.height
        if minX >= maxX or minY >= maxY
        {
            return
        }

        let runWidth = cast(u64, (maxX - minX))
        if minX == 0 and minY == 0 and maxX == image.width and maxY == image.height
        {
            .clearStencil()
        }
        else
        {
            // A scissored clear can leave part of the dirty rectangle intact.
            let stencil = .currentStencil()
            let cleared = PixelBounds{Math.max(minX, stencil.dirty.minX), Math.max(minY, stencil.dirty.minY),
                                      Math.min(maxX - 1, stencil.dirty.maxX), Math.min(maxY - 1, stencil.dirty.maxY)}
            if not cleared.isEmpty()
            {
                RasterState.clearScratchRows(stencil.pixels.storage(), image.width, image.height - 1, cleared)
            }
        }

        // The masked general write reduces to raw byte stores for the BGRA8 targets every frame
        // clears: all channels under a forced or full mask, or the three color bytes under the
        // default mask, whose disabled alpha simply keeps the fourth byte in place.
        let writeAll = forceColorMask or (.colorMask.r and .colorMask.g and .colorMask.b and .colorMask.a)
        let writeRgb = not writeAll and .colorMask.r and .colorMask.g and .colorMask.b and not .colorMask.a
        if image.pixelFormat == .BGRA8 and (writeAll or writeRgb)
        {
            let pixels = image.pixels.storage()

            // Transparent target clears are the common layer setup. Clear each contiguous
            // BGRA row in one operation instead of issuing four stores per pixel.
            if writeAll and not color.a and not color.r and not color.g and not color.b
            {
                let byteCount = runWidth * 4
                for var y = minY; y < maxY; y += 1
                {
                    let row = pixels + cast(u64, ((image.height - y - 1) * image.rowStride + minX * 4))
                    Memory.clear(row, byteCount)
                }

                return
            }

            let fill = cast(Math.Simd.U8x16, [color.b, color.g, color.r, color.a,
                                              color.b, color.g, color.r, color.a,
                                              color.b, color.g, color.r, color.a,
                                              color.b, color.g, color.r, color.a])
            for var y = minY; y < maxY; y += 1
            {
                let row       = pixels + cast(u64, ((image.height - y - 1) * image.rowStride + minX * 4))
                var offset    = 0_u64
                let byteCount = runWidth * 4
                while byteCount - offset >= #sizeof(Math.Simd.U8x16)
                {
                    if writeAll
                    {
                        Math.Simd.store(row + offset, fill)
                    }
                    else
                    {
                        Math.Simd.store(row + offset, Math.Simd.select(CpuBgraRgbMask, fill, Math.Simd.load(row + offset)))
                    }

                    offset += #sizeof(Math.Simd.U8x16)
                }

                while offset < byteCount
                {
                    row[offset]     = color.b
                    row[offset + 1] = color.g
                    row[offset + 2] = color.r
                    if writeAll
                    {
                        row[offset + 3] = color.a
                    }

                    offset += 4
                }
            }

            return
        }

        for var y = minY; y < maxY; y += 1
        {
            for var x = minX; x < maxX; x += 1
            {
                if forceColorMask
                {
                    RasterState.writePixel(image, x, y, color)
                    continue
                }

                let old = RasterState.readPixel(image, x, y)
                var out = color
                if not .colorMask.r
                {
                    out.r = old.r
                }

                if not .colorMask.g
                {
                    out.g = old.g
                }

                if not .colorMask.b
                {
                    out.b = old.b
                }

                if not .colorMask.a
                {
                    out.a = old.a
                }

                RasterState.writePixel(image, x, y, out)
            }
        }
    }

    mtd resetDrawState()
    {
        .modelTransform = Transform2.Identity
        .scissorOn      = false
        .blendingMode   = .Alpha
        .colorMask      = {true, true, true, false}
        .paintOn        = false
        .program        = CpuProgram_Default
        .stencilOn      = false
        .stencilWrite   = false
        .stencilMode    = .Set
        .stackStencilOn.clear()
        .font           = null
        .fontAtlasIndex = -1
        .fontEffect     = {}
        .overlapMode    = false
        .overlapPass    = 0
        .alphaResolve   = false
    }

    mtd replayTargetAlpha(painter: *Painter, first, last: u64)
    {
        let image = .currentImage()
        if not image
        {
            return
        }

        // The clipping rectangles are replayed too: a mark the color pass clipped would otherwise
        // leave coverage with no color under it, a dark rim wherever a clip cut a fractional edge.
        // The layer starts without one, as the painter resets its state when it binds the target.
        .scissorOn = false

        // The replay rebuilds the whole alpha plane rather than one batch's scratch, so it starts
        // from the whole clipped region and not from any batch's bounds.
        let planes = .targetPlanes(image)
        RasterState.clearAlpha(ref planes, .clipBounds(image))

        // The clipping region is replayed with the geometry, so the alpha plane is carved by the
        // same clips the color plane was. That only reproduces the color pass from a region the
        // recording started with: the target was cleared right after it was bound, and a clear
        // empties the stencil, so the replay starts from an empty one too.
        .clearStencil()
        .stencilOn    = false
        .stencilWrite = false
        .stencilMode  = .Set

        .alphaResolve = true
        for var i = first; i < last; i += 1
        {
            let replay = ref painter.commandBuffer[i]
            switch replay.op
            {
            case .Transform, .StartFont, .StartMsdfFont, .EndFont, .ResetTexture0,
                 .BindTexture0, .ResetTextureFont, .BindTextureFont, .SetFontEffect,
                 .StartClippingRegion, .SetClippingRegionMode, .EndClippingRegion,
                 .ResetClippingRegion, .DrawTriangles, .SetClippingRect, .ResetClippingRect:
                .executeCommand(painter, replay, i)

            default: break
            }
        }

        .alphaResolve = false
    }

    mtd executeCommand(painter: *Painter, cmd: *const Command, cmdIdx: u64)
    {
        switch cmd.op
        {
        case .SetBlendingMode:
            .blendingMode = cmd.blendingMode.mode

        case .Clear:
            .clearCurrent(cmd.clear.color)

        case .ColorMask:
            .colorMask = cmd.colorMask

        case .Transform:
            .modelTransform = cmd.transform.tr

        case .StartClippingRegion:

            if let image = .currentImage()
            {
                .ensureStencil(image.width, image.height)
            }

            // The previous mask can extend past the current scissor.
            .clearStencil()
            .stencilOn    = true
            .stencilWrite = true
            .stencilMode  = cmd.clippingRegion.mode

        case .SetClippingRegionMode:
            .stencilMode = cmd.clippingRegion.mode

        case .EndClippingRegion:
            .stencilWrite = false

        case .ResetClippingRegion:
            .stencilOn    = false
            .stencilWrite = false

        case .SetClippingRect:

            // Painter clip rectangles are logical; the scissor tests device pixels.
            .scissorOn          = true
            .scissorRect.x      = Math.round(cmd.clippingRect.rect.x * .contentScale)
            .scissorRect.y      = Math.round(cmd.clippingRect.rect.y * .contentScale)
            .scissorRect.width  = Math.round(cmd.clippingRect.rect.right() * .contentScale) - .scissorRect.x
            .scissorRect.height = Math.round(cmd.clippingRect.rect.bottom() * .contentScale) - .scissorRect.y

        case .ResetClippingRect:
            .scissorOn = false

        case .StartNoOverlap:
            .overlapMode = true

        case .StopNoOverlap:
            .overlapMode = false

        case .DrawTriangles:
            .drawTriangles(painter, ref cmd.drawTriangles)

        case .DrawScanFill:
            .drawScanFill(painter, ref cmd.scanFill)

        case .DrawScanClip:
            .drawScanClip(painter, cmd.scanClip.first, cmd.scanClip.end)

        case .StartFont:
            .program = CpuProgram_Font

        case .StartMsdfFont:
            .program = CpuProgram_Msdf

        case .EndFont:
            .program = CpuProgram_Default

        case .BindTextureFont:
            .font = cmd.textureFont.font
            .fontAtlasIndex = cmd.textureFont.atlasIndex

        case .ResetTextureFont:
            .font = null
            .fontAtlasIndex = -1

        case .UpdateFont:

            // Glyph pixels already live in CPU memory; no upload is required.
            break

        case .ResetTexture0:
            .paintOn = false

        case .BindTexture0:
            .paint = cmd.texture0
            if cmd.texture0.gradientStopCount
            {
                .gradientStops = Swag.makeSlice(painter.gradientStops.buffer + cmd.texture0.gradientStopStart, cmd.texture0.gradientStopCount)
            }
            else
            {
                .gradientStops = null
            }

            .orderedGradientStops = .gradientStops and orderedStops(.gradientStops)

            .paintOn = true

        case .ReleaseTexture:
            var texture = cmd.texture0.texture
            me.removeTextureImpl(ref texture)

        case .BindRenderTarget:
            .bindRenderTargetImpl(cmd.renderTgt.tgt)
            let target = unwrap .curRT
            target.paintAlpha    = cmd.renderTgt.paintAlpha
            target.paintAlphaIdx = cmdIdx

            // A layer has a space of its own: the region in force around it cuts the layer when
            // it is drawn, not the marks inside it.
            .stackStencilOn.add(.stencilOn)
            .stencilOn    = false
            .stencilWrite = false

        case .UnbindRenderTarget:
            let target = unwrap .curRT
            if target.paintAlpha
            {
                .replayTargetAlpha(painter, target.paintAlphaIdx, cmdIdx)
            }

            .unbindRenderTargetImpl()
            if .stackStencilOn.count
            {
                .stencilOn = .stackStencilOn.popBack()
            }

        case .ReleaseRenderTarget:
            .releaseRenderTargetImpl(cmd.renderTgt.tgt)

        case .CaptureBackdrop:
            let source = unwrap .currentImage()
            let target = unwrap .findTexture(cmd.backdropCapture.tgt.colorBuffer.handle)
            let rect   = cmd.backdropCapture.rect
            for y in cast(s32, rect.height)
            {
                for x in cast(s32, rect.width)
                {
                    RasterState.writePixel(ref target.image, x, y, RasterState.readPixel(source, x + cast(s32, rect.x), y + cast(s32, rect.y)))
                }
            }

        case .SetBackdropShader:
            .program      = CpuProgram_Backdrop
            .backdropPass = cmd.backdropPass

        case .SetDefaultShader:
            switch #complete cmd.defaultShader.id
            {
            case .Default:
                .program = CpuProgram_Default

            case .Simple:
                .program = CpuProgram_Simple

            case .Blur:

                // The blur samples target texels; a logical radius must cover the
                // same on-screen extent whatever the content scale.
                .program    = CpuProgram_Blur
                .blurAxis   = cmd.defaultShader.axis
                .blurRadius = cmd.defaultShader.radius * .contentScale

            case .Resolve:
                .program       = CpuProgram_Resolve
                .resolveFactor = cmd.defaultShader.factor
            }

        case .SetShader:
            let shader = cmd.shader.shader
            if not shader
            {
                .program = CpuProgram_Default
            }
            else
            {
                Swag.assert(false, "RenderCpu does not support custom shaders")
            }

        case .SetShaderParam:
            Swag.assert(false, "RenderCpu does not support custom shader parameters")

        case .SetFontEffect:
            .fontEffect = cmd.fontEffect
        }
    }
}

impl RenderCpu
{
    // Releases pooled render-target descriptors owned by the renderer.
    mtd opDrop()
    {
        .generation.release()
        for rt in .stackReleasedRT
        {
            Memory.delete(rt)
        }
    }

    // Resets all renderer-owned resources and returns to an empty deterministic state.
    //
    // Every outstanding texture and render-target handle from this renderer becomes invalid.
    mtd reset()
        where ends me
    {
        Swag.drop(me, 1)
        Swag.init(me, 1)
    }

    // Starts a CPU frame with the requested positive BGRA surface dimensions.
    //
    // Reusing the same dimensions preserves the surface pixels until they are cleared or drawn
    // over. No native context is created.
    mtd begin(width, height: s32)
    {
        Swag.assert(width > 0 and height > 0, "RenderCpu.begin needs positive width and height")
        .ensureSurface(width, height)
        .resetTransformImpl()
    }

    // Starts a CPU frame with its surface filled by `background`.
    //
    // Reuses a same-sized surface, replacing every pixel and resetting its stencil.
    mtd begin(width, height: s32, background: Color)
    {
        Swag.assert(width > 0 and height > 0, "RenderCpu.begin needs positive width and height")
        .ensureSurface(width, height, ref background)
        .resetTransformImpl()
    }

    // Finishes a CPU frame.
    //
    // CPU rendering is synchronous, so this operation does not present or wait for work.
    #[Swag.Trusted("The renderer owns the targets that it deletes: they ended for their users when they came back to it")]
    internal mtd endImpl()
        where ends .textures
    {
        for ref cache in .backdropCache
        {
            if cache.used
            {
                cache.used = false
            }
            else
            {
                Swag.drop(cache, 1)
                Swag.init(cache, 1)
            }
        }

        for index in reversed(.stackReleasedRT.count)
        {
            let target = unwrap .stackReleasedRT[index]
            if not target.poolUsed
            {
                .stackReleasedRT.removeAt(index)
                .deleteRenderTargetImpl(target)
                Memory.delete(target)
            }
            else
            {
                target.poolUsed = false
            }
        }
    }

    // Returns an owned copy of the current surface pixels.
    mtd surfaceImage()->Image
    {
        Swag.assert(.surface.isValid(), "surfaceImage needs an active CPU surface")
        return .surface
    }

    // Transfers ownership of the current frame surface without copying its pixels.
    //
    // Requires an active CPU surface. The next `begin` creates a new surface and stencil.
    mtd takeSurfaceImage()->Image
    {
        Swag.assert(.surface.isValid(), "takeSurfaceImage needs an active CPU surface")
        var result: #returntype
        swap(ref result, ref .surface)
        .surfaceStencil = {}
        return result
    }

    // Clears the active target, or the frame surface, to transparent black.
    //
    // All color channels are written; an active direct scissor rectangle still limits the clear.
    internal mtd clearImpl()
    {
        .clearCurrent(Color.fromArgb(Argb.Zero), true)
    }

    // Returns the active target size in pixels.
    internal mtd targetSizeImpl()->{ width, height: s32 }
    {
        let image = .currentImage()
        if image
        {
            return {width: image.width, height: image.height}
        }

        return {width: 0, height: 0}
    }

    // Restricts following writes to a surface-space rectangle.
    internal mtd setScissorRectImpl(rect: Math.Rectangle)
    {
        .scissorOn   = true
        .scissorRect = rect
    }

    // Disables the surface-space scissor rectangle.
    internal mtd resetScissorRectImpl()
    {
        .scissorOn = false
    }

    // Executes a completed painter command stream synchronously.
    //
    // The painter must have been ended and must remain unchanged until this call returns. A
    // stream that refers to a retired render target fails before changing renderer state.
    #[Swag.Trusted("What the commands release ended for its users when the painter recorded it, and the gradient of the last brush is not read again")]
    internal mtd drawImpl(painter: *Painter) fail
        where ends me
    {
        var nextCommand: u64
        defer #fail
        {
            for cmd in painter.commandBuffer.toSlice()[nextCommand until painter.commandBuffer.count]
            {
                switch cmd.op
                {
                case .ReleaseRenderTarget:
                    .releaseRenderTargetImpl(cmd.renderTgt.tgt)

                case .ReleaseTexture:
                    var texture = cmd.texture0.texture
                    .removeTextureImpl(ref texture)

                default:
                    break
                }
            }

            painter.markSubmitted()
        }

        for cmd in painter.commandBuffer
        {
            switch cmd.op
            {
            case .BindRenderTarget:
                if not cmd.renderTgt.tgt.colorBuffer.isValid()
                {
                    fail RenderResourceError{"CPU renderer cannot bind a render target from an earlier resource generation"}
                }

            case .CaptureBackdrop:
                if not cmd.backdropCapture.tgt.colorBuffer.isValid()
                {
                    fail RenderResourceError{"CPU renderer cannot capture into a target from an earlier resource generation"}
                }

            default:
                break
            }
        }

        .resetDrawState()
        .contentScale = painter.contentScale()
        let commands = painter.commandBuffer.toSlice()

        // Asking for the worker count starts the pool, so a stream too short to hold a group does not.
        let available    = commands.count >= CpuMinGroupCommands ? cast(u64, Swag.workerCount()) : 1_u64
        let minScanGroup = available >= 4 ? 64_u64 : 256_u64
        while nextCommand < commands.count
        {
            let cmd = ref commands[nextCommand]
            if available > 1 and cmd.op is .BindTexture0
            {
                let end = .tryDrawGradientGroup(painter, commands, nextCommand, available)
                if end
                {
                    nextCommand = end
                    continue
                }
            }

            if available > 1 and not .overlapMode and cmd.op is .StartNoOverlap
            {
                const MaxGroupDraws = 8_192_u64
                let limit = Math.min(nextCommand + MaxGroupDraws * 3, commands.count)
                var end   = nextCommand
                var vertices: u64
                while end + 2 < limit
                {
                    let draw = ref commands[end + 1]
                    if not (commands[end].op is .StartNoOverlap) or
                       not (draw.op is .DrawTriangles) or
                       not (commands[end + 2].op is .StopNoOverlap)
                    {
                        break
                    }

                    vertices += draw.drawTriangles.count
                    end      += 3
                }

                if end - nextCommand >= 64 * 3 and
                   vertices >= 24 * 1024 and
                   .tryDrawOverlapGroup(painter, commands[nextCommand until end], available)
                {
                    nextCommand = end
                    continue
                }

                // A failed group is replayed once so long stretches of ineligible draws
                // never cause the same commands to be examined repeatedly.
                if end > nextCommand
                {
                    for index in nextCommand until end
                    {
                        .executeCommand(painter, ref commands[index], index)
                    }

                    nextCommand = end
                    continue
                }
            }

            if not .stencilOn and not .stencilWrite and cmd.op is .DrawScanFill
            {
                var end   = nextCommand + 1
                let limit = Math.min(nextCommand + 65_536, commands.count)
                while end < limit and commands[end].op is .DrawScanFill
                {
                    end += 1
                }

                if end - nextCommand < minScanGroup or
                   not .tryDrawScanGroup(painter, commands[nextCommand until end], available)
                {
                    for index in nextCommand until end
                    {
                        .executeCommand(painter, ref commands[index], index)
                    }
                }

                nextCommand = end
                continue
            }

            .executeCommand(painter, cmd, nextCommand)
            nextCommand += 1
        }
    }

    // Preserves accumulated alpha for full-color draws into CPU render targets.
    //
    // Enable this before submitting a painter that clears its target to transparent, writes all
    // four channels, and binds without alpha replay. Render-target reads then return straight
    // alpha, with the premultiplied color converted on read. The option is disabled by default.
    mtd setRenderTargetAlphaCompositing(enabled: bool)
    {
        .compositeTargetAlpha = enabled
    }

    // Shares geometry and coverage with a second matte during an SVG tile submission.
    // The paired targets are distinct BGRA buffers of identical dimensions.
    internal mtd beginSvgMattes(white: Texture)
    {
        let image = ref .findTexture(white.handle)!.image
        let bytes = image.pixels.storage()
        Memory.set(bytes, 255, image.byteCount)
        .whiteMatte = bytes
    }

    internal mtd endSvgMattes()
    {
        .whiteMatte = null
    }

    // Binds an off-screen target for following direct operations or painter submission.
    //
    // The target is borrowed until [[Pixel.RenderCpu.unbindRenderTarget]] restores its parent.
    internal mtd bindRenderTargetImpl(rt: *RenderTarget)
        where .curRT keeps rt
        where ends .stackRT
    {
        Swag.assert(rt != null, "bindRenderTarget needs a target")
        if not rt.colorBuffer.isValid()
        {
            return
        }

        if .curRT
        {
            .stackRT.add(.curRT)
        }

        .curRT = rt
        .curRT.paintAlpha = false
        .ensureStencil(rt.colorBuffer.width, rt.colorBuffer.height)
    }

    // Borrows the CPU target image until the next change to texture storage.
    internal mtd renderTargetImage(rt: *const RenderTarget)->maybe *const Image
    {
        let texture = .findTexture(rt.colorBuffer.handle)
        return texture ? ref texture.image : null
    }

    // Resolves the whole CPU matte with the same sample order as the painter resolve.
    internal mtd resolveSvgTarget(source, target: *const RenderTarget, factor: s32)
    {
        let sourceTexture = unwrap .findTexture(source.colorBuffer.handle)
        let targetTexture = unwrap .findTexture(target.colorBuffer.handle)
        resolveTexture(ref sourceTexture.image, ref targetTexture.image, factor)
    }

    // Reads a rectangle of an off-screen target into a new image.
    //
    // The rectangle is clamped to the target and must retain at least one pixel.
    internal mtd readRenderTargetImpl(rt: *const RenderTarget, x, y, width, height: s32)->Image
    {
        Swag.assert(rt != null and width > 0 and height > 0, "readRenderTarget needs a target and positive dimensions")
        if not rt.colorBuffer.isValid()
        {
            return {}
        }

        let storage = .findTexture(rt.colorBuffer.handle)
        Swag.assert(storage != null, "render target is not owned by this renderer")
        let source = storage

        // Cropping a copy allocates and walks the whole target a second time, and the read that
        // matters — a page, a thumbnail, a captured frame — asks for the whole of it.
        var result: #returntype
        if x == 0 and y == 0 and width == source.image.width and height == source.image.height
        {
            result = source.image
        }
        else
        {
            result = #move source.image.cropped(x, y, width, height)
        }

        if .compositeTargetAlpha and result.isValid()
        {
            let pixels = result.pixels.storage()
            PackedPixel.writeStraightAlpha8(Swag.makeSlice(pixels, (cast(u64, result.width) * cast(u64, result.height)) * 4), Swag.makeSlice(pixels, (cast(u64, result.width) * cast(u64, result.height)) * 4), false)
        }

        return #move result
    }

    // Reads the active target into a new image, then restores the previous target.
    internal mtd unbindRenderTargetToImageImpl(x, y, width, height: s32)->Image
    {
        let rt     = unwrap .curRT
        var result = .readRenderTargetImpl(rt, x, y, width, height)
        .unbindRenderTargetImpl()
        return result
    }

    // Restores the previous render target, or the frame surface.
    internal mtd unbindRenderTargetImpl()
    {
        if .stackRT.count
        {
            .curRT = .stackRT.popBack()
        }
        else
        {
            .curRT = null
        }
    }

    // Creates a transparent off-screen BGRA target with positive dimensions.
    internal mtd createRenderTargetImpl(width, height: s32)->RenderTarget
        where ends .textures
    {
        Swag.assert(width > 0 and height > 0, "createRenderTarget needs positive width and height")
        if not .ensureGeneration()
        {
            return {}
        }

        let targetHandle = cast(RenderTargetHandle, .nextHandle)
        .nextHandle += 1
        let textureHandle = cast(TextureHandle, .nextHandle)
        .nextHandle += 1

        var result: #returntype
        result.attach(targetHandle, textureHandle, .BGRA8, width, height, .generation)

        var storage: CpuTexture
        storage.handle = textureHandle
        storage.image  = Image.create(width, height, .BGRA8)
        storage.image.clear()
        .textures.add(#move storage)
        return result
    }

    // Releases an off-screen target and invalidates its descriptor.
    internal mtd deleteRenderTargetImpl(rt: *RenderTarget)
        where ends .textures
    {
        if rt.handle == InvalidRenderTargetHandle
        {
            return
        }

        if not rt.colorBuffer.isValid()
        {
            rt.clear()
            return
        }

        .removeTextureStorage(rt.colorBuffer.handle)
        rt.clear()
    }

    // Registers a planar picture.
    //
    // This backend has no shaders, so it converts once here rather than once per sample and holds
    // an ordinary packed surface. The descriptor still says the picture is planar, which is what
    // the caller handed over.
    internal mtd addImageImpl(view: *const YuvPlanarView)->Texture
        where ends .textures
    {
        if not view.isValidLayout() or not .ensureGeneration()
        {
            return {}
        }

        var image: Image
        view.convertToImage(ref image)

        var result: #returntype
        result.attach(cast(TextureHandle, .nextHandle), view.planarFormat(), view.width, view.height, .generation)
        .nextHandle += 1

        var storage: CpuTexture
        storage.handle = result.handle
        storage.image  = #move image
        .copyPlanar(view, ref storage.planar)
        .textures.add(#move storage)
        return result
    }

    // Converts a planar picture into the surface that holds it.
    internal mtd updatePlanarImpl(texture: Texture, view: *const YuvPlanarView)->bool
    {
        if not view.isValidLayout() or
           not texture.isValid() or
           view.width != texture.width or
           view.height != texture.height
        {
            return false
        }

        if texture.pixelFormat != view.planarFormat()
        {
            return false
        }

        let storage = .findTexture(texture.handle)
        Swag.assert(storage != null, "texture is not owned by this renderer")
        view.convertToImage(ref storage.image)
        .copyPlanar(view, ref storage.planar)
        return true
    }

    // Reuses the renderer-owned plane buffers as decoded video frames replace each other.
    private mtd copyPlanar(view: *const YuvPlanarView, target: *CpuPlanarTexture)
    {
        target.width        = view.width
        target.height       = view.height
        target.chromaWidth  = view.chromaWidth()
        target.chromaHeight = view.chromaHeight()
        target.matrix       = view.matrix
        target.studioRange  = view.studioRange
        target.luma.resize(cast(u64, target.width * target.height))
        target.chromaB.resize(cast(u64, target.chromaWidth * target.chromaHeight))
        target.chromaR.resize(cast(u64, target.chromaWidth * target.chromaHeight))
        for y in target.height
        {
            copyPlaneRow(target.luma.toSlice(), view.luma, view.lumaStride, cast(u64, y), cast(u64, target.width))
        }

        target.alpha.resize(view.alpha ? target.luma.count : 0)
        if let alpha = view.alpha
        {
            for y in cast(u64, target.height)
            {
                copyPlaneRow(target.alpha.toSlice(), alpha, view.alphaStride, y, cast(u64, target.width))
            }
        }

        for y in target.chromaHeight
        {
            copyPlaneRow(target.chromaB.toSlice(), view.chromaB, view.chromaStride, cast(u64, y), cast(u64, target.chromaWidth))
            copyPlaneRow(target.chromaR.toSlice(), view.chromaR, view.chromaStride, cast(u64, y), cast(u64, target.chromaWidth))
        }
    }

    // Copies row `y` of a plane into one whose rows have no padding.
    private func copyPlaneRow(target: [..] u8, source: [..] const u8, stride, y, width: u64)
    {
        Slice.copy(target[y * width until (y + 1) * width], source[y * stride until y * stride + width])
    }

    // Converts a high dynamic range picture into a renderer-owned sRGB texture.
    internal mtd addImageImpl(view: *const HdrPlanarView)->Texture
        where ends .hdrDisplay.tables.bytes
        where ends .hdrDisplay.tables.curve
        where ends .hdrDisplay.tables.gain
        where ends .hdrDisplay.tables.slope
        where ends .textures
    {
        var image: Image
        if not view.isValidLayout() or not .convertHdr(view, ref image)
        {
            return {}
        }

        return .addImageImpl(ref image)
    }

    // Replaces the picture of a texture created from a high dynamic range view.
    internal mtd updateHdrImpl(texture: Texture, view: *const HdrPlanarView)->bool
        where ends .hdrDisplay.tables.bytes
        where ends .hdrDisplay.tables.curve
        where ends .hdrDisplay.tables.gain
        where ends .hdrDisplay.tables.slope
    {
        if not view.isValidLayout() or
           not texture.isValid() or
           view.width != texture.width or
           view.height != texture.height or
           texture.pixelFormat != (view.alpha ? PixelFormat.RGBA8 : PixelFormat.RGB8)
        {
            return false
        }

        let storage = .findTexture(texture.handle)
        Swag.assert(storage != null, "texture is not owned by this renderer")
        return not storage.borrowed and .convertHdr(view, ref storage.image)
    }

    private mtd convertHdr(view: *const HdrPlanarView, image: *Image)->bool
    {
        var failure: Swag.Error
        catch .hdrDisplay.convertToImage(view, image) into failure
        return failure.isEmpty()
    }

    // Copies an image into a renderer-owned CPU texture.
    internal mtd addImageImpl(image: *const Image)->Texture
        where ends .textures
    {
        if not image.isValid() or not .ensureGeneration()
        {
            return {}
        }

        if image.colorEncoding == .Linear
        {
            let shown = image.encodedForDisplay()
            return .addImageImpl(ref shown)
        }

        var result: #returntype
        result.attach(cast(TextureHandle, .nextHandle), image.pixelFormat, image.width, image.height, .generation)
        .nextHandle += 1

        var storage: CpuTexture
        storage.handle = result.handle
        if image.alphaMode == .Premultiplied
        {
            storage.image = image.convertedAlphaTo(.Straight)
        }
        else
        {
            storage.image = deref image
        }

        .textures.add(#move storage)
        return result
    }

    // Replaces all bytes of a renderer-owned texture.
    //
    // `pixels` must address at least [[Pixel.Texture.byteCount]] readable bytes.
    internal mtd updateTextureImpl(texture: Texture, pixels: *const u8)->bool
    {
        if not texture.isValid()
        {
            return false
        }

        let storage = .findTexture(texture.handle)
        Swag.assert(storage != null, "texture is not owned by this renderer")
        let target = storage
        if target.borrowed
        {
            return false
        }

        if not texture.pixelFormat.isPacked()
        {
            let chromaWidth  = texture.pixelFormat.chromaWidth(texture.width)
            let chromaHeight = texture.pixelFormat.chromaHeight(texture.height)
            let lumaSize     = cast(u64, texture.width) * cast(u64, texture.height)
            let chromaSize   = cast(u64, chromaWidth) * cast(u64, chromaHeight)
            let source       = Swag.makeSlice(cast([*] const u8, pixels), lumaSize + 2 * chromaSize)
            let planar       = ref target.planar
            let view         = YuvPlanarView{
                luma: source,
                chromaB: source[lumaSize to],
                chromaR: source[lumaSize + chromaSize to],
                lumaStride: cast(u64, texture.width),
                chromaStride: cast(u64, chromaWidth),
                width: texture.width,
                height: texture.height,
                chromaShift: texture.pixelFormat == .Yuv444 ? 0 : 1,
                fullHeightChroma: texture.pixelFormat == .Yuv422,
                matrix: planar.matrix,
                studioRange: planar.studioRange}
            view.convertToImage(ref target.image)
            .copyPlanar(ref view, ref target.planar)
            return true
        }

        Memory.copy(target.image.pixels.storage(), pixels, target.image.byteCount)
        return true
    }

    // Reads a renderer-owned texture into the requested tightly packed format.
    internal mtd readTexturePixelsImpl(texture: Texture, pixelFormat: PixelFormat)->Array!{u8}
    {
        var result: #returntype
        if not texture.isValid()
        {
            return result
        }

        let storage = .findTexture(texture.handle)
        Swag.assert(storage != null, "texture is not owned by this renderer")
        let source = storage
        let image  = source.sourceImage().convertedTo(pixelFormat)
        result = image.pixels
        return result
    }

    // Releases a renderer-owned texture and invalidates its descriptor.
    internal mtd removeTextureImpl(texture: *Texture)
        where ends .textures
    {
        if not texture.isValid()
        {
            texture.clear()
            return
        }

        .removeTextureStorage(texture.handle)
        texture.clear()
    }

    // Translates following painter submissions in surface pixels.
    internal mtd translateTransformImpl(x, y: f32)
    {
        .worldTransform.multiply(Transform2.createTranslation(x, y))
    }

    // Rotates following painter submissions around the surface origin.
    internal mtd rotateTransformImpl(angle: Math.Angle)
    {
        .worldTransform.multiply(Transform2.createRotation(angle.radians, 0, 0))
    }

    // Rotates following painter submissions around a surface-space center.
    internal mtd rotateTransformImpl(angle: Math.Angle, centerX, centerY: f32)
    {
        .worldTransform.multiply(Transform2.createRotation(angle.radians, centerX, centerY))
    }

    // Scales following painter submissions independently on both axes.
    internal mtd scaleTransformImpl(x, y: f32)
    {
        .worldTransform.multiply(Transform2.createScale(x, y, 0, 0))
    }

    // Scales following painter submissions uniformly.
    internal mtd scaleTransformImpl(scale: f32)
    {
        .scaleTransformImpl(scale, scale)
    }

    // Restores the identity world transform.
    internal mtd resetTransformImpl()
    {
        .worldTransform = Transform2.Identity
    }

    // Acquires a pooled off-screen target at least as large as the requested size.
    //
    // The renderer owns the returned descriptor. Return it with
    // [[Pixel.RenderCpu.releaseRenderTarget]] after unbinding it.
    internal mtd acquireRenderTargetImpl(width, height: s32)->*RenderTarget
        where ends .textures
    {
        Swag.assert(width > 0 and height > 0, "acquireRenderTarget needs positive width and height")
        let bucketWidth  = RenderTarget.pooledExtent(width)
        let bucketHeight = RenderTarget.pooledExtent(height)
        if not bucketWidth or not bucketHeight
        {
            let result = Memory.new!{RenderTarget}()
            result.clear()
            return result
        }

        // Match RenderOgl's small buckets and let larger, unused targets expire.
        for rt, idx in .stackReleasedRT
        {
            let candidate = unwrap rt
            if candidate.colorBuffer.width == bucketWidth and candidate.colorBuffer.height == bucketHeight
            {
                .stackReleasedRT.removeAt(idx)
                return candidate
            }
        }

        let result = Memory.new!{RenderTarget}()
        deref result = .createRenderTargetImpl(cast(s32, bucketWidth), cast(s32, bucketHeight))
        return result
    }

    // Returns a pooled target to this renderer; `null` is ignored.
    //
    // `target` must be a currently unbound pointer returned by
    // [[Pixel.RenderCpu.acquireRenderTarget]]. Ownership transfers back to the renderer.
    internal mtd releaseRenderTargetImpl(target: maybe *RenderTarget)
        where .stackReleasedRT keeps target
        where ends .stackReleasedRT
        where ends target
    {
        if not target
        {
            return
        }

        if not target.colorBuffer.isValid()
        {
            target.clear()
            Memory.delete(target)
            return
        }

        target.poolUsed = true
        .stackReleasedRT.add(target)
    }
}
