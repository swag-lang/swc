#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Only up to three zero alignment bytes may follow the final WOFF block.
#test
{
    let original = loadFontBytes("arial-regular.ttf")
    var woff     = expect buildWoffFont(original.toSlice())
    woff.add(0)
    woff.add(0)
    woff.add(0)
    writeBigU32(ref woff, 8, cast(u32, woff.count))
    discard expect inflateWoff(woff.toSlice())

    woff = expect buildWoffFont(original.toSlice())
    woff.add(0)
    woff.add(0)
    woff.add(0)
    woff.add(0)
    writeBigU32(ref woff, 8, cast(u32, woff.count))
    var outcome: Swag.Error
    discard catch inflateWoff(woff.toSlice()) into outcome
    Swag.require(outcome.value() != null)

    woff = expect buildWoffFont(original.toSlice())
    woff.add(1)
    writeBigU32(ref woff, 8, cast(u32, woff.count))
    outcome = {}
    discard catch inflateWoff(woff.toSlice()) into outcome
    Swag.require(outcome.value() != null)
}

// WOFF1 reconstruction preserves the face and outline even when sfnt padding bytes differ.
#test
{
    let original = loadFontBytes("arial-regular.ttf")
    var woff     = expect buildWoffFont(original.toSlice())
    let restored = expect inflateWoff(woff.toSlice())

    let originalFace = expect Face.load(original.toSlice())
    defer originalFace.destroy()
    let restoredFace = expect Face.load(restored.toSlice())
    defer restoredFace.destroy()
    let woffFace = expect Face.load(woff.toSlice())
    defer woffFace.destroy()
    let reordered     = expect buildWoffFont(original.toSlice(), reverseBlocks: true)
    let reorderedFace = expect Face.load(reordered.toSlice())
    defer reorderedFace.destroy()
    Swag.require(reorderedFace.familyName == originalFace.familyName)
    Swag.require(reorderedFace.glyphIndex('A') == originalFace.glyphIndex('A'))
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-face-%.woff", Guid128.random().toString()))
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, woff.toSlice())
    let fileFace = expect Face.loadFile(path)
    defer fileFace.destroy()
    Swag.require(fileFace.familyName == woffFace.familyName and fileFace.glyphCount == woffFace.glyphCount)
    expect fileFace.setPixelSize(0, 20)
    expect fileFace.loadChar('A', .Render)
    Swag.require(countBitmapCoverage(ref fileFace.glyph.bitmap) > 0)
    Swag.require(restoredFace.familyName == originalFace.familyName)
    Swag.require(woffFace.familyName == originalFace.familyName)
    Swag.require(restoredFace.glyphCount == originalFace.glyphCount)
    Swag.require(woffFace.glyphCount == originalFace.glyphCount)
    Swag.require(restoredFace.unitsPerEm == originalFace.unitsPerEm)
    Swag.require(woffFace.unitsPerEm == originalFace.unitsPerEm)

    expect originalFace.setPixelSize(0, 20)
    expect restoredFace.setPixelSize(0, 20)
    expect originalFace.loadChar('A')
    expect restoredFace.loadChar('A')
    Swag.require(restoredFace.glyph.advance.x == originalFace.glyph.advance.x)
    let originalPoints = unwrap originalFace.glyph.outline.points
    let restoredPoints = unwrap restoredFace.glyph.outline.points
    Swag.require(restoredFace.glyph.outline.pointCount == originalFace.glyph.outline.pointCount)
    for index in originalFace.glyph.outline.pointCount
    {
        Swag.require(restoredPoints[index].x == originalPoints[index].x)
        Swag.require(restoredPoints[index].y == originalPoints[index].y)
    }

    Swag.require(expect Face.countFaces(woff.toSlice()) == 1)
    Swag.require(expect Face.familyNameAt(woff.toSlice(), 0) == "Arial")
    let metadata = expect Face.metadataAt(woff.toSlice(), 0)
    Swag.require(metadata.familyName == "Arial" and metadata.styleName == "Regular")

    var indexOutcome: Swag.Error
    discard catch Face.loadAt(woff.toSlice(), 1) into indexOutcome
    Swag.require(indexOutcome.value() != null)

    var compressedTables = 0_u32
    for index in readBigU16(ref woff, 12)
    {
        let record = 44_u64 + cast(u64, index) * 20
        if readBigU32(ref woff, record + 8) < readBigU32(ref woff, record + 12)
        {
            compressedTables += 1
        }
    }

    Swag.require(compressedTables > 0)
    Swag.require(compressedTables < readBigU16(ref woff, 12))
}

// Source metadata and faces share the reconstructed WOFF1 bytes.
#test
{
    let original = loadFontBytes("arial-regular.ttf")
    var woff     = expect buildWoffFont(original.toSlice())
    var allocator: Swag.Allocator
    allocator.setup()
    defer allocator.releaseAll()
    let allocatorView: IAllocator = ref allocator
    let baseline = allocator.stats().countAlloc

    var source   = FontSource.copy(woff.toSlice(), allocatorView)
    let metadata = expect source.metadataAt()
    Swag.require(metadata.familyName == "Arial")
    let first  = expect source.loadFace()
    let second = expect source.loadFace()
    Swag.require((expect readU32(source.bytes(), 0)) == TAG_WOFF)
    let firstImpl  = expect getFaceImpl(first)
    let secondImpl = expect getFaceImpl(second)
    Swag.require(firstImpl.fontBytes().buffer == secondImpl.fontBytes().buffer)

    var badIndex: Swag.Error
    discard catch source.loadFace(1) into badIndex
    Swag.require(badIndex.value() != null)
    source = {}
    woff.fill(0)
    first.destroy()
    expect second.setPixelSize(0, 20)
    expect second.loadChar('A', .Render)
    Swag.require(countBitmapCoverage(ref second.glyph.bitmap) > 0)
    second.destroy()
    Swag.require(allocator.stats().countAlloc == baseline)
}

// WOFF1 declarations cannot extend beyond the file or disagree with its declared length.
#test
{
    let original = loadFontBytes("arial-regular.ttf")
    var woff     = expect buildWoffFont(original.toSlice())

    var outcome: Swag.Error
    writeBigU32(ref woff, 8, cast(u32, woff.count - 1))
    discard catch inflateWoff(woff.toSlice()) into outcome
    Swag.require(outcome.value() != null)

    outcome = {}
    woff    = expect buildWoffFont(original.toSlice())
    writeBigU32(ref woff, 48, cast(u32, woff.count + 1))
    discard catch inflateWoff(woff.toSlice()) into outcome
    Swag.require(outcome.value() != null)

    outcome = {}
    woff    = expect buildWoffFont(original.toSlice())
    writeBigU32(ref woff, 48, 44)
    discard catch inflateWoff(woff.toSlice()) into outcome
    Swag.require(outcome.value() != null)

    outcome = {}
    woff    = expect buildWoffFont(original.toSlice())
    let firstTableOffset = readBigU32(ref woff, 48)
    writeBigU32(ref woff, 24, firstTableOffset)
    writeBigU32(ref woff, 28, 4)
    writeBigU32(ref woff, 32, 4)
    discard catch inflateWoff(woff.toSlice()) into outcome
    Swag.require(outcome.value() != null)

    outcome = {}
    woff    = expect buildWoffFont(original.toSlice())
    writeBigU32(ref woff, 68, readBigU32(ref woff, 48))
    discard catch inflateWoff(woff.toSlice()) into outcome
    Swag.require(outcome.value() != null)
}

// Metadata follows all font tables, and private data follows metadata at end of file.
#test
{
    let original = loadFontBytes("arial-regular.ttf")
    var woff     = expect buildWoffFont(original.toSlice())

    var zlib: Compress.ZLib
    let metadata = expect zlib.compress("font metadata")
    while (woff.count & 3) != 0
    {
        woff.add(0)
    }

    let metadataOffset = cast(u32, woff.count)
    woff.add(metadata.toSlice())

    while (woff.count & 3) != 0
    {
        woff.add(0)
    }

    let privateOffset = cast(u32, woff.count)
    woff.add(1_u8)
    woff.add(2_u8)
    woff.add(3_u8)

    writeBigU32(ref woff, 8, cast(u32, woff.count))
    writeBigU32(ref woff, 24, metadataOffset)
    writeBigU32(ref woff, 28, cast(u32, metadata.count))
    writeBigU32(ref woff, 32, cast(u32, "font metadata".count))
    writeBigU32(ref woff, 36, privateOffset)
    writeBigU32(ref woff, 40, 3)

    let face = expect Face.load(woff.toSlice())
    defer face.destroy()
    Swag.require(face.familyName == "Arial")

    var trailingBytes: Array!{u8}
    trailingBytes.add(woff.toSlice())
    trailingBytes.add(0)
    trailingBytes.add(0)
    trailingBytes.add(0)
    trailingBytes.add(0)
    writeBigU32(ref trailingBytes, 8, cast(u32, trailingBytes.count))
    var outcome: Swag.Error
    discard catch inflateWoff(trailingBytes.toSlice()) into outcome
    Swag.require(outcome.value() != null)
}

// A compressed table may not expand past or stop short of its declared original length.
#test
{
    let original         = loadFontBytes("arial-regular.ttf")
    var woff             = expect buildWoffFont(original.toSlice())
    var compressedRecord = Swag.U64.Max
    for index in readBigU16(ref woff, 12)
    {
        let record = 44_u64 + cast(u64, index) * 20
        if readBigU32(ref woff, record + 8) < readBigU32(ref woff, record + 12)
        {
            compressedRecord = record
            break
        }
    }

    Swag.require(compressedRecord != Swag.U64.Max)

    let compressedLength = readBigU32(ref woff, compressedRecord + 8)
    let originalLength   = readBigU32(ref woff, compressedRecord + 12)
    writeBigU32(ref woff, compressedRecord + 12, compressedLength + 1)
    writeBigU32(ref woff, 16, readBigU32(ref woff, 16) - originalLength + compressedLength + 1)

    var outcome: Swag.Error
    discard catch inflateWoff(woff.toSlice()) into outcome
    Swag.require(outcome.value() != null)
}
