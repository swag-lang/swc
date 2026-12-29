#global #[Swag.StrictSafety]
using Swag, Core

private func setCompositeTestGlyphs(face: *Face, first, second: [..] const u8)
{
    face.setGlyphCount(2)
    var bytes: Array!{u8}
    bytes.add(first)
    bytes.add(second)
    let glyfLength = cast(u32, bytes.count)
    face.tables.add({tag: TAG_GLYF, offset: 0, length: glyfLength})
    bytes.resize(cast(u64, glyfLength) + 12)
    writeBigU32(ref bytes, cast(u64, glyfLength) + 4, cast(u32, first.count))
    writeBigU32(ref bytes, cast(u64, glyfLength) + 8, glyfLength)
    giveTestBytes(face, bytes.toSlice())
    face.tables.add({tag: TAG_LOCA, offset: glyfLength, length: 12})
    face.indexToLocFormat = 1
    expect buildGlyphLocations(face)
}

#test
{
    // Point numbers in a nested composite are relative to that composite's own
    // points, even when its parent has already appended an unrelated component.
    var firstGlyph: Array!{u8}
    firstGlyph.add([
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x33, 0x0A])

    var secondGlyph: Array!{u8}
    secondGlyph.add([
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x33, 0x14])

    var nestedComposite: Array!{u8}
    nestedComposite.add([
        0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x23, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x00,
        0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00])

    var face: Face
    face.setHeader(1000, 0, 0, 0, 0)
    face.work.points.add(Vector{x: 6400, y: 0})
    setCompositeTestGlyphs(ref face, firstGlyph.toSlice(), secondGlyph.toSlice())

    expect appendCompositeGlyph(ref face, nestedComposite.toSlice(), 1000, 1000, 0)
    Swag.require(face.work.points.count == 3)
    Swag.require(face.work.points[2].x == face.work.points[1].x)
}

#test
{
    var parentGlyph: Array!{u8}
    parentGlyph.add([
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x33, 0x00])

    var childGlyph: Array!{u8}
    childGlyph.add([
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x33, 0x00])

    var compositeGlyph: Array!{u8}
    compositeGlyph.add([
        0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x23, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00])

    var face: Face
    face.setHeader(1000, 0, 0, 0, 0)
    setCompositeTestGlyphs(ref face, parentGlyph.toSlice(), childGlyph.toSlice())

    // The second component's parent point index is outside the assembled outline.
    requireError(try appendCompositeGlyph(ref face, compositeGlyph.toSlice(), 16, 16, 0))

    // A valid parent index still fails when the child point index is outside its outline.
    face.work.points.clear()
    face.work.contours.clear()
    writeBigU16(ref compositeGlyph, 22, 0)
    writeBigU16(ref compositeGlyph, 24, 1)
    requireError(try appendCompositeGlyph(ref face, compositeGlyph.toSlice(), 16, 16, 0))
}

#test
{
    // Point numbers in composite arguments are unsigned. A parent anchor of 128
    // must still attach when its high bit is set in either representation.
    var parentGlyph: Array!{u8}
    parentGlyph.add([
        0x00, 0x01, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x80, 0x00, 0x00, 0x39, 0x7F, 0x33, 0x64])

    var childGlyph: Array!{u8}
    childGlyph.add([
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x31])

    var compositeGlyph: Array!{u8}
    compositeGlyph.add([
        0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x23, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00])

    var face: Face
    face.setHeader(1000, 0, 0, 0, 0)
    setCompositeTestGlyphs(ref face, parentGlyph.toSlice(), childGlyph.toSlice())

    expect appendCompositeGlyph(ref face, compositeGlyph.toSlice(), 1000, 1000, 0)
    Swag.require(face.work.points.count == 130)
    Swag.require(face.work.points[129].x == 6400)
    Swag.require(face.work.points[129].y == 0)

    // The byte form carries the same unsigned point number in one byte.
    var byteComposite: Array!{u8}
    byteComposite.add([
        0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x22, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x01, 0x80, 0x00])
    face.work.points.clear()

    expect appendCompositeGlyph(ref face, byteComposite.toSlice(), 1000, 1000, 0)
    Swag.require(face.work.points.count == 130)
    Swag.require(face.work.points[129].x == 6400)
    Swag.require(face.work.points[129].y == 0)
}

#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    let glyphIndex = face.glyphIndex(0x00E9)
    Swag.require(glyphIndex > 0)

    let glyf         = expect getTableSlice(face, TAG_GLYF, .InvalidReference)
    let range        = face.glyphByteRange(glyphIndex)
    let glyphData    = expect getSlice(glyf, range.start, range.stop - range.start)
    let contourCount = expect readS16(glyphData, 0)
    Swag.require(contourCount < 0)

    discard expect face.setPixelSize(0, 20)
    discard expect face.loadChar(0x00E9)
    Swag.require(face.glyph.index == glyphIndex)
    Swag.require(face.glyph.outline.points.count > 0)
    Swag.require(face.glyph.outline.contours.count > 0)

    discard expect face.renderGlyph()
    Swag.require(countBitmapCoverage(ref face.glyph.bitmap) > 0)
}

// A composite translation uses the horizontal and vertical scales and keeps its last point.
#test
{
    const Simple: [23] u8 = [
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x02, 0x00, 0x00, 0x37, 0x27, 0x17, 1, 2, 3, 2, 4, 3]
    const Composite: [18] u8 = [
        0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x03, 0x00, 0x00, 0xFF, 0xFC, 0x00, 0x05]
    var face: Face
    face.setHeader(1000, 0, 0, 0, 0)
    setCompositeTestGlyphs(ref face, Simple, [])
    expect appendCompositeGlyph(ref face, Composite, 1000, 500, 0)
    Swag.require(face.work.points.count == 3)
    Swag.require(face.work.points[0].x == -192 and face.work.points[0].y == 224)
    Swag.require(face.work.points[1].x == -320 and face.work.points[1].y == 352)
    Swag.require(face.work.points[2].x == -128 and face.work.points[2].y == 256)
}
