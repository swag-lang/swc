using Swag, Core

// Rotation and translation put this fringe pixel close to a coverage rounding boundary.
#test
{
    const Source = #raw """
        <svg width="132" height="96">
            <rect width="132" height="96" fill="#193942"/>
            <g transform="translate(60.125 45.7) rotate(-24) translate(-60.125 -45.7)">
                <path d="M 10,9 H 80 V 73 H 10 Z" fill="#6e9a43"/>
            </g>
        </svg>
        """
    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(264, 192, 1)
    Swag.require(image.pixelColor(12, 96).argb == 0xFF33_5642)
}

// Returns the bounds of the ink a source rasterizes to, in a square of `side` pixels.
private func inkBounds(source: string, side = 100_s32)->{ minX, minY, maxX, maxY: s32, area: s32 }
{
    var result: #returntype
    result.minX = side
    result.minY = side
    result.maxX = -1
    result.maxY = -1

    let drawing = expect Svg.Drawing.parse(source)
    let image   = drawing.rasterize(side, side, 2)
    for y in side
    {
        for x in side where image.pixelColor(x, y).a >= 128
        {
            result.area += 1
            result.minX = Math.min(result.minX, x)
            result.minY = Math.min(result.minY, y)
            result.maxX = Math.max(result.maxX, x)
            result.maxY = Math.max(result.maxY, y)
        }
    }

    return result
}

// `transform` is a full affine matrix: a rotation, a matrix and a skew place geometry where the
// document says, and a nested one composes with the space it is written in.
#test
{
    // The reference: an unrotated bar across the middle.
    let plain = inkBounds("<svg viewBox='0 0 100 100'><rect x='20' y='40' width='60' height='20' fill='#000'/></svg>")
    Swag.require(plain.minX == 20 and plain.minY == 40 and plain.maxX == 79 and plain.maxY == 59)

    // A quarter turn about the middle stands it up.
    let turned = inkBounds("<svg viewBox='0 0 100 100'><g transform='rotate(90 50 50)'><rect x='20' y='40' width='60' height='20' fill='#000'/></g></svg>")
    Swag.require(turned.minX == 40 and turned.minY == 20 and turned.maxX == 59 and turned.maxY == 79)

    // The same turn written as a matrix.
    let matrix = inkBounds("<svg viewBox='0 0 100 100'><g transform='matrix(0,1,-1,0,100,0)'><rect x='20' y='40' width='60' height='20' fill='#000'/></g></svg>")
    Swag.require(matrix.minX == turned.minX and matrix.minY == turned.minY)
    Swag.require(matrix.maxX == turned.maxX and matrix.maxY == turned.maxY)

    // Half a turn keeps the bounds and covers the same area.
    let half = inkBounds("<svg viewBox='0 0 100 100'><g transform='rotate(45 50 50)'><rect x='20' y='40' width='60' height='20' fill='#000'/></g></svg>")
    Swag.require(Math.abs(half.minX - 22) <= 1 and Math.abs(half.maxX - 77) <= 1)
    Swag.require(Math.abs(half.minY - 22) <= 1 and Math.abs(half.maxY - 77) <= 1)

    // A skew leans the bar without moving its rows.
    let skewed = inkBounds("<svg viewBox='0 0 100 100'><g transform='skewX(20)'><rect x='20' y='40' width='40' height='20' fill='#000'/></g></svg>")
    Swag.require(skewed.minY == 40 and skewed.maxY == 59)
    Swag.require(skewed.minX > 20 and skewed.maxX > 60)

    // Nested transforms compose: the inner turn happens in the space the outer one placed.
    let nested = inkBounds("""\
                           <svg viewBox='0 0 100 100'><g transform='translate(50,50)'><g transform='rotate(45)'>\
                           <rect x='-20' y='-5' width='40' height='10' fill='#000'/></g></g></svg>""")
    Swag.require(Math.abs(nested.minX - 32) <= 1 and Math.abs(nested.maxX - 67) <= 1)
    Swag.require(Math.abs(nested.minY - 32) <= 1 and Math.abs(nested.maxY - 67) <= 1)
}

// An ellipse and a rounded rectangle under a turning transform become the curves they stand for,
// instead of an axis-aligned stand-in placed at the transformed centre.
#test
{
    // A flat ellipse turned by thirty degrees is wider than it is tall, and taller than the
    // untransformed one: an axis-aligned stand-in would keep the original bounds.
    let turned = inkBounds("<svg viewBox='0 0 100 100'><g transform='rotate(30 50 50)'><ellipse cx='50' cy='50' rx='40' ry='10' fill='#000'/></g></svg>")
    Swag.require(Math.abs(turned.minX - 15) <= 1 and Math.abs(turned.maxX - 84) <= 1)
    Swag.require(Math.abs(turned.minY - 28) <= 1 and Math.abs(turned.maxY - 71) <= 1)

    // A rounded rectangle keeps its area under a quarter turn, including its corners. The curves
    // are written out rather than reduced to an axis-aligned stand-in. Because the source and
    // rotated forms use different primitives, their areas agree within a few pixels, not exactly.
    let plain   = inkBounds("<svg viewBox='0 0 100 100'><rect x='20' y='30' width='60' height='40' rx='10' ry='10' fill='#000'/></svg>")
    let rotated = inkBounds("<svg viewBox='0 0 100 100'><g transform='rotate(90 50 50)'><rect x='20' y='30' width='60' height='40' rx='10' ry='10' fill='#000'/></g></svg>")
    Swag.require(rotated.minX == 30 and rotated.maxX == 69)
    Swag.require(rotated.minY == 20 and rotated.maxY == 79)
    Swag.require(Math.abs(rotated.area - plain.area) <= 16)
}

// An arc states its own x-axis rotation, which turns the ellipse it is an arc of.
#test
{
    // Without rotation the chord is the ellipse's own major axis, so the arc is a cap exactly
    // two radii wide and one radius tall.
    let upright = inkBounds("<svg viewBox='0 0 100 100'><path d='M20,50 A30,10 0 1 1 80,50 Z' fill='#000'/></svg>")
    Swag.require(upright.minX == 20 and upright.maxX == 79)
    Swag.require(upright.minY == 40 and upright.maxY == 49)

    // A quarter turn puts the short radius across the chord, which no longer spans it: the
    // radii grow to reach and the cap becomes a tall one.
    let quarter = inkBounds("<svg viewBox='0 0 100 100'><path d='M20,50 A30,10 90 1 1 80,50 Z' fill='#000'/></svg>")
    Swag.require(quarter.minX == 20 and quarter.maxX == 79)
    Swag.require(quarter.maxY == 49 and quarter.minY < 10)
    Swag.require(quarter.area > upright.area * 4)

    // A leaning ellipse is neither of the two.
    let leaning = inkBounds("<svg viewBox='0 0 100 100'><path d='M20,50 A30,10 45 1 1 80,50 Z' fill='#000'/></svg>")
    Swag.require(leaning.area > upright.area and leaning.area < quarter.area)
    Swag.require(leaning.minX < upright.minX)
}

// Relative control points under an affine transform match the mapped coordinates.
#test
{
    let transformed = expect Svg.Drawing.parse("""
        <svg width='64' height='64'>
          <path fill='#286490' transform='matrix(1.25 .5 -.25 .75 8 6)' d='M8 10c4-8 22 8 26-2q-4 26-22 24z'/>
        </svg>""")
    let mapped      = expect Svg.Drawing.parse("""
        <svg width='64' height='64'>
          <path fill='#286490' d='M15.5 17.5C22.5 13.5 41 34.5 48.5 29Q37 46.5 15 36Z'/>
        </svg>""")
    let first       = transformed.rasterize(64, 64, 2)
    let second      = mapped.rasterize(64, 64, 2)
    Swag.require(first.pixelColor(24, 26).a > 0)
    for byte, index in first.pixels
    {
        Swag.require(byte == second.pixels[index])
    }
}
