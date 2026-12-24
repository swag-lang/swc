using Swag, Core

// Counts the texels whose multi-channel median falls on the other side of the glyph than
// their true signed distance does.
private func countMsdfSignMismatches(bitmap: *const Bitmap)->u32
{
    var result: u32
    let buf = unwrap bitmap.buffer
    for i in cast(u64, bitmap.width) * bitmap.rows
    {
        let p      = i * 4
        let median = Math.max(Math.min(buf[p], buf[p + 1]), Math.min(Math.max(buf[p], buf[p + 1]), buf[p + 2]))
        let alpha  = buf[p + 3]
        if (alpha > 128 and median < 128) or (alpha < 128 and median > 128)
        {
            result += 1
        }
    }

    return result
}

// One texel of a rendered field.
private struct MsdfTexel
{
    median: u8
    alpha:  u8
}

// Renders a glyph made of axis-aligned squares, each wound like a TrueType outer contour, and
// returns the texel whose center is at `(x, y)` pixels.
//
// A square is `[left, bottom, right, top]` in 26.6 units.
private func renderSquares(face: *Face, squares: [..] const ([4] s32), x, y: f64)->MsdfTexel
{
    var points:   Array!{Vector}
    var tags:     Array!{u8}
    var contours: Array!{s16}
    for sq in squares
    {
        points.add(Vector{sq[0], sq[1]})
        points.add(Vector{sq[0], sq[3]})
        points.add(Vector{sq[2], sq[3]})
        points.add(Vector{sq[2], sq[1]})
        for 4
        {
            tags.add(CURVE_TAG_ON)
        }

        contours.add(cast(s16, points.count) - 1)
    }

    // Loading any glyph leaves the slot holding an outline, which the view then replaces.
    discard expect face.loadChar('A')
    let faceData = getFaceData(face)
    faceData.outlinePoints   = #move points
    faceData.outlineTags     = #move tags
    faceData.outlineContours = #move contours
    face.glyph.outline.setView(faceData.outlinePoints.buffer, faceData.outlineTags.buffer, faceData.outlineContours.buffer, cast(s16, faceData.outlinePoints.count), cast(s16, faceData.outlineContours.count))
    discard expect face.renderGlyphMsdf(8)

    let bitmap = ref face.glyph.bitmap
    Swag.require(countMsdfSignMismatches(bitmap) == 0)

    let col = cast(u64, (x - face.glyph.bitmapLeft))
    let row = cast(u64, (face.glyph.bitmapTop - y))
    let buf = unwrap bitmap.buffer
    let p   = (row * bitmap.width + col) * 4

    var result: #returntype
    result.median = Math.max(Math.min(buf[p], buf[p + 1]), Math.min(Math.max(buf[p], buf[p + 1]), buf[p + 2]))
    result.alpha  = buf[p + 3]
    return result
}

// A synthetic bold closes the narrow notches of a glyph over themselves: the two sides of the
// notch between a stem and a diagonal cross, and run on inside the ink. The field must still
// agree with the fill everywhere instead of opening holes beside them.
#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    discard expect face.setPixelSize(0, 40)
    for c in "MWkx"
    {
        discard expect face.loadChar(cast(rune, c))
        discard expect face.glyph.outline.embolden(3 * 64)
        discard expect face.renderGlyphMsdf(8)
        Swag.require(countMsdfSignMismatches(ref face.glyph.bitmap) == 0)
    }
}

// Overlapping contours fill their union, whose boundary is the only thing a distance measures.
// At (15.5, 15.5), inside both squares, the union's nearest boundary is the corner at (10, 20),
// 7.1 pixels away; the edges of either square that run through the other are 4.5 pixels away
// and must not count.
#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    let squares: [2] [4] s32 = [[0, 0, 1280, 1280], [640, 640, 1920, 1920]]
    let texel = renderSquares(face, squares, 15.5, 15.5)
    Swag.require(texel.median > 128)
    Swag.require(texel.alpha >= 239)
}

// A contour nested inside another, wound the same way, adds nothing to the fill and bounds
// nothing either. At (4.5, 10.5), half a pixel outside the inner square, the nearest boundary
// is the outer square's left side, 4.5 pixels away.
#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    let squares: [2] [4] s32 = [[0, 0, 1280, 1280], [320, 320, 960, 960]]
    let texel = renderSquares(face, squares, 4.5, 10.5)
    Swag.require(texel.median > 128)
    Swag.require(texel.alpha >= 198)
}

// A measured field has the extent of the rendered one without rendering it, including when the
// outline has an extent but encloses nothing.
#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    discard expect face.setPixelSize(0, 40)
    for c in "Mgi. "
    {
        discard expect face.loadChar(cast(rune, c))
        let measured = expect face.measureGlyphMsdf(8)
        Swag.require(face.glyph.bitmap.buffer == null)
        discard expect face.renderGlyphMsdf(8)

        let bitmap = ref face.glyph.bitmap
        Swag.require(measured.width == bitmap.width and measured.rows == bitmap.rows)
        Swag.require(measured.left == face.glyph.bitmapLeft and measured.top == face.glyph.bitmapTop)
    }

    // A square wound one way, then back over itself.
    var points: [8] Vector = [{0, 0}, {0, 640}, {640, 640}, {640, 0}, {0, 0}, {640, 0}, {640, 640}, {0, 640}]
    var tags:   [8] u8
    for ref tag in tags
    {
        deref tag = CURVE_TAG_ON
    }

    var contours: [2] s16 = [3, 7]
    discard expect face.loadChar('A')
    face.glyph.outline.setView(ref points[0], ref tags[0], ref contours[0], 8, 2)
    let measured = expect face.measureGlyphMsdf(8)
    Swag.require(measured.width == 0 and measured.rows == 0)
    discard expect face.renderGlyphMsdf(8)
    Swag.require(face.glyph.bitmap.width == 0 and face.glyph.bitmap.rows == 0)
}
