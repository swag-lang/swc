#global #[Swag.StrictSafety]
#global private

using Swag, Core

// A valid font may still contain a point whose scaled 26.6 coordinate cannot fit the outline.
#test
{
    var face: Face
    face.setHeader(1, 0, 0, 0, 0)
    face.work.points.add(Vector{x: 13, y: -4})
    face.work.tags.add(CURVE_TAG_ON)
    face.work.contours.add(0)

    var glyphData: Array!{u8}
    glyphData.resize(17)
    glyphData[1]  = 1        // One contour.
    glyphData[10] = 0        // End point index zero.
    glyphData[14] = 0x21     // On-curve, with a signed x delta and zero y delta.
    glyphData[15] = 0x7F
    glyphData[16] = 0xFF

    requireError(try appendSimpleGlyph(ref face, glyphData.toSlice(), 65_535, 65_535))
    Swag.require(face.work.points.count == 1 and
                 face.work.tags.count == 1 and
                 face.work.contours.count == 1)
    Swag.require(face.work.points[0].x == 13 and face.work.points[0].y == -4)
    Swag.require(face.work.tags[0] == CURVE_TAG_ON and face.work.contours[0] == 0)
}

// Truncated glyph headers, endpoints, instructions, flags, and coordinates are rejected.
#test
{
    var face: Face
    face.setHeader(1000, 0, 0, 0, 0)

    var negativeCount: Array!{u8}
    negativeCount.resize(10)
    negativeCount[0] = 0xFF
    negativeCount[1] = 0xFF

    requireError(try appendSimpleGlyph(ref face, negativeCount.toSlice(), 16, 16))

    var glyphData: Array!{u8}
    glyphData.resize(9)
    glyphData[1] = 1

    requireError(try appendSimpleGlyph(ref face, glyphData.toSlice(), 16, 16))

    glyphData.resize(10)
    requireError(try appendSimpleGlyph(ref face, glyphData.toSlice(), 16, 16))

    glyphData.resize(14)
    writeBigU16(ref glyphData, 10, Swag.U16.Max)
    writeBigU16(ref glyphData, 12, 0)
    requireError(try appendSimpleGlyph(ref face, glyphData.toSlice(), 16, 16))

    glyphData.resize(12)
    writeBigU16(ref glyphData, 10, 0)
    requireError(try appendSimpleGlyph(ref face, glyphData.toSlice(), 16, 16))

    glyphData.resize(14)
    writeBigU16(ref glyphData, 12, 1)
    requireError(try appendSimpleGlyph(ref face, glyphData.toSlice(), 16, 16))

    glyphData.resize(14)
    writeBigU16(ref glyphData, 12, 0)
    requireError(try appendSimpleGlyph(ref face, glyphData.toSlice(), 16, 16))

    glyphData.resize(15)
    glyphData[14] = 0x02
    requireError(try appendSimpleGlyph(ref face, glyphData.toSlice(), 16, 16))
    Swag.require(face.work.tags.isEmpty())

    glyphData.resize(16)
    glyphData[14] = 0x39
    glyphData[15] = 1
    requireError(try appendSimpleGlyph(ref face, glyphData.toSlice(), 16, 16))
    Swag.require(face.work.points.isEmpty() and
                 face.work.tags.isEmpty() and
                 face.work.contours.isEmpty())
}

// Every combination of four coordinate modes decodes to the same signed deltas on both axes.
#test
{
    const PointCount = 16_u32
    const Deltas     = [-32768_s32, -249, 0, 250]
    const XFlags     = [0_u8, 0x02, 0x10, 0x12]
    const YFlags     = [0_u8, 0x04, 0x20, 0x24]
    var glyph: Array!{u8}
    var face:  Face
    face.setHeader(64000, 0, 0, 0, 0)
    for key in 256
    {
        glyph.clear()
        glyph.resize(14 + PointCount)
        writeBigU16(ref glyph, 0, 1)
        writeBigU16(ref glyph, 10, cast(u16, PointCount - 1))

        var expected: [PointCount] Vector
        var x, y:     s32
        for point in PointCount
        {
            let shift = (point % 4) * 2
            let xMode = (key >> shift) & 3
            let yMode = ((key ^ 0xFF) >> shift) & 3
            glyph[14 + point] = XFlags[xMode] | YFlags[yMode] | cast(u8, point & 1)
            x                 += Deltas[xMode]
            y                 += Deltas[yMode]
            expected[point]   = {x: x, y: y}
        }

        for keyAxis in [key, key ^ 0xFF]
        {
            for point in PointCount
            {
                let mode = (keyAxis >> ((point % 4) * 2)) & 3
                switch mode
                {
                case 0: glyph.add([0x80_u8, 0])
                case 1: glyph.add(249_u8)
                case 3: glyph.add(250_u8)
                }
            }
        }

        // Give the final group room for its full load, independent of its encoded size.
        let end = glyph.count
        glyph.resize(end + 16)
        face.work.points.clear()
        face.work.tags.clear()
        face.work.contours.clear()
        expect appendSimpleGlyph(ref face, glyph.toSlice(), 1000, 1000)
        Swag.require(face.work.points.count == PointCount)
        for point in PointCount
        {
            Swag.require(face.work.points[point].x == expected[point].x)
            Swag.require(face.work.points[point].y == expected[point].y)
            Swag.require(face.work.tags[point] == (point & 1))
        }

        Swag.require(face.work.contours.count == 1 and face.work.contours[0] == PointCount - 1)

        glyph.resize(end - 1)
        requireError(try appendSimpleGlyph(ref face, glyph.toSlice(), 1000, 1000))
    }
}

// A contour names its last point with a signed 16-bit index, so a larger outline is refused, whether one glyph has all
// the points or several components bring them.
#test
{
    const Points = 20_480_u32

    var glyph: Array!{u8}
    glyph.add([0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])

    // Every point is on the curve and at the same place as the previous one.
    var left = Points * 2
    while left
    {
        let run = Math.min(left, 256)
        glyph.add(0x39)
        glyph.add(cast(u8, run - 1))
        left -= run
    }

    var face: Face
    face.setHeader(1000, 0, 0, 0, 0)
    writeBigU16(ref glyph, 10, cast(u16, Points * 2 - 1))
    requireError(try appendSimpleGlyph(ref face, glyph.toSlice(), 16, 16))
    Swag.require(face.work.points.isEmpty())

    writeBigU16(ref glyph, 10, cast(u16, Points - 1))
    expect appendSimpleGlyph(ref face, glyph.toSlice(), 16, 16)
    Swag.require(face.work.contours[0] == cast(s16, Points - 1))
    requireError(try appendSimpleGlyph(ref face, glyph.toSlice(), 16, 16))
    Swag.require(face.work.points.count == Points)
}

// The left side bearing of `hmtx` says where a glyph starts, even when its coordinates start elsewhere.
#test
{
    var bytes = loadFontBytes("arial-regular.ttf")
    let hmtx  = cast(u64, readBigU32(ref bytes, parseTestTableRecord(ref bytes, TAG_HMTX) + 8))
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()

    // An accented letter is a composite, whose components keep their own places.
    for character in ['H', 'é']
    {
        let glyph   = face.glyphIndex(character)
        let bearing = hmtx + cast(u64, glyph) * 4 + 2
        let stated  = cast #bit(s16, readBigU16(ref bytes, bearing))
        writeBigU16(ref bytes, bearing, cast #bit(u16, cast(s16, stated + 200)))
        let moved = expect Face.load(bytes.toSlice())
        defer moved.destroy()

        for loaded in [face, moved]
        {
            expect loaded.setPixelSize(loaded.unitsPerEm, loaded.unitsPerEm)
            expect loaded.loadGlyph(glyph)
        }

        let before = face.glyph.outline.points.toSlice()
        let after  = moved.glyph.outline.points.toSlice()
        Swag.require(before.count and before.count == after.count)
        for index in before.count
        {
            Swag.require(after[index].x == before[index].x + 200 * 64 and after[index].y == before[index].y)
        }

        Swag.require(moved.glyph.advance.x == face.glyph.advance.x)
    }
}
