#global public

using Core, Pixel

private const DefaultImageName = "../theme/widgets.svg"

private const DefaultFontRegularName    = "../theme/inter-regular.ttf"
private const DefaultFontBoldName       = "../theme/inter-bold.ttf"
private const DefaultFontBoldItalicName = "../theme/inter-bolditalic.ttf"
private const DefaultFontItalicName     = "../theme/inter-italic.ttf"
private const DefaultFontLightName      = "../theme/inter-light.ttf"
private const DefaultFontSemiBoldName   = "../theme/inter-semibold.ttf"

private const DefaultFontSerifRegularName    = "../theme/liberation-serif-regular.ttf"
private const DefaultFontSerifBoldName       = "../theme/liberation-serif-bold.ttf"
private const DefaultFontSerifBoldItalicName = "../theme/liberation-serif-bolditalic.ttf"
private const DefaultFontSerifItalicName     = "../theme/liberation-serif-italic.ttf"

private const DefaultFontFsRegularName    = "../theme/robotomono-regular.ttf"
private const DefaultFontFsBoldName       = "../theme/robotomono-bold.ttf"
private const DefaultFontFsBoldItalicName = "../theme/robotomono-bolditalic.ttf"
private const DefaultFontFsItalicName     = "../theme/robotomono-italic.ttf"

private const DefaultIconsName = "../theme/icons.svg"

private const DefaultImage               = #include(DefaultImageName)
private const DefaultFontRegular         = #include("../theme/inter-regular.ttf.zlib")
private const DefaultFontBold            = #include("../theme/inter-bold.ttf.zlib")
private const DefaultFontBoldItalic      = #include("../theme/inter-bolditalic.ttf.zlib")
private const DefaultFontItalic          = #include("../theme/inter-italic.ttf.zlib")
private const DefaultFontLight           = #include("../theme/inter-light.ttf.zlib")
private const DefaultFontSemiBold        = #include("../theme/inter-semibold.ttf.zlib")
private const DefaultFontSerifRegular    = #include("../theme/liberation-serif-regular.ttf.zlib")
private const DefaultFontSerifBold       = #include("../theme/liberation-serif-bold.ttf.zlib")
private const DefaultFontSerifBoldItalic = #include("../theme/liberation-serif-bolditalic.ttf.zlib")
private const DefaultFontSerifItalic     = #include("../theme/liberation-serif-italic.ttf.zlib")
private const DefaultFontFsRegular       = #include("../theme/robotomono-regular.ttf.zlib")
private const DefaultFontFsBold          = #include("../theme/robotomono-bold.ttf.zlib")
private const DefaultFontFsBoldItalic    = #include("../theme/robotomono-bolditalic.ttf.zlib")
private const DefaultFontFsItalic        = #include("../theme/robotomono-italic.ttf.zlib")
private const DefaultIcons               = #include(DefaultIconsName)

private const DefaultFontRegularSize:         u64 = 349252
private const DefaultFontBoldSize:            u64 = 358040
private const DefaultFontBoldItalicSize:      u64 = 363676
private const DefaultFontItalicSize:          u64 = 355768
private const DefaultFontLightSize:           u64 = 350456
private const DefaultFontSemiBoldSize:        u64 = 357356
private const DefaultFontSerifRegularSize:    u64 = 393692
private const DefaultFontSerifBoldSize:       u64 = 370196
private const DefaultFontSerifBoldItalicSize: u64 = 376892
private const DefaultFontSerifItalicSize:     u64 = 375760
private const DefaultFontFsRegularSize:       u64 = 112300
private const DefaultFontFsBoldSize:          u64 = 113232
private const DefaultFontFsBoldItalicSize:    u64 = 122544
private const DefaultFontFsItalicSize:        u64 = 125064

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

// System font file names preferred for CJK document text. The first available face is optional:
// applications still have the embedded theme face on minimal installations.
private const CjkFontCandidates: [5] string = ["YuGothR.ttc", "msgothic.ttc", "meiryo.ttc", "NotoSansCJK-Regular.ttc", "NotoSansJP-Regular.otf"]

private var g_DefaultThemeImages:    ThemeImages
private var g_EmbeddedFontFaces:     HashTable!{string, *TypeFace}
private var g_EmbeddedFontFacesLock: Swag.Mutex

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
    bundle.addEmbeddedZlib(ResFontRegularName, DefaultFontRegular, DefaultFontRegularSize)
    bundle.addEmbeddedZlib(ResFontBoldName, DefaultFontBold, DefaultFontBoldSize)
    bundle.addEmbeddedZlib(ResFontBoldItalicName, DefaultFontBoldItalic, DefaultFontBoldItalicSize)
    bundle.addEmbeddedZlib(ResFontItalicName, DefaultFontItalic, DefaultFontItalicSize)
    bundle.addEmbeddedZlib(ResFontLightName, DefaultFontLight, DefaultFontLightSize)
    bundle.addEmbeddedZlib(ResFontSemiBoldName, DefaultFontSemiBold, DefaultFontSemiBoldSize)
    bundle.addEmbeddedZlib(ResFontSerifRegularName, DefaultFontSerifRegular, DefaultFontSerifRegularSize)
    bundle.addEmbeddedZlib(ResFontSerifBoldName, DefaultFontSerifBold, DefaultFontSerifBoldSize)
    bundle.addEmbeddedZlib(ResFontSerifBoldItalicName, DefaultFontSerifBoldItalic, DefaultFontSerifBoldItalicSize)
    bundle.addEmbeddedZlib(ResFontSerifItalicName, DefaultFontSerifItalic, DefaultFontSerifItalicSize)
    bundle.addEmbeddedZlib(ResFontFsRegularName, DefaultFontFsRegular, DefaultFontFsRegularSize)
    bundle.addEmbeddedZlib(ResFontFsBoldName, DefaultFontFsBold, DefaultFontFsBoldSize)
    bundle.addEmbeddedZlib(ResFontFsBoldItalicName, DefaultFontFsBoldItalic, DefaultFontFsBoldItalicSize)
    bundle.addEmbeddedZlib(ResFontFsItalicName, DefaultFontFsItalic, DefaultFontFsItalicSize)
}

// Creates the typeface behind one theme font resource, honoring a disk override.
//
// The process-wide typeface cache is keyed by name. Include the override's digest so
// distinct bundles and edits to the same file cannot reuse an older face. An override
// that cannot be read or parsed falls back to the embedded face.
private func themeTypeFace(res: *const Resources.Bundle, name: string)->*TypeFace fail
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
        let bytes = unwrap entry.bytes
        if entry.zlibCompressed
        {
            return try embeddedFontTypeFace(name, bytes, entry.uncompressedSize)
        }

        return try TypeFace.create(name, bytes)
    }

    fail Errors.FileNotFoundError{fileName: Errors.mkString(name)}
}

private func embeddedFontTypeFace(name: string, compressed: [..] const u8, uncompressedSize: u64)->*TypeFace fail
{
    Sync.scopedLock(ref g_EmbeddedFontFacesLock)
    if let found = g_EmbeddedFontFaces.tryFind(name)
    {
        return found.value
    }

    Memory.useProcessAllocator()
    var zlib: Compress.ZLib
    let bytes = try zlib.decompress(compressed, uncompressedSize)
    let face  = try TypeFace.create(name, bytes.toSlice())
    g_EmbeddedFontFaces.add(name, face)
    return face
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
func embeddedTypeFace(fixedPitch: bool, style: FontFamilyStyle)->*TypeFace fail
{
    let bold   = style == .Bold or style == .BoldItalic or style == .SemiBold
    let italic = style == .Italic or style == .BoldItalic
    if fixedPitch
    {
        if bold and italic
        {
            return try embeddedFontTypeFace(ResFontFsBoldItalicName, DefaultFontFsBoldItalic, DefaultFontFsBoldItalicSize)
        }

        if bold
        {
            return try embeddedFontTypeFace(ResFontFsBoldName, DefaultFontFsBold, DefaultFontFsBoldSize)
        }

        if italic
        {
            return try embeddedFontTypeFace(ResFontFsItalicName, DefaultFontFsItalic, DefaultFontFsItalicSize)
        }

        return try embeddedFontTypeFace(ResFontFsRegularName, DefaultFontFsRegular, DefaultFontFsRegularSize)
    }

    if bold and italic
    {
        return try embeddedFontTypeFace(ResFontBoldItalicName, DefaultFontBoldItalic, DefaultFontBoldItalicSize)
    }

    if bold
    {
        return try embeddedFontTypeFace(ResFontBoldName, DefaultFontBold, DefaultFontBoldSize)
    }

    if italic
    {
        return try embeddedFontTypeFace(ResFontItalicName, DefaultFontItalic, DefaultFontItalicSize)
    }

    return try embeddedFontTypeFace(ResFontRegularName, DefaultFontRegular, DefaultFontRegularSize)
}

private func systemCjkTypeFace()->maybe *TypeFace fail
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
// are rasterized on the processor, whatever renderer the application draws with. The
// banded software rasterizer fills the supersampled buffer, while
// the OpenGL path reads every tile back across the bus and took seconds on a busy adapter. It
// also ran before the first window was shown, on that window's own context, and an OpenGL
// window whose context did that heavy offscreen work while hidden could come up with none of
// its frames ever reaching the compositor: an empty window, on a display chained through a
// DisplayLink adapter. Each parsed document caches rasterizations by scale. Embedded art shares
// that cache across themes; disk overrides keep a cache owned by their theme.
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
            defaultTypeFaceR:       *TypeFace     // Regular face of the interface font.
            defaultTypeFaceB:       *TypeFace     // Bold face of the interface font.
            defaultTypeFaceI:       *TypeFace     // Italic face of the interface font.
            defaultTypeFaceBI:      *TypeFace     // Bold italic face of the interface font.
            defaultTypeFaceL:       *TypeFace     // Light face of the interface font.
            defaultTypeFaceSB:      *TypeFace     // Semibold face of the interface font.
            defaultSerifTypeFaceR:  *TypeFace     // Regular face of the serif document font.
            defaultSerifTypeFaceB:  *TypeFace     // Bold face of the serif document font.
            defaultSerifTypeFaceI:  *TypeFace     // Italic face of the serif document font.
            defaultSerifTypeFaceBI: *TypeFace     // Bold italic face of the serif document font.
            defaultFsTypeFaceR:     *TypeFace     // Regular face of the fixed-width font.
            defaultFsTypeFaceB:     *TypeFace     // Bold face of the fixed-width font.
            defaultFsTypeFaceI:     *TypeFace     // Italic face of the fixed-width font.
            defaultFsTypeFaceBI:    *TypeFace     // Bold italic face of the fixed-width font.
        }

        fontDefault:   FontFamily     // Interface font family at the default font size of the metrics.
        fontDefaultFs: FontFamily     // Fixed-width font family at the default fixed font size of the metrics.
    }

    cjkTypeFace:         maybe *TypeFace     // System face covering CJK text, or `null` when none was found.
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
    late fonts: *Pixel.FontCache

    images:      maybe *ThemeImages
    ownedImages: maybe *ThemeImages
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

    // Uploads again the theme textures a reset of the graphics device took with it.
    //
    // The atlas comes back at the density it had, from the vector document it caches; the icon
    // frames come back from their own atlas. Textures that are still valid are left alone.
    internal mtd restoreLostTextures(renderer: IRenderer)
    {
        if .res.atlasScale > 0 and not .res.imgWidgets.isValid()
        {
            let scale = .res.atlasScale
            .res.atlasScale = 0
            .ensureAtlasScale(renderer, scale)
        }

        .res.icons.restoreLostTextures()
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
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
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
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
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
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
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
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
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
    mtd createFont(typeFace: *TypeFace, size: u32, mode = FontRenderMode.Auto)->*Font
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches => .fonts.createFont(typeFace, size, mode)

    // Creates the `style` face of the fixed-width font at `size`, rasterized as `mode` asks.
    //
    // See [[Gui.Theme.createDefaultFont]].
    mtd createDefaultFontFs(size: u32, style = FontFamilyStyle.Regular, mode = FontRenderMode.Auto)->*Font
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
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
