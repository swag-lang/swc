using Core, TrueType

// Sets the glyph-coverage exponent used by the font shaders.
//
// This approximates linear-space text compositing when framebuffer blending uses
// nonlinear sRGB.
// 1.0 = off; ~1.33 (= 1/0.75) is a mild, safe correction for dark-on-light text.
public const FontGamma = 1.0_f32 / 0.75

// MSDF distance range in atlas texels mapped to the stored [0,1] range.
//
// The value must remain twice the font atlas spread.
public const MsdfRange = 16.0_f32

// Pixel storage for one page of cached glyph bitmaps.
//
// Applications normally obtain atlas data through a [[Pixel.GlyphCache]]. Atlas
// dimensions are expressed in pixels, while `width` and `curX` count bytes for
// multi-channel distance-field textures.
#[Swag.Opaque]
public struct GlyphAtlas
{
    internal
    {
        texture:       Texture        // GPU texture associated with this atlas page.
        width:         u32            // Row width in bytes.
        height:        u32            // Page height in pixels.
        bytesPerPixel: u32            // Bytes used by one atlas pixel.
        data:          Array!{u8}     // CPU-side pixel storage.
        dirty:         bool           // Whether `data` contains changes not uploaded to `texture`.
        dirtyMinX:     u32            // Inclusive changed column in texture pixels.
        dirtyMinY:     u32            // Inclusive changed row in bottom-up texture storage.
        dirtyMaxX:     u32            // Exclusive changed column in texture pixels.
        dirtyMaxY:     u32            // Exclusive changed row in bottom-up texture storage.
        curX:          s32            // Byte offset of the next glyph in the current row.
        curY:          s32            // Pixel offset of the current row.
        nextY:         s32            // Pixel offset available for the following row.
    }
}

impl GlyphAtlas
{
    // Track the bytes actually written, not the top-down placement coordinates used by glyph UVs.
    mtd markDirty(x, y, width, height: u32)
    {
        if width == 0 or height == 0
        {
            return
        }

        if .dirty
        {
            .dirtyMinX = Math.min(.dirtyMinX, x)
            .dirtyMinY = Math.min(.dirtyMinY, y)
            .dirtyMaxX = Math.max(.dirtyMaxX, x + width)
            .dirtyMaxY = Math.max(.dirtyMaxY, y + height)
        }
        else
        {
            .dirtyMinX = x
            .dirtyMinY = y
            .dirtyMaxX = x + width
            .dirtyMaxY = y + height
        }

        .dirty = true
    }
}

// Cached placement and metrics for one rendered glyph.
//
// Metric values are measured at the cache reference size. Multiply them by
// [[Pixel.Font.scale]] to obtain values for a particular font view.
public struct GlyphDesc
{
    cache: maybe *GlyphCache     // Cache that owns this descriptor; glyph indices are local to it.

    public
    {
        uv:         Math.Rectangle     // Normalized texture coordinates in the atlas.
        atlasIndex: s32 = -1           // Atlas page containing the glyph, or `-1` when it has no bitmap or was only measured.
        glyphIndex: u32                // Typeface glyph index, used for kerning lookups.
        advanceX:   f32                // Horizontal pen advance in reference-size pixels.
        advanceY:   f32                // Vertical pen advance in reference-size pixels.
        shiftX:     f32                // Horizontal offset from the pen to the bitmap.
        shiftY:     f32                // Vertical offset from the baseline to the bitmap.
        width:      f32                // Bitmap width in reference-size pixels.
        height:     f32                // Bitmap height in reference-size pixels.
    }
}

// Selects the glyph rendering technique used by a [[Pixel.Font]].
//
// `Auto` is the recommended default and chooses the concrete technique from the
// effective on-screen size. `Bitmap` and `Msdf` force one technique. A glyph cache
// always uses a concrete mode; `Auto` belongs only to a font view.
public enum FontRenderMode
{
    Auto       // Select bitmap or MSDF rendering from the effective on-screen size.
    Bitmap     // Rasterize crisp grayscale glyphs at the exact pixel size.
    Msdf       // Use a size-independent multi-channel signed-distance-field atlas.
}

public impl FontRenderMode
{
    // Returns the glyph-atlas bytes per pixel for this mode.
    //
    // MSDF is 4 (MTSDF): RGB multi-channel field + a true SDF in alpha for effects.
    mtd bytesPerPixel()->u32 => me == .Msdf ? 4 : 1

    // Returns whether the mode stores a distance field, which is sampled with linear filtering.
    mtd isDistanceField()->bool => me == .Msdf
}

// Defines the reference em size and range for size-independent MSDF rendering.
//
// A single MSDF atlas rendered at this size serves every draw size and zoom.
const RefEmSize:   u32 = 40
const RefEmSpread: u32 = 8

// Sets the on-screen threshold where automatic fonts switch to MSDF rendering.
//
// Below this size, an `Auto` font rasterizes a crisp bitmap at the exact pixel size.
// At or above it, the size-independent MSDF atlas scales and zooms cleanly.
//
// The threshold sits well above the size where the two techniques become hard to tell apart
// because they are not equally cheap. The MSDF atlas is size independent, so vertical
// hinting and stem darkening cannot apply to it, and text stays visibly softer and lighter
// than a bitmap until roughly thirty pixels; above that the two are indistinguishable. A
// first MSDF glyph also costs an order of magnitude more to produce than a bitmap glyph at
// the exact device size, and a page of text meeting a cold atlas pays that on the frame that
// draws it. So everything the eye cannot separate is rasterized, and MSDF is kept for text
// large enough to be scaled or zoomed. Thirty-two device pixels covers ordinary interface
// text at every common display scale: a sixteen-pixel body size only reaches it at 200%.
const AutoMsdfMinPx: f32 = 32.0

// Sets how many horizontal positions inside one device pixel a bitmap glyph can be drawn at.
//
// A bitmap glyph is rasterized once for each position it is drawn at: its quad stays on whole
// device pixels, so the atlas maps texel for pixel, while its ink keeps the pen position the
// layout computed. Four positions bound the placement error to an eighth of a pixel. Rounding
// every glyph to a whole pixel instead erases each kerning pair below half a pixel and lets the
// spacing inside a word drift by a pixel, which reads as letters that touch.
const SubpixelPositions: u32 = 4

// Stores glyphs shared by compatible [[Pixel.Font]] views.
//
// Fonts with the same typeface, style, render mode, reference size, and spread share
// this cache. A typeface therefore needs only one MSDF atlas across draw sizes.
#[Swag.Opaque]
public struct GlyphCache
{
    internal
    {
        late typeFace: *TypeFace          // Typeface borrowed for rasterization and metrics.
        renderMode:    FontRenderMode     // Concrete atlas representation; never `Auto`.
        refSize:       u32                // Reference em size in pixels.
        spread:        u32                // Distance-field range in pixels, or zero for bitmap atlases.
        forceBold:     bool               // Whether glyph rasterization synthesizes bold weight.
        forceItalic:   bool               // Whether glyph rasterization synthesizes italic slant.
        hasKerning:    bool               // Whether the typeface advertises kerning information.

        ascent:        f32     // Distance from the baseline to the highest recommended extent.
        descent:       f32     // Signed distance from the baseline to the lowest recommended extent.
        height:        f32     // Recommended line height.
        capHeight:     f32     // Distance from the baseline to the top of an uppercase letter.
        underlinePos:  f32     // Underline position relative to the baseline.
        underlineSize: f32     // Recommended underline thickness.

        atlases:  Array!{GlyphAtlas}              // Atlas pages populated on demand.
        glyphRef: HashTable!{u32, *GlyphDesc}     // Cached descriptors keyed by glyph index and subpixel position.
        kernRef:  HashTable!{u64, f32}            // Kerning cache keyed by two glyph indices.
        dirty:    bool     // Whether at least one atlas requires a GPU upload.
    }
}

// Represents a lightweight view of a shared [[Pixel.GlyphCache]] at one draw size.
//
// Glyph quads and metrics scale from the cache reference size when drawn or
// measured.
//
// ## Example
//
// ```swag
// let font = try renderer.fontCache().createFont("Inter-Regular.ttf", 18)
// painter.drawString(20, 32, "Hello, Pixel", font, Pixel.Argb.White)
// ```
public struct Font
{
    // A font view is what the cache hands out: everything it carries is a result to read.
    // Ask the cache for another view instead of rewriting this one.

    public readonly
    {
        mode:        FontRenderMode     // Creation intent; the underlying cache is always concrete.
        size:        u32      // Requested drawing size in pixels.
        forceBold:   bool     // Whether this view synthesizes bold glyphs.
        forceItalic: bool     // Whether this view synthesizes italic glyphs.

        // Metrics scaled to 'size', in pixels.
        ascent:        f32     // Distance from the baseline to the highest recommended extent.
        descent:       f32     // Signed distance from the baseline to the lowest recommended extent.
        height:        f32     // Recommended line height.
        capHeight:     f32     // Distance from the baseline to the top of an uppercase letter.
        underlinePos:  f32     // Underline position relative to the baseline.
        underlineSize: f32     // Recommended underline thickness.
    }

    // Links back to the storage this view borrows. The text pipeline resolves glyphs through
    // them; a caller has no use for either.

    internal
    {
        late owner:    *FontCache      // Cache that created this view and owns it.
        late cache:    *GlyphCache     // Shared glyph storage borrowed by this font view.
        fallbackFonts: HashTable!{rune, *Font}     // Resolved misses, including the primary font when no face covers the rune.
    }
}

// Owns the glyph storage and the font views created through it.
//
// Each renderer owns its cache and the fonts it creates. [[Pixel.RenderGpu]] uploads atlas pixels
// to textures. [[Pixel.RenderCpu]] samples the atlas bytes directly. Code that only measures or lays out text can own a bare cache with no
// renderer at all.
//
// A cache holds a handful of entries (one per typeface, size and style actually drawn), so lookups
// walk them rather than hashing a key. That keeps font creation allocation-free on the draw path,
// which matters because an automatic font resolves a concrete view on every run it draws.
#[Swag.NoCopy]
public struct FontCache
{
    // The storage the cache owns. Views come out of 'createFont'; nothing else should reach in.

    internal
    {
        #[Swag.Owns]
        glyphCaches:       Array!{maybe *GlyphCache}     // Glyph storage, one per typeface / reference size / style.
        fonts:             ArrayPtr!{Font}     // Views handed out by this cache.
        fallbackTypeFaces: Array!{*TypeFace}
        useSystemFallback: bool = true
    }
}

// Layout controls and non-scalars have no fallback ink, regardless of the font provider.
internal func isFontFallbackRune(c: rune)->bool
{
    let code = cast(u32, c)
    return code >= 0x20 and
           not (code >= 0x7F and code <= 0x9F) and
           code <= 0x10FFFF and
           not (code >= 0xD800 and code <= 0xDFFF) and
           not (code >= 0xFDD0 and code <= 0xFDEF) and
           (code & 0xFFFF) < 0xFFFE
}

private func mulFix(a, b: s32)->s32
{
    let ab = cast(s64, a) * cast(s64, b)
    return cast(s32, ((ab + 0x8000 - (ab < 0 ? 1 : 0)) >> 16))
}

public impl FontCache
{
    // Drops every glyph cache and font view created through this cache.
    //
    // The GPU renderer releases atlas textures before dropping the cache.
    mtd clear()
        where ends me
        where drops Font
    {
        .fonts.clear()
        for it in .glyphCaches
        {
            Memory.delete(it)
        }

        .glyphCaches.clear()
        .fallbackTypeFaces.clear()
        .useSystemFallback = true
    }

    // Sets the ordered typefaces searched when a font lacks a Unicode character.
    //
    // The list is copied; typefaces retain their process-wide lifetime. The primary face
    // always wins. Installed system fonts are searched last on Windows when `useSystemFonts`
    // is true (the default). Other platforms use only this list. An empty list with false
    // disables fallback. Existing font views adopt the policy; reshape any retained text runs.
    // Fallback preserves size and rendering mode and synthesizes missing bold or italic styles.
    //
    // ```swag
    // let symbols = try Pixel.TypeFace.load("symbols.ttf")
    // cache.setFallbackTypeFaces([symbols], false)
    // ```
    mtd setFallbackTypeFaces(faces: [..] const (*TypeFace), useSystemFonts = true)
        where .fallbackTypeFaces keeps faces
        where ends .fallbackTypeFaces
    {
        .fallbackTypeFaces.clear()
        for face in faces
        {
            .fallbackTypeFaces.add(face)
        }

        .useSystemFallback = useSystemFonts
        for font in .fonts
        {
            font!.fallbackFonts.clear()
        }
    }

    // Adopts the fallback policy of `other`, as [[Pixel.FontCache.setFallbackTypeFaces]] would set it.
    //
    // A cache measuring text on another thread then resolves the same faces as the one drawing it.
    mtd copyFallback(other: *const FontCache)
        where .fallbackTypeFaces keeps other.fallbackTypeFaces
        where ends .fallbackTypeFaces
        where .fallbackTypeFaces keeps other.fallbackTypeFaces
    {
        .setFallbackTypeFaces(other.fallbackTypeFaces.toSlice(), other.useSystemFallback)
    }

    // Releases every glyph cache and font view owned by this cache.
    //
    // Uses the same cleanup contract as [[Pixel.FontCache.clear]].
    mtd opDrop()
    {
        .clear()
    }

    // Returns the glyph storage for one typeface, style, mode, reference size, and spread, creating it on first use.
    private mtd acquireGlyphCache(typeFace: *TypeFace, refSize, spread: u32, renderMode: FontRenderMode, forceBold, forceItalic: bool)->*GlyphCache
    {
        for it in .glyphCaches
        {
            let cache = unwrap it
            if cache.typeFace == typeFace and
               cache.refSize == refSize and
               cache.spread == spread and
               cache.renderMode == renderMode and
               cache.forceBold == forceBold and
               cache.forceItalic == forceItalic
            {
                return cache
            }
        }

        let cache = Memory.new!{GlyphCache}()
        .glyphCaches.add(cache)
        cache.typeFace    = typeFace
        cache.renderMode  = renderMode
        cache.refSize     = refSize
        cache.spread      = spread
        cache.forceBold   = forceBold
        cache.forceItalic = forceItalic
        cache.hasKerning  = typeFace.face.hasKerning()

        Sync.scopedLock(ref typeFace.glyphMutex)
        expect typeFace.face.setPixelSize(0, refSize)
        let metrics = ref typeFace.face.size.metrics
        cache.ascent        = metrics.ascender / 64.0
        cache.descent       = metrics.descender / 64.0
        cache.height        = cache.ascent - cache.descent
        cache.underlinePos  = mulFix(cast(s32, typeFace.face.underlinePosition), metrics.yScale) / 64.0
        cache.underlineSize = mulFix(cast(s32, typeFace.face.underlineThickness), metrics.yScale) / 64.0

        // A face older than OS/2 version 2 declares no cap height. Reading a capital out of
        // the outlines would settle it exactly, but a face that old is a fallback anyway, so
        // take the proportion the common interface faces share rather than pay for a glyph
        // load on every cache miss.
        cache.capHeight = metrics.capHeight / 64.0
        if cache.capHeight <= 0
        {
            cache.capHeight = cache.ascent * 0.72
        }

        return cache
    }

    // Builds (or returns the already created) font view.
    //
    // 'atlasMode' is the concrete glyph cache mode; 'intent' is the creation mode stored on the
    // font and may be 'Auto'. Both take part in the identity, so an automatic font and an explicit
    // MSDF font of the same size are two distinct views.
    #[Swag.Trusted("Only the tables of the cache grow, and nothing shows them")]
    private mtd createView(typeFace: *TypeFace, size, refSize, spread: u32, atlasMode, intent: FontRenderMode, forceBold, forceItalic: bool)->*Font
    {
        Swag.assert(typeFace != null)
        Swag.assert(size > 0)

        for it in .fonts
        {
            let font = unwrap it
            if font.cache.typeFace == typeFace and
               font.size == size and
               font.cache.refSize == refSize and
               font.cache.spread == spread and
               font.cache.renderMode == atlasMode and
               font.mode == intent and
               font.forceBold == forceBold and
               font.forceItalic == forceItalic
            {
                return font
            }
        }

        let cache = .acquireGlyphCache(typeFace, refSize, spread, atlasMode, forceBold, forceItalic)
        let font  = .fonts.addNew()
        font.owner       = me
        font.cache       = cache
        font.mode        = intent
        font.size        = size
        font.forceBold   = forceBold
        font.forceItalic = forceItalic

        let s = cast(f32, size) / cast(f32, refSize)
        font.ascent        = cache.ascent * s
        font.descent       = cache.descent * s
        font.height        = cache.height * s
        font.capHeight     = cache.capHeight * s
        font.underlinePos  = cache.underlinePos * s
        font.underlineSize = cache.underlineSize * s

        return font
    }

    // Creates a font from an existing typeface and draw size.
    //
    // `mode` selects the rendering technique. `Auto`, the default, adapts between bitmap and MSDF
    // rendering at draw time. The returned view is owned by this cache; never delete it.
    mtd createFont(typeFace: *TypeFace, size: u32, mode = FontRenderMode.Auto, forceBold = false, forceItalic = false)->*Font
    {
        switch mode
        {
        case .Bitmap:

            // Classic grayscale bitmap, rasterized at the exact pixel size.
            return .createView(typeFace, size, size, 0, .Bitmap, .Bitmap, forceBold, forceItalic)

        case .Msdf:

            // Multi-channel SDF, size-independent reference atlas.
            return .createView(typeFace, size, RefEmSize, RefEmSpread, .Msdf, .Msdf, forceBold, forceItalic)

        case .Auto:

            // An MSDF reference view substitutes a crisp bitmap at small on-screen sizes.
            return .createView(typeFace, size, RefEmSize, RefEmSpread, .Msdf, .Auto, forceBold, forceItalic)
        }
    }

    // Loads a typeface file and creates a font at the requested draw size.
    //
    // The file is loaded by [[Pixel.TypeFace.load]], which reports a missing or malformed file
    // through `fail`. Typefaces are shared process-wide: they are immutable parsed files with no
    // graphics resource of their own, so loading the same one through two caches parses it once.
    mtd createFont(fullName: string, size: u32, mode = FontRenderMode.Auto, forceBold = false, forceItalic = false)->*Font fail
    {
        Swag.assert(fullName.count != 0)
        let typeFace = try TypeFace.load(fullName)
        return .createFont(typeFace, size, mode, forceBold, forceItalic)
    }
}

public impl Font
{
    // Returns the factor that scales reference-size glyph metrics to this font's draw size.
    mtd const scale()->f32 => cast(f32, .size) / cast(f32, .cache.refSize)

    // Returns the distance from the middle of a line box to the middle of the text a reader sees in it.
    //
    // A line box reaches from the ascender to the descender, but a word is read on its capitals,
    // and the two middles are not the same point: the ascender keeps room above the capitals for
    // accents the word may not carry, and the descender keeps room below the baseline for tails it
    // may not carry either. The sign therefore belongs to the face, not to the rule — a text face
    // with generous accent room reads low in its line box, a compact one reads high. Add it to the
    // center of a rectangle a single line box is centered in to place anything that has to look
    // level with that line, such as a leading icon or a check mark.
    mtd const opticalOffset()->f32 => (.ascent + .descent - .capHeight) * 0.5

    // Returns the top of an item `size` pixels tall placed level with a line of this font centered on `centerY`.
    mtd const opticalTop(centerY, size: f32)->f32 => centerY + .opticalOffset() - size * 0.5

    // Returns the top of a line box of this font whose capitals are centered on `centerY`.
    //
    // This is how a single line is centered in something a reader sees the edges of — a field, a
    // cell, a button. Centering the line *box* instead hands the placement to the internal leading
    // of the face: two fields of one form, one set in the interface face and one in the fixed-width
    // one, then put their words on centers a couple of pixels apart, and neither on the center of
    // the frame around it. What the eye compares is the ink, so it is the ink that is centered.
    mtd const opticalLineTop(centerY: f32)->f32 => centerY - .height * 0.5 - .opticalOffset()

    // Returns the render mode requested at creation, which can be `Auto`.
    mtd const renderMode()->FontRenderMode => .mode

    // Resolves the font used to draw a Unicode character, including configured fallbacks.
    //
    // The returned view belongs to the same cache and has the same size, reference units,
    // and rendering mode. If no face covers `c`, returns this font for its missing glyph.
    // System lookup can load font data. With `searchSystemFallback: false`, only configured
    // faces and the font's cached resolutions are used. A skipped search leaves no cached miss.
    //
    // This resolves individual scalars; it does not perform cluster shaping or bidi layout.
    #[Swag.Trusted("Only the table of fallback fonts grows, and nothing shows it")]
    mtd resolveRune(c: rune, searchSystemFallback = true)->*Font
    {
        if .glyphIndex(c)
        {
            return me
        }

        if not isFontFallbackRune(c)
        {
            return me
        }

        if let found = .fallbackFonts.tryFind(c)
        {
            return found.value
        }

        var face: maybe *TypeFace
        for candidate in .owner.fallbackTypeFaces
        {
            if candidate.face.hasChar(c)
            {
                face = candidate
                break
            }
        }

        if not face and .owner.useSystemFallback
        {
            if not searchSystemFallback
            {
                return me
            }

            face = FontFamily.findSystemFallback(c, .cache.typeFace.isBold() or .cache.typeFace.forceBold or .forceBold, .cache.typeFace.isItalic() or .cache.typeFace.forceItalic or .forceItalic)
        }

        let resolved = face ? .withTypeFace(face) : me
        .fallbackFonts.add(c, resolved)
        return resolved
    }

    internal mtd withTypeFace(face: *TypeFace)->*Font
    {
        let bold   = .cache.typeFace.isBold() or .cache.typeFace.forceBold or .forceBold
        let italic = .cache.typeFace.isItalic() or .cache.typeFace.forceItalic or .forceItalic
        return .owner.createFont(face, .size, .mode, bold and not (face.isBold() or face.forceBold), italic and not (face.isItalic() or face.forceItalic))
    }

    // Returns a rune's descriptor, including fallback, in this font's reference-size units.
    mtd getGlyphDesc(c: rune)->*const GlyphDesc => .resolveRune(c).cache.getGlyphDesc(c)

    // Returns the descriptor of a glyph index of this font's typeface, in reference-size pixels.
    mtd getGlyphDescByIndex(glyphIndex: u32)->*const GlyphDesc => .cache.getGlyphDescByIndex(glyphIndex)

    // Returns the descriptor of a glyph index with its metrics, whether or not it was ever drawn.
    //
    // It is the descriptor [[Pixel.Font.getGlyphDescByIndex]] returns, except that a distance-field
    // glyph gets its `uv` and `atlasIndex` only once something draws it. A field costs far more
    // than the metrics, and an automatic font measures many glyphs it then draws as bitmaps.
    mtd getGlyphMetrics(glyphIndex: u32)->*const GlyphDesc => .cache.getGlyphMetrics(glyphIndex)

    // Returns a glyph's horizontal advance in the font cache's reference-size pixels.
    // Loads the metrics without allocating an atlas or generating bitmap coverage.
    mtd referenceGlyphAdvance(glyphIndex: u32)->f32 fail
    {
        let cache = .cache
        if let entry = cache.glyphRef.tryFind(glyphIndex)
        {
            return cast(*const GlyphDesc, entry.value).advanceX
        }

        let typeFace = cache.typeFace
        Sync.scopedLock(ref typeFace.glyphMutex)
        try typeFace.face.setPixelSize(0, cache.refSize)
        try typeFace.face.loadGlyph(glyphIndex)
        return typeFace.face.glyph.advance.x / 64.0
    }

    // Returns a rune's glyph index in this typeface alone, or zero when absent.
    //
    // Use [[Pixel.Font.resolveRune]] first when fallback is wanted. Glyph indices are local
    // to a face; explicit indices, PDF encodings, and glyph-name lookups never use fallback.
    mtd glyphIndex(c: rune)->u32 => .cache.typeFace.face.glyphIndex(c)

    // Returns the glyph index a PostScript glyph name selects, or zero when the typeface
    // names no glyph so.
    //
    // A CFF or Type 1 program keys its outlines by name, which is how a document format
    // addresses them; a TrueType face names none and always answers zero.
    mtd glyphIndexByName(name: string)->u32 => .cache.typeFace.face.glyphIndexByName(name)

    // Returns the glyph index the typeface's own built-in encoding places at one code.
    //
    // This is the encoding the font program declares, not a Unicode map. Zero is returned
    // for a typeface that declares none, and for an unused code.
    mtd glyphIndexByCode(code: u32)->u32 => .cache.typeFace.face.glyphIndexByCode(code)

    // Returns the glyph index a character identifier selects in a CID-keyed typeface.
    //
    // Zero is returned for any typeface that is not CID-keyed.
    mtd glyphIndexByCid(cid: u32)->u32
        where ends any Face.size => .cache.typeFace.face.glyphIndexByCid(cid)

    // Returns the horizontal kerning between two glyph indices, in pixels at the drawing size.
    //
    // Returns zero when the typeface carries no kerning for the pair. Pass the indices
    // returned by [[Pixel.Font.glyphIndex]].
    mtd kerning(leftIndex, rightIndex: u32)->f32 => .cache.kerning(leftIndex, rightIndex)

    // Resolves the concrete font for an on-screen pixel size.
    //
    // `effectivePx` is the glyph size in physical device pixels, including zoom and
    // display scale. An MSDF font returns itself: it is size independent. A bitmap
    // font re-rasterizes at the effective size when it differs from its own, so the
    // atlas always matches the device pixels it lands on. An automatic font uses the
    // size-independent MSDF view at or above the automatic quality threshold, and a
    // crisp bitmap rasterized at the exact device pixel size below it.
    func resolveDrawFont(font: *Font, effectivePx: f32)->*Font
    {
        if font.mode == .Bitmap
        {
            let px = cast(s32, Math.max(Math.round(effectivePx), 1.0))
            if px == font.cache.refSize
            {
                return font
            }

            return font.owner.createView(font.cache.typeFace, font.size, cast(u32, px), 0, .Bitmap, .Bitmap, font.forceBold, font.forceItalic)
        }

        if font.mode != .Auto
        {
            return font
        }

        if effectivePx >= AutoMsdfMinPx
        {
            return font
        }

        var px = cast(s32, Math.round(effectivePx))
        px = Math.clamp(px, 1, cast(s32, AutoMsdfMinPx))
        return font.owner.createView(font.cache.typeFace, font.size, cast(u32, px), 0, .Bitmap, .Bitmap, font.forceBold, font.forceItalic)
    }
}

impl GlyphCache
{
    // Releases atlas descriptors and cached kerning data owned by this cache.
    mtd opDrop()
    {
        for _, v in .glyphRef
        {
            Memory.delete(v)
        }

        .glyphRef.free()
        .kernRef.free()
    }

    // Returns horizontal kerning in reference-size pixels.
    //
    // Returns 0 when the typeface has no kerning pair for the pair.
    #[Swag.Trusted("Only the table of kerning pairs grows, and nothing shows it")]
    mtd kerning(leftIndex, rightIndex: u32)->f32
    {
        // Most fonts carry no legacy 'kern' table: skip the per-pair hash lookup entirely.
        if not .hasKerning or not leftIndex or not rightIndex
        {
            return 0
        }

        let key = (cast(u64, leftIndex) << 32) | cast(u64, rightIndex)
        if let here = .kernRef.tryFind(key)
        {
            return here.value
        }

        // 'kern' is scaled to the current pixel size, so query it at the reference size.
        Sync.scopedLock(ref .typeFace.glyphMutex)
        expect .typeFace.face.setPixelSize(0, .refSize)
        let kv = .typeFace.face.getKerning(leftIndex, rightIndex)
        let px = kv.x / 64.0
        .kernRef.add(key, px)
        return px
    }

    // Returns the descriptor of a rune, rendered at the reference size on first use.
    mtd getGlyphDesc(c: rune)->*const GlyphDesc => .getGlyphDescByIndex(.typeFace.face.glyphIndex(c))

    // Rasterizes a typeface glyph into the face bitmap using this cache's mode.
    //
    // A bitmap glyph is rasterized with its pen `subpixel` / `SubpixelPositions` of a pixel
    // right of the origin; an MSDF glyph is size independent and ignores it.
    //
    // This is a low-level cache operation; [[Pixel.GlyphCache.getGlyphDescByIndex]]
    // normally invokes it automatically when a descriptor is first requested.
    mtd renderGlyphBitmap(glyphIndex: u32, subpixel: u32 = 0) fail
    {
        Sync.scopedLock(ref .typeFace.glyphMutex)
        try .renderGlyphBitmapLocked(glyphIndex, subpixel)
    }

    private mtd renderGlyphBitmapLocked(glyphIndex, subpixel: u32) fail
    {
        switch .renderMode
        {
        case .Msdf:
            discard try .typeFace.renderGlyphMsdfByIndexLocked(glyphIndex, .refSize, .spread, .forceBold, .forceItalic)

        default:
            let penOffsetX = cast(f32, subpixel % SubpixelPositions) / cast(f32, SubpixelPositions)
            discard try .typeFace.renderGlyphByIndexLocked(glyphIndex, .refSize, .forceBold, .forceItalic, penOffsetX)
        }
    }

    // Returns the descriptor of a glyph index, rendered at the reference size on first use.
    //
    // `subpixel` selects the rasterization of a bitmap glyph drawn with its pen `subpixel` /
    // `SubpixelPositions` of a device pixel right of a whole pixel; its `shiftX` and bitmap
    // carry that offset, and its advance is the same at every position. An MSDF glyph has one
    // rasterization, returned for every position.
    mtd getGlyphDescByIndex(glyphIndex: u32, subpixel: u32 = 0)->*const GlyphDesc
    {
        let desc = .getGlyphMetrics(glyphIndex, subpixel)
        .requireInk(desc)
        return desc
    }

    // Puts a glyph that was only measured in the atlas, before a draw samples it.
    #[Swag.Trusted("Only the atlases of the cache grow, and nothing shows them")]
    mtd requireInk(desc: *const GlyphDesc)
    {
        if desc.atlasIndex >= 0 or desc.width == 0 or desc.height == 0
        {
            return
        }

        // Only a distance-field glyph, which has a single position, waits for its ink.
        let entry = .glyphRef.tryFind(desc.glyphIndex)
        if entry
        {
            Sync.scopedLock(ref .typeFace.glyphMutex)
            discard catch .renderGlyphBitmapLocked(desc.glyphIndex, 0)
            .storeBitmapLocked(entry.value)
        }
    }

    // Returns the descriptor of a glyph index, measured at the reference size on first use.
    //
    // A bitmap glyph is rasterized at once. A distance field is left to
    // [[Pixel.GlyphCache.requireInk]].
    #[Swag.Trusted("Only the tables of the cache grow, and nothing shows them")]
    mtd getGlyphMetrics(glyphIndex: u32, subpixel: u32 = 0)->*const GlyphDesc
    {
        let position = .renderMode == .Msdf ? 0 : subpixel % SubpixelPositions
        let key      = glyphIndex | (position << 28)
        let entry    = .glyphRef.tryFind(key)
        if entry
        {
            return cast(*const GlyphDesc, entry.value)
        }

        // Separate renderer caches share one mutable face. Keep its slot stable through
        // rasterization, the atlas copy and the metrics read; a render-only lock is too short.
        Sync.scopedLock(ref .typeFace.glyphMutex)
        let glyph = ref .typeFace.face.glyph
        let refr  = Memory.new!{GlyphDesc}()
        .glyphRef.add(key, refr)
        refr.cache      = me
        refr.glyphIndex = glyphIndex
        if .renderMode.isDistanceField()
        {
            let field = catch .typeFace.measureGlyphMsdfByIndexLocked(glyphIndex, .refSize, .spread, .forceBold, .forceItalic) orelse {0, 0, 0, 0}
            refr.width  = field.width
            refr.height = field.rows
            refr.shiftX = field.left
            refr.shiftY = field.top
        }
        else
        {
            discard catch .renderGlyphBitmapLocked(glyphIndex, position)
            refr.width  = glyph.bitmap.width
            refr.height = glyph.bitmap.rows
            refr.shiftX = glyph.bitmapLeft
            refr.shiftY = glyph.bitmapTop
            .storeBitmapLocked(refr)
        }

        refr.advanceX = glyph.advance.x / 64.0
        refr.advanceY = glyph.advance.y / 64.0
        return refr
    }

    // Copies the bitmap the typeface has just rendered into the atlas, and tells `refr` where it is.
    private mtd storeBitmapLocked(refr: *GlyphDesc)
    {
        let bpp    = .renderMode.bytesPerPixel()
        let bmpRef = ref .typeFace.face.glyph.bitmap
        if bmpRef.width == 0 or bmpRef.rows == 0
        {
            return
        }

        // Glyph width in bytes (atlas columns are measured in bytes, rows in pixels)
        let rowBytes = bmpRef.width * bpp

        // A distance-field atlas is mipmapped, and each level of its chain averages blocks of
        // texels. A glyph that starts on a block boundary and fills whole blocks reads the same
        // whatever was packed beside it, so a text renders alike whichever texts came first. The
        // cell is the spread every glyph keeps as its margin, and the chain stops at that size.
        let cell      = .renderMode.isDistanceField() ? RefEmSpread : 1_u32
        let cellBytes = ((bmpRef.width + cell - 1) / cell) * cell * bpp
        let cellRows  = cast(s32, ((bmpRef.rows + cell - 1) / cell) * cell)

        // A sample at the border of a glyph also reads the texels beyond it. The channels of a
        // distance field disagree far from the ink, and blending those of two glyphs raises the
        // median into a false edge. One empty cell between glyphs leaves nothing to blend with,
        // at every level of the chain.
        let gutter = .renderMode.isDistanceField() ? cell : 0_u32

        // Creates a new atlas if this is the first time, or if the last atlas is full
        var atlas = .atlases.count ? ref .atlases.storage()[.atlases.count - 1] : null
        if atlas
        {
            let a = atlas
            if a.curX + cellBytes > a.width
            {
                a.curX = 0
                if a.nextY + cellRows > a.height
                {
                    atlas = null
                }
                else
                {
                    a.curY = a.nextY
                }
            }
            else if a.curY + cellRows > a.height
            {
                atlas = null
            }
        }

        if not atlas
        {
            var newAtlas: GlyphAtlas
            newAtlas.bytesPerPixel = bpp
            let atlasSide = Math.roundUpToPowerOf2(Math.max(.refSize * 4, Math.max(bmpRef.width, bmpRef.rows) * 2))
            newAtlas.width  = atlasSide * newAtlas.bytesPerPixel
            newAtlas.height = atlasSide
            newAtlas.data.resize(cast(u64, newAtlas.width) * newAtlas.height)
            let data = newAtlas.data.storage()
            Memory.clear(data, newAtlas.data.count)
            .atlases.add(newAtlas)
            atlas = ref .atlases.storage()[.atlases.count - 1]
        }

        let ca = atlas
        let x  = ca.curX
        let y  = ca.curY
        ca.curX  += cellBytes + gutter * bpp
        ca.nextY = Math.max(ca.nextY, ca.curY + cellRows + cast(s32, gutter))

        // Copy the rendered glyph to the atlas datas
        let pixels = ca.data.toSlice()
        for row in cast(u64, bmpRef.rows)
        {
            let source = row * cast(u64, bmpRef.pitch)
            let target = (ca.height - 1 - cast(u64, y) - row) * ca.width + cast(u64, x)
            Slice.copy(pixels[target until target + rowBytes], bmpRef.buffer[source until source + rowBytes])
        }

        // 'x' and the atlas width are measured in bytes; both numerator and
        // denominator carry the bpp factor, so the resulting uv stays correct.
        let widthf  = cast(f32, ca.width)
        let heightf = cast(f32, ca.height)
        refr.uv.x      = x / widthf
        refr.uv.y      = y / heightf
        refr.uv.width  = cast(f32, rowBytes) / widthf
        refr.uv.height = refr.height / heightf

        refr.atlasIndex = cast(u32, (.atlases.count - 1))

        ca.markDirty(cast(u32, x) / bpp, ca.height - cast(u32, y) - bmpRef.rows, bmpRef.width, bmpRef.rows)
        .dirty = .dirty or ca.dirty
    }
}
