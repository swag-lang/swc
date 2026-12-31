#global public

using Core, Pixel

private const DefaultImageName = "../theme/widgets.svg"

private const DefaultIconsName = "../theme/icons.svg"

private const DefaultImage = #include(DefaultImageName)
private const DefaultIcons = #include(DefaultIconsName)

// Parsed theme art and its cached rasterizations, the backing type of a [[Gui.Theme]].
//
// The embedded sources are shared by every default Theme instance; a theme with resource
// overrides owns a separate cache. Embedded SVG is parsed only when a requested size has no
// shipped raster, once per process (same sharing policy as the TypeFace/Font caches). Every
// piece of theme art is a vector document, and rasterizing one depends on the requested size and
// scale alone, so the results are cached beside the drawings: widget atlases here by scale, icon
// sheets inside the [[Gui.IconAtlas]] by cell size. A process that builds many themes — a test
// executable creates one per headless host — then pays for the rasterization of each sheet once
// rather than once per theme.
#[Swag.Opaque]
internal struct ThemeImages
{
    lock:           Swag.Mutex
    initialized:    bool
    widgetsSource:  maybe string     // Static stock source, parsed only for an uncached scale.
    widgets:        Svg.Drawing      // Vector widgets atlas, parsed once.
    widgetsRasters: HashTable!{s32, *Image}     // Raster image addresses stay stable as scales are added.
    icons:          IconAtlas        // Vector icon set, parsed once, with its own frames.
}

impl ThemeImages
{
    // Releases the theme-owned widget raster images.
    mtd opDrop()
    {
        Sync.scopedLock(ref .lock)
        for _, image in .widgetsRasters
        {
            Memory.delete(image)
        }
    }
}

// Bundle names of the theme resources. The `Default*Name` constants above are include
// paths relative to this file; these are the logical names a disk folder overrides.
private const ResImageName               = "theme/widgets.svg"
private const ResIconsName               = "theme/icons.svg"
private const ResFontRegularName         = "theme/inter-regular.ttf"
private const ResFontBoldName            = "theme/inter-bold.ttf"
private const ResFontBoldItalicName      = "theme/inter-bolditalic.ttf"
private const ResFontItalicName          = "theme/inter-italic.ttf"
private const ResFontLightName           = "theme/inter-light.ttf"
private const ResFontSemiBoldName        = "theme/inter-semibold.ttf"
private const ResFontSerifRegularName    = "theme/liberation-serif-regular.ttf"
private const ResFontSerifBoldName       = "theme/liberation-serif-bold.ttf"
private const ResFontSerifBoldItalicName = "theme/liberation-serif-bolditalic.ttf"
private const ResFontSerifItalicName     = "theme/liberation-serif-italic.ttf"
private const ResFontFsRegularName       = "theme/robotomono-regular.ttf"
private const ResFontFsBoldName          = "theme/robotomono-bold.ttf"
private const ResFontFsBoldItalicName    = "theme/robotomono-bolditalic.ttf"
private const ResFontFsItalicName        = "theme/robotomono-italic.ttf"

// One face of a family that the module holds: the name of its resource, and the number of bytes of its program.
private struct EmbeddedFont
{
    name: string
    size: u64
}

// The faces of a family, one after the other in one stream: together they take a third less room than apart.
//
// `tools/std/gui/compress-theme-fonts.swgs` writes the streams, with the faces in this order.
private struct EmbeddedFontFamily
{
    bytes: [..] const u8
    fonts: [..] const EmbeddedFont
}

private const MaxFamilyFonts = 6_u64

// The faces of a family, once its stream is decoded.
private struct EmbeddedFaces
{
    lock:  Swag.Mutex
    faces: [MaxFamilyFonts] maybe *const TypeFace     // In the order of [[EmbeddedFontFamily.fonts]]
}

private const EmbeddedFontFamilies: [3] EmbeddedFontFamily = [
    {#include("../theme/inter.ttf.zst"), [{ResFontRegularName, 349252},
                                          {ResFontLightName, 350456},
                                          {ResFontSemiBoldName, 357356},
                                          {ResFontBoldName, 358040},
                                          {ResFontBoldItalicName, 363676},
                                          {ResFontItalicName, 355768}]},
    {#include("../theme/liberation-serif.ttf.zst"), [{ResFontSerifRegularName, 393692},
                                                     {ResFontSerifBoldName, 370196},
                                                     {ResFontSerifBoldItalicName, 376892},
                                                     {ResFontSerifItalicName, 375760}]},
    {#include("../theme/robotomono.ttf.zst"), [{ResFontFsRegularName, 112300},
                                               {ResFontFsItalicName, 125064},
                                               {ResFontFsBoldItalicName, 122544},
                                               {ResFontFsBoldName, 113232}]}]

// System font file names preferred for CJK document text. The first available face is optional:
// applications still have the embedded theme face on minimal installations.
private const CjkFontCandidates: [5] string = ["YuGothR.ttc", "msgothic.ttc", "meiryo.ttc", "NotoSansCJK-Regular.ttc", "NotoSansJP-Regular.otf"]

private var g_DefaultThemeImages: ThemeImages
private var g_EmbeddedFaces:      [EmbeddedFontFamilies.count] EmbeddedFaces

// Registers the embedded theme art and fonts as the fallback providers of `bundle`.
//
// The application calls this before the first surface exists, so a disk folder added
// to the bundle can override any of these names while a bare application keeps the
// compiled-in theme without any configuration.
internal func registerDefaultThemeResources(bundle: *Resources.Bundle)
    where ends bundle.embedded
{
    bundle.addEmbedded(ResImageName, DefaultImage)
    bundle.addEmbedded(ResIconsName, DefaultIcons)
    for family in EmbeddedFontFamilies
    {
        var start = 0_u64
        for font in family.fonts
        {
            bundle.addEmbeddedZstd(font.name, family.bytes, start, font.size)
            start += font.size
        }
    }
}

// Creates the typeface behind one theme font resource, honoring a disk override.
//
// The process-wide typeface cache is keyed by name. Include the override's digest so
// distinct bundles and edits to the same file cannot reuse an older face. An override
// that cannot be read or parsed falls back to the embedded face.
private func themeTypeFace(res: *const Resources.Bundle, name: string)->*const TypeFace fail
{
    if res.isOverridden(name)
    {
        var loadErrOutcome: Swag.Error
        var bytes: #decltype(expect res.load(name))
        catch { bytes = try res.load(name) } into loadErrOutcome
        let loadErr = loadErrOutcome.value()
        if loadErr == null
        {
            var overrideName: String = name
            overrideName += "#override"
            for word in Hash.Sha256.compute(bytes.toSlice())
            {
                overrideName += Format.toString("#%", word)
            }

            catch { return try TypeFace.create(overrideName.toString(), bytes.toSlice()) }
        }
    }

    for ref entry in res.embedded where entry.name == name
    {
        return entry.compression == .None ? try TypeFace.create(name, unwrap entry.bytes) : try embeddedFontTypeFace(name)
    }

    fail Errors.FileNotFoundError{fileName: Errors.mkString(name)}
}

// Returns the face of a font that the module holds.
private func embeddedFontTypeFace(name: string)->*const TypeFace fail
{
    for ref family, index in EmbeddedFontFamilies
    {
        for ref font, place in family.fonts where font.name == name
        {
            try loadEmbeddedFamily(index)
            return unwrap g_EmbeddedFaces[index].faces[place]
        }
    }

    fail Errors.FileNotFoundError{fileName: Errors.mkString(name)}
}

// Creates the faces of a family, all at once: they come out of its stream together, and a theme needs them all.
private func loadEmbeddedFamily(index: u64) fail
{
    let loaded = ref g_EmbeddedFaces[index]
    let family = ref EmbeddedFontFamilies[index]
    Sync.scopedLock(ref loaded.lock)
    if loaded.faces[family.fonts.count - 1]
    {
        return
    }

    let bytes = try Compress.Zstd.decompress(family.bytes, Swag.U64.Max)
    var start = 0_u64
    for ref font, place in family.fonts
    {
        loaded.faces[place] = try TypeFace.create(font.name, bytes.toSlice()[start to][0 until font.size])
        start += font.size
    }
}

// Returns the typeface compiled into the module that is closest to a shape.
//
// It is the interface face, or its fixed-pitch companion when `fixedPitch` is set, in the
// nearest of the regular, bold, italic and bold italic styles both carry. Use it for content
// that must draw the same on every machine, and as the last resort of a search through the
// installed fonts: it needs no window, no theme and no font on the machine. A theme whose
// resources override the interface font is not consulted. The face is shared and belongs to
// Pixel; never delete it. Parsing the embedded program fails only if the module is damaged.
//
// ```swag
// let face = try Gui.embeddedTypeFace(false, .Bold)
// let font = cache.createFont(face, 13)
// ```
func embeddedTypeFace(fixedPitch: bool, style: FontFamilyStyle)->*const TypeFace fail
{
    let bold   = style == .Bold or style == .BoldItalic or style == .SemiBold
    let italic = style == .Italic or style == .BoldItalic
    if fixedPitch
    {
        if bold and italic
        {
            return try embeddedFontTypeFace(ResFontFsBoldItalicName)
        }

        if bold
        {
            return try embeddedFontTypeFace(ResFontFsBoldName)
        }

        if italic
        {
            return try embeddedFontTypeFace(ResFontFsItalicName)
        }

        return try embeddedFontTypeFace(ResFontFsRegularName)
    }

    if bold and italic
    {
        return try embeddedFontTypeFace(ResFontBoldItalicName)
    }

    if bold
    {
        return try embeddedFontTypeFace(ResFontBoldName)
    }

    if italic
    {
        return try embeddedFontTypeFace(ResFontItalicName)
    }

    return try embeddedFontTypeFace(ResFontRegularName)
}

private func systemCjkTypeFace()->maybe *const TypeFace fail
{
    for name in CjkFontCandidates
    {
        if not TypeFace.exists(name)
        {
            continue
        }

        return try TypeFace.load(name)
    }

    return null
}

private func defaultThemeImages()->*ThemeImages
{
    let cache = ref g_DefaultThemeImages
    Sync.scopedLock(ref cache.lock)
    if not cache.initialized
    {
        // The include payloads own their bytes for the process lifetime. Borrow them as strings
        // so unsupported sizes can still parse them without retaining another copy.
        cache.widgetsSource       = Swag.makeString(DefaultImage.buffer, DefaultImage.count)
        cache.icons.pendingSource = Swag.makeString(DefaultIcons.buffer, DefaultIcons.count)
        cache.icons.embedded      = true
        cache.initialized         = true
    }

    return cache
}

// Returns the shared widgets atlas rasterized at `scale` device pixels per authored texel.
//
// The stock atlas decodes a lossless embedded PNG at common scales. Other scales and custom art
// are rasterized on the processor. Each parsed document caches rasterizations by scale.
// Embedded art shares that cache across themes; disk overrides keep a cache owned by their theme.
internal func themeWidgetsImage(cache: *ThemeImages, scale: f32)->*Image
{
    Sync.scopedLock(ref cache.lock)

    let key   = cast(s32, scale)
    let found = cache.widgetsRasters.tryFind(key)
    if found
    {
        return found.value
    }

    if cache == ref g_DefaultThemeImages
    {
        let bytes = themeWidgetRaster(key)
        if bytes
        {
            let image = Memory.new!{Image}()
            deref image = decodeThemeRaster(bytes)
            cache.widgetsRasters.add(key, image)
            return image
        }
    }

    if let source = cache.widgetsSource
    {
        cache.widgets       = expect Svg.Drawing.parseVector(source)
        cache.widgetsSource = null
    }

    let w = cast(s32, Math.round(cache.widgets.width * scale))
    let h = cast(s32, Math.round(cache.widgets.height * scale))

    // Rasterize with strong supersampling so tile edges carry exact coverage; cap
    // the internal buffer so a dense display keeps the one-time cost bounded.
    var ss = 4_u8
    while ss > 1 and w * cast(s32, ss) > 4096
    {
        ss /= 2
    }

    let image = Memory.new!{Image}()
    deref image = cache.widgets.rasterize(w, h, ss)
    cache.widgetsRasters.add(key, image)
    return image
}

// A theme with disk art owns its parsed documents. Another bundle, or a later theme created
// after a file changes, must not inherit a raster made from different bytes.
private func themeDrawing(resources: *const Resources.Bundle, name: string, embedded: [..] const u8)->Svg.Drawing
{
    if resources.isOverridden(name)
    {
        var loadErrOutcome: Swag.Error
        var bytes: #decltype(expect resources.load(name))
        catch { bytes = try resources.load(name) } into loadErrOutcome
        let loadErr = loadErrOutcome.value()
        if loadErr == null and not bytes.isEmpty()
        {
            var parseErrOutcome: Swag.Error
            var drawing:         #decltype(expect Svg.Drawing.parseVector(Swag.makeString(bytes.storage(), bytes.count)))
            catch { drawing = try Svg.Drawing.parseVector(Swag.makeString(bytes.storage(), bytes.count)) } into parseErrOutcome
            let parseErr = parseErrOutcome.value()
            if parseErr == null
            {
                return drawing
            }
        }
    }

    return expect Svg.Drawing.parseVector(Swag.makeString(embedded.buffer, embedded.count))
}

// Owns decoded theme textures, icon atlases, typefaces, and derived font families.
struct ThemeResources
{
    public
    {
        imgWidgets: Texture     // Widgets atlas texture, rasterized from the vector theme document.
        atlasScale: f32         // Device pixels per authored atlas texel; zero until the atlas is built.
        icons:      IconSet     // The theme icon set, rasterized on demand per size and scale.

        late
        {
            #[Swag.View]
            defaultTypeFaceR:       *const TypeFace     // Regular face of the interface font.
            #[Swag.View]
            defaultTypeFaceB:       *const TypeFace     // Bold face of the interface font.
            #[Swag.View]
            defaultTypeFaceI:       *const TypeFace     // Italic face of the interface font.
            #[Swag.View]
            defaultTypeFaceBI:      *const TypeFace     // Bold italic face of the interface font.
            #[Swag.View]
            defaultTypeFaceL:       *const TypeFace     // Light face of the interface font.
            #[Swag.View]
            defaultTypeFaceSB:      *const TypeFace     // Semibold face of the interface font.
            #[Swag.View]
            defaultSerifTypeFaceR:  *const TypeFace     // Regular face of the serif document font.
            #[Swag.View]
            defaultSerifTypeFaceB:  *const TypeFace     // Bold face of the serif document font.
            #[Swag.View]
            defaultSerifTypeFaceI:  *const TypeFace     // Italic face of the serif document font.
            #[Swag.View]
            defaultSerifTypeFaceBI: *const TypeFace     // Bold italic face of the serif document font.
            #[Swag.View]
            defaultFsTypeFaceR:     *const TypeFace     // Regular face of the fixed-width font.
            #[Swag.View]
            defaultFsTypeFaceB:     *const TypeFace     // Bold face of the fixed-width font.
            #[Swag.View]
            defaultFsTypeFaceI:     *const TypeFace     // Italic face of the fixed-width font.
            #[Swag.View]
            defaultFsTypeFaceBI:    *const TypeFace     // Bold italic face of the fixed-width font.
        }

        fontDefault:   FontFamily     // Interface font family at the default font size of the metrics.
        fontDefaultFs: FontFamily     // Fixed-width font family at the default fixed font size of the metrics.
    }

    #[Swag.View]
    cjkTypeFace:         maybe *const TypeFace     // System face covering CJK text, or `null` when none was found.
    cjkTypeFaceResolved: bool     // Whether the system was already searched for that face.
}

// Groups all render resources, colors, metrics, and atlas rectangles for one GUI theme.
struct Theme
{
    public
    {
        res:     ThemeResources      // Decoded art, fonts, and font families of the theme.
        rects:   ThemeImageRects     // Regions of the theme atlas each part is drawn from.
        metrics: ThemeMetrics        // Logical dimensions, spacing, and timings.
        colors:  ThemeColors         // One color per painted part, derived from `palette`.

        // The tokens the colors were derived from. A theme sheet that names one of them
        // re-derives the whole palette, which is what makes a theme file thirty lines rather
        // than three hundred; a sheet that names a color instead overrides that one part.
        readonly palette: ThemePalette

        // Whether the theme was set up. A theme is established once against a renderer, so the
        // flag is a result to read, never a switch to flip.
        readonly initialized: bool
    }

    // Font storage of the renderer this theme was set up against; borrowed, never owned. Every
    // font the theme hands out therefore lives exactly as long as the renderer that will draw it.
    #[Swag.View]
    late fonts: *Pixel.FontCache

    #[Swag.View]
    images:      maybe *ThemeImages
    ownedImages: maybe *ThemeImages

    placeFolders: Array!{String}     // Where the folders of the system stand, asked once.
}

impl Theme
{
    // Applies a theme sheet to this theme.
    //
    // A sheet is a tweak text with up to four folders whose keys are the reflected field
    // names of [[Gui.ThemePalette]], [[Gui.ThemeColors]], [[Gui.ThemeMetrics]] and
    // [[Gui.ThemeImageRects]]. An omitted key keeps its current value, so a sheet only
    // describes what it changes, and `$name` copies another key of the same folder:
    //
    // ```
    // /ThemePalette
    // ground             0xFF161310
    // text               0xFFEDE4D4
    // signature.mark     0xFFD79921
    // signature.ground   0xFFD79921
    // signature.onGround 0xFF161310
    // /ThemeColors
    // btnPush_Bk       0xFF202026
    // /ThemeMetrics
    // btnPush_Height   32
    // /ThemeImageRects
    // btnPush_Normal   {{1 29 27 27} 0}
    // btnPush_Hot      $btnPush_Normal
    // ```
    //
    // A whole theme is written in the first folder: naming any palette token re-derives
    // every color from the tokens, so a sheet of thirty lines answers for the three hundred
    // parts of the interface and cannot leave one of them behind. The other folders are for
    // the parts a theme wants different from what its own tokens derive, and they are read
    // after the derivation whatever order they appear in.
    //
    // An unknown key or a malformed value fails with [[Core.Errors.SyntaxError]] carrying
    // the line number; the theme keeps the values already applied before the error. Call
    // [[Gui.Application.notifyThemeChanged]] afterwards when the theme is already on screen.
    mtd applySheet(sheet: string) fail
    {
        // The two layers of a sheet cannot be filled in one pass: deriving the palette would
        // overwrite the individual parts the same text asks for. So the sheet is read twice,
        // each pass keeping the folders it owns and sending the others to a scratch copy —
        // which is also what lets a sheet name its folders in any order.
        var palette        = .palette
        var scratchColors  = .colors
        var scratchMetrics = .metrics
        var scratchRects   = .rects

        var tokens: File.TweakFile
        tokens.registerFolder!{ThemePalette}(ref palette)
        tokens.registerFolder!{ThemeColors}(ref scratchColors)
        tokens.registerFolder!{ThemeMetrics}(ref scratchMetrics)
        tokens.registerFolder!{ThemeImageRects}(ref scratchRects)
        try tokens.parse(sheet)

        if palette != .palette
        {
            .setPalette(palette)
        }

        var scratchPalette = .palette
        var parts: File.TweakFile
        parts.registerFolder!{ThemePalette}(ref scratchPalette)
        parts.registerFolder!{ThemeColors}(ref .colors)
        parts.registerFolder!{ThemeMetrics}(ref .metrics)
        parts.registerFolder!{ThemeImageRects}(ref .rects)
        try parts.parse(sheet)
    }

    // Derives every color of the theme from `palette`.
    //
    // The tokens are kept, so a later sheet that changes one of them re-derives from the
    // whole set rather than from the defaults.
    mtd setPalette(palette: ThemePalette)
    {
        .palette = palette
        .colors.apply(palette)
    }

    // Loads the theme sheet resource `name` from `resources` and applies it.
    mtd loadSheet(resources: *const Resources.Bundle, name: string) fail
    {
        let bytes = try resources.load(name)
        try .applySheet(cast(string, bytes.toSlice()))
    }

    // Applies Encre, the dark theme.
    //
    // Both shipped themes share the geometry of the charter, so changing theme changes colors
    // only: the measures declared by [[Gui.ThemeMetrics]] and [[Gui.ThemeImageRects]] stay as
    // they are, including any a sheet already set.
    mtd setDark()
    {
        .setPalette(ThemeColors.encrePalette())
    }

    // Applies Papier, the light theme. See [[Gui.Theme.setDark]].
    mtd setLight()
    {
        .setPalette(ThemeColors.papierPalette())
    }

    internal mtd freeDefault()
        where ends any ThemeImages
    {
        .res.icons.free()
        .res.icons.atlas = null
        if .ownedImages
        {
            Memory.delete(.ownedImages)
            .ownedImages = null
            .images      = null
        }
    }

    // Establishes the shared theme resources against `renderer`, sharp at `dpiScale`.
    //
    // The caller passes the density of the surface the theme is about to draw on, because
    // rasterizing the widgets atlas is the single most expensive step of a GUI startup and
    // [[Gui.Theme.ensureAtlasScale]] cannot reuse a coarser atlas: building at 1 first would
    // throw that work away on every scaled display. Fonts and vector art resolve through
    // `resources`; an unreadable or malformed disk override falls back to its embedded source.
    internal mtd setupDefault(renderer: IRenderer, resources: *const Resources.Bundle, dpiScale = 1.0_f32)
        where .res.icons.renderer keeps renderer
    {
        .initialized = true
        .fonts       = renderer.fontCache()
        .setDark()
        .findPlaceFolders()

        .images = defaultThemeImages()
        if resources.isOverridden(ResImageName) or resources.isOverridden(ResIconsName)
        {
            let images = Memory.new!{ThemeImages}()
            .ownedImages         = images
            .images              = images
            images.widgets       = themeDrawing(resources, ResImageName, DefaultImage)
            images.icons.drawing = themeDrawing(resources, ResIconsName, DefaultIcons)
            images.initialized   = true
        }

        .ensureAtlasScale(renderer, dpiScale)

        .res.icons.setup(renderer, ref .images.icons)

        .setupDefaultFonts(resources)
    }

    // Keeps the widgets atlas texture at least as sharp as `scale` device pixels per authored texel.
    //
    // The vector theme document is the source of truth; the atlas texture is only its cached
    // rasterization, rebuilt here so themed drawing stays one textured blit at native
    // resolution. The scale is rounded up to a whole number so the nine-slice source cuts of
    // [[Gui.ThemeImageRects]] stay on texel boundaries: on a fractional grid every tile border
    // would sample its neighbor. The atlas only sharpens; a request at or below the current
    // scale returns immediately, so a surface moving to a coarser monitor keeps the sharp
    // atlas, which minifies cleanly.
    mtd ensureAtlasScale(renderer: IRenderer, scale: f32)
    {
        let wanted = Math.max(Math.ceil(scale), 1.0)
        if wanted <= .res.atlasScale
        {
            return
        }

        let image    = themeWidgetsImage(.images orelse defaultThemeImages(), wanted)
        let uploaded = renderer.addImage(deref image)
        if not uploaded.isValid()
        {
            return
        }

        if .res.atlasScale > 0
        {
            renderer.removeTexture(ref .res.imgWidgets)
        }

        .res.imgWidgets = uploaded
        .res.atlasScale = wanted
    }

    // Sets up document fonts and light paper defaults for a renderer with no window.
    internal mtd setupDocumentFonts(renderer: IRenderer)
    {
        .setupDocumentFonts(renderer.fontCache())
    }

    // Sets up document fonts without creating a graphics surface to measure text.
    internal mtd setupDocumentFonts(fonts: *FontCache)
        where .fonts keeps fonts
        where .res.fontDefault.bold keeps fonts
        where .res.fontDefault.boldItalic keeps fonts
        where .res.fontDefault.italic keeps fonts
        where .res.fontDefault.light keeps fonts
        where .res.fontDefault.regular keeps fonts
        where .res.fontDefault.semiBold keeps fonts
        where .res.fontDefaultFs.bold keeps fonts
        where .res.fontDefaultFs.boldItalic keeps fonts
        where .res.fontDefaultFs.italic keeps fonts
        where .res.fontDefaultFs.regular keeps fonts
        where ends fonts
    {
        .fonts = fonts
        .setLight()
        var resources: Resources.Bundle
        registerDefaultThemeResources(ref resources)
        .setupDefaultFonts(ref resources)
    }

    // Borrows the typefaces of `other` to measure text against another font storage, such as the
    // one a worker owns. Typefaces are shared by every thread; the fonts made from them are not.
    internal mtd shareTypeFaces(other: *const Theme, fonts: *FontCache)
        where .fonts keeps fonts
        where .res.cjkTypeFace keeps other
        where .res.defaultFsTypeFaceB keeps other
        where .res.defaultFsTypeFaceBI keeps other
        where .res.defaultFsTypeFaceI keeps other
        where .res.defaultFsTypeFaceR keeps other
        where .res.defaultSerifTypeFaceB keeps other
        where .res.defaultSerifTypeFaceBI keeps other
        where .res.defaultSerifTypeFaceI keeps other
        where .res.defaultSerifTypeFaceR keeps other
        where .res.defaultTypeFaceB keeps other
        where .res.defaultTypeFaceBI keeps other
        where .res.defaultTypeFaceI keeps other
        where .res.defaultTypeFaceL keeps other
        where .res.defaultTypeFaceR keeps other
        where .res.defaultTypeFaceSB keeps other
    {
        .fonts                      = fonts
        .metrics                    = other.metrics
        .res.cjkTypeFace            = other.res.cjkTypeFace
        .res.cjkTypeFaceResolved    = other.res.cjkTypeFaceResolved
        .res.defaultTypeFaceR       = other.res.defaultTypeFaceR
        .res.defaultTypeFaceB       = other.res.defaultTypeFaceB
        .res.defaultTypeFaceI       = other.res.defaultTypeFaceI
        .res.defaultTypeFaceBI      = other.res.defaultTypeFaceBI
        .res.defaultTypeFaceL       = other.res.defaultTypeFaceL
        .res.defaultTypeFaceSB      = other.res.defaultTypeFaceSB
        .res.defaultSerifTypeFaceR  = other.res.defaultSerifTypeFaceR
        .res.defaultSerifTypeFaceB  = other.res.defaultSerifTypeFaceB
        .res.defaultSerifTypeFaceI  = other.res.defaultSerifTypeFaceI
        .res.defaultSerifTypeFaceBI = other.res.defaultSerifTypeFaceBI
        .res.defaultFsTypeFaceR     = other.res.defaultFsTypeFaceR
        .res.defaultFsTypeFaceB     = other.res.defaultFsTypeFaceB
        .res.defaultFsTypeFaceI     = other.res.defaultFsTypeFaceI
        .res.defaultFsTypeFaceBI    = other.res.defaultFsTypeFaceBI
    }

    // Loads the default typefaces and builds the default font families, resolving each
    // font resource through `resources` so a disk folder can override the embedded ones.
    //
    // Glyph metrics are rasterized on the CPU, so this works with either painter backend.
    // Idempotent.
    private mtd setupDefaultFonts(resources: *const Resources.Bundle)
    {
        with me.res
        {
            if .defaultTypeFaceR != null
            {
                return
            }

            // The lines below report the family that cannot be read.
            parallel for index in EmbeddedFontFamilies.count
            {
                discard catch loadEmbeddedFamily(index)
            }

            .defaultTypeFaceR       = expect themeTypeFace(resources, ResFontRegularName)
            .defaultTypeFaceB       = expect themeTypeFace(resources, ResFontBoldName)
            .defaultTypeFaceI       = expect themeTypeFace(resources, ResFontItalicName)
            .defaultTypeFaceBI      = expect themeTypeFace(resources, ResFontBoldItalicName)
            .defaultTypeFaceL       = expect themeTypeFace(resources, ResFontLightName)
            .defaultTypeFaceSB      = expect themeTypeFace(resources, ResFontSemiBoldName)
            .defaultSerifTypeFaceR  = expect themeTypeFace(resources, ResFontSerifRegularName)
            .defaultSerifTypeFaceB  = expect themeTypeFace(resources, ResFontSerifBoldName)
            .defaultSerifTypeFaceI  = expect themeTypeFace(resources, ResFontSerifItalicName)
            .defaultSerifTypeFaceBI = expect themeTypeFace(resources, ResFontSerifBoldItalicName)

            .defaultFsTypeFaceR  = expect themeTypeFace(resources, ResFontFsRegularName)
            .defaultFsTypeFaceB  = expect themeTypeFace(resources, ResFontFsBoldName)
            .defaultFsTypeFaceI  = expect themeTypeFace(resources, ResFontFsItalicName)
            .defaultFsTypeFaceBI = expect themeTypeFace(resources, ResFontFsBoldItalicName)

            .fontDefault.regular    = me.fonts.createFont(.defaultTypeFaceR, me.metrics.defaultFontSize)
            .fontDefault.bold       = me.fonts.createFont(.defaultTypeFaceB, me.metrics.defaultFontSize)
            .fontDefault.italic     = me.fonts.createFont(.defaultTypeFaceI, me.metrics.defaultFontSize)
            .fontDefault.boldItalic = me.fonts.createFont(.defaultTypeFaceBI, me.metrics.defaultFontSize)
            .fontDefault.light      = me.fonts.createFont(.defaultTypeFaceL, me.metrics.defaultFontSize)
            .fontDefault.semiBold   = me.fonts.createFont(.defaultTypeFaceSB, me.metrics.defaultFontSize)

            .fontDefaultFs.regular    = me.fonts.createFont(.defaultFsTypeFaceR, me.metrics.defaultFixedFontSize)
            .fontDefaultFs.bold       = me.fonts.createFont(.defaultFsTypeFaceB, me.metrics.defaultFixedFontSize)
            .fontDefaultFs.italic     = me.fonts.createFont(.defaultFsTypeFaceI, me.metrics.defaultFixedFontSize)
            .fontDefaultFs.boldItalic = me.fonts.createFont(.defaultFsTypeFaceBI, me.metrics.defaultFixedFontSize)
        }
    }

    // Creates the interface font family at `size`.
    mtd createDefaultFontFamily(size: u32)->FontFamily
    {
        var result: #returntype
        result.regular    = .fonts.createFont(.res.defaultTypeFaceR, size)
        result.bold       = .fonts.createFont(.res.defaultTypeFaceB, size)
        result.italic     = .fonts.createFont(.res.defaultTypeFaceI, size)
        result.boldItalic = .fonts.createFont(.res.defaultTypeFaceBI, size)
        result.light      = .fonts.createFont(.res.defaultTypeFaceL, size)
        result.semiBold   = .fonts.createFont(.res.defaultTypeFaceSB, size)
        return result
    }

    // Creates the serif family used by document text that asks for a serif face.
    mtd createDefaultSerifFont(size: u32, style = FontFamilyStyle.Regular, mode = FontRenderMode.Auto)->*Font
    {
        switch #complete style
        {
        case .Regular:    return .fonts.createFont(.res.defaultSerifTypeFaceR, size, mode)
        case .Bold:       return .fonts.createFont(.res.defaultSerifTypeFaceB, size, mode)
        case .Italic:     return .fonts.createFont(.res.defaultSerifTypeFaceI, size, mode)
        case .BoldItalic: return .fonts.createFont(.res.defaultSerifTypeFaceBI, size, mode)
        case .Light:      return .fonts.createFont(.res.defaultSerifTypeFaceR, size, mode)
        case .SemiBold:   return .fonts.createFont(.res.defaultSerifTypeFaceB, size, mode)
        }
    }

    // Creates the fixed-width font family at `size`.
    //
    // A widget set in the fixed-width face takes the whole family, not its regular face alone:
    // markup that asks for bold or italic otherwise falls back to the proportional face the
    // family still carries, which sets one word of a line in another typeface at another size,
    // and lands it on another optical center than the words beside it.
    mtd createDefaultFontFamilyFs(size: u32)->FontFamily
    {
        var result: #returntype
        result.regular    = .fonts.createFont(.res.defaultFsTypeFaceR, size)
        result.bold       = .fonts.createFont(.res.defaultFsTypeFaceB, size)
        result.italic     = .fonts.createFont(.res.defaultFsTypeFaceI, size)
        result.boldItalic = .fonts.createFont(.res.defaultFsTypeFaceBI, size)
        return result
    }

    // Creates the `style` face of the interface font at `size`.
    //
    // The charter sets a fact read at a glance — a percentage, a capacity, a count — large and
    // `Light`, a name that leads a row and a section label `SemiBold`, and keeps `Bold` for titles.
    //
    // `mode` chooses how the glyphs are rasterized. A font that is drawn with a
    // [[Pixel.TextEffect]] outline or shadow needs `.Msdf`: an automatic font draws bitmap
    // glyphs at small sizes, and bitmap glyphs ignore every effect.
    mtd createDefaultFont(size: u32, style = FontFamilyStyle.Regular, mode = FontRenderMode.Auto)->*Font
    {
        switch #complete style
        {
        case .Regular:    return .fonts.createFont(.res.defaultTypeFaceR, size, mode)
        case .Bold:       return .fonts.createFont(.res.defaultTypeFaceB, size, mode)
        case .Italic:     return .fonts.createFont(.res.defaultTypeFaceI, size, mode)
        case .BoldItalic: return .fonts.createFont(.res.defaultTypeFaceBI, size, mode)
        case .Light:      return .fonts.createFont(.res.defaultTypeFaceL, size, mode)
        case .SemiBold:   return .fonts.createFont(.res.defaultTypeFaceSB, size, mode)
        }
    }

    // Creates a font of `typeFace` at `size`, for words set in a face the reader chose, such as
    // the face of a text drawn on a picture; the theme keeps it with its own fonts.
    //
    // See [[Gui.Theme.createDefaultFont]] for `mode`.
    mtd createFont(typeFace: *const TypeFace, size: u32, mode = FontRenderMode.Auto)->*Font => .fonts.createFont(typeFace, size, mode)

    // Creates the `style` face of the fixed-width font at `size`, rasterized as `mode` asks.
    //
    // See [[Gui.Theme.createDefaultFont]].
    mtd createDefaultFontFs(size: u32, style = FontFamilyStyle.Regular, mode = FontRenderMode.Auto)->*Font
    {
        switch #complete style
        {
        case .Regular:    return .fonts.createFont(.res.defaultFsTypeFaceR, size, mode)
        case .Bold:       return .fonts.createFont(.res.defaultFsTypeFaceB, size, mode)
        case .Italic:     return .fonts.createFont(.res.defaultFsTypeFaceI, size, mode)
        case .BoldItalic: return .fonts.createFont(.res.defaultFsTypeFaceBI, size, mode)

        // The fixed-width family ships four faces; a light measure reads regular, a semibold one bold.
        case .Light:    return .fonts.createFont(.res.defaultFsTypeFaceR, size, mode)
        case .SemiBold: return .fonts.createFont(.res.defaultFsTypeFaceB, size, mode)
        }
    }

    // Creates a document font with CJK coverage when the platform supplies one.
    //
    // The optional face keeps ordinary application chrome on the embedded theme font while
    // allowing document readers to render Japanese, Chinese, and Korean source text. A minimal
    // installation falls back to the default face instead of making opening a document fail.
    internal mtd createCjkFont(size: u32, style = FontFamilyStyle.Regular)->*Font
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        if not .res.cjkTypeFaceResolved
        {
            .res.cjkTypeFaceResolved = true
            var loadErrorOutcome: Swag.Error
            var face: #decltype(expect systemCjkTypeFace())
            catch { face = try systemCjkTypeFace() } into loadErrorOutcome
            let loadError = loadErrorOutcome.value()
            if loadError == null
            {
                .res.cjkTypeFace = face
            }
        }

        if not .res.cjkTypeFace
        {
            return .createDefaultFont(size, style)
        }

        switch #complete style
        {
        case .Regular:    return .fonts.createFont(.res.cjkTypeFace, size)
        case .Bold:       return .fonts.createFont(.res.cjkTypeFace, size, forceBold: true)
        case .Italic:     return .fonts.createFont(.res.cjkTypeFace, size, forceItalic: true)
        case .BoldItalic: return .fonts.createFont(.res.cjkTypeFace, size, forceBold: true, forceItalic: true)
        case .Light:      return .fonts.createFont(.res.cjkTypeFace, size)
        case .SemiBold:   return .fonts.createFont(.res.cjkTypeFace, size, forceBold: true)
        }
    }
}
