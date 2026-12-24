using Swag, Core

#test
{
    // A repeated point flag cannot write more flags than the contour declares.
    var glyphData: Array!{u8}
    glyphData.add([
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x09, 0x01])

    var faceData: FaceImpl
    requireError(try appendSimpleGlyph(ref faceData, glyphData.toSlice(), 1, 1))
}

#test
{
    // Contour endpoints must increase; otherwise later outline walks can index past
    // the point array using an endpoint from an earlier contour.
    var glyphData: Array!{u8}
    glyphData.add([
        0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x00, 0x00])

    var faceData: FaceImpl
    requireError(try appendSimpleGlyph(ref faceData, glyphData.toSlice(), 1, 1))
}

#test
{
    let identity = Matrix.Identity
    Swag.require(identity.xx == 65536 and identity.xy == 0)
    Swag.require(identity.yx == 0 and identity.yy == 65536)
}

#test
{
    var points:   [3] Vector = [{x: 0, y: 0}, {x: 64, y: 64}, {x: 128, y: 0}]
    var tags:     [3] u8     = [1, 0, 1]
    var contours: [1] s16    = [2]

    var outline = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 3, 1)

    let commands = buildOutlineCommands(ref outline)
    Swag.require(commands.count == 3)
    Swag.require(commands[0].op is .MoveTo)
    Swag.require(commands[1].op is .ConicTo)
    Swag.require(commands[2].op is .LineTo)

    let bounds = outline.bounds()
    Swag.require(bounds.xMin == 0 and bounds.yMin == 0)
    Swag.require(bounds.xMax == 128 and bounds.yMax == 64)

    var empty: Outline
    let emptyBounds = empty.bounds()
    Swag.require(emptyBounds.xMin == 0 and emptyBounds.yMin == 0)
    Swag.require(emptyBounds.xMax == 0 and emptyBounds.yMax == 0)
}

// Bounds combine all packed coordinates with the final scalar point.
#test
{
    var points: [9] Vector = [
        {x: 15, y: -22}, {x: -83, y: 551}, {x: 8, y: 7},
        {x: 199, y: 44}, {x: 24, y: 38}, {x: -110, y: -29},
        {x: 35, y: 9}, {x: -50, y: 52}, {x: -141, y: 39}]
    var tags:     [9] u8  = [1, 1, 1, 1, 1, 1, 1, 1, 1]
    var contours: [1] s16 = [8]
    let outline           = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 9, 1)
    let bounds            = outline.bounds()
    Swag.require(bounds.xMin == -141 and bounds.yMin == -29)
    Swag.require(bounds.xMax == 199 and bounds.yMax == 551)
}

#test
{
    var points:   [4] Vector = [Vector{0, 0}, Vector{64, 128}, Vector{128, 128}, Vector{192, 0}]
    var tags:     [4] u8     = [CURVE_TAG_ON, CURVE_TAG_CUBIC, CURVE_TAG_CUBIC, CURVE_TAG_ON]
    var contours: [1] s16    = [3]
    var outline = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 4, 1)

    let commands = outline.decompose()
    Swag.require(commands.count == 3)
    Swag.require(commands[0].op is .MoveTo)
    Swag.require(commands[1].op is .CubicTo)
    Swag.require(commands[2].op is .LineTo)
}

#test
{
    var points:   [3] Vector = [Vector{0, 0}, Vector{64, 128}, Vector{128, 128}]
    var tags:     [3] u8     = [CURVE_TAG_ON, CURVE_TAG_CUBIC, CURVE_TAG_CUBIC]
    var contours: [1] s16    = [2]
    var outline = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 3, 1)

    let commands = outline.decompose()
    Swag.require(commands.count == 2)
    Swag.require(commands[0].op is .MoveTo)
    Swag.require(commands[1].op is .CubicTo)
}

#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    discard expect face.setPixelSize(0, 18)
    discard expect face.loadChar('A')
    Swag.require(face.glyph.outline.contourCount > 0)
    Swag.require(face.glyph.outline.pointCount > 0)
    Swag.require(face.glyph.advance.x > 0)

    var counter: OutlineCounter
    let commands = face.glyph.outline.decompose()
    for cmd in commands
    {
        switch cmd.op
        {
        case .MoveTo:  counter.moves += 1
        case .LineTo:  counter.lines += 1
        case .ConicTo: counter.conics += 1
        case .CubicTo: discard cmd
        }
    }

    Swag.require(counter.moves > 0)
    Swag.require(counter.lines + counter.conics > 0)

    let bounds0 = face.glyph.outline.bounds()
    face.glyph.outline.translate(64, 0)
    let bounds1 = face.glyph.outline.bounds()
    Swag.require(bounds1.xMin == bounds0.xMin + 64)
    Swag.require(bounds1.xMax == bounds0.xMax + 64)

    discard expect face.loadChar('A')
    let transformIdx     = findPointWithNonZeroY(ref face.glyph.outline)
    let transformPts     = unwrap face.glyph.outline.points
    let beforeTransformX = transformPts[transformIdx].x
    let beforeTransformY = transformPts[transformIdx].y
    let scaleY           = Matrix{xx: 65536, yy: 131072}
    face.glyph.outline.transform(scaleY)
    Swag.require(transformPts[transformIdx].x == beforeTransformX)
    Swag.require(transformPts[transformIdx].y == beforeTransformY * 2)

    discard expect face.loadChar('A')
    let bounds2 = face.glyph.outline.bounds()
    discard expect face.glyph.outline.embolden(64)
    let bounds3 = face.glyph.outline.bounds()
    Swag.require(bounds3.xMax - bounds3.xMin >= bounds2.xMax - bounds2.xMin)

    // Emboldening a glyph with a counter ('o') must add ink: the outer contour
    // grows while the inner hole shrinks. A per-contour winding bug would instead
    // grow the hole, so the total filled area would not increase.
    discard expect face.loadChar('o')
    Swag.require(face.glyph.outline.contourCount >= 2)
    let inkBefore = Math.abs(totalOutlineSignedArea(ref face.glyph.outline))
    discard expect face.glyph.outline.embolden(128)
    let inkAfter = Math.abs(totalOutlineSignedArea(ref face.glyph.outline))
    Swag.require(inkAfter > inkBefore)

    discard expect face.loadChar('A')
    let sampleIdx = findPointWithNonZeroY(ref face.glyph.outline)

    // The calls above alias the outline, so the point array is unproven again here.
    let samplePts     = unwrap face.glyph.outline.points
    let sampleBeforeX = samplePts[sampleIdx].x
    let sampleBeforeY = samplePts[sampleIdx].y
    face.glyph.oblique()
    Swag.require(samplePts[sampleIdx].x == sampleBeforeX + cast(s32, Math.round(sampleBeforeY * 0.21256)))
}

// A 3/64-pixel embolden of this captured contour lies on a half-integer boundary.
// Its fixed-point result must not change when automatic FMA is enabled in Release.
#test
{
    var points:   [12] Vector = [Vector{272, 298}, Vector{147, 473}, Vector{53, 473}, Vector{229, 239}, Vector{48, 0}, Vector{143, 0}, Vector{273, 180}, Vector{404, 0}, Vector{498, 0}, Vector{317, 239}, Vector{493, 473}, Vector{398, 473}]
    var tags:     [12] u8     = [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]
    var contours: [1] s16     = [11]
    var outline = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 12, 1)
    discard expect outline.embolden(3)

    let expected: [12] Vector = [Vector{272, 301}, Vector{148, 475}, Vector{50, 475}, Vector{227, 239}, Vector{45, -2}, Vector{144, -2}, Vector{273, 177}, Vector{403, -2}, Vector{501, -2}, Vector{319, 239}, Vector{496, 475}, Vector{397, 475}]
    for point, index in expected
    {
        Swag.require(points[index].x == point.x)
        Swag.require(points[index].y == point.y)
    }
}

// The dot product also needs separate product rounding: this two-contour outline
// crosses the lower baseline tie when either dot-product term is fused.
#test
{
    var points:   [17] Vector = [Vector{23, 0}, Vector{259, 652}, Vector{356, 652}, Vector{595, 0}, Vector{508, 0}, Vector{443, 182}, Vector{174, 182}, Vector{111, 0}, Vector{200, 255}, Vector{417, 255}, Vector{370, 387}, Vector{358, 420}, Vector{328, 515}, Vector{307, 585}, Vector{287, 513}, Vector{256, 417}, Vector{245, 387}]
    var tags:     [17] u8     = [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 1, 0, 0, 1]
    var contours: [2] s16     = [7, 16]
    var outline = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 17, 2)
    discard expect outline.embolden(3)

    let expected: [17] Vector = [Vector{21, -2}, Vector{258, 654}, Vector{357, 654}, Vector{597, -2}, Vector{507, -2}, Vector{442, 181}, Vector{175, 181}, Vector{112, -2}, Vector{202, 257}, Vector{415, 257}, Vector{369, 386}, Vector{357, 420}, Vector{327, 515}, Vector{307, 580}, Vector{288, 513}, Vector{257, 417}, Vector{246, 386}]
    for point, index in expected
    {
        Swag.require(points[index].x == point.x)
        Swag.require(points[index].y == point.y)
    }
}

// At strength 1, rounding the Y dot-product term together with the addition moves
// the first point from just above the negative half-unit tie onto it.
#test
{
    var points:   [13] Vector = [Vector{277, 0}, Vector{19, 699}, Vector{219, 699}, Vector{336, 336}, Vector{351, 289}, Vector{375, 194}, Vector{386, 146}, Vector{397, 194}, Vector{420, 289}, Vector{435, 336}, Vector{551, 699}, Vector{748, 699}, Vector{490, 0}]
    var tags:     [13] u8     = [1, 1, 1, 1, 0, 0, 1, 0, 0, 1, 1, 1, 1]
    var contours: [1] s16     = [12]
    var outline = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 13, 1)
    discard expect outline.embolden(1)

    let expected: [13] Vector = [Vector{277, 0}, Vector{18, 700}, Vector{219, 700}, Vector{336, 336}, Vector{351, 289}, Vector{375, 194}, Vector{386, 147}, Vector{397, 194}, Vector{420, 289}, Vector{435, 336}, Vector{551, 700}, Vector{749, 700}, Vector{490, -1}]
    for point, index in expected
    {
        Swag.require(points[index].x == point.x)
        Swag.require(points[index].y == point.y)
    }
}

// These two reduced contour neighborhoods have a final Y displacement of -2.5.
// Rounding that displacement before adding the origin preserves the +0.5 tie.
#test
{
    var points:   [6] Vector = [Vector{58, 11}, Vector{55, 3}, Vector{53, 3}, Vector{53, 3}, Vector{52, 3}, Vector{47, 8}]
    var tags:     [6] u8     = [1, 0, 1, 1, 0, 1]
    var contours: [2] s16    = [2, 5]
    var outline = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 6, 2)
    discard expect outline.embolden(5)

    Swag.require(points[1].x == 57 and points[1].y == 1)
    Swag.require(points[4].x == 51 and points[4].y == 1)
}

// The second point moves down by half a unit, which the computation gives as 0.49999999999999994. It is still a half.
#test
{
    var points:   [3] Vector = [Vector{876, 0}, Vector{782, 0}, Vector{765, 202}]
    var tags:     [3] u8     = [1, 1, 1]
    var contours: [1] s16    = [2]
    var outline = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 3, 1)
    discard expect outline.embolden(1)
    Swag.require(points[1].y == -1)
}

// Edge differences must be widened before subtraction, even when both endpoints fit s32.
#test
{
    var points: [4] Vector = [
        Vector{-1200000000, -1200000000},
        Vector{-1200000000, 1200000000},
        Vector{1200000000, 1200000000},
        Vector{1200000000, -1200000000}]
    var tags:     [4] u8  = [1, 1, 1, 1]
    var contours: [1] s16 = [3]
    var outline = Outline.borrowed(ref points[0], ref tags[0], ref contours[0], 4, 1)
    discard expect outline.embolden(64)

    Swag.require(points[0].x < -1200000000)
    Swag.require(points[0].y < -1200000000)
}

// The ink of a curve stops at its extremum, short of the control points that shape it.
#test
{
    var conicPoints:   [3] Vector = [Vector{0, 0}, Vector{64, 128}, Vector{128, 0}]
    var conicTags:     [3] u8     = [CURVE_TAG_ON, 0, CURVE_TAG_ON]
    var conicContours: [1] s16    = [2]
    let conic                     = Outline.borrowed(ref conicPoints[0], ref conicTags[0], ref conicContours[0], 3, 1)
    let arch                      = conic.inkBounds()
    Swag.require(arch.xMin == 0 and arch.yMin == 0 and arch.xMax == 128 and arch.yMax == 64)
    Swag.require(conic.bounds().yMax == 128)

    var cubicPoints:   [4] Vector = [Vector{0, 0}, Vector{0, -128}, Vector{192, 128}, Vector{192, 0}]
    var cubicTags:     [4] u8     = [CURVE_TAG_ON, CURVE_TAG_CUBIC, CURVE_TAG_CUBIC, CURVE_TAG_ON]
    var cubicContours: [1] s16    = [3]
    let cubic                     = Outline.borrowed(ref cubicPoints[0], ref cubicTags[0], ref cubicContours[0], 4, 1)
    let wave                      = cubic.inkBounds()

    // The wave peaks at 128 / (2 * sqrt(3)), rounded outward.
    Swag.require(wave.xMin == 0 and wave.xMax == 192 and wave.yMin == -37 and wave.yMax == 37)

    let empty = (Outline{}).inkBounds()
    Swag.require(empty.xMin == 0 and empty.yMin == 0 and empty.xMax == 0 and empty.yMax == 0)
}
