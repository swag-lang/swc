#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math, Pixel.Clipper

func addOffsetRect(list: *Pixel.LinePathList, serial: s32, x, y: f32)
{
    let path = list.newPath()
    path.setRect(x, y, 20, 12)
    path.serial = serial
}

// Assign group identities after construction, then retain them through offset and cleanup.
#test
{
    var paths: Pixel.LinePathList
    addOffsetRect(ref paths, 10, 0, 0)
    addOffsetRect(ref paths, 20, 100, 0)
    Swag.require(paths.paths[0].serial == 10 and paths.paths[1].serial == 20)

    paths.flatten(.Normal)
    paths.offset(2)
    Swag.require(paths.paths.count == 2)

    Swag.require(paths.paths[0].serial == 10)
    Swag.require(paths.paths[1].serial == 20)
    Swag.require(not paths.paths[0].polygon.points.isEmpty())
    Swag.require(not paths.paths[1].polygon.points.isEmpty())

    paths.clean()
    Swag.require(paths.paths.count == 2)
    Swag.require(paths.paths[0].serial == 10 and paths.paths[1].serial == 20)
}

// A zero offset returns an independent, closed path with the source contour's bounds and area.
#test
{
    var source: Pixel.Polygon
    source.points.add({3, 5})
    source.points.add({23, 5})
    source.points.add({23, 17})
    source.points.add({3, 17})
    source.recompute()

    let paths = source.offsetPaths(0, .Round)
    Swag.require(paths.paths.count == 1)
    let path = paths.paths[0]
    Swag.require(path.isClosed and path.isPolyOnly and path.isFlatten)
    Swag.require(path.polygon.points.count == source.points.count)
    Swag.require(path.polygon.area == source.area)
    Swag.require(path.minBounds == source.minBounds and path.maxBounds == source.maxBounds)
    Swag.require(paths.minBounds == source.minBounds and paths.maxBounds == source.maxBounds)
    for i in source.points.count
    {
        Swag.require(path.polygon.points[i] == source.points[i])
    }
}

// MiterBevel keeps a miter when its extension fits Clipper's miter limit.
#test
{
    var source: Pixel.Polygon
    source.points.add({0, 0})
    source.points.add({10, 0})
    source.points.add({10, 10})
    source.points.add({0, 10})
    source.recompute()

    var bevel      = source
    var miter      = source
    var miterBevel = source
    bevel.offset(2, .Bevel)
    miter.offset(2, .Miter)
    miterBevel.offset(2, .MiterBevel)

    Swag.require(miterBevel.area == miter.area)
    Swag.require(miterBevel.area > bevel.area)
}

// A regular polygon of `sides` corners on a circle of radius `radius`, centred on the origin.
func regularPolygon(sides: u32, radius: f64)->ClipperPath
{
    var result: #returntype
    result.reserve(sides)

    for i in sides
    {
        let angle = ConstF64.TwoPi * cast(f64, i) / cast(f64, sides)
        result.add(IntPoint{cast(s64, (radius * Math.cos(angle))), cast(s64, (radius * Math.sin(angle)))})
    }

    return result
}

// Runs one offset over one contour and returns the area its solution covers.
func offsetArea(contour: ClipperPath, delta: f64, joinType: JoinType)->{area: f64, contours: u64}
{
    var result: #returntype

    var off: Offset
    off.arcTolerance = 4        // A chord this far from its arc leaves the area exact to 1e-5.
    off.miterLimit   = 1000     // High enough that a regular polygon's corners never fall back.
    off.addPath(contour, joinType)

    var solution: ClipperPaths
    off.execute(ref solution, delta)

    result.area     = solutionArea(solution)
    result.contours = solution.count
    return result
}

// Offsetting a convex region is Steiner's formula, and it is exact.
//
// Growing a convex body by `d` adds a band equal to perimeter times `d`, plus one full disc of
// radius `d`. The corner wedges of a closed contour sum to one full turn. A miter join
// replaces each wedge with a kite whose area is `d^2 * tan(pi/n)` for a regular n-gon.
// Shrinking by `d` removes the same perimeter band and disc.
//
// This is what says an offset is the shape it claims to be. A join emitted on the wrong side, a
// wedge swept the wrong way, or a union that keeps the offset's own self-intersections all move
// the area by far more than the tolerance below, which only has to cover the polygonal
// approximation of the arcs.
#test
{
    const Sides  = 12_u32
    const Radius = 400_000.0_f64

    let contour   = regularPolygon(Sides, Radius)
    let area      = Math.abs(contourArea(contour))
    let perimeter = 2.0 * cast(f64, Sides) * Radius * Math.sin(ConstF64.Pi / cast(f64, Sides))

    for delta in [20_000.0_f64, 60_000.0]
    {
        let cornerTerm = cast(f64, Sides) * delta * delta * Math.tan(ConstF64.Pi / cast(f64, Sides))

        let round = offsetArea(contour, delta, .Round)
        Swag.require(round.contours == 1)
        let expectedRound = area + perimeter * delta + ConstF64.Pi * delta * delta
        Swag.require(Math.abs(round.area - expectedRound) <= 1e-4 * expectedRound)

        let miter = offsetArea(contour, delta, .Miter)
        Swag.require(miter.contours == 1)
        let expectedMiter = area + perimeter * delta + cornerTerm
        Swag.require(Math.abs(miter.area - expectedMiter) <= 1e-4 * expectedMiter)

        // Shrinking stays inside the inradius, so the result remains one convex region. A convex corner
        // has no inner arc, regardless of join type: its edges meet, so the corner term is the
        // same miter kite in each case.
        let expectedShrunk = area - perimeter * delta + cornerTerm
        for joinType in [JoinType.Round, .Miter, .Square]
        {
            let shrunk = offsetArea(contour, -delta, joinType)
            Swag.require(shrunk.contours == 1)
            Swag.require(Math.abs(shrunk.area - expectedShrunk) <= 1e-4 * expectedShrunk)
        }
    }
}

// A contour with fewer than three corners encloses nothing, and the count is unsigned: the guard
// has to turn it away rather than compute a length of minus one.
#test
{
    var empty: ClipperPath
    var pair:  ClipperPath
    pair.add({0, 0})
    pair.add({1000, 0})

    var off: Offset
    off.addPath(empty, .Round)
    off.addPath(pair, .Round)

    var solution: ClipperPaths
    off.execute(ref solution, 500)
    Swag.require(solution.isEmpty())
}
