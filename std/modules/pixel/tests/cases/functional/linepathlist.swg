#global private

using Core, Core.Math

// Two nested clockwise squares: a shape whose ruled fill needs normalization, and whose
// direction fill does not.
func nestedSquares()->LinePathList
{
    var result: #returntype
    with let outer = result.newPath()
    {
        .start(0, 0)
        .lineTo(100, 0)
        .lineTo(100, 100)
        .lineTo(0, 100)
        .close()
    }

    with let hole = result.newPath()
    {
        .start(25, 25)
        .lineTo(75, 25)
        .lineTo(75, 75)
        .lineTo(25, 75)
        .close()
    }

    return result
}

// The ruled fill normalizes once per geometry change: the same list answers the cached copy,
// a rule change rebuilds it, and a geometry change rebuilds it again.
#test
{
    var list = nestedSquares()
    list.flatten(.Normal)

    // Under the alternating rule two nested same-direction contours enclose a ring.
    let ring = list.normalizedFill(.EvenOdd, byDirection: false)
    Swag.require(ring != ref list)
    Swag.require(ring.count() == 2)

    // An unchanged list answers the exact cached storage. The next request may rebuild the
    // cache, so the first answer is kept as an address and not as a view.
    let ringAddress = cast(u64, ring)
    Swag.require(cast(u64, list.normalizedFill(.EvenOdd, byDirection: false)) == ringAddress)

    // Under the winding count the inner contour counts twice and the shape is solid.
    let solid = list.normalizedFill(.NonZero, byDirection: false)
    Swag.require(solid.count() == 1)

    // A geometry change is seen through the contours' revisions and rebuilds the cache.
    with let hole = list.atMutable(1)
    {
        .start(10, 10)
        .lineTo(20, 10)
        .lineTo(20, 20)
        .lineTo(10, 20)
        .close()
    }

    list.flatten(.Normal)
    let moved = list.normalizedFill(.EvenOdd, byDirection: false)
    Swag.require(moved.count() == 2)
    var holeBounds: Math.Rectangle
    for ref owner in moved.paths where not owner.get().polygon.isClockwise
    {
        let p = owner.get()
        holeBounds = Math.Rectangle{p.minBounds.x, p.minBounds.y, p.maxBounds.x - p.minBounds.x, p.maxBounds.y - p.minBounds.y}
    }

    Swag.require(Math.isEqualEpsilon(holeBounds.x, 10, 0.01) and Math.isEqualEpsilon(holeBounds.width, 10, 0.01))
}

// The direction fill hands back the list itself when its simple contours already express the
// region, and caches that verdict too.
#test
{
    var list = nestedSquares()
    list.flatten(.Normal)
    Swag.require(list.normalizedFill(.NonZero, byDirection: true) == ref list)
    Swag.require(list.normalizedFill(.NonZero, byDirection: true) == ref list)

    // A self-intersecting contour cannot be triangulated as it is, so the direction fill
    // normalizes it — once.
    var bowtie: LinePathList
    with let path = bowtie.newPath()
    {
        .start(0, 0)
        .lineTo(100, 100)
        .lineTo(100, 0)
        .lineTo(0, 100)
        .close()
    }

    bowtie.flatten(.Normal)
    let cleaned = bowtie.normalizedFill(.NonZero, byDirection: true)
    Swag.require(cleaned != ref bowtie)
    let cleanedAddress = cast(u64, cleaned)
    Swag.require(cast(u64, bowtie.normalizedFill(.NonZero, byDirection: true)) == cleanedAddress)
}

// Blocks of outer edges may skip a distant hole while retaining tolerant contacts.
#test
{
    for top in [25.0_f32, 0.25_f32, -1.0_f32]
    {
        var list: LinePathList
        with let outer = list.newPath()
        {
            .start(0, 0)
            .lineTo(10, 0)
            .lineTo(10.02, 0)
            for i in 49
            {
                .lineTo(cast(f32, 12 + i * 2), 0)
            }

            .lineTo(108, 100)
            .lineTo(0, 100)
            .close()
        }

        with let inner = list.newPath()
        {
            .start(10.002, top)
            .lineTo(10.018, top)
            .lineTo(10.018, top + 2)
            .lineTo(10.002, top + 2)
            .close()
        }

        list.flatten(.Normal)
        Swag.require(list.at(0).polygon.points.count > 32)
        let normalized = list.normalizedFill(.NonZero, byDirection: true)
        Swag.require((normalized != ref list) == (top != 25))
    }
}

// A deep copy leaves the fill cache with the source and rebuilds its own.
#test
{
    var list = nestedSquares()
    list.flatten(.Normal)
    let ringAddress = cast(u64, list.normalizedFill(.EvenOdd, byDirection: false))

    var copy = list
    copy.flatten(.Normal)
    let copyRing = copy.normalizedFill(.EvenOdd, byDirection: false)
    Swag.require(cast(u64, copyRing) != ringAddress)
    Swag.require(copyRing.count() == 2)
    Swag.require(cast(u64, list.normalizedFill(.EvenOdd, byDirection: false)) == ringAddress)
}

// Filling through the painter keeps the normalized copy's tessellation from one fill to the
// next, which is what makes repainting an unchanged shape cheap.
#test
{
    var list = nestedSquares()

    var painter: Painter
    painter.begin()
    painter.fillPath(ref list, Color.fromArgb(Argb.Black), .EvenOdd)
    painter.end()

    let cache         = unwrap list.fillCache
    var triangleCount = 0_u64
    for ref owner in cache.paths
    {
        let p = owner.get()
        triangleCount += p.triangles.vertices.count
    }

    Swag.require(triangleCount > 0)

    painter.begin()
    painter.fillPath(ref list, Color.fromArgb(Argb.Black), .EvenOdd)
    painter.end()
    Swag.require(list.fillCache == cache)
    var again = 0_u64
    for ref owner in cache.paths
    {
        let p = owner.get()
        again += p.triangles.vertices.count
    }

    Swag.require(again == triangleCount)
}

// The flattening tolerance follows the declared scale: a zoomed curve takes more segments,
// and the finest flattening produced so far stays cached.
#test
{
    var path: LinePath
    path.setEllipseRaw(50, 50, 40, 40)
    path.flatten(.Normal)
    let coarse = path.polygon.points.count
    path.flatten(.Normal, 8)
    let fine = path.polygon.points.count
    Swag.require(fine > coarse)
    path.flatten(.Normal)
    Swag.require(path.polygon.points.count == fine)
}

// The painter quantizes the flattening scale to power-of-two buckets, between a sixty-fourth
// and sixty-four.
#test
{
    var painter: Painter
    Swag.require(painter.flattenScale() == 1)
    painter.setFlattenScale(1.7)
    Swag.require(painter.flattenScale() == 1)
    painter.setFlattenScale(2)
    Swag.require(painter.flattenScale() == 2)
    painter.setFlattenScale(11.9)
    Swag.require(painter.flattenScale() == 8)
    painter.setFlattenScale(1000)
    Swag.require(painter.flattenScale() == 64)
    painter.setFlattenScale(0.2)
    Swag.require(painter.flattenScale() == 0.125)
    painter.setFlattenScale(0.5)
    Swag.require(painter.flattenScale() == 0.5)
    painter.setFlattenScale(0.0001)
    Swag.require(painter.flattenScale() == 1.0_f32 / 64)
}

// A minified pass never coarsens the flattening itself: a contour keeps the finest
// tessellation anything asked of it, whichever order the consumers arrived in.
#test
{
    var path: LinePath
    path.setEllipseRaw(50, 50, 40, 40)
    path.flatten(.Normal)
    let expected = path.polygon.points.count
    path.flatten(.Normal, 1.0 / 32)
    Swag.require(path.polygon.points.count == expected)
}

// A closed square whose corners are `(x, y)` and `(x + size, y + size)`.
func square(x, y, size: f32)->LinePathList
{
    var result: #returntype
    with let path = result.newPath()
    {
        .start(x, y)
        .lineTo(x + size, y)
        .lineTo(x + size, y + size)
        .lineTo(x, y + size)
        .close()
    }

    return result
}

// A transform maps every segment kind, and an arc is rewritten so that it maps exactly.
#test
{
    var list        = square(0, 0, 10)
    with let curved = list.newPath()
    {
        .start(20, 0)
        .bezierTo(30, 10, 20, 10)
        .bezierTo(40, 0, 35, 10, 40, 10)
    }

    var placement = Math.Transform2.createScale(2, 3, 0, 0)
    placement.multiply(Math.Transform2.createTranslation(5, 7))
    list.transform(placement)

    let bounds = list.controlBounds()
    Swag.require(Math.isEqualEpsilon(bounds.x, 5, 0.001) and Math.isEqualEpsilon(bounds.y, 7, 0.001))
    Swag.require(Math.isEqualEpsilon(bounds.width, 80, 0.001) and Math.isEqualEpsilon(bounds.height, 30, 0.001))
    Swag.require(list.at(1).startPoint.isEqualEpsilon({45, 7}, 0.001))
    Swag.require(list.at(1).endPoint.isEqualEpsilon({85, 7}, 0.001))

    // A half circle of radius 10 about (10, 10) becomes a half ellipse about (25, 37) with radii
    // 20 and 30: every flattened point lies on it.
    var arc: LinePathList
    with let path = arc.newPath()
    {
        .start(10, 0)
        .arcTo(10, 10, 10, 10, 0.0_deg, 180.0_deg)
    }

    Swag.require(arc.controlBounds() == {0, 0, 20, 20})
    arc.transform(placement)
    arc.flatten(.High)
    let polygon = arc.atMutable(0).flattenedPolygon(.High)
    Swag.require(polygon.points.count > 8)
    for i in polygon.points.count
    {
        let pt = polygon.points[i]
        let dx = (pt.x - 25) / 20
        let dy = (pt.y - 37) / 30
        Swag.require(Math.isEqualEpsilon(dx * dx + dy * dy, 1, 0.01))
    }
}

// An intersection keeps the region two lists share, honours each list's rule, and leaves
// nothing when they share no region.
#test
{
    var shape = square(0, 0, 100)
    var clip  = square(50, 50, 100)
    shape.flatten(.Normal)
    clip.flatten(.Normal)
    shape.intersect(ref clip)
    Swag.require(shape.count() == 1)
    Swag.require(shape.minBounds.isEqualEpsilon({50, 50}, 0.01))
    Swag.require(shape.maxBounds.isEqualEpsilon({100, 100}, 0.01))
    Swag.require(shape.controlBounds() == {50, 50, 50, 50})
    Swag.require(shape.at(0).controlBounds() == {50, 50, 50, 50})

    // A ring under the alternating rule clips as a ring: its hole lets nothing through.
    var ring = nestedSquares()
    var full = square(0, 0, 100)
    ring.flatten(.Normal)
    full.flatten(.Normal)
    full.intersect(ref ring, .NonZero, .EvenOdd)
    Swag.require(full.count() == 2)

    var far = square(500, 500, 10)
    far.flatten(.Normal)
    shape.intersect(ref far)
    Swag.require(shape.count() == 0)
}

// One cell of a table, by its corners in page units.
struct Cell
{
    left, top, right, bottom: f32
}

// A table whose column boundary is authored at 44.815002 on one side and 44.814999 on the other.
// The solver works in integers, so the two land one unit apart and the columns overlap along a
// strip a thousandth of a pixel wide: the cells touch along horizontal runs it has to stitch.
// Two such runs meeting head on used to be joined back to front, leaving a point whose successor
// did not name it as its predecessor; tidying that ring never terminated, and a real document
// froze its viewer on the page that holds this table.
const TouchingCells: [5] Cell = [
    Cell{34.894001, 195.505005, 44.815002, 206.843994},
    Cell{34.894001, 206.843018, 44.815002, 218.182007},
    Cell{44.814999, 206.843018, 54.736000, 218.182007},
    Cell{34.894001, 218.182007, 44.815002, 229.520996},
    Cell{44.814999, 218.182007, 54.736000, 229.520996}]

#test
{
    var list: LinePathList
    for cell in TouchingCells
    {
        with let path = list.newPath()
        {
            .start(cell.left, cell.top)
            .lineTo(cell.right, cell.top)
            .lineTo(cell.right, cell.bottom)
            .lineTo(cell.left, cell.bottom)
            .close()
        }
    }

    list.flatten()
    list.clean()

    // The strip joins the two columns, so the union is one contour: the full left column with
    // the right column's pair of cells attached below its own top edge.
    Swag.require(list.count() == 1)
    Swag.require(list.minBounds.isEqualEpsilon({34.894, 195.505}, 0.01))
    Swag.require(list.maxBounds.isEqualEpsilon({54.736, 229.521}, 0.01))

    // Six corners, because the step from the left column's top down to the right column's is the
    // only place the outline turns away from its bounding box.
    let outline = list.at(0).polygon.points
    Swag.require(outline.count == 7 and outline[0] == outline[6])
    Swag.require(outline[3].isEqualEpsilon({44.815, 195.505}, 0.01))
    Swag.require(outline[4].isEqualEpsilon({44.815, 206.843}, 0.01))
}

// A contour of straight segments reads the same at every tolerance, so asking for a finer one
// leaves it — and everything keyed on it — alone. A page of rules and boxes is polygons all the
// way down, and rebuilding them for a zoom step is what used to cost it its whole tessellation.
#test
{
    var list = nestedSquares()

    var painter: Painter
    painter.begin()
    painter.fillPath(ref list, Color.fromArgb(Argb.Black), .EvenOdd)
    painter.end()

    let cache     = unwrap list.fillCache
    let revision  = list.at(0).revision
    var triangles = 0_u64
    for ref owner in cache.paths
    {
        let p = owner.get()
        triangles += p.triangles.vertices.count
    }

    Swag.require(triangles > 0)

    // A frame at eight times the scale asks for a tolerance eight times finer.
    painter.begin()
    painter.setFlattenScale(8)
    painter.fillPath(ref list, Color.fromArgb(Argb.Black), .EvenOdd)
    painter.end()

    Swag.require(list.at(0).revision == revision)
    Swag.require(list.fillCache == cache)
    var again = 0_u64
    for ref owner in cache.paths
    {
        let p = owner.get()
        again += p.triangles.vertices.count
    }

    Swag.require(again == triangles)
}

// A curved contour does depend on the tolerance, so a finer one still rebuilds it.
#test
{
    var list: LinePathList
    list.newPath().setEllipseRaw(50, 50, 40, 40)
    list.flatten(.Normal)

    let revision = list.at(0).revision
    let coarse   = list.at(0).polygon.points.count
    list.flatten(.Normal, 8)
    Swag.require(list.at(0).revision != revision)
    Swag.require(list.at(0).polygon.points.count > coarse)
}

// A contour resolves the outward direction of its points once for the state it is in, so the
// antialiasing band of a shape painted every frame is placed rather than recomputed.
#test
{
    var path: LinePath
    path.setEllipseRaw(50, 50, 40, 40)
    path.flatten(.Normal)

    var expected: Array!{Vector2}
    path.polygon.fillOffsetDirections(ref expected)

    let dirs = path.offsetDirections()
    Swag.require(dirs.count == expected.count)
    for i in dirs.count
    {
        Swag.require(dirs[i] == expected[i])
    }

    // Editing the contour in place is announced through its revision, and the directions follow.
    path.polygon.points[0] += {10, 10}
    path.touchContour()
    path.polygon.fillOffsetDirections(ref expected)
    let moved = path.offsetDirections()
    Swag.require(moved.count == expected.count)
    for i in moved.count
    {
        Swag.require(moved[i] == expected[i])
    }
}

// Preparing a shape builds exactly what a fill of it looks for, so the first fill after it
// triangulates nothing and records the geometry it finds.
#test
{
    var list = nestedSquares()

    var preparer: FillPreparer
    preparer.prepare(ref list, 1, .EvenOdd)

    let cache     = unwrap list.fillCache
    var triangles = 0_u64
    for ref owner in cache.paths
    {
        let p = owner.get()
        triangles += p.triangles.vertices.count
    }

    Swag.require(triangles > 0)

    var painter: Painter
    painter.begin()
    painter.fillPath(ref list, Color.fromArgb(Argb.Black), .EvenOdd)
    painter.end()

    Swag.require(list.fillCache == cache)
    var again = 0_u64
    for ref owner in cache.paths
    {
        let p = owner.get()
        again += p.triangles.vertices.count
    }

    Swag.require(again == triangles)

    // A preparation quantizes its scale the way the painter does, so preparing for a scale
    // between two buckets is what the frame at either of them looks for.
    Swag.require(Painter.quantizeFlattenScale(11.9) == 8)
}

// A shape prepared for one scale is prepared for every coarser one, and preparing for a finer
// one replaces what a coarser preparation built.
#test
{
    var list: LinePathList
    list.newPath().setEllipseRaw(50, 50, 40, 40)

    var preparer: FillPreparer
    preparer.prepare(ref list, 8, .NonZero)
    let fine = list.at(0).polygon.points.count

    var painter: Painter
    painter.begin()
    painter.setFlattenScale(2)
    painter.fillPath(ref list, Color.fromArgb(Argb.Black), .NonZero)
    painter.end()
    Swag.require(list.at(0).polygon.points.count == fine)
}

// Points further than the integers of the clipper reach are brought back to its limits, and the shape keeps its side.
#test
{
    var list: LinePathList
    with let far = list.newPath()
    {
        .start(0, 0)
        .lineTo(1e20, 0)
        .lineTo(1e20, 1e20)
        .lineTo(0, 1e20)
        .close()
    }

    list.flatten(.Normal)
    list.offset(10, .Miter)
    Swag.require(list.paths.count == 1)
    Swag.require(list.minBounds == Vector2{-10, -10} and list.maxBounds.x > 1_000_000 and list.maxBounds.y > 1_000_000)
}
