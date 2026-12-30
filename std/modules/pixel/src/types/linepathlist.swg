#global public
#global #[Swag.StrictSafety]

using Core, Core.Math

// Owns one path of a list, which keeps its address when the list grows, and copies it with the list.
internal struct OwnedPath
{
    #[Swag.Owns]
    private path: maybe *LinePath
}

impl OwnedPath
{
    // Allocates an empty path.
    func create()->OwnedPath
    {
        return {Memory.new!{LinePath}()}
    }

    mtd opDrop()
        where ends .path
        where drops LinePath
    {
        if .path
        {
            Memory.delete(.path)
            .path = null
        }
    }

    // Gives the copy a path of its own.
    mtd opPostCopy()
    {
        let source = .path
        .path = null
        if source
        {
            let path = Memory.new!{LinePath}()
            deref path = deref source
            .path      = path
        }
    }

    // Hands the path over, and leaves this owner empty.
    mtd take()->OwnedPath
    {
        let path = .path
        .path = null
        return {path}
    }

    // Returns the path, which this owner keeps.
    #[Swag.Inline]
    mtd const get()->*const LinePath
        where result from .path => unwrap .path

    // Returns the path for modification.
    #[Swag.Inline]
    mtd getMutable()->*LinePath
        where result from .path => unwrap .path
}

// Owns an ordered collection of heap-allocated paths and their combined bounds.
//
// Copies are deep: each path is duplicated and remains independently mutable.
struct LinePathList
{
    internal paths: Array!{OwnedPath}     // Contours, each at an address of its own.

    // Combined bounds of the paths, derived when the list is flattened.

    public readonly
    {
        minBounds: Vector2     // Minimum combined bound after flattening.
        maxBounds: Vector2     // Maximum combined bound after flattening.
    }

    // Fill-normalization cache (see [[Pixel.LinePathList.normalizedFill]]): the verdict and,
    // when normalizing was needed, the owned normalized copy. Keyed by the revision of every
    // contour, so any geometry change rebuilds it and an unchanged list never normalizes twice.

    internal
    {
        #[Swag.Owns]
        fillCache:            maybe *LinePathList     // Owned normalized copy, when one was needed.
        fillCacheRevisions:   Array!{u64}             // Revisions of two or more contours.
        fillCacheRevision:    u64                     // The revision of a single contour.
        fillCacheRule:        Clipper.PolyFillType = NonZero
        fillCacheEmpty:       bool     // The cache describes an empty list.
        fillCacheByDirection: bool     // The cache serves the winding-direction fill.
        fillCacheValid:       bool
    }
}

private func contourPointCount(polygon: *const Polygon)->u64
{
    let count = polygon.points.count
    if count > 1 and polygon.points[0].isEqualEpsilon(polygon.points[count - 1])
    {
        return count - 1
    }

    return count
}

private const ContourEdgeBlockSize      = 16_u64
private const FillIntersectionTolerance = 0.01_f32

private struct ContourEdgeBounds
{
    min, max: Vector2
    bounded:  bool
}

// Includes both the crossing factors' endpoint tolerance and the near-collinear test's
// dominant-axis projection. Two cross products below epsilon can put the projected edges
// up to 2 * sqrt(2) apart when the first segment's length is at least epsilon.
private func contourEdgeBounds(points: [..] const Vector2, last: Vector2)->ContourEdgeBounds
{
    func bounded(point: Vector2)->bool
    {
        return point.isFinite() and Math.abs(point.x) < 32768 and Math.abs(point.y) < 32768
    }

    if not bounded(last)
    {
        return {}
    }

    var min = last
    var max = last
    for point in points
    {
        if not bounded(point)
        {
            return {}
        }

        min = Vector2.min(min, point)
        max = Vector2.max(max, point)
    }

    let extent  = max - min
    let padding = 3.01 + FillIntersectionTolerance * (extent.x + extent.y)
    return {min - Vector2{padding, padding}, max + Vector2{padding, padding}, true}
}

private func contoursIntersect(a, b: *const Polygon, blocks: *Array!{ContourEdgeBounds})->bool
{
    if a.maxBounds.x < b.minBounds.x or
       b.maxBounds.x < a.minBounds.x or
       a.maxBounds.y < b.minBounds.y or
       b.maxBounds.y < a.minBounds.y
    {
        return false
    }

    let countA = contourPointCount(a)
    let countB = contourPointCount(b)
    if countA < 2 or countB < 2
    {
        return false
    }

    let pointsA = a.points.toSlice()
    let pointsB = b.points.toSlice()
    if countA >= ContourEdgeBlockSize * 2 and blocks.isEmpty()
    {
        // Consecutive edges tend to stay local. Build their bounds once and reuse them
        // for every possible neighbor, including the small holes inside a large outline.
        for block in (countA - 1) / ContourEdgeBlockSize + 1
        {
            let first = block * ContourEdgeBlockSize
            let end   = first + Math.min(ContourEdgeBlockSize, countA - first)
            blocks.add(contourEdgeBounds(pointsA[first until end], pointsA[end == countA ? 0 : end]))
        }
    }

    var probe: ContourEdgeBounds
    if blocks.count
    {
        probe = contourEdgeBounds(pointsB[until countB], pointsB[0])
    }

    for block in Math.max(blocks.count, 1)
    {
        var first = 0_u64
        var end   = countA
        if blocks.count
        {
            let bounds = ref blocks[block]
            if bounds.bounded and
               probe.bounded and
               (bounds.max.x < probe.min.x or
                probe.max.x < bounds.min.x or
                bounds.max.y < probe.min.y or
                probe.max.y < bounds.min.y)
            {
                continue
            }

            first = block * ContourEdgeBlockSize
            end   = first + Math.min(ContourEdgeBlockSize, countA - first)
        }

        for i in first until end
        {
            let a0 = pointsA[i]
            let a1 = pointsA[i + 1 == countA ? 0 : i + 1]
            for j in countB
            {
                let b0 = pointsB[j]
                let b1 = pointsB[j + 1 == countB ? 0 : j + 1]
                if Geometry.intersectSegments(a0, a1, b0, b1, FillIntersectionTolerance).intersects
                {
                    return true
                }
            }
        }
    }

    return false
}

private func contourContainsContour(outer, inner: *const Polygon)->bool
{
    if not outer.points.count or
       not inner.points.count or
       inner.minBounds.x < outer.minBounds.x or
       inner.maxBounds.x > outer.maxBounds.x or
       inner.minBounds.y < outer.minBounds.y or
       inner.maxBounds.y > outer.maxBounds.y
    {
        return false
    }

    return outer.contains(deref inner.pointAt(0))
}

private func contourBoundsArea(polygon: *const Polygon)->f64
{
    let width  = cast(f64, polygon.maxBounds.x) - cast(f64, polygon.minBounds.x)
    let height = cast(f64, polygon.maxBounds.y) - cast(f64, polygon.minBounds.y)
    return width * height
}

private func pathListNeedsCleaning(pathList: *const LinePathList)->bool
{
    for ref p in pathList.paths where not p.get().polygon.isSimple
    {
        return true
    }

    var blocks: Array!{ContourEdgeBounds}
    for i in pathList.paths.count
    {
        blocks.clear()
        for j in i + 1 until pathList.paths.count
        {
            if contoursIntersect(ref pathList.at(i).polygon, ref pathList.at(j).polygon, ref blocks)
            {
                return true
            }
        }
    }

    return false
}

impl LinePathList
{
    // Returns roughly what this list holds in memory, in bytes.
    //
    // The answer is the sum of every contour's own [[Pixel.LinePath.memoryUsage]] and of the
    // normalized copy the fill cache may hold beside them.
    mtd const memoryUsage()->u64
    {
        var result = cast(u64, #sizeof(LinePathList))
        result += .paths.capacity * #sizeof(OwnedPath) + .fillCacheRevisions.capacity * #sizeof(u64)
        for ref path in .paths
        {
            result += path.get().memoryUsage()
        }

        if .fillCache
        {
            result += .fillCache.memoryUsage()
        }

        return result
    }

    // Establishes the combined bounds of the list.
    //
    // The operations that build a list from an existing shape already know its bounds, so they
    // carry them over instead of walking every path again.
    internal mtd setBounds(min, max: Vector2)
    {
        .minBounds = min
        .maxBounds = max
    }

    // Releases every owned path when the list leaves scope.
    mtd opDrop()
        where ends .fillCache
    {
        .invalidateFillCache()
    }

    // Detaches the fill cache of a copy.
    //
    // The cache stays with the source: its pointer was copied raw, so it is detached
    // here rather than dropped, and the copy rebuilds its own on first use.
    mtd opPostCopy()
        where ends .fillCacheRevisions
    {
        .fillCache      = null
        .fillCacheValid = false
        .fillCacheRevisions.clear()
    }

    // Drops the cached fill normalization; the next fill rebuilds it.
    private mtd invalidateFillCache()
    {
        if .fillCache
        {
            Memory.delete(.fillCache)
            .fillCache = null
        }

        .fillCacheValid = false
    }

    // Returns the number of owned paths.
    #[Swag.Inline]
    mtd const count()->u64 => .paths.count

    // Returns the path at `index`, which lasts until the list is cleared, offset, cleaned or destroyed.
    #[Swag.Inline]
    mtd const at(index: u64)->*const LinePath
        where result from .paths => .paths[index].get()

    // Returns the path at `index` for modification.
    #[Swag.Inline]
    mtd atMutable(index: u64)->*LinePath
        where result from .paths => .paths[index].getMutable()

    // Returns the rectangle enclosing every point that defines the owned paths.
    //
    // This is the union of each path's [[Pixel.LinePath.controlBounds]], and shares its
    // properties: it needs no flattening, it can be wider than the ink, and it is never
    // narrower. An empty list answers an empty rectangle.
    mtd const controlBounds()->Math.Rectangle
    {
        var result: #returntype
        for ref path, index in .paths
        {
            let bounds = path.get().controlBounds()
            if not index
            {
                result = bounds
            }
            else
            {
                result.expandToInclude(bounds)
            }
        }

        return result
    }

    // Releases and removes all owned paths.
    mtd clear()
        where ends .fillCache
        where ends .paths
    {
        .invalidateFillCache()
        .paths.clear()
        .setBounds({}, {})
    }

    // Allocates, owns, and returns a new empty path.
    mtd newPath()->*LinePath
        where result from .paths
        where ends .paths
    {
        .paths.add(OwnedPath.create())
        return .paths[.paths.count - 1].getMutable()
    }

    // Flattens all paths at `quality` and recomputes combined bounds.
    //
    // `scale` is the number of device pixels one path unit covers when the result is drawn;
    // see [[Pixel.LinePath.flatten]].
    mtd flatten(quality: PaintQuality = .Normal, scale = 1.0_f32)
        where ends .paths
    {
        if .paths.isEmpty()
        {
            .setBounds({}, {})
            return
        }

        .minBounds = Vector2.Max
        .maxBounds = Vector2.Min
        for ref owner in .paths
        {
            let p = owner.getMutable()
            p.flatten(quality, scale)
            .minBounds = Vector2.min(.minBounds, p.minBounds)
            .maxBounds = Vector2.max(.maxBounds, p.maxBounds)
        }
    }

    // Maps every path through an affine transform, in place.
    //
    // Each segment maps the way [[Pixel.LinePath.transform]] describes. The combined bounds are
    // derived again by the next flattening.
    mtd transform(transform: Math.Transform2)
        where ends .paths
    {
        for ref p in .paths
        {
            p.getMutable().transform(transform)
        }

        .setBounds({}, {})
    }

    // Offsets every already-flattened polygon using its winding direction.
    mtd offset(value: f32)
        where ends .paths
    {
        if Math.isZeroEpsilon(value)
        {
            return
        }

        for ref owner, i in .paths
        {
            let p = owner.getMutable()
            let v = p.polygon.isClockwise ? value : -value
            p.polygon.offset(v)
            p.touchContour()
            p.minBounds = p.polygon.minBounds
            p.maxBounds = p.polygon.maxBounds
            if i == 0
            {
                .setBounds(p.minBounds, p.maxBounds)
            }
            else
            {
                .setBounds(Vector2.min(.minBounds, p.minBounds), Vector2.max(.maxBounds, p.maxBounds))
            }
        }
    }

    // Rebuilds every already-flattened path with a quality offset.
    //
    // `toler` controls round-join approximation in pixels.
    mtd offset(value: f32, joinStyle: JoinStyle, toler: f32 = 0.5)
        where ends .fillCache
        where ends .paths
    {
        if Math.isZeroEpsilon(value)
        {
            return
        }

        var joinType: Clipper.JoinType
        switch joinStyle
        {
        case .Round: joinType = .Round
        case .None, .Bevel, .MiterBevel: joinType = .Square
        case .Miter: joinType = .Miter
        }

        var newList: LinePathList
        newList.minBounds = Vector2.Max
        newList.maxBounds = Vector2.Min

        var serial = 0
        var i      = 0_u64
        while i < .paths.count
        {
            serial = .at(i).serial

            var off: Clipper.Offset
            off.arcTolerance = toler * ClipperScaleCoords

            while i < .paths.count and .at(i).serial == serial
            {
                .atMutable(i).polygon.addOffsetInputs(ref off, joinType)
                i += 1
            }

            var res: Clipper.ClipperPaths
            off.execute(ref res, cast(f64, (value * ClipperScaleCoords)))

            for path in res
            {
                let np = newList.newPath()
                np.serial = serial
                np.polygon.storeClipperResult(path)
                Polygon.setupGeneratedPath(np)
                newList.minBounds = Vector2.min(newList.minBounds, np.minBounds)
                newList.maxBounds = Vector2.max(newList.maxBounds, np.maxBounds)
            }
        }

        .clear()
        .paths = #move newList.paths
        .refreshBounds()
    }

    // Moves the paths of `solved` over, each outer contour followed by its own holes.
    //
    // Emptying the source is what keeps the paths owned exactly once: they are heap values
    // this type deletes, so they are handed over rather than copied.
    private mtd appendGroupedByContainment(solved: *LinePathList)
        where ends .paths
        where ends solved
    {
        var claimed: Array!{bool}
        claimed.resize(solved.paths.count)
        var parentOuter: Array!{u64}
        parentOuter.resize(solved.paths.count)
        for i in parentOuter.count
        {
            parentOuter[i] = Swag.U64.Max
        }

        // The contours do not cross, so containing outers are nested. The smallest bounds area
        // therefore identifies the immediate parent for each hole.
        for ref hole, holeIndex in solved.paths where not hole.get().polygon.isClockwise
        {
            var smallestArea = Swag.F64.Max
            for ref outer, outerIndex in solved.paths where outer.get().polygon.isClockwise
            {
                if not contourContainsContour(ref outer.get().polygon, ref hole.get().polygon)
                {
                    continue
                }

                let area = contourBoundsArea(ref outer.get().polygon)
                if area < smallestArea
                {
                    smallestArea = area
                    parentOuter[holeIndex] = outerIndex
                }
            }
        }

        // A path that was handed over leaves an empty owner behind, which is in no contour of the list any more.
        for outerIndex in solved.paths.count where not claimed[outerIndex] and solved.at(outerIndex).polygon.isClockwise
        {
            claimed[outerIndex] = true
            .paths.add(solved.paths[outerIndex].take())
            for index in solved.paths.count where not claimed[index] and parentOuter[index] == outerIndex
            {
                claimed[index] = true
                .paths.add(solved.paths[index].take())
            }
        }

        // A hole no outer claims encloses nothing, and the fill would paint it as a shape
        // of its own. Dropping it is what keeps the result the region the rule defined.
        solved.paths.clear()
    }

    // Unions and normalizes groups of already-flattened paths.
    //
    // `rule` decides which regions of a self-overlapping or multi-contour group count as
    // interior. The default treats a nonzero winding count as filled, which is what the
    // clockwise-outer, anticlockwise-hole convention of this type expresses; pass
    // `EvenOdd` for geometry authored under the alternating rule, where two overlapping
    // contours of the same direction cancel instead of merging.
    mtd clean(rule = Clipper.PolyFillType.NonZero)
        where ends .fillCache
        where ends .paths
    {
        var newList: LinePathList
        newList.minBounds = Vector2.Max
        newList.maxBounds = Vector2.Min

        var serial = 0
        var i      = 0_u64
        while i < .paths.count
        {
            serial = .at(i).serial

            var trf: Clipper.Transform
            while i < .paths.count and .at(i).serial == serial
            {
                var path: Clipper.ClipperPath
                .at(i).polygon.appendClipperPath(ref path)
                trf.addPath(ref path, .Subject)
                i += 1
            }

            // Normalizing is what this is for, so the result always comes back with its
            // outer contours clockwise and its holes anticlockwise — the arrangement every
            // consumer of a cleaned list reads. Carrying the input's own orientation over
            // instead would hand back a shape whose outer ring reads as a hole whenever the
            // geometry happened to be wound the other way, which is how the counter of a
            // letter ends up filled in.
            var res: Clipper.ClipperPaths
            trf.execute(.Union, ref res, rule, rule)

            var solved: LinePathList
            for path in res
            {
                let np = solved.newPath()
                np.serial = serial
                np.polygon.storeClipperResult(path)
                Polygon.setupGeneratedPath(np)
            }

            // The boolean result names the regions but not the order they belong in. A
            // consumer reads a shape as one outer contour followed by the holes inside it,
            // so a run of several shapes — every letter of an outlined word, say — has to be
            // regrouped: left in the order the solver happened to emit, one letter's counter
            // is read as a hole of a different letter, or of nothing at all.
            newList.appendGroupedByContainment(ref solved)
        }

        .clear()
        .paths = #move newList.paths
        .refreshBounds()
    }

    // Derives the combined bounds from the paths' own, after a boolean operation rebuilt them.
    //
    // An empty result has no bounds. Reporting the bounds of the shape that was operated away
    // would describe geometry that is gone.
    private mtd refreshBounds()
    {
        if .paths.isEmpty()
        {
            .setBounds({}, {})
            return
        }

        var minimum = Vector2.Max
        var maximum = Vector2.Min
        for ref path in .paths
        {
            minimum = Vector2.min(minimum, path.get().minBounds)
            maximum = Vector2.max(maximum, path.get().maxBounds)
        }

        .setBounds(minimum, maximum)
    }

    // Keeps the regions of this already-flattened list that also lie inside `clip`.
    //
    // `rule` says which regions of this list count as interior and `clipRule` says the same for
    // `clip`, so a ring authored under the alternating rule clips as a ring. Both lists must be
    // flattened first, the way [[Pixel.LinePathList.clean]] requires, and the result is
    // normalized the same way: outer contours clockwise, each followed by its own holes. A clip
    // that shares no region with the list leaves it empty.
    //
    // ```swag
    // shape.flatten(.High)
    // frame.flatten(.High)
    // shape.intersect(ref frame)
    // ```
    mtd intersect(clip: *LinePathList, rule = Clipper.PolyFillType.NonZero, clipRule = Clipper.PolyFillType.NonZero)
        where ends .fillCache
        where ends .paths
    {
        var trf: Clipper.Transform
        for ref p in .paths
        {
            var path: Clipper.ClipperPath
            p.get().polygon.appendClipperPath(ref path)
            trf.addPath(ref path, .Subject)
        }

        for ref p in clip.paths
        {
            var path: Clipper.ClipperPath
            p.get().polygon.appendClipperPath(ref path)
            trf.addPath(ref path, .Clip)
        }

        var res: Clipper.ClipperPaths
        trf.execute(.Intersection, ref res, rule, clipRule)

        var solved: LinePathList
        for path in res
        {
            let np = solved.newPath()
            np.polygon.storeClipperResult(path)
            Polygon.setupGeneratedPath(np)
        }

        .clear()
        .appendGroupedByContainment(ref solved)
        .refreshBounds()
    }

    private func returnsToStart(points: *const Array!{Math.Vector2})->bool =>
        points.count < 3 or points.front().distanceSquaredTo(points.back()) < 0.5 * 0.5

    // Reports whether the fill cache still describes the current contours.
    private mtd const fillCacheMatches(rule: Clipper.PolyFillType, byDirection: bool)->bool
    {
        if not .fillCacheValid or .fillCacheRule != rule or .fillCacheByDirection != byDirection
        {
            return false
        }

        let count = .paths.count
        if not count
        {
            return .fillCacheEmpty
        }

        if .fillCacheEmpty
        {
            return false
        }

        if count == 1
        {
            return .fillCacheRevisions.isEmpty() and .fillCacheRevision == .at(0).revision
        }

        if .fillCacheRevisions.count != count
        {
            return false
        }

        for ref p, i in .paths where .fillCacheRevisions[i] != p.get().revision
        {
            return false
        }

        return true
    }

    private mtd storeFillCacheRevisions()
    {
        let count = .paths.count
        .fillCacheEmpty = count == 0
        .fillCacheRevisions.clear()
        if count < 2
        {
            .fillCacheRevision = count ? .at(0).revision : 0
            return
        }

        .fillCacheRevisions.reserve(count)
        for ref p in .paths
        {
            .fillCacheRevisions.add(p.get().revision)
        }
    }

    // Returns a new list with the region of this one under `rule`, without overlaps.
    private mtd const cleanedCopy(rule: Clipper.PolyFillType)->*LinePathList
        where result from nothing
    {
        let copy = Memory.new!{LinePathList}()
        copy.paths = .paths
        copy.setBounds(.minBounds, .maxBounds)
        copy.clean(rule)
        return copy
    }

    // Returns the geometry a fill can triangulate directly under `rule`, normalizing at most
    // once per geometry change.
    //
    // Deciding whether a list needs normalizing walks every contour pair, and normalizing
    // deep-copies the list through a boolean solver — both far too expensive to repeat for a
    // list that has not changed, which is every frame of a viewer painting a static document.
    // The verdict and the normalized copy are therefore cached against the revision of every
    // contour: an unchanged list answers immediately, and the copy keeps its own fill
    // tessellations alive from one fill to the next.
    //
    // `byDirection` selects the winding-direction convention of the plain fill, where a list
    // whose simple contours already express outers and holes is filled as it is; otherwise the
    // region is defined by `rule` over the winding count, and only a single simple contour
    // skips normalization. The list must be flattened first.
    #[Swag.Trusted("The only paths that end are those of the copy that the list keeps for itself")]
    internal mtd normalizedFill(rule: Clipper.PolyFillType, byDirection: bool)->*LinePathList
        where result from me or .fillCache
        where ends .fillCache
        where ends .fillCacheRevisions
    {
        if .fillCacheMatches(rule, byDirection)
        {
            return .fillCache orelse me
        }

        .invalidateFillCache()

        var direct = false
        if byDirection
        {
            direct = not pathListNeedsCleaning(me)
        }
        else
        {
            // The antialiased edge follows the points, so an open contour needs its closing segment.
            direct = .paths.count < 2 and
                     (.paths.isEmpty() or
                      (.at(0).polygon.isSimple and returnsToStart(ref .at(0).polygon.points)))
        }

        if not direct
        {
            .fillCache = .cleanedCopy(rule)
        }

        .storeFillCacheRevisions()
        .fillCacheRule        = rule
        .fillCacheByDirection = byDirection
        .fillCacheValid       = true
        return .fillCache orelse me
    }
}
