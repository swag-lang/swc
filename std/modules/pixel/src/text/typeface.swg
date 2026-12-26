using Core, TrueType, Swag

// Loaded font-face data used to create fonts and rasterize glyphs.
//
// Use [[Pixel.TypeFace.load]] for a font file or [[Pixel.TypeFace.create]] for
// bytes already in memory. Their `At` variants select a face within a font collection. Returned pointers are shared by Pixel's process-wide
// typeface cache and remain valid until module shutdown; never delete them.
// Separate rendering-thread font caches may share a typeface: glyph loading, atlas copying
// and metric reads serialize access to its mutable workspace. Each font cache still belongs
// to its rendering thread.
#[Swag.Opaque]
public struct TypeFace
{
    internal
    {
        fullName:     String         // Cache key or source filename, owned so a dynamic key cannot dangle.
        late allocationAllocator: IAllocator     // Allocator that owns this cached value.
        late face:    *Face          // Owned TrueType face retaining its font bytes.
        faceLoaded:   bool           // Whether `face` can be destroyed during cleanup.
        glyphMutex:   Swag.Mutex     // Protects the shared size, outline and glyph bitmap.
        forceBoldDiv: u32 = 11       // Em-size divisor used for synthetic bold strength.
        forceItalic:  bool           // Whether every rasterized glyph is synthetically slanted.
        forceBold:    bool           // Whether every rasterized glyph is synthetically emboldened.
    }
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

var g_HashTypeFace: HashTable!{TypeFaceCacheKey, *TypeFace}

#drop
{
    for _, v in g_HashTypeFace
    {
        let allocator = v.allocationAllocator
        Memory.delete(v, allocator)
    }

    g_HashTypeFace.free()
}

impl TypeFace
{
    var lock: Swag.Mutex

    func createCached(fullName: string, faceIndex: u32, bytes: [..] const u8, source: maybe *const FontSource = null)->*TypeFace fail
        where result from nothing
    {
        Sync.scopedLock(ref lock)

        let key = TypeFaceCacheKey{String.from(fullName), faceIndex}
        if let here = g_HashTypeFace.tryFind(key)
        {
            return here.value
        }

        Memory.useProcessAllocator()
        let allocator = unwrap Swag.getContext().allocator
        let tf        = Memory.new!{TypeFace}(allocator)
        tf.allocationAllocator = allocator
        defer #fail Memory.delete(tf, allocator)
        tf.fullName = fullName

        if source
        {
            tf.face = try source.loadFace(faceIndex, allocator)
        }
        else
        {
            tf.face = faceIndex == 0 ? try Face.loadSubset(bytes, fullName, allocator) : try Face.loadAt(bytes, faceIndex, allocator)
        }

        tf.faceLoaded = true

        // A copy of a string takes the allocator of the string: the key that stays is a new one.
        g_HashTypeFace.add(TypeFaceCacheKey{String.from(fullName), faceIndex}, tf)
        return tf
    }

    func addOutlineToPathList(pathList: *LinePathList, commands: [..] const OutlineCommand)
        where ends pathList
        where ends pathList.paths.elements
    {
        for cmd in commands
        {
            switch cmd.op
            {
            case .MoveTo:
                let path = pathList.newPath()
                path.start(cmd.point.x / 64.0, -cmd.point.y / 64.0)

            case .LineTo:
                let path = pathList.paths[pathList.paths.count - 1]
                path.lineTo(cmd.point.x / 64.0, -cmd.point.y / 64.0)

            case .ConicTo:
                let path = pathList.paths[pathList.paths.count - 1]
                path.bezierTo(cmd.conic.endPoint.x / 64.0, -cmd.conic.endPoint.y / 64.0, cmd.conic.control.x / 64.0, -cmd.conic.control.y / 64.0)

            case .CubicTo:
                let path = pathList.paths[pathList.paths.count - 1]
                path.bezierTo(cmd.cubic.endPoint.x / 64.0, -cmd.cubic.endPoint.y / 64.0, cmd.cubic.control0.x / 64.0, -cmd.cubic.control0.y / 64.0, cmd.cubic.control1.x / 64.0, -cmd.cubic.control1.y / 64.0)
            }
        }
    }
}

public impl TypeFace
{
    // Destroys the native face associated with this value.
    mtd opDrop()
    {
        if .faceLoaded
        {
            .face.destroy()
        }

        .fullName.opDrop()
        Swag.init(ref .fullName, 1)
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
    func create(fullName: string, bytes: [..] const u8)->*TypeFace fail
        where result from nothing => try createAt(fullName, bytes, 0)

    // Returns the shared typeface for one zero-based face in an in-memory font collection.
    //
    // The cache identity is the pair (`fullName`, `faceIndex`); repeated calls reuse that face.
    // Bytes are copied on the first call. Index zero follows [[Pixel.TypeFace.create]], including
    // its rendering-subset fallback name. Other indices require a collection; invalid indices
    // fail without adding a cache entry. The returned pointer belongs to Pixel until shutdown.
    func createAt(fullName: string, bytes: [..] const u8, faceIndex: u32)->*TypeFace fail
        where result from nothing =>
            try createCached(fullName, faceIndex, bytes)

    // Returns the cached typeface for a zero-based face of an immutable font source.
    //
    // The first successful call for (`fullName`, `faceIndex`) loads a complete face through
    // [[TrueType.FontSource.loadFace]]. The face retains the source bytes until Pixel shuts down,
    // so the source allocator must live that long. Later calls with the same key reuse the face.
    // Invalid input fails without creating a cache entry.
    func createFromSource(fullName: string, source: *const FontSource, faceIndex: u32 = 0)->*TypeFace fail
        where result from source
        where g_HashTypeFace keeps source =>
            try createCached(fullName, faceIndex, "", source)

    // Renders an image using one uncached face of an immutable font source.
    //
    // The face belongs to this call. The callback must release any cache that borrows it before
    // returning. The face index is zero-based, and invalid input propagates the font load error.
    func renderImage(source: *const FontSource, faceIndex: u32, paint: func||(*TypeFace)->Image fail)->Image fail
    {
        var face: TypeFace
        face.face       = try source.loadFace(faceIndex)
        face.faceLoaded = true
        face.fullName   = face.familyName()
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
        scope
        {
            Sync.scopedLock(ref lock)
            if g_HashTypeFace.tryFind(TypeFaceCacheKey{String.from(fullName), 0})
            {
                return true
            }
        }

        if File.exists(fullName)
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
    func load(fullName: string)->*TypeFace fail => try loadAt(fullName, 0)

    // Returns the shared typeface for one zero-based face of a font file or collection.
    //
    // Uses the same file lookup as [[Pixel.TypeFace.load]], with a separate cache entry for each
    // (`fullName`, `faceIndex`) pair. A standalone font accepts only index zero. File, format and
    // index errors fail without adding a cache entry. Never delete the returned pointer.
    func loadAt(fullName: string, faceIndex: u32)->*TypeFace fail =>
        try loadWithKey(TypeFaceCacheKey{String.from(fullName), faceIndex})

    // Style variants own independent glyph workspaces and never mutate an ordinary cached face.
    internal func loadStyledAt(fullName: string, faceIndex: u32, style: FontFamilyStyle)->*TypeFace fail =>
        try loadWithKey(TypeFaceCacheKey{String.from(fullName), faceIndex, cast(u8, style) + 1})

    private func loadWithKey(key: TypeFaceCacheKey)->*TypeFace fail
    {
        Sync.scopedLock(ref lock)

        let fullName = key.name.toString()
        if let here = g_HashTypeFace.tryFind(key)
        {
            return here.value
        }

        Memory.useProcessAllocator()
        let allocator = unwrap Swag.getContext().allocator
        let tf        = Memory.new!{TypeFace}(allocator)
        tf.allocationAllocator = allocator
        defer #fail Memory.delete(tf, allocator)
        tf.fullName = fullName

        // If file does not exist, try the system folder.
        //
        // The installed fonts belong to the machine, not to the program, so this looks past
        // any sandbox: a sandboxed run has no fonts of its own and would find nothing.
        // A name that is no file is an installed font, where the machine's fonts may answer.
        if not File.exists(fullName) and FontFamily.hasSystemFontAccess()
        {
            let path = Path.combine(Env.realSpecialDirectory(.Font), fullName)
            tf.face = try Face.loadFile(path, key.index, allocator)
        }
        else
        {
            tf.face = try Face.loadFile(fullName, key.index, allocator)
        }

        tf.faceLoaded = true

        if key.style != 0
        {
            let style = FontFamilyStyleValues[key.style - 1]
            tf.forceBold   = (style == .Bold or style == .BoldItalic) and not tf.isBold()
            tf.forceItalic = (style == .Italic or style == .BoldItalic) and not tf.isItalic()
        }

        // A copy of a string takes the allocator of the string: the key that stays is a new one.
        g_HashTypeFace.add(TypeFaceCacheKey{String.from(fullName), key.index, key.style}, tf)
        return tf
    }

    private mtd transform(size: u32 = 0, embolden: u32 = 0, forceBold = false, forceItalic = false) fail
    {
        var emb = .forceBold or forceBold ? Math.max(1, size / .forceBoldDiv) : 0
        emb += embolden
        if emb
        {
            try .face.glyph.outline.embolden(cast(s32, emb) * 64)
        }

        if .forceItalic or forceItalic
        {
            .face.glyph.oblique()
        }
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

    // Rasterizes one rune as a grayscale bitmap at `size` pixels.
    //
    // Small sizes are slightly emboldened to offset antialiasing thinning, and outlines are
    // grid-fitted vertically. The caller owns the image, which has the size of the ink and one
    // byte of coverage for each pixel. A strike that the font embeds in color is `.RGBA8`
    // instead. The image of a glyph without ink, such as a space, is empty.
    mtd renderGlyph(c: rune, size: u32, forceBold = false, forceItalic = false)->Image fail =>
        try .renderGlyphByIndex(.face.glyphIndex(c), size, forceBold, forceItalic)

    // Rasterizes one glyph index as a grayscale bitmap at `size` pixels, like [[Pixel.TypeFace.renderGlyph]].
    //
    // `penOffsetX` moves the outline right by a fraction of a pixel before rasterization, so a
    // glyph drawn from a fractional pen position keeps its exact ink while its bitmap stays
    // aligned to whole pixels.
    mtd renderGlyphByIndex(glyphIndex: u32, size: u32, forceBold = false, forceItalic = false, penOffsetX = 0.0_f32)->Image fail
    {
        Sync.scopedLock(ref .glyphMutex)
        return copyBitmap(try .renderGlyphByIndexLocked(glyphIndex, size, forceBold, forceItalic, penOffsetX))
    }

    // Copies a rasterized glyph, while the caller holds glyphMutex.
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

    // The caller holds glyphMutex until it has copied the bitmap and glyph metrics.
    #[Swag.Trusted("Only the glyph of the face ends, and nothing shows it outside the lock")]
    #[Swag.Propagate]
    internal mtd renderGlyphByIndexLocked(glyphIndex: u32, size: u32, forceBold, forceItalic: bool, penOffsetX: f32)->*const Bitmap fail
    {
        .face.setPixelSize(0, size)
        .face.loadGlyph(glyphIndex)
        .transform(size, 0, forceBold, forceItalic)
        .face.glyph.outline.embolden(stemDarkenStrength(size))
        .face.hintVertical()
        .face.glyph.outline.translate(cast(s32, Math.round(penOffsetX * 64)), 0)
        .face.renderGlyph()
        return ref .face.glyph.bitmap
    }

    // Renders one rune as a multi-channel signed distance field at `size` pixels.
    //
    // `spread` is the distance range in pixels. The caller owns the image: its `.RGBA8` pixels hold
    // three distances and the distance to the true outline, and no colors. The image of a glyph
    // without ink is empty.
    mtd renderGlyphMsdf(c: rune, size, spread: u32, forceBold = false, forceItalic = false)->Image fail =>
        try .renderGlyphMsdfByIndex(.face.glyphIndex(c), size, spread, forceBold, forceItalic)

    // Renders one glyph index as a multi-channel signed distance field, like [[Pixel.TypeFace.renderGlyphMsdf]].
    mtd renderGlyphMsdfByIndex(glyphIndex: u32, size, spread: u32, forceBold = false, forceItalic = false)->Image fail
    {
        Sync.scopedLock(ref .glyphMutex)
        return copyBitmap(try .renderGlyphMsdfByIndexLocked(glyphIndex, size, spread, forceBold, forceItalic))
    }

    // The caller holds glyphMutex until it has copied the bitmap and glyph metrics.
    #[Swag.Trusted("Only the glyph of the face ends, and nothing shows it outside the lock")]
    #[Swag.Propagate]
    internal mtd renderGlyphMsdfByIndexLocked(glyphIndex: u32, size, spread: u32, forceBold, forceItalic: bool)->*const Bitmap fail
    {
        .face.setPixelSize(0, size)
        .face.loadGlyph(glyphIndex)
        .transform(size, 0, forceBold, forceItalic)
        .face.renderGlyphMsdf(spread)
        return ref .face.glyph.bitmap
    }

    // Loads what [[Pixel.TypeFace.renderGlyphMsdfByIndexLocked]] renders and measures its field.
    //
    // The caller holds glyphMutex until it has read the glyph metrics.
    #[Swag.Trusted("Only the glyph of the face ends, and nothing shows it outside the lock")]
    internal mtd measureGlyphMsdfByIndexLocked(glyphIndex: u32, size, spread: u32, forceBold, forceItalic: bool)->{left, top: s32, width, rows: u32} fail
    {
        try .face.setPixelSize(0, size)
        try .face.loadGlyph(glyphIndex)
        try .transform(size, 0, forceBold, forceItalic)
        return try .face.measureGlyphMsdf(spread)
    }

    // Builds the outline and advance of one rune at the requested size.
    //
    // Coordinates are in pixels with the baseline at zero and `y` growing downward. `embolden`
    // widens the outline and the advance by that many pixels.
    mtd buildRuneOutline(c: rune, size: u32, embolden: u32 = 0)->{outline: LinePathList, advance: f32} fail
    {
        Sync.scopedLock(ref .glyphMutex)
        try .face.setPixelSize(0, size)
        try .loadRuneLocked(c, size, embolden)
        return .copyGlyphOutline(embolden)
    }

    // Builds an owned outline for a glyph index at the requested size.
    //
    // Coordinates are in pixels with the baseline at zero and `y` growing downward.
    // Emboldening widens the outline and advance by the given number of pixels.
    mtd buildGlyphOutline(glyphIndex: u32, size: u32, embolden: u32 = 0)->{outline: LinePathList, advance: f32} fail
    {
        Sync.scopedLock(ref .glyphMutex)
        try .face.setPixelSize(0, size)
        try .loadGlyphLocked(glyphIndex, size, embolden)
        return .copyGlyphOutline(embolden)
    }

    // Loads the outline of one rune. The caller holds glyphMutex until it has copied it.
    #[Swag.Trusted("Only the glyph of the face ends, and nothing shows it outside the lock")]
    private mtd loadRuneLocked(c: rune, size, embolden: u32) fail
    {
        try .face.loadChar(c)
        try .transform(size, embolden)
    }

    // Loads the outline of one glyph. The caller holds glyphMutex until it has copied it.
    #[Swag.Trusted("Only the glyph of the face ends, and nothing shows it outside the lock")]
    private mtd loadGlyphLocked(glyphIndex, size, embolden: u32) fail
    {
        try .face.loadGlyph(glyphIndex)
        try .transform(size, embolden)
    }

    private mtd copyGlyphOutline(embolden: u32)->{outline: LinePathList, advance: f32}
    {
        var result: #returntype
        let commands = .face.glyph.outline.decompose()
        addOutlineToPathList(ref result.outline, commands.toSlice())
        for path in result.outline.paths
        {
            path.assumeClosed()
        }

        result.advance = embolden + (.face.glyph.advance.x / 64.0)
        return result
    }

    // Builds the outlines of a UTF-8 string at the requested size.
    //
    // Runes are laid out on one baseline by their advances, without kerning. The contours of each
    // rune form one group, so path-list boolean operations keep the glyphs apart.
    mtd buildStringOutline(text: string, size: u32, embolden: u32 = 0)->LinePathList fail
    {
        Sync.scopedLock(ref .glyphMutex)
        var result: #returntype

        try .face.setPixelSize(0, size)

        var serial = 0
        var x      = 0

        Utf8.visitRunes(text)
        {
            try .loadRuneLocked(c, size, embolden)

            .face.glyph.outline.translate(x, 0)

            let prevIdx  = result.paths.count
            let commands = .face.glyph.outline.decompose()
            addOutlineToPathList(ref result, commands.toSlice())

            if prevIdx != result.paths.count
            {
                for i in prevIdx until result.paths.count
                {
                    result.paths[i].assumeClosed()
                    result.paths[i].serial = serial
                }

                serial += 1
            }

            x += .face.glyph.advance.x
        }

        return result
    }
}
