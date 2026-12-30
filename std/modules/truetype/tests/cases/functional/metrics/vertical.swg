#global #[Swag.StrictSafety]
#global private

using Swag, Core

const VerticalHeaderFixture: [36] u8 = [
    0x00, 0x01, 0x00, 0x00,
    0x02, 0xBC, 0xFF, 0x06, 0x00, 0x00,
    0x03, 0xE8, 0x00, 0x64, 0xFF, 0x9C, 0x03, 0x20,
    0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00,
    0x00, 0x02]

// Two long metrics followed by two top-side-bearing-only entries.
const VerticalLongMetricsFixture: [8] u8 = [
    0x03, 0xE8, 0x00, 0x64,
    0x03, 0x84, 0x00, 0xC8]

func writeTestU16(bytes: *Array!{u8}, offset: u64, value: u16)
{
    bytes[offset]     = cast(u8, value >> 8)
    bytes[offset + 1] = cast(u8, value & 0xFF)
}

func findTestTableRecord(bytes: *Array!{u8}, tag: u32)->u64
{
    for index in readBigU16(bytes, 4)
    {
        let record = 12_u64 + cast(u64, index) * 16
        if readBigU32(bytes, record) == tag
        {
            return record
        }
    }

    Swag.require(false, "font fixture must contain the requested table")
    return 0
}

func buildVerticalFont()->Array!{u8}
{
    var source       = loadFontBytes("arial-regular.ttf")
    let tableCount   = readBigU16(ref source, 4)
    let directoryEnd = 12_u64 + cast(u64, tableCount) * 16

    let input = source.toSlice()
    var result: #returntype
    result.add(input[until directoryEnd])
    result.resize(directoryEnd + 32)
    result.add(input[directoryEnd until input.count])
    writeTestU16(ref result, 4, tableCount + 2)

    for index in tableCount
    {
        let record = 12_u64 + cast(u64, index) * 16
        writeBigU32(ref result, record + 8, readBigU32(ref result, record + 8) + 32)
    }

    result.resize((result.count + 3) & ~3_u64)
    let vheaOffset = cast(u32, result.count)
    result.add(VerticalHeaderFixture)
    result.resize((result.count + 3) & ~3_u64)
    let vmtxOffset = cast(u32, result.count)

    var verticalMetrics: Array!{u8}
    verticalMetrics.add(VerticalLongMetricsFixture)
    let maxpRecord = findTestTableRecord(ref result, TAG_MAXP)
    let glyphCount = readBigU16(ref result, readBigU32(ref result, maxpRecord + 8) + 4)
    for glyphIndex in glyphCount
    {
        if glyphIndex < 2
        {
            continue
        }

        let topSideBearing = glyphIndex == 3 ? 400_u16 : 300_u16
        verticalMetrics.add(cast(u8, topSideBearing >> 8))
        verticalMetrics.add(cast(u8, topSideBearing & 0xFF))
    }

    result.add(verticalMetrics.toSlice())

    let vheaRecord = directoryEnd
    writeBigU32(ref result, vheaRecord, TAG_VHEA)
    writeBigU32(ref result, vheaRecord + 4, 0)
    writeBigU32(ref result, vheaRecord + 8, vheaOffset)
    writeBigU32(ref result, vheaRecord + 12, VerticalHeaderFixture.count)

    let vmtxRecord = directoryEnd + 16
    writeBigU32(ref result, vmtxRecord, TAG_VMTX)
    writeBigU32(ref result, vmtxRecord + 4, 0)
    writeBigU32(ref result, vmtxRecord + 8, vmtxOffset)
    writeBigU32(ref result, vmtxRecord + 12, cast(u32, verticalMetrics.count))

    // Make the horizontal advance visibly differ from the vertical one.
    let hmtxRecord = findTestTableRecord(ref result, TAG_HMTX)
    let hmtxOffset = cast(u64, readBigU32(ref result, hmtxRecord + 8))
    writeTestU16(ref result, hmtxOffset, 600)
    return result
}

func hasNoVerticalMetrics(face: *Face)->bool fail => (try face.getVerticalMetrics(0)) == null

// Compare the cache entry's identity across calls that may replace a borrowed view.
#[Swag.Trusted("This test compares the address as a number and never converts it back to a pointer")]
func metricAddress(metric: *const GlyphVerticalMetrics)->u64
    where result from nothing => cast(u64, metric)

#test
{
    var bytes = buildVerticalFont()
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()

    let metrics = unwrap face.verticalMetrics.get()
    Swag.require(metrics.values.tryGet() == null)
    expect face.setPixelSize(32, 32)
    expect face.loadGlyph(0)
    Swag.require(face.glyph.metrics.horizontalAdvance == expect scale26_6(600, 32, face.unitsPerEm))
    Swag.require(face.glyph.metrics.verticalAdvance == expect scale26_6(1000, 32, face.unitsPerEm))
    Swag.require(face.glyph.metrics.verticalTopSideBearing == expect scale26_6(100, 32, face.unitsPerEm))
    expect face.loadGlyph(3)
    Swag.require(face.glyph.metrics.verticalAdvance == expect scale26_6(900, 32, face.unitsPerEm))
    Swag.require(face.glyph.metrics.verticalTopSideBearing == expect scale26_6(400, 32, face.unitsPerEm))
    Swag.require(metrics.values.tryGet() == null)

    let first = unwrap (expect face.getVerticalMetrics(0))
    Swag.require(first.advanceHeight == 1000 and first.topSideBearing == 100)
    let firstAddress = metricAddress(first)
    let second       = unwrap (expect face.getVerticalMetrics(1))
    Swag.require(second.advanceHeight == 900 and second.topSideBearing == 200)
    let third = unwrap (expect face.getVerticalMetrics(2))
    Swag.require(third.advanceHeight == 900 and third.topSideBearing == 300)
    let fourth = unwrap (expect face.getVerticalMetrics(3))
    Swag.require(fourth.advanceHeight == 900 and fourth.topSideBearing == 400)

    let repeated = unwrap (expect face.getVerticalMetrics(0))
    Swag.require((unwrap face.verticalMetrics.get()).values.tryGet() != null)
    Swag.require(metricAddress(repeated) == firstAddress)
}

#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()
    Swag.require(expect hasNoVerticalMetrics(face))

    requireError(try face.getVerticalMetrics(face.glyphCount))
}

#test
{
    var bytes      = buildVerticalFont()
    let vmtxRecord = findTestTableRecord(ref bytes, TAG_VMTX)
    writeBigU32(ref bytes, vmtxRecord + 12, 2)

    requireError(try checkFaceLoad(bytes.toSlice()))
}

// A full group of long records, both scalar tails, and a group of short records retain their signed bearings.
#test
{
    const ExtraMetrics: [12] u8 = [
        0x03, 0x20, 0xFF, 0x9C,
        0x02, 0xBC, 0x00, 0x21,
        0x02, 0x58, 0xFF, 0x38]
    const ShortBearings: [9] s16 = [-23, 0, 8192, -8192, Swag.S16.Min, Swag.S16.Max, 17, -37, 53]
    var face: Face
    face.setGlyphCount(5 + ShortBearings.count)
    var bytes: Array!{u8}
    bytes.add(VerticalHeaderFixture)
    writeTestU16(ref bytes, 34, 5)
    bytes.add(VerticalLongMetricsFixture)
    bytes.add(ExtraMetrics)
    for bearing in ShortBearings
    {
        let offset = bytes.count
        bytes.resize(offset + 2)
        writeTestU16(ref bytes, offset, cast #bit(u16, bearing))
    }

    giveTestBytes(ref face, bytes.toSlice())
    face.tables.add({tag: TAG_VHEA, offset: 0, length: VerticalHeaderFixture.count})
    face.tables.add({tag: TAG_VMTX, offset: VerticalHeaderFixture.count, length: VerticalLongMetricsFixture.count + ExtraMetrics.count + ShortBearings.count * 2})
    expect buildVerticalGlyphMetrics(ref face)

    const Advances: [5] u16 = [1000, 900, 800, 700, 600]
    const Bearings: [5] s16 = [100, 200, -100, 33, -200]
    for index in Advances.count
    {
        let metrics = unwrap (expect face.getVerticalMetrics(cast(u32, index)))
        Swag.require(metrics.advanceHeight == Advances[index] and metrics.topSideBearing == Bearings[index])
    }

    for bearing, index in ShortBearings
    {
        let metrics = unwrap (expect face.getVerticalMetrics(cast(u32, Advances.count + index)))
        Swag.require(metrics.advanceHeight == 600 and metrics.topSideBearing == bearing)
    }
}

// Retained faces keep the shared metrics alive after the source handle is dropped.
#test
{
    let bytes = buildVerticalFont()
    var allocator: Swag.Allocator
    allocator.setup()
    defer allocator.releaseAll()
    var allocationView: IAllocator
    #[Swag.Trusted("The allocator is a local that outlives the source and both faces, which the test releases before the allocator")]
    {
        allocationView = ref allocator
    }

    let baseline = allocator.stats().countAlloc

    var source = FontSource.copy(bytes.toSlice(), allocationView)
    let first  = expect source.loadFace()
    let second = expect source.loadFace()

    let shared        = unwrap (expect first.getVerticalMetrics(3))
    let sharedAddress = metricAddress(shared)
    Swag.require(shared == expect second.getVerticalMetrics(3))
    source = {}
    first.destroy()

    let table   = unwrap second.verticalMetrics.get()
    let cached  = unwrap table.values.tryGet()
    let metrics = ref cached[3]
    Swag.require(metricAddress(metrics) == sharedAddress)
    Swag.require(metrics.advanceHeight == 900 and metrics.topSideBearing == 400)
    expect second.setPixelSize(32, 32)
    expect second.loadGlyph(0)
    Swag.require(second.glyph.metrics.verticalAdvance == expect scale26_6(1000, 32, second.unitsPerEm))
    second.destroy()
    Swag.require(allocator.stats().countAlloc == baseline)
}
