#global public

using Core, Core.Math

// Owns an ordered collection of heap-allocated paths and their combined bounds.
//
// Copies are deep: each path is duplicated and remains independently mutable.
struct LinePathList
{
    #[Swag.Owns]
    internal paths: Array!{*LinePath}     // Owned path pointers.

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
        fillCache: maybe *LinePathList     // Owned normalized copy, when one was needed.
        #[Swag.Owns]
        fillCacheRevisions:   maybe [*] u64     // Revisions of two or more contours.
        fillCacheRevision:    u64     // A single revision, or the number allocated above.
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

    let pointsA = a.points.storage()
    let pointsB = b.points.storage()
    if countA >= ContourEdgeBlockSize * 2 and blocks.isEmpty()
    {
        // Consecutive edges tend to stay local. Build their bounds once and reuse them
        // for every possible neighbor, including the small holes inside a large outline.
        for block in (countA - 1) / ContourEdgeBlockSize + 1
        {
            let first = block * ContourEdgeBlockSize
            let end   = first + Math.min(ContourEdgeBlockSize, countA - first)
            blocks.add(contourEdgeBounds(Swag.makeSlice(pointsA + first, end - first), pointsA[end == countA ? 0 : end]))
        }
    }

    var probe: ContourEdgeBounds
    if blocks.count
    {
        probe = contourEdgeBounds(Swag.makeSlice(pointsB, countB), pointsB[0])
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
    for p in pathList.paths where not p.polygon.isSimple
    {
        return true
    }

    var blocks: Array!{ContourEdgeBounds}
    for i in pathList.paths.count
    {
        blocks.clear()
        for j in i + 1 until pathList.paths.count
        {
            if contoursIntersect(ref pathList.paths[i].polygon, ref pathList.paths[j].polygon, ref blocks)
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
        result += .paths.capacity * #sizeof(*LinePath)
        for path in .paths
        {
            result += path.memoryUsage()
        }

        if .fillCacheRevisions
        {
            result += .fillCacheRevision * #sizeof(u64)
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
    {
        .clear()
        .releaseFillCacheRevisions()
    }

    // Deep-copies every owned path after copying the list.
    //
    // The fill cache stays with the source: its pointer was copied raw, so it is detached
    // here rather than dropped, and the copy rebuilds its own on first use.
    mtd opPostCopy()
    {
        for p, i in .paths
        {
            var ptr = Memory.new!{LinePath}()
            deref ptr = deref p
            .paths[i] = ptr
        }

        .fillCache          = null
        .fillCacheRevisions = null
        .fillCacheValid     = false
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

    private mtd releaseFillCacheRevisions()
    {
        if not .fillCacheRevisions
        {
            return
        }

        Memory.free(.fillCacheRevisions, .fillCacheRevision * #sizeof(u64))
        .fillCacheRevisions = null
    }

    // Returns the number of owned paths.
    #[Swag.Inline]
    mtd const count() => .paths.count

    // Returns a borrowed read-only view of the owned path pointers.
    //
    // The view is invalidated when the list is cleared, offset, cleaned, copied,
    // or destroyed.
    mtd const toSlice()->[..] const (*LinePath) => .paths.toSlice()

    // Returns the rectangle enclosing every point that defines the owned paths.
    //
    // This is the union of each path's [[Pixel.LinePath.controlBounds]], and shares its
    // properties: it needs no flattening, it can be wider than the ink, and it is never
    // narrower. An empty list answers an empty rectangle.
    mtd const controlBounds()->Math.Rectangle
    {
        var result: #returntype
        for path, index in .paths
        {
            let bounds = path.controlBounds()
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
        where drops LinePath
    {
        .invalidateFillCache()
        for p in .paths
        {
            Memory.delete(p)
        }

        .paths.clear()
        .setBounds({}, {})
    }

    // Allocates, owns, and returns a new empty path.
    mtd newPath()->*LinePath
        where result from .paths
        where ends .paths
    {
        let ptr = Memory.new!{LinePath}()
        .paths.add(ptr)
        return ptr
    }

    // Flattens all paths at `quality` and recomputes combined bounds.
    //
    // `scale` is the number of device pixels one path unit covers when the result is drawn;
    // see [[Pixel.LinePath.flatten]].
    mtd flatten(quality: PaintQuality = .Normal, scale = 1.0_f32)
        where ends any LinePath.polygon.points
    {
        if .paths.isEmpty()
        {
            .setBounds({}, {})
            return
        }

        .minBounds = Vector2.Max
        .maxBounds = Vector2.Min
        for p in .paths
        {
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
        where ends any LinePath
    {
        for p in .paths
        {
            p.transform(transform)
        }

        .setBounds({}, {})
    }

    // Offsets every already-flattened polygon using its winding direction.
    mtd offset(value: f32)
        where ends any LinePath.polygon.points
    {
        if Math.isZeroEpsilon(value)
        {
            return
        }

        for p, i in .paths
        {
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
        where ends .paths
        where ends any LinePath.polygon.points
        where drops LinePath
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
            serial = .paths[i].serial

            var off: Clipper.Offset
            off.arcTolerance = toler * ClipperScaleCoords

            while i < .paths.count and .paths[i].serial == serial
            {
                .paths[i].polygon.addOffsetInputs(ref off, joinType)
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
        where ends .paths.elements
        where ends solved
        where ends solved.paths.elements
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
        for hole, holeIndex in solved.paths where not hole.polygon.isClockwise
        {
            var smallestArea = Swag.F64.Max
            for outer, outerIndex in solved.paths where outer.polygon.isClockwise
            {
                if not contourContainsContour(ref outer.polygon, ref hole.polygon)
                {
                    continue
                }

                let area = contourBoundsArea(ref outer.polygon)
                if area < smallestArea
                {
                    smallestArea = area
                    parentOuter[holeIndex] = outerIndex
                }
            }
        }

        for outer, outerIndex in solved.paths where outer.polygon.isClockwise
        {
            .paths.add(outer)
            for hole, index in solved.paths
                where not hole.polygon.isClockwise and
                      not claimed[index] and
                      parentOuter[index] == outerIndex
            {
                claimed[index] = true
                .paths.add(hole)
            }
        }

        // A hole no outer claims encloses nothing, and the fill would paint it as a shape
        // of its own. Dropping it is what keeps the result the region the rule defined.
        for path, index in solved.paths where not path.polygon.isClockwise and not claimed[index]
        {
            Memory.delete(path)
        }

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
        where ends .paths
        where ends any LinePath.polygon.points
        where drops LinePath
    {
        var newList: LinePathList
        newList.minBounds = Vector2.Max
        newList.maxBounds = Vector2.Min

        var serial = 0
        var i      = 0_u64
        while i < .paths.count
        {
            serial = .paths[i].serial

            var trf: Clipper.Transform
            while i < .paths.count and .paths[i].serial == serial
            {
                var path: Clipper.ClipperPath
                .paths[i].polygon.appendClipperPath(ref path)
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
        for path in .paths
        {
            minimum = Vector2.min(minimum, path.minBounds)
            maximum = Vector2.max(maximum, path.maxBounds)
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
        where ends .paths
        where ends any LinePath.polygon.points
        where drops LinePath
    {
        var trf: Clipper.Transform
        for p in .paths
        {
            var path: Clipper.ClipperPath
            p.polygon.appendClipperPath(ref path)
            trf.addPath(ref path, .Subject)
        }

        for p in clip.paths
        {
            var path: Clipper.ClipperPath
            p.polygon.appendClipperPath(ref path)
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

        let revisions = .fillCacheRevisions
        if count == 1
        {
            return not revisions and .fillCacheRevision == .paths[0].revision
        }

        if not revisions or .fillCacheRevision != count
        {
            return false
        }

        for p, i in .paths where revisions[i] != p.revision
        {
            return false
        }

        return true
    }

    private mtd storeFillCacheRevisions()
    {
        let count = .paths.count
        .fillCacheEmpty = count == 0
        if count < 2
        {
            .releaseFillCacheRevisions()
            .fillCacheRevision = count ? .paths[0].revision : 0
            return
        }

        if not .fillCacheRevisions or .fillCacheRevision != count
        {
            let previousBytes = .fillCacheRevisions ? .fillCacheRevision * #sizeof(u64) : 0
            .fillCacheRevisions = cast([*] u64, Memory.realloc(.fillCacheRevisions, count * #sizeof(u64), previousBytes, alignment: #alignof(u64)))
            .fillCacheRevision  = count
        }

        let revisions = .fillCacheRevisions
        for p, i in .paths
        {
            revisions[i] = p.revision
        }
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
                      (.paths[0].polygon.isSimple and returnsToStart(ref .paths[0].polygon.points)))
        }

        if not direct
        {
            let cache = Memory.new!{LinePathList}()
            deref cache = deref me
            cache.clean(rule)
            .fillCache = cache
        }

        .storeFillCacheRevisions()
        .fillCacheRule        = rule
        .fillCacheByDirection = byDirection
        .fillCacheValid       = true
        return .fillCache orelse me
    }
}
