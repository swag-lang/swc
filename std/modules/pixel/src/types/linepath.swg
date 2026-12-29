#global #[Swag.StrictSafety]

using Core, Core.Math

// Identifies the segment encoded by one [[Pixel.Element]].
public enum ElementType
{
    Line        // Straight segment ending at `position`.
    Arc         // Elliptical arc encoded by center, angle, and radius data.
    Bezier1     // Quadratic Bézier segment with one control point.
    Bezier2     // Cubic Bézier segment with two control points.
    Curve       // Smoothed curve point interpreted with neighboring elements.
}

// Stores one compact segment in a [[Pixel.LinePath]].
public struct Element
{
    public
    {
        type:     ElementType     // Segment representation.
        position: Vector2         // Endpoint, or center for an arc.
        p1:       Vector2         // First control point, or arc angle interval.
        p2:       Vector2         // Second control point, or arc radii.
    }
}

// Builds a mutable vector path from lines, arcs, and Bézier curves.
//
// A path begins with [[Pixel.LinePath.start]]. Segment methods update `endPoint`;
// [[Pixel.LinePath.close]] optionally joins the last point to the first. Flattened
// polygons and triangles are cached and invalidated by geometry changes.
//
// ## Example
//
// ```swag
// var path: LinePath
// path.start(12, 12)
// path.lineTo(84, 12)
// path.lineTo(48, 72)
// path.close()
// ```
public struct LinePath
{
    public readonly
    {
        elements:   Array!{Element}     // Ordered segments after the starting point.
        startPoint: Vector2             // First point in path-space pixels.
        endPoint:   Vector2             // Current last point in path-space pixels.
        isClosed:   bool                // Whether the path forms a closed contour.
    }

    // Flattening cache, rebuilt from the segments whenever the path or the quality changes.
    // Call 'flatten' and read the result through the accessors; the cache is not an input.

    internal
    {
        isDirty:           bool                // Whether cached flattened geometry is stale.
        serial:            s32                 // Group identifier used by path-list boolean operations.
        flattenTolerance:  f32                 // Tolerance used to build the current flattened cache, in path units.
        isPolyOnly:        bool                // Whether every segment is already polygonal.
        isFlatten:         bool                // Whether flattened geometry is available.
        hasPolygonMetrics: bool                // Whether the cached points have polygon metrics.
        revision:          u64                 // Advances whenever the flattened contour changes; keys derived caches.
        minBounds:         Vector2             // Minimum cached path bound.
        maxBounds:         Vector2             // Maximum cached path bound.
        endPosBuffer:      Vector2             // Reusable endpoint workspace for flattening.
        polygon:           Polygon             // Cached flattened contour.
        triangles:         Poly2Tri.Result     // Cached fill tessellation.

        // Outward direction of every tessellation vertex that came from a contour, and zero for
        // one the tessellator introduced. A fill insets its solid along these so its edge can be
        // placed by the antialiasing band rather than by the triangulation, and they are cached
        // beside the triangulation because they describe exactly its vertices.
        triangleOffsets:       Array!{Vector2}
        triangleInsetVertices: Array!{Vector2}
        triangleInsetScale:    f32 = -1

        // Outward direction of every point of the flattened contour, and the revision it was
        // derived from. See [[Pixel.LinePath.offsetDirections]].
        offsetDirs:         Array!{Vector2}
        offsetDirsRevision: u64
    }
}

// Source of contour revisions, shared by every path of the process.
//
// A revision identifies one state of one flattened contour, so a cache keyed by it can never
// read a stale entry: the counter only moves forward, and a rebuilt contour always takes a
// value no contour has carried before — a path cleared and rebuilt identically included.
private var g_ContourRevision: Swag.AtomicValue!{u64}

private func nextContourRevision()->u64 => g_ContourRevision.add(1) + 1

// Returns how much two corner radii sharing one side must shrink to fit inside it.
private func sideScale(side, first, second: f32)->f32
{
    let total = first + second
    if total <= 0 or side >= total
    {
        return 1
    }

    return Math.max(side, 0) / total
}

public impl LinePath
{
    // Returns roughly what this contour holds in memory, in bytes.
    //
    // The answer covers the segments the contour is described by and the geometry cached beside
    // them — the flattened points, the tessellation, and the outward directions of its vertices —
    // which is what makes a contour expensive once it has been drawn. It is an estimate: a
    // consumer bounding a cache of shapes needs the order of magnitude, not the allocator's exact
    // bookkeeping.
    mtd const memoryUsage()->u64
    {
        var result = cast(u64, #sizeof(LinePath))
        result += .elements.capacity * #sizeof(Element)
        result += .polygon.points.capacity * #sizeof(Vector2)
        result += .triangles.vertices.capacity * #sizeof(Vector2)
        result += .triangleOffsets.capacity * #sizeof(Vector2)
        result += .triangleInsetVertices.capacity * #sizeof(Vector2)
        result += .offsetDirs.capacity * #sizeof(Vector2)
        return result
    }

    // Releases cached tessellation when the path leaves scope.
    mtd opDrop()
        where ends .polygon.points
        where ends .triangleInsetVertices
        where ends .triangleOffsets
        where ends .triangles
    {
        .clearCache()
    }

    // Detaches cached tessellation after copying the path.
    mtd opPostCopy()
        where ends .triangleOffsets
        where ends .triangleInsetVertices
        where ends .triangles
    {
        .triangles.clear()
        .triangleOffsets.clear()
        .clearTriangleInsetCache()
    }

    // Releases all cached polygon and tessellation data.
    internal mtd clearCache()
        where ends .polygon.points
        where ends .triangleOffsets
        where ends .triangleInsetVertices
        where ends .triangles
    {
        .triangles.clear()
        .triangleOffsets.clear()
        .clearTriangleInsetCache()
        .polygon.clear()
        .hasPolygonMetrics = false
        .isFlatten         = false
        .isDirty           = true
        .revision          = nextContourRevision()
    }

    internal mtd clearTriangleInsetCache()
        where ends .triangleInsetVertices
    {
        .triangleInsetVertices.clear()
        .triangleInsetScale = -1
    }

    // Releases all path geometry and restores an empty value.
    mtd clear()
        where ends me
    {
        deref me = {}
    }

    // Clears the path and starts a new open contour at `(startX, startY)`.
    mtd start(startX, startY: f32)
        where ends .elements
    {
        .elements.clear()
        .isClosed   = false
        .isDirty    = true
        .isPolyOnly = false
        .serial     = 0
        .startPoint = Vector2{startX, startY}
        .endPoint   = .startPoint
    }

    // Builds an authored contour known to contain only straight segments. The points are
    // already flat, but winding and other polygon metrics can wait for the first paint.
    internal mtd startLinear(start: Vector2)
        where ends .elements
        where ends .polygon.points
        where ends .triangleInsetVertices
        where ends .triangleOffsets
        where ends .triangles
    {
        .clearCache()
        .start(start.x, start.y)
        .isPolyOnly   = true
        .isDirty      = false
        .isFlatten    = true
        .minBounds, .maxBounds = start
        .endPosBuffer = start
    }

    #[Swag.Inline]
    internal mtd appendLinear(point: Vector2)->bool
        where ends .polygon.points
    {
        if point.isEqualEpsilon(.endPoint)
        {
            return false
        }

        if .polygon.points.isEmpty()
        {
            .polygon.points.add(.startPoint)
        }

        .flattenLine(point)
        .endPoint = point
        return true
    }

    internal mtd closeLinear()->bool
        where ends .polygon.points
    {
        if .isClosed or .polygon.points.isEmpty()
        {
            return false
        }

        let added = (.endPoint - .startPoint).lengthSquared() >= 0.5 * 0.5 and .appendLinear(.startPoint)
        .isClosed = true
        return added
    }

    // Adds a straight segment from the current endpoint to `(x, y)`.
    //
    // Like every segment method, it adds nothing when `(x, y)` is the current endpoint.
    mtd lineTo(x, y: f32)
        where ends .elements
    {
        let newEndPoint = Vector2{x, y}
        if newEndPoint.isEqualEpsilon(.endPoint)
        {
            return
        }

        var elem: Element
        elem.type = .Line
        elem.position.set(x, y)
        .elements.add(elem)
        .endPoint = newEndPoint
        .isDirty  = true
    }

    // Adds a smoothed curve point at `(x, y)`.
    mtd curveTo(x, y: f32)
        where ends .elements
    {
        let newEndPoint = Vector2{x, y}
        if newEndPoint.isEqualEpsilon(.endPoint)
        {
            return
        }

        var elem: Element
        elem.type = .Curve
        elem.position.set(x, y)
        .elements.add(elem)
        .endPoint = newEndPoint
        .isDirty  = true
    }

    // Adds a quadratic Bézier ending at `(x, y)` with one control point.
    mtd bezierTo(x, y: f32, ctx, cty: f32)
        where ends .elements
    {
        let newEndPoint = Vector2{x, y}
        if newEndPoint.isEqualEpsilon(.endPoint)
        {
            return
        }

        var elem: Element
        elem.type = .Bezier1
        elem.position.set(x, y)
        elem.p1.set(ctx, cty)
        .elements.add(elem)
        .endPoint = newEndPoint
        .isDirty  = true
    }

    internal mtd reserveSegments(count: u64)
        where ends .elements
    {
        .elements.reserve(count)
    }

    // Adds a cubic Bézier ending at `(x, y)` with two control points.
    mtd bezierTo(x, y: f32, ct1x, ct1y: f32, ct2x, ct2y: f32)
        where ends .elements
    {
        let newEndPoint = Vector2{x, y}
        if newEndPoint.isEqualEpsilon(.endPoint)
        {
            return
        }

        var elem: Element
        elem.type = .Bezier2
        elem.position.set(x, y)
        elem.p1.set(ct1x, ct1y)
        elem.p2.set(ct2x, ct2y)
        .elements.add(elem)
        .endPoint = newEndPoint
        .isDirty  = true
    }

    // Adds an elliptical arc around `(centerX, centerY)` from `initAngle` to `maxAngle`.
    //
    // Angles run clockwise from the top of the ellipse. `maxAngle` is advanced by whole turns
    // until it is not below `initAngle`, so the arc always runs clockwise. The arc starts where
    // `initAngle` lands; flattening joins it to the current endpoint with a straight segment.
    mtd arcTo(centerX, centerY: f32, radiusX, radiusY: f32, initAngle, maxAngle: Math.Angle)
        where ends .elements
    {
        var ia = initAngle.radians
        while ia < 0
        {
            ia += Math.ConstF32.TwoPi
        }

        var ma = maxAngle.radians
        while ma < 0
        {
            ma += Math.ConstF32.TwoPi
        }

        while ma < ia
        {
            ma += Math.ConstF32.TwoPi
        }

        let newEndPoint = arcPoint({centerX, centerY}, {radiusX, radiusY}, ma)
        if newEndPoint.isEqualEpsilon(.endPoint)
        {
            return
        }

        var elem: Element
        elem.type = .Arc
        elem.position.set(centerX, centerY)

        elem.p1.x = ia
        elem.p1.y = ma

        elem.p2.x = radiusX
        elem.p2.y = radiusY
        .elements.add(elem)
        .isDirty = true

        .endPoint = newEndPoint
    }

    // Maps every point of the path through an affine transform, in place.
    //
    // Lines and Bézier segments map exactly. An arc does not survive an affine map — a rotation
    // or a skew turns it into an elliptical arc this representation cannot express — so an arc
    // is first rewritten as the cubic Bézier segments that trace it, and those are mapped. The
    // flattened geometry is discarded; the path flattens again the next time it is painted.
    //
    // ```swag
    // clip.transform(placement.inverse())
    // ```
    mtd transform(transform: Math.Transform2)
        where ends me
    {
        if .isPolyOnly
        {
            .startPoint = transform.transformPoint(.startPoint)
            .endPoint   = transform.transformPoint(.endPoint)
            for ref point in .polygon.points
            {
                deref point = transform.transformPoint(deref point)
            }

            .polygon.recompute()
            .triangles.clear()
            .triangleOffsets.clear()
            .clearTriangleInsetCache()
            .minBounds = .polygon.minBounds
            .maxBounds = .polygon.maxBounds
            .isDirty   = false
            .isFlatten = true
            .revision  = nextContourRevision()
            return
        }

        .rewriteArcsAsBeziers()
        .startPoint = transform.transformPoint(.startPoint)
        .endPoint   = transform.transformPoint(.endPoint)
        for ref elem in .elements
        {
            elem.position = transform.transformPoint(elem.position)
            switch #complete elem.type
            {
            case .Bezier1:
                elem.p1 = transform.transformPoint(elem.p1)

            case .Bezier2:
                elem.p1 = transform.transformPoint(elem.p1)
                elem.p2 = transform.transformPoint(elem.p2)

            case .Line, .Curve, .Arc:
                break
            }
        }

        .clearCache()
    }

    // Returns the rectangle enclosing every point that defines this path.
    //
    // A Bézier is contained by its control polygon and an arc by its centre and radii, so
    // this answers without flattening anything: it works on a path still being built, and
    // costs one pass over the segments. The result can be wider than the ink the path
    // finally lays down, and is never narrower — which is what makes it safe to reject
    // work against, and unsuitable for measuring a drawing.
    //
    // ```swag
    // if not path.controlBounds().intersects(dirtyRect)
    // {
    //     return
    // }
    // ```
    mtd const controlBounds()->Math.Rectangle
    {
        // Boolean operations adopt a polygon without rebuilding authored segments. Its
        // cached bounds enclose the geometry; the start point alone does not.
        if .isPolyOnly
        {
            return Math.Rectangle{.minBounds.x, .minBounds.y, .maxBounds.x - .minBounds.x, .maxBounds.y - .minBounds.y}
        }

        #[Swag.Inline]
        func extend(low, high: *Vector2, first, last: Vector2)
        {
            low.x  = Math.min(low.x, first.x)
            low.y  = Math.min(low.y, first.y)
            high.x = Math.max(high.x, last.x)
            high.y = Math.max(high.y, last.y)
        }

        var min = .startPoint
        var max = .startPoint

        for ref element in .elements
        {
            if element.type == .Arc
            {
                // An arc stores its centre, its angle interval, and its radii, so the
                // circle around the centre is the bound that holds for every interval.
                let radius = Vector2{Math.abs(element.p2.x), Math.abs(element.p2.y)}
                extend(ref min, ref max, element.position - radius, element.position + radius)
                continue
            }

            extend(ref min, ref max, element.position, element.position)
            if element.type == .Bezier1 or element.type == .Bezier2
            {
                extend(ref min, ref max, element.p1, element.p1)
            }

            if element.type == .Bezier2
            {
                extend(ref min, ref max, element.p2, element.p2)
            }
        }

        return Math.Rectangle{min.x, min.y, max.x - min.x, max.y - min.y}
    }

    // Closes the contour, joining the last point to the first when they differ.
    //
    // The closing segment is a curve when the last segment is one, and a line otherwise. An empty
    // or already closed path is left unchanged.
    mtd close()
        where ends .elements
    {
        if .isClosed or .elements.isEmpty()
        {
            return
        }

        let v = .endPoint - .startPoint
        if v.lengthSquared() >= 0.5 * 0.5
        {
            if .elements.backPtr().type == .Curve
            {
                .curveTo(.startPoint.x, .startPoint.y)
            }
            else
            {
                .lineTo(.startPoint.x, .startPoint.y)
            }
        }

        .isClosed = true
        .isDirty  = true
    }

    // Marks geometry produced by a trusted contour source as closed without
    // inserting an explicit closing segment.
    internal mtd assumeClosed()
    {
        .isClosed = true
        .isDirty  = true
    }

    // Records that the flattened contour was modified in place, so caches keyed on its
    // revision rebuild without the cost of a full recompute.
    internal mtd touchContour()
    {
        .revision = nextContourRevision()
    }

    // Returns the outward direction of every point of the flattened contour, at offset one.
    //
    // This is what [[Pixel.Polygon.fillOffsetDirections]] answers, kept against the revision of
    // the contour it describes. A fill reads it to place its antialiasing band and, when it
    // tessellates, to inset its solid — so a viewer painting a page it already painted resolved
    // a miter per contour point per frame, for geometry that had not moved. On a page of a few
    // thousand marks that was most of what a warm frame spent.
    internal mtd offsetDirections()->[..] const Vector2
        where ends .offsetDirs
    {
        if .offsetDirsRevision != .revision or .offsetDirs.count != .polygon.points.count
        {
            .polygon.fillOffsetDirections(ref .offsetDirs)
            .offsetDirsRevision = .revision
        }

        return .offsetDirs.toSlice()
    }

    // Adopts the already-populated polygon cache as the complete path geometry.
    internal mtd adoptGeneratedPolygon()
    {
        .isPolyOnly        = true
        .hasPolygonMetrics = true
        .assumeClosed()
        .isDirty   = false
        .isFlatten = true
        .revision  = nextContourRevision()
        .minBounds = .polygon.minBounds
        .maxBounds = .polygon.maxBounds

        if not .polygon.points.isEmpty()
        {
            .startPoint = deref .polygon.pointAt(0)
            .endPoint   = .startPoint
        }
    }

    // Replaces the path with a closed rectangle at exact coordinates.
    //
    // Unlike [[Pixel.LinePath.setRect]], nothing is snapped to the pixel grid: authored fractional
    // geometry, such as a parsed vector document, stays untouched.
    mtd setRectRaw(l, t, w, h: f32)
        where ends .elements
    {
        .setRectCornersRaw(l, t, l + w, t + h)
    }

    internal mtd setRectCornersRaw(l, t, r, b: f32)
        where ends .elements
    {
        .start(l, t)
        if not .elements.capacity and not Math.isEqualEpsilon(l, r) and not Math.isEqualEpsilon(t, b)
        {
            .elements.reserve(4)
        }

        .lineTo(r, t)
        .lineTo(r, b)
        .lineTo(l, b)
        .lineTo(l, t)
        .close()
    }

    // Replaces the path with a closed rectangle whose position and size are rounded to whole pixels.
    mtd setRect(left, top, width, height: f32)
        where ends .elements
    {
        let l = Math.round(left)
        let t = Math.round(top)
        let w = Math.round(width)
        let h = Math.round(height)

        .setRectRaw(l, t, w, h)
    }

    // Replaces the path with a closed rectangle with elliptical corners, at exact coordinates.
    //
    // Unlike [[Pixel.LinePath.setRoundRect]], nothing is snapped to the pixel grid; the radii are
    // clamped to half the dimensions, so a full radius produces a capsule.
    mtd setRoundRectRaw(l, t, w, h: f32, radiusX, radiusY: f32)
        where ends .elements
    {
        let r  = l + w
        let b  = t + h
        let rX = Math.clamp(radiusX, 0.0, w * 0.5)
        let rY = Math.clamp(radiusY, 0.0, h * 0.5)

        .start(l, t + rY)
        if not .elements.capacity and
           not Math.isEqualEpsilon(l + rX, l) and
           not Math.isEqualEpsilon(t + rY, t)
        {
            .elements.reserve(rX > 0 or rY > 0 ? 8 : 4)
        }

        .arcTo(l + rX, t + rY, rX, rY, 270_deg, 360_deg)
        .lineTo(r - rX, t)
        .arcTo(r - rX, t + rY, rX, rY, 0_deg, 90_deg)
        .lineTo(r, b - rY)
        .arcTo(r - rX, b - rY, rX, rY, 90_deg, 180_deg)
        .lineTo(l + rX, b)
        .arcTo(l + rX, b - rY, rX, rY, 180_deg, 270_deg)
        .close()
    }

    // Replaces the path with a closed rounded rectangle whose corners carry their own radius.
    //
    // The radii are given clockwise from the top left, as a style sheet writes them, and each
    // corner is a quarter circle. Two radii that together exceed the side they share would make
    // the corners overlap; all four are then scaled by one common factor, so the shape shrinks
    // evenly instead of one corner swallowing another.
    //
    // Nothing is snapped to the pixel grid; see [[Pixel.LinePath.setRoundRectRaw]].
    mtd setRoundRectRaw(l, t, w, h: f32, topLeft, topRight, bottomRight, bottomLeft: f32)
        where ends .elements
    {
        let r = l + w
        let b = t + h

        var tl = Math.max(topLeft, 0.0)
        var tr = Math.max(topRight, 0.0)
        var br = Math.max(bottomRight, 0.0)
        var bl = Math.max(bottomLeft, 0.0)

        var scale = 1.0_f32
        scale = Math.min(scale, sideScale(w, tl, tr))
        scale = Math.min(scale, sideScale(h, tr, br))
        scale = Math.min(scale, sideScale(w, bl, br))
        scale = Math.min(scale, sideScale(h, tl, bl))
        if scale < 1
        {
            tl *= scale
            tr *= scale
            br *= scale
            bl *= scale
        }

        .start(l, t + tl)
        if not .elements.capacity and
           not Math.isEqualEpsilon(l + w, l) and
           not Math.isEqualEpsilon(t + h, t)
        {
            .elements.reserve(tl > 0 or tr > 0 or br > 0 or bl > 0 ? 8 : 4)
        }

        .arcTo(l + tl, t + tl, tl, tl, 270_deg, 360_deg)
        .lineTo(r - tr, t)
        .arcTo(r - tr, t + tr, tr, tr, 0_deg, 90_deg)
        .lineTo(r, b - br)
        .arcTo(r - br, b - br, br, br, 90_deg, 180_deg)
        .lineTo(l + bl, b)
        .arcTo(l + bl, b - bl, bl, bl, 180_deg, 270_deg)
        .close()
    }

    // Replaces the path with a closed rectangle with elliptical corners, rounded to whole pixels.
    //
    // The position, size, and radii are rounded; see [[Pixel.LinePath.setRoundRectRaw]].
    mtd setRoundRect(left, top, width, height: f32, radiusX, radiusY: f32)
        where ends .elements
    {
        let l = Math.round(left)
        let t = Math.round(top)
        let w = Math.round(width)
        let h = Math.round(height)

        .setRoundRectRaw(l, t, w, h, Math.round(radiusX), Math.round(radiusY))
    }

    // Replaces the path with a closed ellipse at exact coordinates.
    //
    // Unlike [[Pixel.LinePath.setEllipse]], the center and radii are not snapped to the pixel grid.
    mtd setEllipseRaw(cX, cY: f32, rX, rY: f32)
        where ends .elements
    {
        .start(cX, cY - rY)
        if not .elements.capacity and
           not Math.isEqualEpsilon(cX + rX, cX) and
           not Math.isEqualEpsilon(cY + rY, cY)
        {
            .elements.reserve(4)
        }

        .arcTo(cX, cY, rX, rY, 0_deg, 90_deg)
        .arcTo(cX, cY, rX, rY, 90_deg, 180_deg)
        .arcTo(cX, cY, rX, rY, 180_deg, 270_deg)
        .arcTo(cX, cY, rX, rY, 270_deg, 360_deg)
        .close()
    }

    // Replaces the path with a closed ellipse snapped to the pixel grid.
    //
    // The center is rounded to whole pixels and the radii to half pixels.
    mtd setEllipse(centerX, centerY: f32, radiusX, radiusY: f32)
        where ends .elements
    {
        let cX = Math.round(centerX)
        let cY = Math.round(centerY)
        let rX = 0.5 * Math.round(radiusX * 2)
        let rY = 0.5 * Math.round(radiusY * 2)

        .setEllipseRaw(cX, cY, rX, rY)
    }

    // Replaces the path with a closed circle snapped to the pixel grid.
    //
    // The center is rounded to whole pixels and the radius to half pixels.
    mtd setCircle(centerX, centerY: f32, radius: f32)
        where ends .elements
    {
        let cX = Math.round(centerX)
        let cY = Math.round(centerY)
        let r  = 0.5 * Math.round(radius * 2)

        .setEllipseRaw(cX, cY, r, r)
    }

    // Replaces the path with an open circular arc from `startAngle` to `endAngle`.
    //
    // Angles run clockwise from the top of the circle. `endAngle` must be greater than
    // `startAngle`, and the span cannot exceed one turn; the start direction is normalized so
    // the span is preserved when it crosses zero. The center and radius are rounded to whole
    // pixels. The path is left unchanged when the two angles are equal.
    mtd setArc(centerX, centerY: f32, radius: f32, startAngle, endAngle: Math.Angle)
        where ends .elements
    {
        if isZeroEpsilon(endAngle.radians - startAngle.radians)
        {
            return
        }

        let angleSpan = endAngle.radians - startAngle.radians
        Swag.assert(angleSpan > 0 and angleSpan <= Math.ConstF32.TwoPi)

        let cX = Math.round(centerX)
        let cY = Math.round(centerY)
        let r  = Math.round(radius)

        var s        = startAngle.normalized().radians
        let arcEnd   = s + angleSpan
        var startPos = Math.Vector2{0, -r}
        startPos.rotateBy(Math.Angle.fromRadians(s))
        .start(cX + startPos.x, cY + startPos.y)

        while s < arcEnd
        {
            let quadrantEnd = (Math.floor(s / Math.ConstF32.PiBy2) + 1) * Math.ConstF32.PiBy2
            let m = Math.min(arcEnd, quadrantEnd)
            .arcTo(cX, cY, r, r, s, m)
            s = m
        }
    }

    // Flattens the path as needed and returns its mutable cached contour.
    //
    // Mutating the returned points changes only the cache. Call
    // [[Pixel.LinePath.recomputeFlattenedPolygon]] after geometric edits; a
    // later path edit may replace the contour completely.
    mtd flattenedPolygon(quality = PaintQuality.Normal)->*Polygon
        where ends .polygon.points
        where ends .triangleOffsets
        where ends .triangleInsetVertices
        where ends .triangles
    {
        .flatten(quality)
        return ref .polygon
    }

    // Refreshes bounds and polygon properties after editing the flattened contour.
    mtd recomputeFlattenedPolygon()
        where ends .triangleOffsets
        where ends .triangleInsetVertices
        where ends .triangles
    {
        .polygon.recompute()
        .hasPolygonMetrics = true
        .minBounds         = .polygon.minBounds
        .maxBounds         = .polygon.maxBounds
        .triangles.clear()
        .triangleOffsets.clear()
        .clearTriangleInsetCache()
        .revision = nextContourRevision()
    }

    // Flattens the segments of the path into its cached polygon.
    //
    // `scale` is the number of device pixels one path unit covers when the result is drawn:
    // the flattening tolerance is expressed in path units, so a curve zoomed by a transform
    // needs proportionally more segments to look as smooth on screen as it does at scale one.
    // The cache keeps the finest flattening produced so far, whichever combination of quality
    // and scale asked for it.
    mtd flatten(quality = PaintQuality.Normal, scale = 1.0_f32)
        where ends .polygon.points
        where ends .triangleOffsets
        where ends .triangleInsetVertices
        where ends .triangles
    {
        .flattenPoints(quality, scale)
        if not .hasPolygonMetrics and .polygon.points.count
        {
            .polygon.recompute()
            .hasPolygonMetrics = true
        }
    }

    // Reports whether the authored segments need a flattening tolerance.
    internal mtd const hasCurves()->bool
    {
        for element in .elements where element.type != .Line
        {
            return true
        }

        return false
    }

    // Builds the contour points without measuring properties needed only by triangulation.
    internal mtd flattenPoints(quality: PaintQuality, scale: f32)
        where ends .polygon.points
        where ends .triangleOffsets
        where ends .triangleInsetVertices
        where ends .triangles
    {
        // A path adopted from a polygon has no segments to flatten.
        if .isPolyOnly
        {
            return
        }

        let tolerance = getFlattenDistance(quality) / Math.max(scale, 1.0)
        if not .isDirty and .isFlatten and .flattenTolerance <= tolerance
        {
            return
        }

        // A path of straight segments answers every tolerance with the same points, so it
        // records one no later request can beat. Rebuilding it would produce that same contour
        // and, because the contour is what every derived cache is keyed on, throw away the
        // path's tessellation and its list's fill normalization for nothing — which is most of
        // what a viewer feels as a freeze on the first frame at a new zoom, since a page of
        // rules, boxes and tables is polygons all the way down.
        let curved = .hasCurves()

        .clearCache()
        .isDirty               = false
        .isFlatten             = true
        .flattenTolerance      = curved ? tolerance : 0
        .minBounds, .maxBounds = .startPoint

        if .elements.isEmpty()
        {
            return
        }

        // A straight path adds at most one flattened point per element. Reserve that exact
        // upper bound before appending so a large authored contour does not grow its point
        // buffer repeatedly during the first flatten.
        .polygon.points.reserve(.elements.count + 1)

        .endPosBuffer = .startPoint
        .polygon.points.add(.endPosBuffer)

        for elem, i in .elements
        {
            let pos = elem.position

            switch #complete elem.type
            {
            case .Line:    .flattenLine(pos)
            case .Bezier1: .flattenBezier(pos, elem.p1, tolerance)
            case .Bezier2: .flattenBezier(pos, elem.p1, elem.p2, tolerance)
            case .Curve:   .flattenCurve(pos, i, tolerance)
            case .Arc:     .flattenArc(pos, elem.p1, elem.p2, tolerance)
            }
        }
    }
}

impl LinePath
{
    func getFlattenDistance(quality: PaintQuality)->f32
    {
        var minDist = 0_f32
        switch quality
        {
        case .Draft:  minDist = 1
        case .Normal: minDist = 0.2
        case .High:   minDist = 0.05
        }

        return minDist
    }

    // Returns the point of an arc at `angle`, as [[Pixel.LinePath.arcTo]] parameterizes it.
    private func arcPoint(center, radii: Vector2, angle: f32)->Vector2
    {
        // Use the same rounded arc points when flattening and joining the contour.
        let radians = cast(f64, angle)
        let sine    = cast(f32, Math.sin(radians))
        let cosine  = cast(f32, Math.cos(radians))
        return {Math.mulAdd(sine, radii.x, center.x), Math.mulAdd(-cosine, radii.y, center.y)}
    }

    // Returns the direction an arc travels at `angle`, per radian.
    private func arcTangent(radii: Vector2, angle: f32)->Vector2 => Vector2{Math.cos(angle) * radii.x, Math.sin(angle) * radii.y}

    // Appends the cubic Bézier segments tracing one arc element, from the path's current point.
    //
    // A straight segment reaches the arc's first point when the current point is elsewhere, the
    // way flattening joins them. Each quarter turn or less then becomes one cubic whose control
    // points follow the tangents at its ends, which keeps the curve within a fraction of a
    // percent of the true arc.
    private func appendArcBeziers(target: *Array!{Element}, current: Vector2, arc: Element)
    {
        let center = arc.position
        let radii  = arc.p2
        let first  = arcPoint(center, radii, arc.p1.x)
        if not first.isEqualEpsilon(current)
        {
            var line: Element
            line.type     = .Line
            line.position = first
            target.add(line)
        }

        let span  = arc.p1.y - arc.p1.x
        let count = Math.max(1_u32, cast(u32, Math.ceil(Math.abs(span) / Math.ConstF32.PiBy2 - 0.0001)))
        let step  = span / cast(f32, count)
        let k     = 4.0 / 3.0 * Math.tan(step / 4)
        for i in count
        {
            let a0 = arc.p1.x + step * cast(f32, i)
            let a1 = a0 + step
            let p0 = arcPoint(center, radii, a0)
            let p3 = arcPoint(center, radii, a1)
            let t0 = arcTangent(radii, a0)
            let t1 = arcTangent(radii, a1)

            var cubic: Element
            cubic.type     = .Bezier2
            cubic.position = p3
            cubic.p1       = Vector2{p0.x + t0.x * k, p0.y + t0.y * k}
            cubic.p2       = Vector2{p3.x - t1.x * k, p3.y - t1.y * k}
            target.add(cubic)
        }
    }

    // Replaces every arc by the cubic Bézier segments that trace it, so that every segment
    // maps exactly under an affine transform.
    private mtd rewriteArcsAsBeziers()
    {
        var hasArc = false
        for elem in .elements where elem.type == .Arc
        {
            hasArc = true
            break
        }

        if not hasArc
        {
            return
        }

        var rewritten: Array!{Element}
        rewritten.reserve(.elements.count + 8)
        var current = .startPoint
        for elem in .elements
        {
            if elem.type == .Arc
            {
                appendArcBeziers(ref rewritten, current, deref elem)
            }
            else
            {
                rewritten.add(deref elem)
            }

            current = rewritten.back().position
        }

        .elements = #move rewritten
    }

    mtd flattenLine(pos: Vector2)
        where ends .polygon.points
    {
        // Curve subdivision and authored paths can land two consecutive samples on
        // the same spot; a coincident point draws nothing, breaks stroke joins, and
        // degenerates fill triangulation, so it is never emitted.
        if .polygon.points.count and
           Math.abs(pos.x - .endPosBuffer.x) < 0.0001 and
           Math.abs(pos.y - .endPosBuffer.y) < 0.0001
        {
            return
        }

        .minBounds.x = Math.min(.minBounds.x, pos.x)
        .minBounds.y = Math.min(.minBounds.y, pos.y)
        .maxBounds.x = Math.max(.maxBounds.x, pos.x)
        .maxBounds.y = Math.max(.maxBounds.y, pos.y)
        .polygon.add(pos)
        .endPosBuffer = pos
    }

    mtd flattenCurve(pos: Math.Vector2, i: u64, tolerance: f32)
        where ends .polygon.points
    {
        var p0, p1, p2, p3: Vector2
        let lastElem = .elements.count - 1

        if lastElem <= 1
        {
            .flattenLine(pos)
            return
        }

        if i == 0
        {
            p0 = .isClosed ? .elements[lastElem - 1].position : (.startPoint - pos) + .startPoint
            p1 = .startPoint
            p2 = pos
            p3 = .elements[i + 1].position
        }
        else if i < lastElem
        {
            p0 = i == 1 ? .startPoint : .elements[i - 2].position
            p1 = .elements[i - 1].position
            p2 = pos
            p3 = .elements[i + 1].position
        }
        else
        {
            p0 = .elements[i - 2].position
            p1 = .elements[i - 1].position
            p2 = pos
            p3 = .isClosed ? .elements[1].position : pos + (pos - p1)
        }

        const Alpha   = 0.5
        const Tension = 0.0

        let t01 = Math.pow(Vector2.distanceTo(p0, p1), Alpha)
        let t12 = Math.pow(Vector2.distanceTo(p1, p2), Alpha)
        let t23 = Math.pow(Vector2.distanceTo(p2, p3), Alpha)

        let m1 = (1.0 - Tension) * (p2 - p1 + t12 * ((p1 - p0) / t01 - (p2 - p0) / (t01 + t12)))
        let m2 = (1.0 - Tension) * (p2 - p1 + t12 * ((p3 - p2) / t23 - (p3 - p1) / (t12 + t23)))

        let sa = 2.0 * (p1 - p2) + m1 + m2
        let sb = -3.0 * (p1 - p2) - m1 - m1 - m2
        let sc = m1
        let sd = p1
        .flattenCurve(sa, sb, sc, sd, tolerance)
    }

    mtd flattenCurve(p0, p1, p2, p3: Vector2, tolerance: f32)
        where ends .polygon.points
    {
        let startPt = .endPosBuffer
        let endPt   = p0 + p1 + p2 + p3     // Point at t=1

        // Calculate optimal number of segments analytically
        let numSegments = calculateCubicPolynomialSegments(p0, p1, p2, p3, startPt, endPt, tolerance)

        if numSegments <= 1
        {
            // Curve is flat enough, just draw direct line
            .flattenLine(endPt)
            return
        }

        let stepSize = 1.0 / numSegments

        // Generate all points in one pass using optimized polynomial evaluation
        for i in 1 to numSegments
        {
            let t     = stepSize * i
            let point = Math.Curve.evaluatePolynomial(p0, p1, p2, p3, t)
            .flattenLine(point)
        }
    }

    // Calculate optimal number of segments for cubic polynomial
    func calculateCubicPolynomialSegments(p0, p1, p2, p3: Vector2, startPt, endPt: Vector2, tolerance: f32)->u32
    {
        // For cubic polynomials, we need to estimate maximum curvature
        // Sample a few points to get an approximation of maximum deviation
        var maxDeviation = 0.0

        // Sample at critical points: t = 0.25, 0.5, 0.75
        let samplePoints = [0.25, 0.5, 0.75]

        for t in samplePoints
        {
            let point     = Curve.evaluatePolynomial(p0, p1, p2, p3, t)
            let deviation = Geometry.distanceFromPointToLine(point, startPt, endPt)
            maxDeviation = Math.max(maxDeviation, deviation)
        }

        if maxDeviation < tolerance
        {
            return 1     // Curve is already flat enough
        }

        // Estimate segments needed based on maximum deviation
        // For cubic curves, use a conservative estimate
        let segments = Math.ceil(Math.sqrt(maxDeviation / tolerance) * 3.0)

        return cast(u32, Math.clamp(segments, 1, 1000))     // Reasonable bounds
    }

    ///////////////////////////////

    mtd flattenBezier(pos, p1: Vector2, tolerance: f32)
        where ends .polygon.points
    {
        let startPt = .endPosBuffer

        // Calculate optimal number of segments analytically
        let numSegments = calculateQuadraticBezierSegments(startPt, p1, pos, tolerance)

        if numSegments <= 1
        {
            // Curve is flat enough, just draw direct line
            .flattenLine(pos)
            return
        }

        let stepSize = 1.0 / numSegments

        // Generate all points in one pass using optimized quadratic Bézier evaluation
        for i in 1 to numSegments
        {
            let t     = stepSize * i
            let point = Math.Curve.evaluateBezier(startPt, pos, p1, t)
            .flattenLine(point)
        }
    }

    // Calculate optimal number of segments for quadratic Bézier
    func calculateQuadraticBezierSegments(p0, p1, p2: Vector2, tolerance: f32)->u32
    {
        // For quadratic Bézier, the maximum deviation occurs at the control point
        // Calculate distance from control point to chord line
        let deviation = Geometry.distanceFromPointToLine(p1, p0, p2)

        if deviation < tolerance
        {
            return 1
        }     // Curve is already flat enough

        // For quadratic curves, the relationship is more direct
        // Maximum error ≈ deviation / 8 per segment
        // So segments needed ≈ sqrt(8 * deviation / tolerance)
        let segments = Math.ceil(Math.sqrt(8.0 * deviation / tolerance))

        return cast(u32, Math.clamp(segments, 1, 1000))     // Reasonable bounds
    }

    ///////////////////////////////

    mtd flattenBezier(pos, p1, p2: Vector2, tolerance: f32)
        where ends .polygon.points
    {
        let startPt = .endPosBuffer

        // Calculate optimal number of segments analytically
        let numSegments = calculateBezierSegments(startPt, p1, p2, pos, tolerance)

        if numSegments <= 1
        {
            // Curve is flat enough, just draw direct line
            .flattenLine(pos)
            return
        }

        let stepSize = 1.0 / numSegments

        // Generate all points in one pass using optimized Bézier evaluation
        for i in 1 to numSegments
        {
            let t     = stepSize * i
            let point = Math.Curve.evaluateBezier(startPt, pos, p1, p2, t)
            .flattenLine(point)
        }
    }

    // Calculate optimal number of segments using curvature analysis
    func calculateBezierSegments(p0, p1, p2, p3: Vector2, tolerance: f32)->u32
    {
        // Calculate the maximum curvature using the control polygon method
        // This is much faster than iterative subdivision

        // The control points share a chord. Project both against its direction
        // before measuring their perpendicular offsets.
        let direction    = (p3 - p0).normalizedOrZero()
        let offset1      = p1 - p0
        let offset2      = p2 - p0
        let dev1         = (offset1 - direction * offset1.dot(direction)).length()
        let dev2         = (offset2 - direction * offset2.dot(direction)).length()
        let maxDeviation = Math.max(Math.max(0.0, dev1), dev2)

        if maxDeviation < tolerance
        {
            return 1     // Curve is already flat enough
        }

        // Use the flatness criterion: segments ≈ sqrt(maxDeviation / tolerance)
        let segments = Math.ceil(Math.sqrt(maxDeviation / tolerance) * 2.0)

        return cast(u32, Math.clamp(segments, 1, 1000))     // Reasonable bounds
    }

    ///////////////////////////////

    mtd flattenArc(pos, p1, p2: Vector2, tolerance: f32)
        where ends .polygon.points
    {
        let angleSpan = p1.y - p1.x
        let radius    = Math.max(Math.abs(p2.x), Math.abs(p2.y))     // Use the larger radius magnitude

        // `arcTo` joins the current point to the arc's start with a straight segment. Add that
        // point before sampling the arc; otherwise the first chord cuts directly to an interior
        // sample and skips the authored join.
        .flattenLine(arcPoint(pos, p2, p1.x))

        // Calculate required number of segments analytically
        let numSegments = calculateFlattenArcSegments(angleSpan, radius, tolerance)

        if numSegments <= 1
        {
            // Arc is small enough, just draw direct line to end
            .flattenLine(arcPoint(pos, p2, p1.y))
            return
        }

        let angleStep = angleSpan / numSegments

        // Generate all points in one pass
        for i in 1 to numSegments
        {
            let angle = Math.mulAdd(angleStep, cast(f32, i), p1.x)
            .flattenLine(arcPoint(pos, p2, angle))
        }
    }

    // Calculate optimal number of segments based on arc properties
    func calculateFlattenArcSegments(angleSpan: f32, radius: f32, tolerance: f32)->u32
    {
        if radius < 0.1
        {
            return 1
        }

        // Use the sagitta formula: segments = ceil(angle / (2 * acos(1 - tolerance/radius)))
        // This gives us the minimum segments needed to stay within tolerance
        var maxAnglePerSegment = 2.0 * Math.acos(1.0 - Math.min(tolerance / radius, 1.0))

        // Clamp to reasonable bounds
        maxAnglePerSegment = Math.max(maxAnglePerSegment, 0.01)     // Minimum angle
        maxAnglePerSegment = Math.min(maxAnglePerSegment, ConstF32.Pi / 4)     // Maximum angle (45°)

        let numSegments = Math.ceil(Math.abs(angleSpan) / maxAnglePerSegment)

        return cast(u32, Math.clamp(numSegments, 1, 1000))     // Reasonable bounds
    }
}
