#global #[Swag.StrictSafety]
using Swag, Core

#test
{
    var grayPixels: Array!{u8}
    var gray:       Bitmap
    grayPixels.add([1, 2, 3, 99, 99, 4, 5, 6, 99, 99])
    gray.set(2, 3, 5, ref grayPixels, .Gray)

    let grayRow = expect gray.row(1)
    Swag.require(grayRow.count == 3)
    Swag.require(grayRow[0] == 4 and grayRow[1] == 5 and grayRow[2] == 6)

    var rgbaPixels: Array!{u8}
    for index in 20
    {
        rgbaPixels.add(cast(u8, index))
    }

    var rgba: Bitmap
    rgba.set(2, 2, 12, ref rgbaPixels, .Rgba)

    let rgbaRow = expect rgba.row(1)
    Swag.require(rgbaRow.count == 8)
    Swag.require(rgbaRow[0] == 12 and rgbaRow[7] == 19)

    requireError(try gray.row(2))

    var badPixels: Array!{u8}
    var badPitch:  Bitmap
    badPixels.add([1, 2, 3, 99, 99, 4, 5, 6, 99, 99])
    badPitch.set(1, 3, 2, ref badPixels, .Gray)
    requireError(try badPitch.row(0))
}

#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    discard expect face.setPixelSize(0, 20)
    let glyphIndex = face.glyphIndex('A')
    discard expect face.loadGlyph(glyphIndex, .Render)
    Swag.require(face.glyph.bitmap.width > 0)
    Swag.require(face.glyph.bitmap.rows > 0)
    Swag.require(face.glyph.bitmap.pitch == cast(s32, face.glyph.bitmap.width))
    Swag.require(face.glyph.bitmap.pixelMode.bytesPerPixel() == 1)
    Swag.require(countBitmapCoverage(ref face.glyph.bitmap) > 0)

    discard expect face.loadChar(' ', .Default)
    discard expect face.renderGlyph()
    Swag.require(countBitmapCoverage(ref face.glyph.bitmap) == 0)
}

#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    discard expect face.setPixelSize(0, 32)
    discard expect face.loadChar('A', .Default)
    discard expect face.renderGlyph()
    let normal     = face.glyph.bitmap
    let normalLeft = face.glyph.bitmapLeft
    let normalTop  = face.glyph.bitmapTop

    discard expect face.renderGlyphSdf(8)
    let sdf = ref face.glyph.bitmap
    Swag.require(sdf.width > normal.width)
    Swag.require(sdf.rows > normal.rows)
    Swag.require(sdf.pitch == cast(s32, sdf.width))
    Swag.require(face.glyph.bitmapLeft < normalLeft)
    Swag.require(face.glyph.bitmapTop > normalTop)

    var hasOutside = false
    var hasInside  = false
    let sdfBuf     = sdf.buffer
    for index in cast(u64, sdf.width) * sdf.rows
    {
        let value = sdfBuf[index]
        if value < 128
        {
            hasOutside = true
        }

        if value > 128
        {
            hasInside = true
        }
    }

    Swag.require(hasOutside)
    Swag.require(hasInside)
}

// Scalar reference for the sign of a sample in the SDF tests.
func referenceSdfInside(edges: [..] const Edge, x, y: f64)->bool
{
    var winding = 0
    for edge in edges
    {
        if y < edge.minY or y >= edge.maxY
        {
            continue
        }

        let cross = (edge.x1 - edge.x0) * (y - edge.y0) - (x - edge.x0) * (edge.y1 - edge.y0)
        if edge.y0 <= y and edge.y1 > y
        {
            if cross > 0
            {
                winding += 1
            }
        }
        else if edge.y1 <= y and edge.y0 > y
        {
            if cross < 0
            {
                winding -= 1
            }
        }
    }

    return winding != 0
}

// The two-pixel SDF kernel must be byte-identical to the scalar distance and winding
// definitions, including the last pixel of an odd-width row.
#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    var sawOddWidth = false
    for pixelSize in [17_u32, 31, 64]
    {
        discard expect face.setPixelSize(0, pixelSize)
        for character in ['A'_rune, 'W', 'g']
        {
            discard expect face.loadChar(character, .Default)

            let spread = 8
            let bounds = computeOutlineBounds(ref face.glyph.outline)
            let left   = Math.floorS32(bounds.minX / 64.0) - spread
            let right  = Math.ceilS32(bounds.maxX / 64.0) + spread
            let bottom = Math.floorS32(bounds.minY / 64.0) - spread
            let top    = Math.ceilS32(bounds.maxY / 64.0) + spread
            let width  = Math.max(0, right - left)
            let rows   = Math.max(0, top - bottom)
            let edges  = buildEdges(ref face.glyph.outline)
            let scale  = 127.0 / cast(f64, spread)

            discard expect face.renderGlyphSdf(spread)
            let bitmap = ref face.glyph.bitmap
            Swag.require(bitmap.width == width)
            Swag.require(bitmap.rows == rows)
            if width & 1
            {
                sawOddWidth = true
            }

            for py in rows
            {
                for px in width
                {
                    let sampleX        = left + cast(f64, px) + 0.5
                    let sampleY        = top - (cast(f64, py) + 0.5)
                    let distance       = closestEdgeDistance(edges.toSlice(), sampleX, sampleY)
                    let signedDistance = referenceSdfInside(edges.toSlice(), sampleX, sampleY) ? distance : -distance
                    let value          = Math.max(0.0, Math.min(255.0, 128.0 + signedDistance * scale))
                    let expected       = cast(u8, Math.round(value))
                    Swag.require(bitmap.buffer[cast(u64, py) * bitmap.width + cast(u64, px)] == expected)
                }
            }
        }
    }

    Swag.require(sawOddWidth)
}

// The analytic rasterizer must produce true anti-aliasing: fully-outside pixels (0),
// fully-covered interior pixels (255), and partially-covered edge pixels in between.
#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    discard expect face.setPixelSize(0, 40)
    discard expect face.loadChar('A', .Default)
    discard expect face.renderGlyph()
    let bmp = ref face.glyph.bitmap
    Swag.require(bmp.width > 0)
    Swag.require(bmp.rows > 0)

    var hasZero    = false
    var hasFull    = false
    var hasPartial = false
    let bmpBuf     = bmp.buffer
    for index in cast(u64, bmp.width) * bmp.rows
    {
        let v = bmpBuf[index]
        if v == 0
        {
            hasZero = true
        }
        else if v == 255
        {
            hasFull = true
        }
        else
        {
            hasPartial = true
        }
    }

    Swag.require(hasZero)        // background corners
    Swag.require(hasFull)        // solid stems are fully covered
    Swag.require(hasPartial)     // anti-aliased edges
}

#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    discard expect face.setPixelSize(0, 20)
    discard expect face.loadChar('A', .Default)
    requireError(try face.loadGlyph(face.glyphCount + 1, .Default))
}

// Multi-channel SDF: four bytes per pixel, padded like the single-channel SDF, and the
// per-pixel median must agree with the actual inside/outside of the glyph.
#[Swag.TestTag("parallel")]
#test
{
    let savedWorkers = Swag.workerCount()
    defer Swag.setWorkerCount(savedWorkers)
    Swag.setWorkerCount(4)
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    // Exceed the row-dispatch threshold so native execution exercises the parallel loop.
    discard expect face.setPixelSize(0, 64)
    discard expect face.loadChar('A', .Default)
    discard expect face.renderGlyph()
    let normalWidth = face.glyph.bitmap.width
    let normalRows  = face.glyph.bitmap.rows
    let normalLeft  = face.glyph.bitmapLeft
    let normalTop   = face.glyph.bitmapTop

    let spread = 8_u32
    discard expect face.renderGlyphMsdf(spread)
    let msdf = ref face.glyph.bitmap
    Swag.require(msdf.width > normalWidth)
    Swag.require(msdf.rows > normalRows)

    // MTSDF: 4 bytes per pixel (RGB multi-channel field + true SDF in alpha).
    Swag.require(msdf.pitch == cast(s32, msdf.width) * 4)
    Swag.require(msdf.pixelMode.bytesPerPixel() == 4)
    Swag.require(face.glyph.bitmapLeft == normalLeft - cast(s32, spread))
    Swag.require(face.glyph.bitmapTop == normalTop + cast(s32, spread))

    // The padded border must be fully outside (median < 128), the glyph body must
    // contain inside pixels (median > 128), and channels must actually differ
    // somewhere (otherwise this degenerated into a plain single-channel SDF). The
    // alpha (true SDF) channel must also carry an inside/outside transition.
    var hasInside      = false
    var hasOutside     = false
    var channelsDiffer = false
    var hasInsideA     = false
    var hasOutsideA    = false
    let msdfBuf        = msdf.buffer
    for y in msdf.rows
    {
        for x in msdf.width
        {
            let p = (cast(u64, y) * msdf.width + x) * 4
            let r = msdfBuf[p + 0]
            let g = msdfBuf[p + 1]
            let b = msdfBuf[p + 2]
            let a = msdfBuf[p + 3]
            let m = Math.max(Math.min(r, g), Math.min(Math.max(r, g), b))
            if m > 128
            {
                hasInside = true
            }

            if m < 128
            {
                hasOutside = true
            }

            if r != g or g != b
            {
                channelsDiffer = true
            }

            if a > 128
            {
                hasInsideA = true
            }

            if a < 128
            {
                hasOutsideA = true
            }
        }
    }

    Swag.require(hasInside)
    Swag.require(hasOutside)
    Swag.require(channelsDiffer)
    Swag.require(hasInsideA)
    Swag.require(hasOutsideA)

    // Top-left corner of the padded bounding box is far outside the glyph.
    let corner = Math.max(Math.min(msdfBuf[0], msdfBuf[1]), Math.min(Math.max(msdfBuf[0], msdfBuf[1]), msdfBuf[2]))
    Swag.require(corner < 128)
}

// Edge filtering preserves winding at band boundaries and in the final partial band.
#test
{
    var faceScope: FaceScope
    faceScope.init()
    let face = unwrap faceScope.face

    var points: [8] Vector = [{0, 0}, {256, 0}, {256, 1088}, {0, 1088},
                              {64, 64}, {64, 576}, {192, 576}, {192, 64}]
    var tags: [8] u8
    Slice.fill(tags, CURVE_TAG_ON)
    var contours: [2] s16 = [3, 7]
    face.glyph.beginLoad(0)
    face.glyph.outline = testOutline(points, tags, contours)

    expect face.renderGlyph()
    let bitmap = ref face.glyph.bitmap
    Swag.require(bitmap.width == 4 and bitmap.rows == 17)
    for row in bitmap.rows
    {
        let pixels = expect bitmap.row(row)
        for pixel, column in pixels
        {
            let inHole = row >= 8 and row < 16 and column >= 1 and column < 3
            Swag.require(pixel == (inHole ? 0_u8 : 255_u8))
        }
    }
}

// The chords of a curve stay close enough to it for a small disc to keep its weight, whichever curves draw it.
#test
{
    const Handle = 0.5522847498
    var edges: Array!{Edge}
    flattenCubic(ref edges, 1, 0, 1, Handle, Handle, 1, 0, 1, 0.05)
    flattenCubic(ref edges, 0, 1, -Handle, 1, -1, Handle, -1, 0, 0.05)
    flattenCubic(ref edges, -1, 0, -1, -Handle, -Handle, -1, 0, -1, 0.05)
    flattenCubic(ref edges, 0, -1, Handle, -1, 1, -Handle, 1, 0, 0.05)

    var area = 0.0_f64
    for edge in edges
    {
        area += (edge.x0 * edge.y1 - edge.x1 * edge.y0) / 2
    }

    Swag.require(area > 0.99 * Math.ConstF64.Pi and area < 1.001 * Math.ConstF64.Pi)
}
