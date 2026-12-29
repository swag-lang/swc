#global #[Swag.StrictSafety]
using Swag, Core

func assertFixtureFontLoads(fileName: string, expectedStyle: StyleFlag)
    where waits
{
    var faceScope: FaceScope
    faceScope.init(fileName)
    let face = unwrap faceScope.face

    Swag.require(not faceScope.bytes.isEmpty())
    Swag.require(face.glyphCount > 0)
    Swag.require(not face.familyName.isEmpty())
    Swag.require(not face.styleName.isEmpty())
    Swag.require((face.style & (.Bold | .Italic)) == expectedStyle)

    let glyphA = face.glyphIndex('A')
    Swag.require(glyphA > 0)

    discard expect face.setPixelSize(0, 18)
    discard expect face.loadGlyph(glyphA, .Render)
    Swag.require(face.glyph.bitmap.width > 0)
    Swag.require(face.glyph.bitmap.rows > 0)
    Swag.require(countBitmapCoverage(ref face.glyph.bitmap) > 0)
}

#test
{
    requireError(try checkFaceLoad(BrokenFontBytes))

    var empty: Array!{u8}
    requireError(try checkFaceLoad(empty.toSlice()))
}

#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    Swag.require(not faceScope.bytes.isEmpty())
    Swag.require(face.glyphCount > 0)
    Swag.require(not face.familyName.isEmpty())
    Swag.require(not face.styleName.isEmpty())
    Swag.require(face.unitsPerEm > 0)
    Swag.require(face.ascender > 0)
    Swag.require(face.descender < 0)
    Swag.require(face.maxAdvanceWidth > 0)

    discard expect face.setPixelSize(0, 16)
    Swag.require(face.size.metrics.xPpem == 16)
    Swag.require(face.size.metrics.yPpem == 16)
    Swag.require(face.size.metrics.ascender > 0)
    Swag.require(face.size.metrics.descender < 0)
    Swag.require(face.size.metrics.maxAdvance > 0)

    discard expect face.setPixelSize(24, 0)
    Swag.require(face.size.metrics.xPpem == 24)
    Swag.require(face.size.metrics.yPpem == 24)

    requireError(try face.setPixelSize(0, 0))

    requireError(try face.setPixelSize(Swag.U16.Max + 1, 16))

    Swag.require(face.hasChar('A'))
    Swag.require(not face.hasChar(0x10FFFF))
}

#test
{
    var face: Face
    face.setHeader(16, 0, 0, 0, 0)
    face.setHorizontalMetrics(16000, -100, -15900, 16000)
    face.initializeRecords()

    discard expect face.setPixelSize(4095, 4095)
    Swag.require(face.size.metrics.xScale > 0)
    Swag.require(face.size.metrics.ascender > 0)

    requireError(try face.setPixelSize(65535, 65535))
    Swag.require(face.size.metrics.xPpem == 4095)
}

#test
{
    var zeroUnitsFace: Face
    zeroUnitsFace.setHeader(0, 0, 0, 0, 0)
    zeroUnitsFace.initializeRecords()
    requireError(try zeroUnitsFace.setPixelSize(16, 16))
    Swag.require(zeroUnitsFace.size.metrics.xPpem == 0)
}

#test
{
    assertFixtureFontLoads("arial-regular.ttf", .None)
    assertFixtureFontLoads("arial-bold.ttf", .Bold)
    assertFixtureFontLoads("arial-italic.ttf", .Italic)
    assertFixtureFontLoads("arial-bold-italic.ttf", .Bold | .Italic)
}

#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let path  = fontTempPath("face", "ttf")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())

    let face = expect Face.loadFile(path)
    defer face.destroy()
    requireError(try Face.loadFile(path, 1))

    discard expect File.writeAllBytes(path, BrokenFontBytes)
    requireError(try Face.loadFile(path))

    discard expect face.setPixelSize(0, 18)
    discard expect face.loadChar('A', .Render)
    Swag.require(countBitmapCoverage(ref face.glyph.bitmap) > 0)
}

// A face retains the allocator that owns its outer allocation. Destroying it after
// the thread context switches allocators must not route the pointer to the new one.
#test
{
    let context = Swag.getContext()
    let originalAllocator = unwrap context.allocator

    var scratchA: ScratchAllocator
    var scratchB: ScratchAllocator
    scratchA.setCapacity(4 * 1024 * 1024, originalAllocator)
    scratchB.setCapacity(4 * 1024 * 1024, originalAllocator)
    defer scratchA.release()
    defer scratchB.release()
    defer context.allocator = originalAllocator

    let bytes = loadFontBytes()
    var allocatorA: IAllocator
    #[Swag.Trusted("The scratch allocators are locals that outlive the face, which the test destroys")]
    {
        allocatorA = ref scratchA
    }
    var allocatorB: IAllocator
    #[Swag.Trusted("The scratch allocators are locals that outlive the face, which the test destroys")]
    {
        allocatorB = ref scratchB
    }
    context.allocator = allocatorA

    let face = expect Face.load(bytes.toSlice(), allocatorA)
    #assert(#typeof(face) == *Face)

    context.allocator = allocatorB
    face.destroy()
}

// A face's nested storage follows its explicit allocator, and destroy releases every block.
#test
{
    var bytes = loadFontBytes()
    var faceAllocator:    Swag.Allocator
    var contextAllocator: Swag.Allocator
    faceAllocator.setup()
    contextAllocator.setup()
    defer faceAllocator.releaseAll()
    defer contextAllocator.releaseAll()

    let context = Swag.getContext()
    let previousAllocator = context.allocator
    defer context.allocator = previousAllocator
    var contextAllocatorView: IAllocator
    #[Swag.Trusted("The allocator is a local, and the test gives the context its own allocator back before this one releases")]
    {
        contextAllocatorView = ref contextAllocator
    }
    var faceAllocatorView: IAllocator
    #[Swag.Trusted("The allocator is a local that outlives the face, which the test destroys")]
    {
        faceAllocatorView = ref faceAllocator
    }
    context.allocator = contextAllocatorView

    let faceBaseline      = faceAllocator.stats().countAlloc
    let contextBaseline   = contextAllocator.stats().countAlloc
    let face              = expect Face.load(bytes.toSlice(), faceAllocatorView)
    let loadedAllocations = faceAllocator.stats().countAlloc
    Swag.require(contextAllocator.stats().countAlloc == contextBaseline)
    Swag.require(loadedAllocations > faceBaseline)
    face.destroy()
    Swag.require(faceAllocator.stats().countAlloc < loadedAllocations)
}

// A duplicate reads the same font, and what one of them loads or destroys leaves the other as it is.
#test
{
    let bytes = loadFontBytes("arial-bold.ttf")
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()
    discard expect face.setPixelSize(0, 18)
    discard expect face.loadChar('A', .Render)
    let ink = countBitmapCoverage(ref face.glyph.bitmap)

    let other = expect face.duplicate()
    Swag.require(other.familyName == face.familyName)
    Swag.require(other.glyphCount == face.glyphCount)
    Swag.require(other.isBold())
    Swag.require(other.size.metrics.yPpem == 0)

    discard expect other.setPixelSize(0, 40)
    discard expect other.loadChar('A', .Render)
    Swag.require(countBitmapCoverage(ref other.glyph.bitmap) > ink)
    other.destroy()

    Swag.require(face.size.metrics.yPpem == 18)
    Swag.require(countBitmapCoverage(ref face.glyph.bitmap) == ink)
    discard expect face.loadChar('A', .Render)
    Swag.require(countBitmapCoverage(ref face.glyph.bitmap) == ink)
}
