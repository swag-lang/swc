#global #[Swag.LevelOrder("InstalledFonts", "TypeFaces", "TypeFace")]

using Core, TrueType, Swag

// Loaded font-face data used to create fonts and rasterize glyphs.
//
// Use [[Pixel.TypeFace.load]] for a font file or [[Pixel.TypeFace.create]] for
// bytes already in memory. Their `At` variants select a face within a font collection. Returned pointers are shared by Pixel's process-wide
// typeface cache and remain valid until module shutdown; never delete them.
// Separate rendering-thread font caches may share a typeface: glyph loading, atlas copying
// and metric reads serialize access to its mutable workspace. Each font cache still belongs
// to its rendering thread.
#[Swag.Opaque, Swag.NoCopy]
public struct TypeFace
{
    internal
    {
        fullName: String     // Cache key or source filename, owned so a dynamic key cannot dangle.

        // Nothing changes this face once it is loaded: every thread reads its tables and looks for its characters.
        #[Swag.Owns]
        late face: *Face

        hasFace:      bool         // Whether `face` is there.
        hasWork:      bool         // Whether `work` is there.
        forceBoldDiv: u32 = 11     // Em-size divisor used for synthetic bold strength.
        forceItalic:  bool         // Whether every rasterized glyph is synthetically slanted.
        forceBold:    bool         // Whether every rasterized glyph is synthetically emboldened.
    }

    // The same font, for what loads a glyph.
    #[Swag.Owns]
    private late work: *FaceWork
}

// The face that loads the glyphs of a typeface, for one thread at a time.
#[Swag.NoCopy]
private struct FaceWork
{
    #[Swag.Level("TypeFace")]
    mutex: Swag.Mutex     // Held until the glyph is copied: the next load ends its outline and its bitmap.

    #[Swag.Owns, Swag.GuardedBy("mutex")]
    private late face: *Face
}

// A copy of what a face made of one glyph.
internal struct GlyphInk
{
    bitmap:  Bitmap
    left:    s32        // Horizontal offset from the pen to the bitmap, in pixels.
    top:     s32        // Vertical offset from the baseline to the bitmap, in pixels.
    advance: Vector     // Movement of the pen, in 26.6 pixels.
}

struct TypeFaceCacheKey
{
    name:  String
    index: u32
    style: u8     // Zero for ordinary loads, otherwise the requested family style plus one.
}

impl Hash.IHash32 for TypeFaceCacheKey
{
    mtd const impl compute()->u32
        where never locks
    {
        return Hash.hash32(.name) ^ Hash.hash32(.index) ^ Hash.hash32(.style)
    }
}

// Every typeface of the process stays until the module ends, so that its address can be given out.
var g_TypeFaces: SharedList!{TypeFace}

#[Swag.Level("TypeFaces")]
var g_TypeFaceLock: Swag.Mutex

#[Swag.GuardedBy("g_TypeFaceLock")]
var g_TypeFaceKeys: HashTable!{TypeFaceCacheKey, u64}     // Places in the list.

impl TypeFace
{
    func findCached(key: TypeFaceCacheKey)->maybe *const TypeFace
        where result from g_TypeFaces
    {
        Sync.scopedLock(ref g_TypeFaceLock)
        let here = g_TypeFaceKeys.tryFind(key)
        return here ? g_TypeFaces.at(here.value) : null
    }

    // Keeps a typeface that was loaded without the lock, unless another thread kept the same one meanwhile.
    func keepCached(key: TypeFaceCacheKey, loaded: #move TypeFace)->*const TypeFace
        where result from g_TypeFaces
    {
        Sync.scopedLock(ref g_TypeFaceLock)
        if let here = g_TypeFaceKeys.tryFind(key)
        {
            return g_TypeFaces.at(here.value)
        }

        Memory.useProcessAllocator()

        // A copy of a string takes the allocator of the string: the key that stays is a new one.
        g_TypeFaceKeys.add(TypeFaceCacheKey{String.from(key.name), key.index, key.style}, g_TypeFaces.count())
        return g_TypeFaces.add(#move loaded)
    }

    // Opens the face that loads the glyphs, beside the one that was just loaded.
    mtd openWork(allocator: IAllocator) fail
        where waits
    {
        .hasFace = true
        let other = try .face.duplicate(allocator)
        let work  = Memory.new!{FaceWork}(allocator)
        Sync.scopedLock(ref work.mutex)
        work.face = other
        .work     = work
        .hasWork  = true
    }

    func createCached(fullName: string, faceIndex: u32, bytes: [..] const u8, source: maybe *const FontSource = null)->*const TypeFace fail
        where result from g_TypeFaces
        where waits
    {
        let key = TypeFaceCacheKey{String.from(fullName), faceIndex}
        if let here = findCached(key)
        {
            return here
        }

        Memory.useProcessAllocator()
        let allocator = unwrap Swag.getContext().allocator
        var loaded: TypeFace
        loaded.fullName = fullName
        if source
        {
            loaded.face = try source.loadFace(faceIndex, allocator)
        }
        else if faceIndex
        {
            loaded.face = try Face.loadAt(bytes, faceIndex, allocator)
        }
        else
        {
            loaded.face = try Face.loadSubset(bytes, fullName, allocator)
        }

        try loaded.openWork(allocator)

        return keepCached(key, #move loaded)
    }

    func addOutlineToPathList(pathList: *LinePathList, commands: [..] const OutlineCommand)
        where ends pathList
        where ends pathList.paths
    {
        for cmd in commands
        {
            switch cmd.op
            {
            case .MoveTo:
                let path = pathList.newPath()
                path.start(cmd.point.x / 64.0, -cmd.point.y / 64.0)

            case .LineTo:
                let path = pathList.atMutable(pathList.paths.count - 1)
                path.lineTo(cmd.point.x / 64.0, -cmd.point.y / 64.0)

            case .ConicTo:
                let path = pathList.atMutable(pathList.paths.count - 1)
                path.bezierTo(cmd.conic.endPoint.x / 64.0, -cmd.conic.endPoint.y / 64.0, cmd.conic.control.x / 64.0, -cmd.conic.control.y / 64.0)

            case .CubicTo:
                let path = pathList.atMutable(pathList.paths.count - 1)
                path.bezierTo(cmd.cubic.endPoint.x / 64.0, -cmd.cubic.endPoint.y / 64.0, cmd.cubic.control0.x / 64.0, -cmd.cubic.control0.y / 64.0, cmd.cubic.control1.x / 64.0, -cmd.cubic.control1.y / 64.0)
            }
        }
    }
}

public impl TypeFace
{
    // Destroys the native face associated with this value.
    mtd opDrop()
        where ends me
        where drops FaceWork
    {
        if .hasFace
        {
            .face.destroy()
        }

        if .hasWork
        {
            Memory.delete(.work)
        }
    }

    // Reports whether the font declares a bold style.
    mtd const isBold()->bool => .face.isBold()

    // Reports whether the font declares an italic style.
    mtd const isItalic()->bool => .face.isItalic()

    // Returns the family name stored in the font.
    mtd const familyName()->string => .face.familyName

    // Returns the shared typeface for an in-memory TrueType program, parsing it on first use.
    //
    // The bytes are copied. `fullName` is both the cache identity and the fallback family name for a rendering-only
    // subset that legally omits standalone font metadata such as `name` and `post`.
    func create(fullName: string, bytes: [..] const u8)->*const TypeFace fail
        where result from g_TypeFaces
        where waits => try createAt(fullName, bytes, 0)

    // Returns the shared typeface for one zero-based face in an in-memory font collection.
    //
    // The cache identity is the pair (`fullName`, `faceIndex`); repeated calls reuse that face.
    // Bytes are copied on the first call. Index zero follows [[Pixel.TypeFace.create]], including
    // its rendering-subset fallback name. Other indices require a collection; invalid indices
    // fail without adding a cache entry. The returned pointer belongs to Pixel until shutdown.
    func createAt(fullName: string, bytes: [..] const u8, faceIndex: u32)->*const TypeFace fail
        where result from g_TypeFaces
        where waits =>
            try createCached(fullName, faceIndex, bytes)

    // Returns the cached typeface for a zero-based face of an immutable font source.
    //
    // The first successful call for (`fullName`, `faceIndex`) loads a complete face through
    // [[TrueType.FontSource.loadFace]]. The face retains the source bytes until Pixel shuts down,
    // so the source allocator must live that long. Later calls with the same key reuse the face.
    // Invalid input fails without creating a cache entry.
    func createFromSource(fullName: string, source: *const FontSource, faceIndex: u32 = 0)->*const TypeFace fail
        where result from source or g_TypeFaces
        where g_TypeFaces keeps source
        where waits =>
            try createCached(fullName, faceIndex, "", source)

    // Renders an image using one uncached face of an immutable font source.
    //
    // The face belongs to this call. The callback must release any cache that borrows it before
    // returning. The face index is zero-based, and invalid input propagates the font load error.
    func renderImage(source: *const FontSource, faceIndex: u32, paint: func||(*const TypeFace)->Image fail)->Image fail
        where waits
    {
        var face: TypeFace
        let allocator = unwrap Swag.getContext().allocator
        face.face = try source.loadFace(faceIndex, allocator)
        try face.openWork(allocator)
        face.fullName = String.from(face.familyName())
        return try paint(ref face)
    }

    // Reports whether [[Pixel.TypeFace.load]] has a font to load for `fullName`.
    //
    // A caller choosing among several families needs a miss to be an answer rather than a
    // failure: a machine that does not carry the requested face still has to draw its text,
    // and asking here is how it moves on to the next candidate. The lookup follows the same
    // order `load` does, so an answer of `true` is one `load` honors.
    func exists(fullName: string)->bool
    {
        if findCached(TypeFaceCacheKey{String.from(fullName), 0}) or File.exists(fullName)
        {
            return true
        }

        return FontFamily.hasSystemFontAccess() and File.exists(Path.combine(Env.realSpecialDirectory(.Font), fullName))
    }

    // Returns the shared typeface for a font file, loading it on first use.
    //
    // `fullName` is a file path; when no such file exists, it is looked up in the system font
    // directory, unless [[Pixel.FontFamily.hasSystemFontAccess]] is false, as in a test run. The
    // typeface is cached process-wide under `fullName`; never delete it. File and parsing errors
    // are reported through `fail`.
    func load(fullName: string)->*const TypeFace fail
        where result from g_TypeFaces
        where waits => try loadAt(fullName, 0)

    // Returns the shared typeface for one zero-based face of a font file or collection.
    //
    // Uses the same file lookup as [[Pixel.TypeFace.load]], with a separate cache entry for each
    // (`fullName`, `faceIndex`) pair. A standalone font accepts only index zero. File, format and
    // index errors fail without adding a cache entry. Never delete the returned pointer.
    func loadAt(fullName: string, faceIndex: u32)->*const TypeFace fail
        where result from g_TypeFaces
        where waits =>
            try loadWithKey(TypeFaceCacheKey{String.from(fullName), faceIndex})

    // Style variants own independent glyph workspaces and never mutate an ordinary cached face.
    internal func loadStyledAt(fullName: string, faceIndex: u32, style: FontFamilyStyle)->*const TypeFace fail
        where result from g_TypeFaces
        where waits =>
            try loadWithKey(TypeFaceCacheKey{String.from(fullName), faceIndex, cast(u8, style) + 1})

    private func loadWithKey(key: TypeFaceCacheKey)->*const TypeFace fail
        where result from g_TypeFaces
        where waits
    {
        if let here = findCached(key)
        {
            return here
        }

        Memory.useProcessAllocator()
        let allocator = unwrap Swag.getContext().allocator
        let fullName  = key.name.toString()
        var loaded: TypeFace
        loaded.fullName = fullName

        // If file does not exist, try the system folder.
        //
        // The installed fonts belong to the machine, not to the program, so this looks past
        // any sandbox: a sandboxed run has no fonts of its own and would find nothing.
        // A name that is no file is an installed font, where the machine's fonts may answer.
        if not File.exists(fullName) and FontFamily.hasSystemFontAccess()
        {
            let path = Path.combine(Env.realSpecialDirectory(.Font), fullName)
            loaded.face = try Face.loadFile(path, key.index, allocator)
        }
        else
        {
            loaded.face = try Face.loadFile(fullName, key.index, allocator)
        }

        try loaded.openWork(allocator)

        if key.style != 0
        {
            let style = FontFamilyStyleValues[key.style - 1]
            loaded.forceBold   = (style == .Bold or style == .BoldItalic) and not loaded.isBold()
            loaded.forceItalic = (style == .Italic or style == .BoldItalic) and not loaded.isItalic()
        }

        return keepCached(key, #move loaded)
    }

    // Rasterizes a glyph, and returns a copy of its bitmap and of its metrics.
    internal mtd const takeInk(glyphIndex, size: u32, forceBold, forceItalic: bool, penOffsetX: f32)->GlyphInk fail =>
        try .work.takeInk(glyphIndex, size, .boldStrength(size, forceBold), .forceItalic or forceItalic, penOffsetX)

    // Renders a glyph as a distance field.
    //
    // It has a face of its own: the field is computed by several tasks, which are never awaited under a lock.
    internal mtd const takeField(glyphIndex, size, spread: u32, forceBold, forceItalic: bool)->GlyphInk fail
        where waits
    {
        let allocator = Swag.getContext().allocator
        let face      = try .face.duplicate(allocator)
        defer face.destroy()
        try loadGlyphOutline(face, glyphIndex, size, .boldStrength(size, forceBold), .forceItalic or forceItalic)
        try face.renderGlyphMsdf(spread)
        let glyph = ref face.glyph
        return {glyph.bitmap, glyph.bitmapLeft, glyph.bitmapTop, glyph.advance}
    }

    // Returns the metrics of what [[Pixel.TypeFace.takeField]] renders, without rendering it.
    internal mtd const measureField(glyphIndex, size, spread: u32, forceBold, forceItalic: bool)->struct {left, top: s32, width, rows: u32, advance: Vector} fail =>
        try .work.measureField(glyphIndex, size, spread, .boldStrength(size, forceBold), .forceItalic or forceItalic)

    // Returns the movement of the pen after a glyph, in 26.6 pixels.
    internal mtd const measureAdvance(glyphIndex, size: u32)->Vector fail => try .work.measureAdvance(glyphIndex, size)

    // Returns the metrics of the font at `size` pixels.
    internal mtd const metricsAt(size: u32)->SizeMetrics fail => try .work.metricsAt(size)

    // Returns the horizontal kerning of two glyphs at `size` pixels, in 26.6 pixels.
    internal mtd const kerningAt(leftIndex, rightIndex, size: u32)->s32 fail => try .work.kerningAt(leftIndex, rightIndex, size)

    // Returns the glyph that a PostScript name selects, or zero. The first search fills a table of the face.
    internal mtd const glyphIndexByName(name: string)->u32 => .work.glyphIndexByName(name)

    // Returns the glyph that the encoding of the font program places at a code, or zero.
    internal mtd const glyphIndexByCode(code: u32)->u32 => .work.glyphIndexByCode(code)

    // Returns the glyph of a character identifier in a CID-keyed font, or zero.
    internal mtd const glyphIndexByCid(cid: u32)->u32 => .work.glyphIndexByCid(cid)

    // Returns the synthetic weight of a glyph at `size`, in pixels.
    internal mtd const boldStrength(size: u32, forceBold: bool)->u32
        where never locks => .forceBold or forceBold ? Math.max(1, size / .forceBoldDiv) : 0

    // Rasterizes one rune as a grayscale bitmap at `size` pixels.
    //
    // Small sizes are slightly emboldened to offset antialiasing thinning, and outlines are
    // grid-fitted vertically. The caller owns the image, which has the size of the ink and one
    // byte of coverage for each pixel. A strike that the font embeds in color is `.RGBA8`
    // instead. The image of a glyph without ink, such as a space, is empty.
    mtd const renderGlyph(c: rune, size: u32, forceBold = false, forceItalic = false)->Image fail =>
        try .renderGlyphByIndex(.face.glyphIndex(c), size, forceBold, forceItalic)

    // Rasterizes one glyph index as a grayscale bitmap at `size` pixels, like [[Pixel.TypeFace.renderGlyph]].
    //
    // `penOffsetX` moves the outline right by a fraction of a pixel before rasterization, so a
    // glyph drawn from a fractional pen position keeps its exact ink while its bitmap stays
    // aligned to whole pixels.
    mtd const renderGlyphByIndex(glyphIndex: u32, size: u32, forceBold = false, forceItalic = false, penOffsetX = 0.0_f32)->Image fail
    {
        let ink = try .takeInk(glyphIndex, size, forceBold, forceItalic, penOffsetX)
        return copyBitmap(ref ink.bitmap)
    }

    // Copies a rasterized glyph.
    private func copyBitmap(bitmap: *const Bitmap)->Image
    {
        if not bitmap.width or not bitmap.rows
        {
            return {}
        }

        var result = Image.create(cast(s32, bitmap.width), cast(s32, bitmap.rows), bitmap.pixelMode == .Gray ? .Gray8 : .RGBA8)
        let pixels = result.pixels.toSlice()
        let bytes  = cast(u64, result.rowStride)
        for y in cast(u64, result.height)
        {
            let source = y * cast(u64, bitmap.pitch)
            let target = (cast(u64, result.height) - 1 - y) * bytes
            Slice.copy(pixels[target until target + bytes], bitmap.buffer[source until source + bytes])
        }

        return result
    }

    // Renders one rune as a multi-channel signed distance field at `size` pixels.
    //
    // `spread` is the distance range in pixels. The caller owns the image: its `.RGBA8` pixels hold
    // three distances and the distance to the true outline, and no colors. The image of a glyph
    // without ink is empty.
    mtd const renderGlyphMsdf(c: rune, size, spread: u32, forceBold = false, forceItalic = false)->Image fail
        where waits =>
            try .renderGlyphMsdfByIndex(.face.glyphIndex(c), size, spread, forceBold, forceItalic)

    // Renders one glyph index as a multi-channel signed distance field, like [[Pixel.TypeFace.renderGlyphMsdf]].
    mtd const renderGlyphMsdfByIndex(glyphIndex: u32, size, spread: u32, forceBold = false, forceItalic = false)->Image fail
        where waits
    {
        let ink = try .takeField(glyphIndex, size, spread, forceBold, forceItalic)
        return copyBitmap(ref ink.bitmap)
    }

    // Whether the face maps `c` to a glyph of its own.
    mtd const hasRune(c: rune)->bool => .face.glyphIndex(c) != 0

    // Builds the outline and advance of one rune at the requested size.
    //
    // Coordinates are in pixels with the baseline at zero and `y` growing downward. `embolden`
    // widens the outline and the advance by that many pixels.
    mtd const buildRuneOutline(c: rune, size: u32, embolden: u32 = 0)->struct {outline: LinePathList, advance: f32} fail
    {
        return try .buildGlyphOutline(.face.glyphIndex(c), size, embolden)
    }

    // Builds an owned outline for a glyph index at the requested size.
    //
    // Coordinates are in pixels with the baseline at zero and `y` growing downward.
    // Emboldening widens the outline and advance by the given number of pixels.
    mtd const buildGlyphOutline(glyphIndex: u32, size: u32, embolden: u32 = 0)->struct {outline: LinePathList, advance: f32} fail
    {
        var result: #returntype
        let glyph = try .work.takeOutline(glyphIndex, size, .boldStrength(size, false) + embolden, .forceItalic)
        addOutlineToPathList(ref result.outline, glyph.commands.toSlice())
        for ref owner in result.outline.paths
        {
            let path = owner.getMutable()
            path.assumeClosed()
        }

        result.advance = embolden + (glyph.advance / 64.0)
        return result
    }

    // Builds the outlines of a UTF-8 string at the requested size.
    //
    // Runes are laid out on one baseline by their advances, without kerning. The contours of each
    // rune form one group, so path-list boolean operations keep the glyphs apart.
    mtd const buildStringOutline(text: string, size: u32, embolden: u32 = 0)->LinePathList fail
    {
        var result: #returntype
        let strength = .boldStrength(size, false) + embolden

        var serial = 0
        var x      = 0

        Utf8.visitRunes(text)
        {
            let prevIdx = result.paths.count
            let glyph   = try .work.takeOutline(.face.glyphIndex(c), size, strength, .forceItalic, x)
            addOutlineToPathList(ref result, glyph.commands.toSlice())

            if prevIdx != result.paths.count
            {
                for i in prevIdx until result.paths.count
                {
                    result.atMutable(i).assumeClosed()
                    result.atMutable(i).serial = serial
                }

                serial += 1
            }

            x += glyph.advance
        }

        return result
    }
}

// Loads the outline of a glyph, `strength` pixels wider.
private func loadGlyphOutline(face: *Face, glyphIndex, size, strength: u32, isSlanted: bool) fail
    where ends face
    where locks TrueType
{
    try face.setPixelSize(0, size)
    try face.loadGlyph(glyphIndex)
    if strength
    {
        try face.glyph.outline.embolden(cast(s32, strength) * 64)
    }

    if isSlanted
    {
        face.glyph.oblique()
    }
}

impl FaceWork
{
    mtd opDrop()
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        .face.destroy()
    }

    // Returns the outline of a glyph, moved right by `offsetX`, and its advance, both in 26.6 pixels.
    mtd takeOutline(glyphIndex, size, strength: u32, isSlanted: bool, offsetX = 0_s32)->struct {commands: Array!{OutlineCommand}, advance: s32} fail
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        try loadGlyphOutline(.face, glyphIndex, size, strength, isSlanted)
        let outline = ref .face.glyph.outline
        if offsetX
        {
            outline.translate(offsetX, 0)
        }

        return {outline.decompose(), .face.glyph.advance.x}
    }

    // Rasterizes a glyph, `strength` pixels wider, and returns a copy of its bitmap and of its metrics.
    mtd takeInk(glyphIndex, size, strength: u32, isSlanted: bool, penOffsetX: f32)->GlyphInk fail
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        try loadGlyphOutline(.face, glyphIndex, size, strength, isSlanted)
        try .face.glyph.outline.embolden(stemDarkenStrength(size))
        try .face.hintVertical()
        .face.glyph.outline.translate(cast(s32, Math.round(penOffsetX * 64)), 0)
        try .face.renderGlyph()
        let glyph = ref .face.glyph
        return {glyph.bitmap, glyph.bitmapLeft, glyph.bitmapTop, glyph.advance}
    }

    // Measures the distance field of a glyph, without rendering it.
    mtd measureField(glyphIndex, size, spread, strength: u32, isSlanted: bool)->struct {left, top: s32, width, rows: u32, advance: Vector} fail
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        try loadGlyphOutline(.face, glyphIndex, size, strength, isSlanted)
        let field = try .face.measureGlyphMsdf(spread)
        return {field.left, field.top, field.width, field.rows, .face.glyph.advance}
    }

    // Returns the movement of the pen after a glyph, in 26.6 pixels.
    mtd measureAdvance(glyphIndex, size: u32)->Vector fail
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        try .face.setPixelSize(0, size)
        try .face.loadGlyph(glyphIndex)
        return .face.glyph.advance
    }

    // Returns the metrics of the font at `size` pixels.
    mtd metricsAt(size: u32)->SizeMetrics fail
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        try .face.setPixelSize(0, size)
        return .face.size.metrics
    }

    mtd glyphIndexByName(name: string)->u32
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        return .face.glyphIndexByName(name)
    }

    mtd glyphIndexByCode(code: u32)->u32
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        return .face.glyphIndexByCode(code)
    }

    mtd glyphIndexByCid(cid: u32)->u32
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        return .face.glyphIndexByCid(cid)
    }

    // Returns the horizontal kerning of two glyphs at `size` pixels, in 26.6 pixels.
    mtd kerningAt(leftIndex, rightIndex, size: u32)->s32 fail
        where locks TypeFace
    {
        Sync.scopedLock(ref .mutex)
        try .face.setPixelSize(0, size)
        return .face.getKerning(leftIndex, rightIndex).x
    }

    // Sub-pixel outline dilation that offsets the anti-aliasing thinning of small
    // text (stem darkening). Per-side strength in 26.6, fading out as the size grows.
    private func stemDarkenStrength(size: u32)->s32
    {
        const FadePx = 24.0_f32     // no darkening at or above this size
        const MaxPx  = 0.12_f32     // per-side dilation in pixels at the smallest sizes
        if cast(f32, size) >= FadePx
        {
            return 0
        }

        let t = (FadePx - cast(f32, size)) / FadePx
        return cast(s32, Math.round(MaxPx * t * 64.0))
    }
}
