// @LICENCE: BSL-1.0
// @ORIGIN: Clipper 6.4.2 by Angus Johnson, https://sourceforge.net/projects/polyclipping/
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#clipper

// This port exposes closed-path results. Open-path and PolyTree internals are retained for
// comparison with the reference, but no public operation enables them.

#global namespace Clipper
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core, Swag

const LoRange       = 0x3FFFFFFF
const HiRange       = 0x3FFFFFFFFFFFFFFF_s64
const Unassigned    = -1
const Skip          = -2
const HorizontalVal = -1.0e+40

public alias CInt         = s64     // Signed integer coordinate used by clipping operations.
public alias ClipperPath  = Array!{IntPoint}        // One closed contour, as a sequence of vertices.
public alias ClipperPaths = Array!{ClipperPath}     // The contours of a polygon, outlines and holes alike.

// Selects whether an input path belongs to the subject or clipping set.
public enum PolyType
{
    Subject     // Geometry being transformed.
    Clip        // Geometry used to clip the subject.
}

// Selects the Boolean operation applied to subject and clip paths.
public enum ClipType
{
    Intersection     // Keep regions present in both sets.
    Union            // Keep regions present in either set.
    Difference       // Remove clip regions from subject regions.
    Xor              // Keep regions present in exactly one set.
}

// Selects the winding rule used to determine polygon interiors.
public enum PolyFillType
{
    EvenOdd      // Toggle interior state at every edge crossing.
    NonZero      // Treat a nonzero winding count as interior.
    Positive     // Treat a positive winding count as interior.
    Negative     // Treat a negative winding count as interior.
}

// Defines optional initialization behavior for clipping transforms.
public enum InitOptions
{
    ReverseSolution   = 1     // Reverse output winding.
    StrictlySimple    = 2     // Split self-touching polygons into simple polygons.
    PreserveCollinear = 4     // Retain collinear vertices where possible.
}

// Selects how offset polygon corners are joined.
public enum JoinType
{
    Square     // Bevel the corner with a square join.
    Round      // Approximate the corner with an arc.
    Miter      // Extend edges to their intersection.
}

enum EdgeSide
{
    Left  = 1
    Right = 2
}

enum Direction
{
    RightToLeft
    LeftToRight
}

// Stores one integer clipping coordinate.
public struct IntPoint
{
    public
    {
        x: CInt     // Horizontal coordinate.
        y: CInt     // Vertical coordinate.
    }
}

struct IntRect
{
    left:   CInt
    top:    CInt
    right:  CInt
    bottom: CInt
}

// The edges, the output records and the output points are in three lists of the transform, and lead to each other by
// their numbers. A number is the place in the list plus one, so that zero is nothing, and a link that leads nowhere
// stops the program when it is followed.
alias EdgeId   = u32
alias RecordId = u32
alias PointId  = u32

struct IntersectNode
{
    edge1: EdgeId
    edge2: EdgeId
    pt:    IntPoint
}

struct LocalMinimum
{
    y:          CInt
    leftBound:  EdgeId
    rightBound: EdgeId
}

impl LocalMinimum
{
    mtd const opCompare(other: LocalMinimum)->s32 => other.y <=> .y
}

struct Edge
{
    bot:       IntPoint
    curr:      IntPoint
    top:       IntPoint
    dx:        f64
    polyType:  PolyType
    side:      EdgeSide
    windDelta: s32
    windCnt:   s32
    windCnt2:  s32
    outIdx:    s32
    next:      EdgeId
    prev:      EdgeId
    nextInLML: EdgeId
    nextInAEL: EdgeId
    prevInAEL: EdgeId
    nextInSEL: EdgeId
    prevInSEL: EdgeId
}

struct OutRec
{
    idx:       s32
    isHole:    bool
    isOpen:    bool
    firstLeft: RecordId
    pts:       PointId
    bottomPt:  PointId
}

struct OutPt
{
    idx:  s32
    pt:   IntPoint
    next: PointId
    prev: PointId
}

struct Join
{
    outPt1: PointId
    outPt2: PointId
    offPt:  IntPoint
}

// Performs integer polygon clipping and Boolean operations.
//
// Add subject and clip paths with `addPath`, then call `execute`. The structure
// is opaque because its edge graph and scanline state are implementation details.
//
// ## Example
//
// ```swag
// var subject: Clipper.ClipperPath
// subject.add({x: 0, y: 0})
// subject.add({x: 100, y: 0})
// subject.add({x: 100, y: 80})
// subject.add({x: 0, y: 80})
//
// var transform: Clipper.Transform
// transform.addPath(ref subject, .Subject)
// var solution: Clipper.ClipperPaths
// transform.execute(.Union, ref solution, .NonZero, .NonZero)
// ```
#[Swag.Opaque]
public struct Transform
{
    public
    {
        // Options of the operation, set before it runs.
        strictSimple:  bool     // Whether self-intersections are resolved strictly.
        reverseOutput: bool     // Whether output orientation is flipped.
    }

    // Sweep-line state of one clipping operation: the edge pool, the scanbeam schedule, and
    // the output records being stitched. Set the operation up through the methods and read
    // the outcome from the produced paths.

    private
    {
        useFullRange:      bool                             // Whether coordinates need the full integer range.
        preserveCollinear: bool                             // Whether collinear vertices survive the output.
        usingPolyTree:     bool                             // Whether the result is built as a hierarchy.
        edges:             Array!{Edge}                     // Edges of the input paths.
        minimaList:        Array!{LocalMinimum}             // Local minima, in scanbeam order.
        polyOuts:          Array!{RecordId}                 // Output records being stitched.
        joinList:          Array!{Join}                     // Pending joins between output points.
        ghostJoinList:     Array!{Join}                     // Joins deferred to a later scanbeam.
        intersectList:     Array!{IntersectNode}            // Intersections of the current scanbeam.
        scanBeamList:      Array!{CInt}                     // Scanbeam boundaries still to process.
        maximaList:        Array!{CInt}                     // Local maxima of the current scanbeam.
        clipFillType:      PolyFillType                     // Fill rule of the clip paths.
        subjFillType:      PolyFillType                     // Fill rule of the subject paths.
        clipType:          ClipType                         // Boolean operation being performed.
        currentLM:         u64                              // Index of the next local minimum to enter.
        activeEdges:       EdgeId                           // Active edge list of the current scanbeam.
        sortedEdges:       EdgeId                           // Sorted edge list used while resolving intersections.

        // Output records and points live exactly as long as one clipping operation: the sweep creates them, tidying the
        // result unlinks some of them, and the rest go together at the end, when the lists keep their storage.
        records: Array!{OutRec}
        points:  Array!{OutPt}
    }
}

impl Transform
{
    #[Swag.Inline]
    mtd edge(id: EdgeId)->*Edge
        where result from .edges => ref .edges[id - 1]

    #[Swag.Inline]
    mtd record(id: RecordId)->*OutRec
        where result from .records => ref .records[id - 1]

    #[Swag.Inline]
    mtd point(id: PointId)->*OutPt
        where result from .points => ref .points[id - 1]

    // Returns a zeroed output point.
    private mtd newOutPt()->PointId
        where ends .points
    {
        .points.add(OutPt{})
        return cast(PointId, .points.count)
    }

    // Returns a zeroed output record.
    private mtd newOutRec()->RecordId
        where ends .records
    {
        .records.add(OutRec{})
        return cast(RecordId, .records.count)
    }

    // Runs one boolean operation over the paths added so far and replaces `solution` with its contours.
    //
    // A sweep that cannot order the intersections of one scanbeam is abandoned and the solution
    // comes back empty, which is what the reference library reports as a failed operation. That
    // needs three or more edges meeting so closely that no adjacent pair remains, and nothing has
    // yet produced one; the alternative — finishing the sweep on a beam that was never applied —
    // would hand back geometry no caller could tell apart from a good result.
    public mtd execute(clipT: ClipType, solution: *ClipperPaths, subjFillT, clipFillT: PolyFillType)
        where ends solution
        where ends .points
        where ends .records
        where ends .intersectList
    {
        .subjFillType  = subjFillT
        .clipFillType  = clipFillT
        .clipType      = clipT
        .usingPolyTree = false

        solution.clear()
        if .executeInternal()
        {
            .buildResult(solution)
        }

        .disposeAllOutRecs()
    }

    // Adds one closed contour to the subject or to the clipping set.
    //
    // A contour left with fewer than three distinct corners, once repeated and collinear vertices are
    // dropped, encloses nothing and is ignored. The vertices are copied: `pg` can change afterwards.
    public mtd addPath(pg: *ClipperPath, polyType: PolyType)
        where ends .edges
        where ends .minimaList
    {
        var highI = cast(s64, pg.count) - 1
        if highI < 2
        {
            return
        }

        let pgBuf = pg.toSlice()
        while highI > 0 and (pgBuf[highI] == pgBuf[0])
        {
            highI -= 1
        }

        while highI > 0 and (pgBuf[highI] == pgBuf[highI - 1])
        {
            highI -= 1
        }

        if highI < 2
        {
            return
        }

        let first  = cast(EdgeId, .edges.count) + 1
        let last   = first + cast(EdgeId, highI)
        var isFlat = true
        .edges.resize(last)

        // 1. Basic (first) edge initialization ...
        .edge(first + 1).curr = pgBuf[1]
        .rangeTest(pgBuf[0])
        .rangeTest(pgBuf[highI])
        .initEdge(first, first + 1, last, pgBuf[0])
        .initEdge(last, first, last - 1, pgBuf[highI])
        for i in range(1_s64, highI).reversed()
        {
            let e = first + cast(EdgeId, i)
            .rangeTest(pgBuf[i])
            .initEdge(e, e + 1, e - 1, pgBuf[i])
        }

        var eStart = first

        // 2. Remove duplicate vertices, and (when closed) collinear edges ...
        var e:         EdgeId = eStart
        var eLoopStop: EdgeId = eStart
        for
        {
            let ec = e
            if .edge(ec).curr == .edge(.edge(ec).next).curr
            {
                if ec == .edge(ec).next
                {
                    break
                }

                if ec == eStart
                {
                    eStart = .edge(ec).next
                }

                e         = .removeEdge(ec)
                eLoopStop = e
                continue
            }

            if .edge(ec).prev == .edge(ec).next
            {
                break
            }

            if .slopesEqual(.edge(.edge(ec).prev).curr, .edge(ec).curr, .edge(.edge(ec).next).curr) and
               (not .preserveCollinear or not pt2IsBetweenPt1AndPt3(.edge(.edge(ec).prev).curr, .edge(ec).curr, .edge(.edge(ec).next).curr))
            {
                if ec == eStart
                {
                    eStart = .edge(ec).next
                }

                let er = .removeEdge(ec)
                e         = .edge(er).prev
                eLoopStop = e
                continue
            }

            e = .edge(ec).next
            if e == eLoopStop
            {
                break
            }
        }

        let eh = e
        if .edge(eh).prev == .edge(eh).next
        {
            return
        }

        // 3. Do second stage of edge initialization ...
        e = eStart
        for
        {
            let ec = e
            .initEdge2(ec, polyType)
            e = .edge(ec).next
            if isFlat and .edge(e).curr.y != .edge(eStart).curr.y
            {
                isFlat = false
            }

            if e == eStart
            {
                break
            }
        }

        // 4. Finally, add edge bounds to LocalMinima list ...
        if isFlat
        {
            return
        }

        let ef = e
        if .edge(.edge(ef).prev).bot == .edge(.edge(ef).prev).top
        {
            e = .edge(ef).next
        }

        var leftBoundIsForward: bool
        var eMin: EdgeId
        for
        {
            e = .findNextLocMin(e)
            if e == eMin
            {
                break
            }
            else if not eMin
            {
                eMin = e
            }

            var locMin: LocalMinimum
            locMin.y = .edge(e).bot.y
            if .edge(e).dx < .edge(.edge(e).prev).dx
            {
                locMin.leftBound   = .edge(e).prev
                locMin.rightBound  = e
                leftBoundIsForward = false
            }
            else
            {
                locMin.leftBound   = e
                locMin.rightBound  = .edge(e).prev
                leftBoundIsForward = true
            }

            let leftBound  = locMin.leftBound
            let rightBound = locMin.rightBound
            if .edge(leftBound).next == locMin.rightBound
            {
                .edge(leftBound).windDelta = -1
            }
            else
            {
                .edge(leftBound).windDelta = 1
            }

            .edge(rightBound).windDelta = -.edge(leftBound).windDelta

            e = .processBound(leftBound, leftBoundIsForward)
            if .edge(e).outIdx == Skip
            {
                e = .processBound(e, leftBoundIsForward)
            }

            var e2 = .processBound(rightBound, not leftBoundIsForward)
            if .edge(e2).outIdx == Skip
            {
                e2 = .processBound(e2, not leftBoundIsForward)
            }

            if .edge(leftBound).outIdx == Skip
            {
                locMin.leftBound = 0
            }
            else if .edge(rightBound).outIdx == Skip
            {
                locMin.rightBound = 0
            }

            .minimaList.add(locMin)
            if not leftBoundIsForward
            {
                e = e2
            }
        }
    }

    mtd initEdge(e, eNext, ePrev: EdgeId, pt: IntPoint)
    {
        .edge(e).next   = eNext
        .edge(e).prev   = ePrev
        .edge(e).curr   = pt
        .edge(e).outIdx = Unassigned
    }

    mtd initEdge2(e: EdgeId, pt: PolyType)
    {
        let next = .edge(e).next
        if .edge(e).curr.y >= .edge(next).curr.y
        {
            .edge(e).bot = .edge(e).curr
            .edge(e).top = .edge(next).curr
        }
        else
        {
            .edge(e).top = .edge(e).curr
            .edge(e).bot = .edge(next).curr
        }

        .setDx(e)
        .edge(e).polyType = pt
    }

    mtd setDx(e: EdgeId)
    {
        let dy = .edge(e).top.y - .edge(e).bot.y
        if dy == 0
        {
            .edge(e).dx = HorizontalVal
        }
        else
        {
            .edge(e).dx = cast(f64, (.edge(e).top.x - .edge(e).bot.x)) / dy
        }
    }

    mtd removeEdge(e: EdgeId)->EdgeId
    {
        let prev = .edge(e).prev
        let next = .edge(e).next
        .edge(prev).next = .edge(e).next
        .edge(next).prev = .edge(e).prev
        .edge(e).prev    = 0
        return next
    }

    mtd addJoin(op1, op2: PointId, offPt: IntPoint)
        where ends .joinList
    {
        .joinList.add({outPt1: op1, outPt2: op2, offPt})
    }

    mtd slopesEqual(e1: EdgeId, e2: EdgeId)->bool
    {
        if .useFullRange
        {
            let v1 = Math.Int128.mul(.edge(e1).top.y - .edge(e1).bot.y, .edge(e2).top.x - .edge(e2).bot.x)
            let v2 = Math.Int128.mul(.edge(e1).top.x - .edge(e1).bot.x, .edge(e2).top.y - .edge(e2).bot.y)
            return v1 == v2
        }

        return (.edge(e1).top.y - .edge(e1).bot.y) * (.edge(e2).top.x - .edge(e2).bot.x) == (.edge(e1).top.x - .edge(e1).bot.x) * (.edge(e2).top.y - .edge(e2).bot.y)
    }

    mtd slopesEqual(pt1, pt2, pt3: IntPoint)->bool
    {
        if .useFullRange
        {
            let v1 = Math.Int128.mul(pt1.y - pt2.y, pt2.x - pt3.x)
            let v2 = Math.Int128.mul(pt1.x - pt2.x, pt2.y - pt3.y)
            return v1 == v2
        }

        return (pt1.y - pt2.y) * (pt2.x - pt3.x) == (pt1.x - pt2.x) * (pt2.y - pt3.y)
    }

    mtd slopesEqual(pt1, pt2, pt3, pt4: IntPoint)->bool
    {
        if .useFullRange
        {
            let v1 = Math.Int128.mul(pt1.y - pt2.y, pt3.x - pt4.x)
            let v2 = Math.Int128.mul(pt1.x - pt2.x, pt3.y - pt4.y)
            return v1 == v2
        }

        return (pt1.y - pt2.y) * (pt3.x - pt4.x) == (pt1.x - pt2.x) * (pt3.y - pt4.y)
    }

    func pt2IsBetweenPt1AndPt3(pt1, pt2, pt3: IntPoint)->bool
    {
        if (pt1 == pt3) or (pt1 == pt2) or (pt3 == pt2)
        {
            return false
        }

        if pt1.x != pt3.x
        {
            return (pt2.x > pt1.x) == (pt2.x < pt3.x)
        }

        return (pt2.y > pt1.y) == (pt2.y < pt3.y)
    }

    mtd rangeTest(pt: IntPoint)
    {
        if pt.x > LoRange or pt.y > LoRange or -pt.x > LoRange or -pt.y > LoRange
        {
            .useFullRange = true
            if pt.x > HiRange or pt.y > HiRange or -pt.x > HiRange or -pt.y > HiRange
            {
                Swag.assert(false, "Coordinate outside allowed range")
            }
        }
    }

    #[Swag.Inline]
    mtd isHorizontal(e: EdgeId)->bool => .edge(e).dx == HorizontalVal

    #[Swag.Inline]
    mtd reverseHorizontal(e: EdgeId)
    {
        swap(ref .edge(e).top.x, ref .edge(e).bot.x)
    }

    mtd findNextLocMin(edge: EdgeId)->EdgeId
    {
        var e = edge
        for
        {
            while .edge(e).bot != .edge(.edge(e).prev).bot or .edge(e).curr == .edge(e).top
            {
                e = .edge(e).next
            }

            if not .isHorizontal(e) and not .isHorizontal(.edge(e).prev)
            {
                break
            }

            while .isHorizontal(.edge(e).prev)
            {
                e = .edge(e).prev
            }

            let e2 = e
            while .isHorizontal(e)
            {
                e = .edge(e).next
            }

            if .edge(e).top.y == .edge(.edge(e).prev).bot.y
            {
                continue
            }

            if .edge(.edge(e2).prev).bot.x < .edge(e).bot.x
            {
                e = e2
            }

            break
        }

        return e
    }

    mtd processBound(edge: EdgeId, nextIsForward: bool)->EdgeId
        where ends .minimaList
    {
        var e      = edge
        var result = e

        if .edge(e).outIdx == Skip
        {
            if nextIsForward
            {
                while .edge(e).top.y == .edge(.edge(e).next).bot.y
                {
                    e = .edge(e).next
                }

                while e != result and .isHorizontal(e)
                {
                    e = .edge(e).prev
                }
            }
            else
            {
                while .edge(e).top.y == .edge(.edge(e).prev).bot.y
                {
                    e = .edge(e).prev
                }

                while e != result and .isHorizontal(e)
                {
                    e = .edge(e).next
                }
            }

            if e == result
            {
                if nextIsForward
                {
                    result = .edge(e).next
                }
                else
                {
                    result = .edge(e).prev
                }
            }
            else
            {
                if nextIsForward
                {
                    e = .edge(result).next
                }
                else
                {
                    e = .edge(result).prev
                }

                let locMin = LocalMinimum{y: .edge(e).bot.y, rightBound: e}
                .edge(e).windDelta = 0
                result      = .processBound(e, nextIsForward)
                .minimaList.add(locMin)
            }

            return result
        }

        var eStart: EdgeId
        if .isHorizontal(e)
        {
            if nextIsForward
            {
                eStart = .edge(e).prev
            }
            else
            {
                eStart = .edge(e).next
            }

            if .isHorizontal(eStart)
            {
                if .edge(eStart).bot.x != .edge(e).bot.x and .edge(eStart).top.x != .edge(e).bot.x
                {
                    .reverseHorizontal(e)
                }
            }
            else if .edge(eStart).bot.x != .edge(e).bot.x
            {
                .reverseHorizontal(e)
            }
        }

        eStart = e
        if nextIsForward
        {
            while .edge(result).top.y == .edge(.edge(result).next).bot.y and .edge(.edge(result).next).outIdx != Skip
            {
                result = .edge(result).next
            }

            if .isHorizontal(result) and .edge(.edge(result).next).outIdx != Skip
            {
                var horz = result
                while .isHorizontal(.edge(horz).prev)
                {
                    horz = .edge(horz).prev
                }

                if .edge(.edge(horz).prev).top.x > .edge(.edge(result).next).top.x
                {
                    result = .edge(horz).prev
                }
            }

            while e != result
            {
                .edge(e).nextInLML = .edge(e).next
                if .isHorizontal(e) and e != eStart and .edge(e).bot.x != .edge(.edge(e).prev).top.x
                {
                    .reverseHorizontal(e)
                }

                e = .edge(e).next
            }

            if .isHorizontal(e) and e != eStart and .edge(e).bot.x != .edge(.edge(e).prev).top.x
            {
                .reverseHorizontal(e)
            }

            result = .edge(result).next
        }
        else
        {
            while .edge(result).top.y == .edge(.edge(result).prev).bot.y and .edge(.edge(result).prev).outIdx != Skip
            {
                result = .edge(result).prev
            }

            if .isHorizontal(result) and .edge(.edge(result).prev).outIdx != Skip
            {
                var horz = result
                while .isHorizontal(.edge(horz).next)
                {
                    horz = .edge(horz).next
                }

                if .edge(.edge(horz).next).top.x == .edge(.edge(result).prev).top.x or .edge(.edge(horz).next).top.x > .edge(.edge(result).prev).top.x
                {
                    result = .edge(horz).next
                }
            }

            while e != result
            {
                .edge(e).nextInLML = .edge(e).prev
                if .isHorizontal(e) and e != eStart and .edge(e).bot.x != .edge(.edge(e).next).top.x
                {
                    .reverseHorizontal(e)
                }

                e = .edge(e).prev
            }

            if .isHorizontal(e) and e != eStart and .edge(e).bot.x != .edge(.edge(e).next).top.x
            {
                .reverseHorizontal(e)
            }

            result = .edge(result).prev
        }

        return result
    }

    mtd popScanbeam(res: *CInt)->bool
    {
        if not .scanBeamList.count
        {
            return false
        }

        let y = .scanBeamList.popBack()
        deref res = y
        while .scanBeamList.count and y == .scanBeamList.back()
        {
            .scanBeamList.removeBack()
        }

        return true
    }

    mtd insertScanbeam(y: CInt)
        where ends .scanBeamList
    {
        // Keep scanBeamList sorted ascending via a binary-search insertion so it stays
        // a simple max-stack for popScanbeam(). The previous code re-sorted the whole
        // list on every insert; with one insert per edge/local-minima that made the
        // Vatti sweep O(n^2 log n) and dominated offset/clean of dense contours (a glyph
        // border offset of ~1600 points spent >100 ms here).
        var lo = 0_u64
        var hi = .scanBeamList.count
        while lo < hi
        {
            let mid = lo + ((hi - lo) >> 1)
            if .scanBeamList[mid] < y
            {
                lo = mid + 1
            }
            else
            {
                hi = mid
            }
        }

        // Skip duplicates (popScanbeam also collapses equal Ys).
        if lo < .scanBeamList.count and .scanBeamList[lo] == y
        {
            return
        }

        .scanBeamList.insertAt(lo, y)
    }

    mtd reset()
        where ends .scanBeamList
    {
        .currentLM = 0
        if .currentLM == .minimaList.count
        {
            return
        }

        .minimaList.sort()

        .scanBeamList.clear()
        for i in .minimaList.count
        {
            let lm = .minimaList[i]
            .insertScanbeam(lm.y)
            if lm.leftBound
            {
                let e = .edge(lm.leftBound)
                e.curr   = e.bot
                e.side   = .Left
                e.outIdx = Unassigned
            }

            if lm.rightBound
            {
                let e = .edge(lm.rightBound)
                e.curr   = e.bot
                e.side   = .Right
                e.outIdx = Unassigned
            }
        }

        .activeEdges = 0
        .currentLM   = 0
    }

    #[Swag.Inline]
    mtd localMinimaPending()->bool => .currentLM != .minimaList.count

    mtd deleteFromSEL(e: EdgeId)
    {
        let selPrev = .edge(e).prevInSEL
        let selNext = .edge(e).nextInSEL
        if not selPrev and not selNext and e != .sortedEdges
        {
            return
        }

        if selPrev
        {
            .edge(selPrev).nextInSEL = selNext
        }
        else
        {
            .sortedEdges = selNext
        }

        if selNext
        {
            .edge(selNext).prevInSEL = selPrev
        }

        .edge(e).nextInSEL, .edge(e).prevInSEL = 0
    }

    mtd popEdgeFromSEL(edge: *EdgeId)->bool
    {
        if not .sortedEdges
        {
            return false
        }

        deref edge = .sortedEdges
        .deleteFromSEL(.sortedEdges)
        return true
    }

    mtd processHorizontals()
        where ends .points
        where ends .records
    {
        var horzEdge: EdgeId
        while .popEdgeFromSEL(ref horzEdge)
        {
            .processHorizontal(horzEdge)
        }
    }

    mtd getHorzDirection(horzEdge: EdgeId, dir: *Direction, left, right: *CInt)
    {
        if .edge(horzEdge).bot.x < .edge(horzEdge).top.x
        {
            deref left  = .edge(horzEdge).bot.x
            deref right = .edge(horzEdge).top.x
            deref dir   = .LeftToRight
        }
        else
        {
            deref left  = .edge(horzEdge).top.x
            deref right = .edge(horzEdge).bot.x
            deref dir   = .RightToLeft
        }
    }

    mtd getMaximaPair(e: EdgeId)->EdgeId
    {
        let next = .edge(e).next
        let prev = .edge(e).prev
        if (.edge(next).top == .edge(e).top) and not .edge(next).nextInLML
        {
            return .edge(e).next
        }
        else if (.edge(prev).top == .edge(e).top) and not .edge(prev).nextInLML
        {
            return .edge(e).prev
        }

        return 0
    }

    mtd getNextInAEL(e: EdgeId, dir: Direction)->EdgeId => dir == .LeftToRight ? .edge(e).nextInAEL : .edge(e).prevInAEL

    mtd getLastOutPt(e: EdgeId)->PointId
    {
        let outRec = .polyOuts[.edge(e).outIdx]
        if .edge(e).side == .Left
        {
            return .record(outRec).pts
        }
        else
        {
            return .point(.record(outRec).pts).prev
        }
    }

    mtd addGhostJoin(op: PointId, offPt: IntPoint)
        where ends .ghostJoinList
    {
        .ghostJoinList.add({outPt1: op, outPt2: 0, offPt})
    }

    mtd processHorizontal(hE: EdgeId)
        where ends .points
        where ends .records
    {
        var horzEdge: EdgeId = hE

        var dir: Direction
        var horzLeft, horzRight: CInt

        let isOpen = (.edge(horzEdge).windDelta == 0)
        .getHorzDirection(horzEdge, ref dir, ref horzLeft, ref horzRight)

        var eLastHorz: EdgeId = hE
        while .edge(eLastHorz).nextInLML and .isHorizontal(.edge(eLastHorz).nextInLML)
        {
            eLastHorz = .edge(eLastHorz).nextInLML
        }

        var eMaxPair: EdgeId
        if not .edge(eLastHorz).nextInLML
        {
            eMaxPair = .getMaximaPair(eLastHorz)
        }

        var maxIt, maxRit: u64
        if not .maximaList.isEmpty()
        {
            if dir == .LeftToRight
            {
                maxIt = 0
                while maxIt != .maximaList.count and .maximaList[maxIt] <= .edge(horzEdge).bot.x
                {
                    maxIt += 1
                }

                if maxIt != .maximaList.count and .maximaList[maxIt] >= .edge(eLastHorz).top.x
                {
                    maxIt = .maximaList.count
                }
            }
            else
            {
                maxRit = .maximaList.count - #wrap 1
                while maxRit != Swag.U64.Max and .maximaList[maxRit] > .edge(horzEdge).bot.x
                {
                    maxRit = maxRit - #wrap 1
                }

                if maxRit != Swag.U64.Max and .maximaList[maxRit] <= .edge(eLastHorz).top.x
                {
                    maxRit = Swag.U64.Max
                }
            }
        }

        var op1: PointId
        for
        {
            let isLastHorz = (horzEdge == eLastHorz)
            var e = .getNextInAEL(horzEdge, dir)
            while e
            {
                if not .maximaList.isEmpty()
                {
                    if dir == .LeftToRight
                    {
                        while maxIt != .maximaList.count and .maximaList[maxIt] < .edge(e).curr.x
                        {
                            if .edge(horzEdge).outIdx >= 0 and not isOpen
                            {
                                .addOutPt(horzEdge, IntPoint{.maximaList[maxIt], .edge(horzEdge).bot.y})
                            }

                            maxIt += 1
                        }
                    }
                    else
                    {
                        while maxRit != Swag.U64.Max and .maximaList[maxRit] > .edge(e).curr.x
                        {
                            if .edge(horzEdge).outIdx >= 0 and not isOpen
                            {
                                .addOutPt(horzEdge, IntPoint{.maximaList[maxRit], .edge(horzEdge).bot.y})
                            }

                            maxRit = maxRit - #wrap 1
                        }
                    }
                }

                if (dir == .LeftToRight and .edge(e).curr.x > horzRight) or (dir == .RightToLeft and .edge(e).curr.x < horzLeft)
                {
                    break
                }

                if .edge(e).curr.x == .edge(horzEdge).top.x and .edge(horzEdge).nextInLML and .edge(e).dx < .edge(.edge(horzEdge).nextInLML).dx
                {
                    break
                }

                if .edge(horzEdge).outIdx >= 0 and not isOpen
                {
                    op1 = .addOutPt(horzEdge, .edge(e).curr)
                    var eNextHorz = .sortedEdges
                    while eNextHorz
                    {
                        if .edge(eNextHorz).outIdx >= 0 and
                           horzSegmentsOverlap(.edge(horzEdge).bot.x, .edge(horzEdge).top.x, .edge(eNextHorz).bot.x, .edge(eNextHorz).top.x)
                        {
                            let op2 = .getLastOutPt(eNextHorz)
                            .addJoin(op2, op1, .edge(eNextHorz).top)
                        }

                        eNextHorz = .edge(eNextHorz).nextInSEL
                    }

                    .addGhostJoin(op1, .edge(horzEdge).bot)
                }

                if e == eMaxPair and isLastHorz and eMaxPair
                {
                    if .edge(horzEdge).outIdx >= 0
                    {
                        .addLocalMaxPoly(horzEdge, eMaxPair, .edge(horzEdge).top)
                    }

                    .deleteFromAEL(horzEdge)
                    .deleteFromAEL(eMaxPair)
                    return
                }

                if dir == .LeftToRight
                {
                    let pt = IntPoint{.edge(e).curr.x, .edge(horzEdge).curr.y}
                    .intersectEdges(horzEdge, e, pt)
                }
                else
                {
                    let pt = IntPoint{.edge(e).curr.x, .edge(horzEdge).curr.y}
                    .intersectEdges(e, horzEdge, pt)
                }

                let eNext = .getNextInAEL(e, dir)
                .swapPositionsInAEL(horzEdge, e)
                e = eNext
            }

            if not .edge(horzEdge).nextInLML or not .isHorizontal(.edge(horzEdge).nextInLML)
            {
                break
            }

            horzEdge = .updateEdgeIntoAEL(horzEdge)
            if .edge(horzEdge).outIdx >= 0
            {
                .addOutPt(horzEdge, .edge(horzEdge).bot)
            }

            .getHorzDirection(horzEdge, ref dir, ref horzLeft, ref horzRight)
        }

        if .edge(horzEdge).outIdx >= 0 and not op1
        {
            op1 = .getLastOutPt(horzEdge)
            var eNextHorz = .sortedEdges
            while eNextHorz
            {
                if .edge(eNextHorz).outIdx >= 0 and
                   horzSegmentsOverlap(.edge(horzEdge).bot.x, .edge(horzEdge).top.x, .edge(eNextHorz).bot.x, .edge(eNextHorz).top.x)
                {
                    let op2 = .getLastOutPt(eNextHorz)
                    .addJoin(op2, op1, .edge(eNextHorz).top)
                }

                eNextHorz = .edge(eNextHorz).nextInSEL
            }

            .addGhostJoin(op1, .edge(horzEdge).top)
        }

        if .edge(horzEdge).nextInLML
        {
            if .edge(horzEdge).outIdx >= 0
            {
                op1      = .addOutPt(horzEdge, .edge(horzEdge).top)
                horzEdge = .updateEdgeIntoAEL(horzEdge)
                if .edge(horzEdge).windDelta == 0
                {
                    return
                }

                let ePrev = .edge(horzEdge).prevInAEL
                let eNext = .edge(horzEdge).nextInAEL
                if ePrev and
                   .edge(ePrev).curr.x == .edge(horzEdge).bot.x and
                   .edge(ePrev).curr.y == .edge(horzEdge).bot.y and
                   .edge(ePrev).windDelta != 0 and
                   .edge(ePrev).outIdx >= 0 and
                   .edge(ePrev).curr.y > .edge(ePrev).top.y and
                   .slopesEqual(horzEdge, ePrev)
                {
                    let op2 = .addOutPt(ePrev, .edge(horzEdge).bot)
                    .addJoin(op1, op2, .edge(horzEdge).top)
                }
                else if eNext and
                        .edge(eNext).curr.x == .edge(horzEdge).bot.x and
                        .edge(eNext).curr.y == .edge(horzEdge).bot.y and
                        .edge(eNext).windDelta != 0 and
                        .edge(eNext).outIdx >= 0 and
                        .edge(eNext).curr.y > .edge(eNext).top.y and
                        .slopesEqual(horzEdge, eNext)
                {
                    let op2 = .addOutPt(eNext, .edge(horzEdge).bot)
                    .addJoin(op1, op2, .edge(horzEdge).top)
                }
            }
            else
            {
                horzEdge = .updateEdgeIntoAEL(horzEdge)
            }
        }
        else
        {
            if .edge(horzEdge).outIdx >= 0
            {
                .addOutPt(horzEdge, .edge(horzEdge).top)
            }

            .deleteFromAEL(horzEdge)
        }
    }

    mtd updateEdgeIntoAEL(e: EdgeId)->EdgeId
        where ends .scanBeamList
    {
        let eNew = .edge(e).nextInLML
        .edge(eNew).outIdx = .edge(e).outIdx
        let aelPrev = .edge(e).prevInAEL
        let aelNext = .edge(e).nextInAEL
        if aelPrev
        {
            .edge(aelPrev).nextInAEL = .edge(e).nextInLML
        }
        else
        {
            .activeEdges = .edge(e).nextInLML
        }

        if aelNext
        {
            .edge(aelNext).prevInAEL = .edge(e).nextInLML
        }

        .edge(eNew).side      = .edge(e).side
        .edge(eNew).windDelta = .edge(e).windDelta
        .edge(eNew).windCnt   = .edge(e).windCnt
        .edge(eNew).windCnt2  = .edge(e).windCnt2
        .edge(eNew).curr      = .edge(eNew).bot
        .edge(eNew).prevInAEL = aelPrev
        .edge(eNew).nextInAEL = aelNext
        if not .isHorizontal(eNew)
        {
            .insertScanbeam(.edge(eNew).top.y)
        }

        return eNew
    }

    mtd swapPositionsInAEL(edge1, edge2: EdgeId)
    {
        if .edge(edge1).nextInAEL == .edge(edge1).prevInAEL or .edge(edge2).nextInAEL == .edge(edge2).prevInAEL
        {
            return
        }

        if .edge(edge1).nextInAEL == edge2
        {
            let next = .edge(edge2).nextInAEL
            if next
            {
                .edge(next).prevInAEL = edge1
            }

            let prev = .edge(edge1).prevInAEL
            if prev
            {
                .edge(prev).nextInAEL = edge2
            }

            .edge(edge2).prevInAEL = prev
            .edge(edge2).nextInAEL = edge1
            .edge(edge1).prevInAEL = edge2
            .edge(edge1).nextInAEL = next
        }
        else if .edge(edge2).nextInAEL == edge1
        {
            let next = .edge(edge1).nextInAEL
            if next
            {
                .edge(next).prevInAEL = edge2
            }

            let prev = .edge(edge2).prevInAEL
            if prev
            {
                .edge(prev).nextInAEL = edge1
            }

            .edge(edge1).prevInAEL = prev
            .edge(edge1).nextInAEL = edge2
            .edge(edge2).prevInAEL = edge1
            .edge(edge2).nextInAEL = next
        }
        else
        {
            let next = .edge(edge1).nextInAEL
            let prev = .edge(edge1).prevInAEL
            .edge(edge1).nextInAEL = .edge(edge2).nextInAEL
            if .edge(edge1).nextInAEL
            {
                .edge(.edge(edge1).nextInAEL).prevInAEL = edge1
            }

            .edge(edge1).prevInAEL = .edge(edge2).prevInAEL
            if .edge(edge1).prevInAEL
            {
                .edge(.edge(edge1).prevInAEL).nextInAEL = edge1
            }

            .edge(edge2).nextInAEL = next
            if .edge(edge2).nextInAEL
            {
                .edge(.edge(edge2).nextInAEL).prevInAEL = edge2
            }

            .edge(edge2).prevInAEL = prev
            if .edge(edge2).prevInAEL
            {
                .edge(.edge(edge2).prevInAEL).nextInAEL = edge2
            }
        }

        if not .edge(edge1).prevInAEL
        {
            .activeEdges = edge1
        }
        else if not .edge(edge2).prevInAEL
        {
            .activeEdges = edge2
        }
    }

    mtd deleteFromAEL(e: EdgeId)
    {
        let aelPrev = .edge(e).prevInAEL
        let aelNext = .edge(e).nextInAEL
        if not aelPrev and not aelNext and e != .activeEdges
        {
            return
        }

        if aelPrev
        {
            .edge(aelPrev).nextInAEL = aelNext
        }
        else
        {
            .activeEdges = aelNext
        }

        if aelNext
        {
            .edge(aelNext).prevInAEL = aelPrev
        }

        .edge(e).nextInAEL = 0
        .edge(e).prevInAEL = 0
    }

    mtd clearJoins()
    {
        .joinList.clear()
    }

    mtd clearGhostJoins()
    {
        .ghostJoinList.clear()
    }

    // Sweeps the scanbeams and stitches the output records. Reports whether every scanbeam was
    // applied; nothing having to be swept at all is not a failure.
    mtd executeInternal()->bool
        where ends .records
        where ends .points
        where ends .intersectList
    {
        .reset()
        .maximaList.clear()
        .sortedEdges = 0

        var succeeded = true
        var botY, topY: CInt
        if not .popScanbeam(ref botY)
        {
            return succeeded
        }

        .insertLocalMinimaIntoAEL(botY)
        while .popScanbeam(ref topY) or .localMinimaPending()
        {
            .processHorizontals()
            .clearGhostJoins()
            if not .processIntersections(topY)
            {
                succeeded = false
                break
            }

            .processEdgesAtTopOfScanbeam(topY)
            botY = topY
            .insertLocalMinimaIntoAEL(botY)
        }

        if succeeded
        {
            // Fix orientations
            for i in .polyOuts.count
            {
                let outRec = .polyOuts[i]
                if not .record(outRec).pts or .record(outRec).isOpen
                {
                    continue
                }

                if (.record(outRec).isHole != .reverseOutput) == (.area(.record(outRec).pts) > 0)
                {
                    .reversePolyPtLinks(.record(outRec).pts)
                }
            }

            if .joinList.count
            {
                .joinCommonEdges()
            }

            for i in .polyOuts.count
            {
                let outRec = .polyOuts[i]
                if not .record(outRec).pts
                {
                    continue
                }

                if .record(outRec).isOpen
                {
                    .fixupOutPolyline(outRec)
                }
                else
                {
                    .fixupOutPolygon(outRec)
                }
            }

            if .strictSimple
            {
                .doSimplePolygons()
            }
        }

        .clearJoins()
        .clearGhostJoins()
        return succeeded
    }

    mtd doSimplePolygons()
        where ends .records
        where ends .polyOuts
    {
        var outrecIndex = 0_u64
        while outrecIndex < .polyOuts.count
        {
            let outrec = .polyOuts[outrecIndex]
            defer outrecIndex += 1

            var op = .record(outrec).pts
            if not op or .record(outrec).isOpen
            {
                continue
            }

            var opn: PointId = op
            for
            {
                var op2 = .point(opn).next
                while op2 != .record(outrec).pts
                {
                    if .point(opn).pt == .point(op2).pt and .point(op2).next != opn and .point(op2).prev != opn
                    {
                        let op3 = .point(opn).prev
                        let op4 = .point(op2).prev
                        .point(opn).prev = op4
                        .point(op4).next = opn
                        .point(op2).prev = op3
                        .point(op3).next = op2

                        .record(outrec).pts = opn
                        let outrec2 = .createOutRec()
                        .record(outrec2).pts = op2
                        .updateOutPtIdxs(outrec2)
                        if .poly2ContainsPoly1(.record(outrec2).pts, .record(outrec).pts)
                        {
                            .record(outrec2).isHole    = not .record(outrec).isHole
                            .record(outrec2).firstLeft = outrec
                            if .usingPolyTree
                            {
                                .fixupFirstLefts2(outrec2, outrec)
                            }
                        }
                        else if .poly2ContainsPoly1(.record(outrec).pts, .record(outrec2).pts)
                        {
                            .record(outrec2).isHole    = .record(outrec).isHole
                            .record(outrec).isHole     = not .record(outrec2).isHole
                            .record(outrec2).firstLeft = .record(outrec).firstLeft
                            .record(outrec).firstLeft  = outrec2
                            if .usingPolyTree
                            {
                                .fixupFirstLefts2(outrec, outrec2)
                            }
                        }
                        else
                        {
                            .record(outrec2).isHole    = .record(outrec).isHole
                            .record(outrec2).firstLeft = .record(outrec).firstLeft
                            if .usingPolyTree
                            {
                                .fixupFirstLefts1(outrec, outrec2)
                            }
                        }

                        op2 = opn
                    }

                    op2 = .point(op2).next
                }

                opn = .point(opn).next
                if opn == .record(outrec).pts
                {
                    break
                }
            }
        }
    }

    mtd fixupOutPolyline(outrec: RecordId)
    {
        var pp     = .record(outrec).pts
        var lastpp = .point(pp).prev
        while pp != lastpp
        {
            pp = .point(pp).next
            if .point(pp).pt == .point(.point(pp).prev).pt
            {
                if pp == lastpp
                {
                    lastpp = .point(pp).prev
                }

                let tmppp = .point(pp).prev
                .point(tmppp).next = .point(pp).next
                .point(.point(pp).next).prev = tmppp
                pp         = tmppp
            }
        }

        if pp == .point(pp).prev
        {
            .record(outrec).pts = 0
        }
    }

    mtd fixupOutPolygon(outrec: RecordId)
    {
        .record(outrec).bottomPt = 0
        var pp = .record(outrec).pts
        let preserveCol = .preserveCollinear or .strictSimple

        var lastOK: PointId
        for
        {
            if .point(pp).prev == pp or .point(pp).prev == .point(pp).next
            {
                .record(outrec).pts = 0
                return
            }

            let ppPrev = .point(pp).prev
            let ppNext = .point(pp).next
            if (.point(pp).pt == .point(ppNext).pt) or
               (.point(pp).pt == .point(ppPrev).pt) or
               (.slopesEqual(.point(ppPrev).pt, .point(pp).pt, .point(ppNext).pt) and
                (not preserveCol or not pt2IsBetweenPt1AndPt3(.point(ppPrev).pt, .point(pp).pt, .point(ppNext).pt)))
            {
                lastOK      = 0
                .point(ppPrev).next = .point(pp).next
                .point(ppNext).prev = .point(pp).prev
                pp          = ppPrev
            }
            else if pp == lastOK
            {
                break
            }
            else
            {
                if not lastOK
                {
                    lastOK = pp
                }

                pp = ppNext
            }
        }

        .record(outrec).pts = pp
    }

    mtd getOutRec(idx: s32)->RecordId
    {
        var outrec = .polyOuts[idx]
        while outrec != .polyOuts[.record(outrec).idx]
        {
            outrec = .polyOuts[.record(outrec).idx]
        }

        return outrec
    }

    mtd joinPoints(j: *Join, outRec1, outRec2: RecordId)->bool
        where ends .points
    {
        var op1 = j.outPt1
        var op2 = j.outPt2

        let isHorizontal = (.point(op1).pt.y == j.offPt.y)

        var op1b, op2b: PointId
        if isHorizontal and (j.offPt == .point(op1).pt) and (j.offPt == .point(op2).pt)
        {
            if outRec1 != outRec2
            {
                return false
            }

            op1b = .point(op1).next
            while op1b != op1 and (.point(op1b).pt == j.offPt)
            {
                op1b = .point(op1b).next
            }

            let reverse1 = (.point(op1b).pt.y > j.offPt.y)
            op2b = .point(op2).next
            while op2b != op2 and (.point(op2b).pt == j.offPt)
            {
                op2b = .point(op2b).next
            }

            let reverse2 = (.point(op2b).pt.y > j.offPt.y)
            if reverse1 == reverse2
            {
                return false
            }

            if reverse1
            {
                op1b      = .dupOutPt(op1, false)
                op2b      = .dupOutPt(op2, true)
                .point(op1).prev  = op2
                .point(op2).next  = op1
                .point(op1b).next = op2b
                .point(op2b).prev = op1b
                j.outPt1  = op1
                j.outPt2  = op1b
                return true
            }

            op1b      = .dupOutPt(op1, true)
            op2b      = .dupOutPt(op2, false)
            .point(op1).next  = op2
            .point(op2).prev  = op1
            .point(op1b).prev = op2b
            .point(op2b).next = op1b
            j.outPt1  = op1
            j.outPt2  = op1b
            return true
        }

        if isHorizontal
        {
            op1b = op1
            while .point(.point(op1).prev).pt.y == .point(op1).pt.y and .point(op1).prev != op1b and .point(op1).prev != op2
            {
                op1 = .point(op1).prev
            }

            while .point(.point(op1b).next).pt.y == .point(op1b).pt.y and .point(op1b).next != op1 and .point(op1b).next != op2
            {
                op1b = .point(op1b).next
            }

            if .point(op1b).next == op1 or .point(op1b).next == op2
            {
                return false
            }

            op2b = op2
            while .point(.point(op2).prev).pt.y == .point(op2).pt.y and .point(op2).prev != op2b and .point(op2).prev != op1b
            {
                op2 = .point(op2).prev
            }

            while .point(.point(op2b).next).pt.y == .point(op2b).pt.y and .point(op2b).next != op2 and .point(op2b).next != op1
            {
                op2b = .point(op2b).next
            }

            if .point(op2b).next == op2 or .point(op2b).next == op1
            {
                return false
            }

            var left, right: CInt
            if not getOverlap(.point(op1).pt.x, .point(op1b).pt.x, .point(op2).pt.x, .point(op2b).pt.x, ref left, ref right)
            {
                return false
            }

            var pt: IntPoint
            var discardLeftSide: bool
            if .point(op1).pt.x >= left and .point(op1).pt.x <= right
            {
                pt = .point(op1).pt
                discardLeftSide = (.point(op1).pt.x > .point(op1b).pt.x)
            }
            else if .point(op2).pt.x >= left and .point(op2).pt.x <= right
            {
                pt = .point(op2).pt
                discardLeftSide = (.point(op2).pt.x > .point(op2b).pt.x)
            }
            else if .point(op1b).pt.x >= left and .point(op1b).pt.x <= right
            {
                pt = .point(op1b).pt
                discardLeftSide = .point(op1b).pt.x > .point(op1).pt.x
            }
            else
            {
                pt = .point(op2b).pt
                discardLeftSide = (.point(op2b).pt.x > .point(op2).pt.x)
            }

            j.outPt1 = op1
            j.outPt2 = op2
            return .joinHorz(op1, op1b, op2, op2b, pt, discardLeftSide)
        }

        op1b = .point(op1).next
        while (.point(op1b).pt == .point(op1).pt) and (op1b != op1)
        {
            op1b = .point(op1b).next
        }

        let reverse1 = ((.point(op1b).pt.y > .point(op1).pt.y) or not .slopesEqual(.point(op1).pt, .point(op1b).pt, j.offPt))
        if reverse1
        {
            op1b = .point(op1).prev
            while (.point(op1b).pt == .point(op1).pt) and (op1b != op1)
            {
                op1b = .point(op1b).prev
            }

            if (.point(op1b).pt.y > .point(op1).pt.y) or not .slopesEqual(.point(op1).pt, .point(op1b).pt, j.offPt)
            {
                return false
            }
        }

        op2b = .point(op2).next
        while (.point(op2b).pt == .point(op2).pt) and (op2b != op2)
        {
            op2b = .point(op2b).next
        }

        let reverse2 = ((.point(op2b).pt.y > .point(op2).pt.y) or not .slopesEqual(.point(op2).pt, .point(op2b).pt, j.offPt))
        if reverse2
        {
            op2b = .point(op2).prev
            while (.point(op2b).pt == .point(op2).pt) and (op2b != op2)
            {
                op2b = .point(op2b).prev
            }

            if (.point(op2b).pt.y > .point(op2).pt.y) or not .slopesEqual(.point(op2).pt, .point(op2b).pt, j.offPt)
            {
                return false
            }
        }

        if (op1b == op1) or
           (op2b == op2) or
           (op1b == op2b) or
           ((outRec1 == outRec2) and (reverse1 == reverse2))
        {
            return false
        }

        if reverse1
        {
            op1b      = .dupOutPt(op1, false)
            op2b      = .dupOutPt(op2, true)
            .point(op1).prev  = op2
            .point(op2).next  = op1
            .point(op1b).next = op2b
            .point(op2b).prev = op1b
            j.outPt1  = op1
            j.outPt2  = op1b
            return true
        }

        op1b      = .dupOutPt(op1, true)
        op2b      = .dupOutPt(op2, false)
        .point(op1).next  = op2
        .point(op2).prev  = op1
        .point(op1b).prev = op2b
        .point(op2b).next = op1b
        j.outPt1  = op1
        j.outPt2  = op1b
        return true
    }

    mtd joinHorz(op1P, op1bP, op2P, op2bP: PointId, pt: IntPoint, discardLeft: bool)->bool
        where ends .points
    {
        var op1  = op1P
        var op1b = op1bP
        var op2  = op2P
        var op2b = op2bP

        let dir1 = .point(op1).pt.x > .point(op1b).pt.x ? Direction.RightToLeft : Direction.LeftToRight
        let dir2 = .point(op2).pt.x > .point(op2b).pt.x ? Direction.RightToLeft : Direction.LeftToRight
        if dir1 == dir2
        {
            return false
        }

        if dir1 == .LeftToRight
        {
            while .point(.point(op1).next).pt.x <= pt.x and
                  .point(.point(op1).next).pt.x >= .point(op1).pt.x and
                  .point(.point(op1).next).pt.y == pt.y
            {
                op1 = .point(op1).next
            }

            if discardLeft and (.point(op1).pt.x != pt.x)
            {
                op1 = .point(op1).next
            }

            op1b = .dupOutPt(op1, not discardLeft)
            if .point(op1b).pt != pt
            {
                op1    = op1b
                .point(op1).pt = pt
                op1b   = .dupOutPt(op1, not discardLeft)
            }
        }
        else
        {
            while .point(.point(op1).next).pt.x >= pt.x and
                  .point(.point(op1).next).pt.x <= .point(op1).pt.x and
                  .point(.point(op1).next).pt.y == pt.y
            {
                op1 = .point(op1).next
            }

            if not discardLeft and (.point(op1).pt.x != pt.x)
            {
                op1 = .point(op1).next
            }

            op1b = .dupOutPt(op1, discardLeft)
            if .point(op1b).pt != pt
            {
                op1    = op1b
                .point(op1).pt = pt
                op1b   = .dupOutPt(op1, discardLeft)
            }
        }

        if dir2 == .LeftToRight
        {
            while .point(.point(op2).next).pt.x <= pt.x and
                  .point(.point(op2).next).pt.x >= .point(op2).pt.x and
                  .point(.point(op2).next).pt.y == pt.y
            {
                op2 = .point(op2).next
            }

            if discardLeft and (.point(op2).pt.x != pt.x)
            {
                op2 = .point(op2).next
            }

            op2b = .dupOutPt(op2, not discardLeft)
            if .point(op2b).pt != pt
            {
                op2    = op2b
                .point(op2).pt = pt
                op2b   = .dupOutPt(op2, not discardLeft)
            }
        }
        else
        {
            while .point(.point(op2).next).pt.x >= pt.x and
                  .point(.point(op2).next).pt.x <= .point(op2).pt.x and
                  .point(.point(op2).next).pt.y == pt.y
            {
                op2 = .point(op2).next
            }

            if not discardLeft and (.point(op2).pt.x != pt.x)
            {
                op2 = .point(op2).next
            }

            op2b = .dupOutPt(op2, discardLeft)
            if .point(op2b).pt != pt
            {
                op2    = op2b
                .point(op2).pt = pt
                op2b   = .dupOutPt(op2, discardLeft)
            }
        }

        // Each duplicate was inserted on the side the discarded half sits on, so the pair that
        // closes the join is the pair on that side. When the direction and the discarded side
        // agree — a left-to-right run discarding its left, or a right-to-left run discarding its
        // right — the duplicates lead the originals and the join runs backwards through them;
        // otherwise it runs forwards. Stitching the other pair links a point's successor to a node
        // that names someone else as its predecessor: the ring stops being a ring, and tidying it
        // afterwards never ends.
        if (dir1 == .LeftToRight) == discardLeft
        {
            .point(op1).prev  = op2
            .point(op2).next  = op1
            .point(op1b).next = op2b
            .point(op2b).prev = op1b
        }
        else
        {
            .point(op1).next  = op2
            .point(op2).prev  = op1
            .point(op1b).prev = op2b
            .point(op2b).next = op1b
        }

        return true
    }

    func getOverlap(a1, a2, b1, b2: CInt, left, right: *CInt)->bool
    {
        if a1 < a2
        {
            if b1 < b2
            {
                deref left  = Math.max(a1, b1)
                deref right = Math.min(a2, b2)
            }
            else
            {
                deref left  = Math.max(a1, b2)
                deref right = Math.min(a2, b1)
            }
        }
        else
        {
            if b1 < b2
            {
                deref left  = Math.max(a2, b1)
                deref right = Math.min(a1, b2)
            }
            else
            {
                deref left  = Math.max(a2, b2)
                deref right = Math.min(a1, b1)
            }
        }

        return deref left < deref right
    }

    mtd dupOutPt(outPt: PointId, insertAfter: bool)->PointId
        where ends .points
    {
        let result = .newOutPt()
        .point(result).pt  = .point(outPt).pt
        .point(result).idx = .point(outPt).idx
        if insertAfter
        {
            let oldNext = .point(outPt).next
            .point(result).next  = .point(outPt).next
            .point(result).prev  = outPt
            .point(oldNext).prev = result
            .point(outPt).next   = result
        }
        else
        {
            let oldPrev = .point(outPt).prev
            .point(result).prev  = .point(outPt).prev
            .point(result).next  = outPt
            .point(oldPrev).next = result
            .point(outPt).prev   = result
        }

        return result
    }

    mtd updateOutPtIdxs(outrec: RecordId)
    {
        var op = .record(outrec).pts
        for
        {
            .point(op).idx = .record(outrec).idx
            op     = .point(op).prev
            if op == .record(outrec).pts
            {
                break
            }
        }
    }

    mtd pointInPolygon(pt: IntPoint, outPoints: PointId)->s32
    {
        var op      = outPoints
        var result  = 0
        let startOp = op
        for
        {
            let opNext = .point(op).next
            if .point(opNext).pt.y == pt.y
            {
                if (.point(opNext).pt.x == pt.x) or (.point(op).pt.y == pt.y and ((.point(opNext).pt.x > pt.x) == (.point(op).pt.x < pt.x)))
                {
                    return -1
                }
            }

            if (.point(op).pt.y < pt.y) != (.point(opNext).pt.y < pt.y)
            {
                if .point(op).pt.x >= pt.x
                {
                    if .point(opNext).pt.x > pt.x
                    {
                        result = 1 - result
                    }
                    else
                    {
                        let d = cast(f64, (.point(op).pt.x - pt.x)) * (.point(opNext).pt.y - pt.y) - cast(f64, (.point(opNext).pt.x - pt.x)) * (.point(op).pt.y - pt.y)
                        if d == 0
                        {
                            return -1
                        }

                        if (d > 0) == (.point(opNext).pt.y > .point(op).pt.y)
                        {
                            result = 1 - result
                        }
                    }
                }
                else
                {
                    if .point(opNext).pt.x > pt.x
                    {
                        let d = cast(f64, (.point(op).pt.x - pt.x)) * (.point(opNext).pt.y - pt.y) - cast(f64, (.point(opNext).pt.x - pt.x)) * (.point(op).pt.y - pt.y)
                        if d == 0
                        {
                            return -1
                        }

                        if (d > 0) == (.point(opNext).pt.y > .point(op).pt.y)
                        {
                            result = 1 - result
                        }
                    }
                }
            }

            op = opNext
            if startOp == op
            {
                break
            }
        }

        return result
    }

    mtd poly2ContainsPoly1(outPt1, outPt2: PointId)->bool
    {
        var op = outPt1
        for
        {
            let res = .pointInPolygon(.point(op).pt, outPt2)
            if res >= 0
            {
                return res > 0
            }

            op = .point(op).next
            if op == outPt1
            {
                break
            }
        }

        return true
    }

    mtd parseFirstLeft(fl: RecordId)->RecordId
    {
        var firstLeft: RecordId = fl
        while firstLeft and not .record(firstLeft).pts
        {
            firstLeft = .record(firstLeft).firstLeft
        }

        return firstLeft
    }

    mtd fixupFirstLefts2(innerOutRec, outerOutRec: RecordId)
    {
        let orfl = .record(outerOutRec).firstLeft
        for i in .polyOuts.count
        {
            let outRec = .polyOuts[i]
            if not .record(outRec).pts or outRec == outerOutRec or outRec == innerOutRec
            {
                continue
            }

            let firstLeft = .parseFirstLeft(.record(outRec).firstLeft)
            if firstLeft != orfl and firstLeft != innerOutRec and firstLeft != outerOutRec
            {
                continue
            }

            if .poly2ContainsPoly1(.record(outRec).pts, .record(innerOutRec).pts)
            {
                .record(outRec).firstLeft = innerOutRec
            }
            else if .poly2ContainsPoly1(.record(outRec).pts, .record(outerOutRec).pts)
            {
                .record(outRec).firstLeft = outerOutRec
            }
            else if .record(outRec).firstLeft == innerOutRec or .record(outRec).firstLeft == outerOutRec
            {
                .record(outRec).firstLeft = orfl
            }
        }
    }

    mtd fixupFirstLefts1(oldOutRec, newOutRec: RecordId)
    {
        for i in .polyOuts.count
        {
            let outRec    = .polyOuts[i]
            let firstLeft = .parseFirstLeft(.record(outRec).firstLeft)
            if .record(outRec).pts and firstLeft == oldOutRec
            {
                if .poly2ContainsPoly1(.record(outRec).pts, .record(newOutRec).pts)
                {
                    .record(outRec).firstLeft = newOutRec
                }
            }
        }
    }

    mtd fixupFirstLefts3(oldOutRec, newOutRec: RecordId)
    {
        for i in .polyOuts.count
        {
            let outRec    = .polyOuts[i]
            let firstLeft = .parseFirstLeft(.record(outRec).firstLeft)
            if .record(outRec).pts and firstLeft == oldOutRec
            {
                .record(outRec).firstLeft = newOutRec
            }
        }
    }

    mtd joinCommonEdges()
        where ends .records
        where ends .points
    {
        for i in .joinList.count
        {
            var jn      = .joinList[i]
            let outRec1 = .getOutRec(.point(jn.outPt1).idx)
            var outRec2 = .getOutRec(.point(jn.outPt2).idx)

            if not .record(outRec1).pts or not .record(outRec2).pts
            {
                continue
            }

            if .record(outRec1).isOpen or .record(outRec2).isOpen
            {
                continue
            }

            var holeStateRec = outRec1
            if outRec1 != outRec2
            {
                if .outRec1RightOfOutRec2(outRec1, outRec2)
                {
                    holeStateRec = outRec2
                }
                else if .outRec1RightOfOutRec2(outRec2, outRec1)
                {
                    holeStateRec = outRec1
                }
                else
                {
                    holeStateRec = .getLowermostRec(outRec1, outRec2)
                }
            }

            if not .joinPoints(ref jn, outRec1, outRec2)
            {
                continue
            }

            if outRec1 == outRec2
            {
                .record(outRec1).pts      = jn.outPt1
                .record(outRec1).bottomPt = 0
                outRec2          = .createOutRec()
                .record(outRec2).pts      = jn.outPt2
                .updateOutPtIdxs(outRec2)

                if .poly2ContainsPoly1(.record(outRec2).pts, .record(outRec1).pts)
                {
                    .record(outRec2).isHole    = not .record(outRec1).isHole
                    .record(outRec2).firstLeft = outRec1
                    if .usingPolyTree
                    {
                        .fixupFirstLefts2(outRec2, outRec1)
                    }

                    if (.record(outRec2).isHole != .reverseOutput) == (.area(.record(outRec2).pts) > 0)
                    {
                        .reversePolyPtLinks(.record(outRec2).pts)
                    }
                }
                else if .poly2ContainsPoly1(.record(outRec1).pts, .record(outRec2).pts)
                {
                    .record(outRec2).isHole    = .record(outRec1).isHole
                    .record(outRec1).isHole    = not .record(outRec2).isHole
                    .record(outRec2).firstLeft = .record(outRec1).firstLeft
                    .record(outRec1).firstLeft = outRec2
                    if .usingPolyTree
                    {
                        .fixupFirstLefts2(outRec1, outRec2)
                    }

                    if (.record(outRec1).isHole != .reverseOutput) == (.area(.record(outRec1).pts) > 0)
                    {
                        .reversePolyPtLinks(.record(outRec1).pts)
                    }
                }
                else
                {
                    .record(outRec2).isHole    = .record(outRec1).isHole
                    .record(outRec2).firstLeft = .record(outRec1).firstLeft
                    if .usingPolyTree
                    {
                        .fixupFirstLefts1(outRec1, outRec2)
                    }
                }
            }
            else
            {
                .record(outRec2).pts      = 0
                .record(outRec2).bottomPt = 0
                .record(outRec2).idx      = .record(outRec1).idx

                .record(outRec1).isHole = .record(holeStateRec).isHole
                if holeStateRec == outRec2
                {
                    .record(outRec1).firstLeft = .record(outRec2).firstLeft
                }

                .record(outRec2).firstLeft = outRec1

                if .usingPolyTree
                {
                    .fixupFirstLefts3(outRec2, outRec1)
                }
            }
        }
    }

    #[Swag.Inline]
    mtd isMaxima(e: EdgeId, y: CInt)->bool => .edge(e).top.y == y and not .edge(e).nextInLML

    mtd getMaximaPairEx(e: EdgeId)->EdgeId
    {
        let result = .getMaximaPair(e)
        if result and
           (.edge(result).outIdx == Skip or
            (.edge(result).nextInAEL == .edge(result).prevInAEL and not .isHorizontal(result)))
        {
            return 0
        }

        return result
    }

    #[Swag.Inline]
    mtd isIntermediate(e: EdgeId, y: CInt)->bool => .edge(e).top.y == y and .edge(e).nextInLML

    mtd doMaxima(e: EdgeId)
        where ends .points
        where ends .records
    {
        let eMaxPair = .getMaximaPairEx(e)
        if not eMaxPair
        {
            if .edge(e).outIdx >= 0
            {
                .addOutPt(e, .edge(e).top)
            }

            .deleteFromAEL(e)
            return
        }

        var eNext = .edge(e).nextInAEL
        while eNext and eNext != eMaxPair
        {
            .intersectEdges(e, eNext, .edge(e).top)
            .swapPositionsInAEL(e, eNext)
            eNext = .edge(e).nextInAEL
        }

        if .edge(e).outIdx == Unassigned and .edge(eMaxPair).outIdx == Unassigned
        {
            .deleteFromAEL(e)
            .deleteFromAEL(eMaxPair)
        }
        else if .edge(e).outIdx >= 0 and .edge(eMaxPair).outIdx >= 0
        {
            if .edge(e).outIdx >= 0
            {
                .addLocalMaxPoly(e, eMaxPair, .edge(e).top)
            }

            .deleteFromAEL(e)
            .deleteFromAEL(eMaxPair)
        }
        else
        {
            Swag.assert(false)
        }
    }

    mtd processEdgesAtTopOfScanbeam(topY: CInt)
        where ends .points
        where ends .records
    {
        var e = .activeEdges
        while e
        {
            // 1. process maxima, treating them as if they're 'bent' horizontal edges,
            //    but exclude maxima with horizontal edges. nb: e can't be a horizontal.
            var isMaximaEdge = .isMaxima(e, topY)
            if isMaximaEdge
            {
                let eMaxPair = .getMaximaPairEx(e)
                isMaximaEdge = not eMaxPair or not .isHorizontal(eMaxPair)
            }

            if isMaximaEdge
            {
                if .strictSimple
                {
                    .maximaList.add(.edge(e).top.x)
                }

                let ePrev = .edge(e).prevInAEL
                .doMaxima(e)
                if not ePrev
                {
                    e = .activeEdges
                }
                else
                {
                    e = .edge(ePrev).nextInAEL
                }
            }
            else
            {
                // 2. promote horizontal edges, otherwise update curr.x and curr.y ...
                if .isIntermediate(e, topY) and .isHorizontal(.edge(e).nextInLML)
                {
                    e = .updateEdgeIntoAEL(e)
                    if .edge(e).outIdx >= 0
                    {
                        .addOutPt(e, .edge(e).bot)
                    }

                    .addEdgeToSEL(e)
                }
                else
                {
                    let ec2 = e
                    .edge(ec2).curr.x = .topX(ec2, topY)
                    .edge(ec2).curr.y = topY
                }

                // When StrictlySimple and 'e' is being touched by another edge, then
                // make sure both edges have a vertex here ...
                if .strictSimple
                {
                    let en    = e
                    let ePrev = .edge(en).prevInAEL
                    if (.edge(en).outIdx >= 0) and
                       (.edge(en).windDelta != 0) and
                       ePrev and
                       (.edge(ePrev).outIdx >= 0) and
                       (.edge(ePrev).curr.x == .edge(en).curr.x) and
                       (.edge(ePrev).windDelta != 0)
                    {
                        let pt  = .edge(en).curr
                        let op  = .addOutPt(ePrev, pt)
                        let op2 = .addOutPt(en, pt)
                        .addJoin(op, op2, pt)
                    }
                }

                e = .edge(e).nextInAEL
            }
        }

        // 3. Process horizontals at the top of the scanbeam ...
        .maximaList.sort()
        .processHorizontals()
        .maximaList.clear()

        // 4. Promote intermediate vertices ...
        e = .activeEdges
        while e
        {
            if .isIntermediate(e, topY)
            {
                var op: PointId
                if .edge(e).outIdx >= 0
                {
                    op = .addOutPt(e, .edge(e).top)
                }

                e = .updateEdgeIntoAEL(e)

                let ePrev = .edge(e).prevInAEL
                let eNext = .edge(e).nextInAEL
                if ePrev and
                   .edge(ePrev).curr.x == .edge(e).bot.x and
                   .edge(ePrev).curr.y == .edge(e).bot.y and
                   op and
                   .edge(ePrev).outIdx >= 0 and
                   .edge(ePrev).curr.y > .edge(ePrev).top.y and
                   .slopesEqual(.edge(e).curr, .edge(e).top, .edge(ePrev).curr, .edge(ePrev).top) and
                   (.edge(e).windDelta != 0) and
                   (.edge(ePrev).windDelta != 0)
                {
                    let op2 = .addOutPt(ePrev, .edge(e).bot)
                    .addJoin(op, op2, .edge(e).top)
                }
                else if eNext and
                        .edge(eNext).curr.x == .edge(e).bot.x and
                        .edge(eNext).curr.y == .edge(e).bot.y and
                        op and
                        .edge(eNext).outIdx >= 0 and
                        .edge(eNext).curr.y > .edge(eNext).top.y and
                        .slopesEqual(.edge(e).curr, .edge(e).top, .edge(eNext).curr, .edge(eNext).top) and
                        (.edge(e).windDelta != 0) and
                        (.edge(eNext).windDelta != 0)
                {
                    let op2 = .addOutPt(eNext, .edge(e).bot)
                    .addJoin(op, op2, .edge(e).top)
                }
            }

            e = .edge(e).nextInAEL
        }
    }

    // Applies every intersection of the scanbeam ending at `topY`, and reports whether it could.
    //
    // The nodes are owned by this list until one of the two exits releases them: leaving them
    // behind would let the next scanbeam append to a list that still names edge pairs from a beam
    // already behind it, and replay them.
    mtd processIntersections(topY: CInt)->bool
        where ends .points
        where ends .intersectList
        where ends .records
    {
        if not .activeEdges
        {
            return true
        }

        .buildIntersectList(topY)
        let ilSize = .intersectList.count
        if ilSize == 0
        {
            return true
        }

        if ilSize != 1 and not .fixupIntersectionOrder()
        {
            .disposeIntersectNodes()
            .sortedEdges = 0
            return false
        }

        .processIntersectList()
        .sortedEdges = 0
        return true
    }

    // Forgets the intersections of a scanbeam that will not be applied.
    mtd disposeIntersectNodes()
        where ends .intersectList
    {
        .intersectList.clear()
    }

    mtd buildIntersectList(topY: CInt)
        where ends .intersectList
    {
        if not .activeEdges
        {
            return
        }

        var e = .activeEdges
        .sortedEdges = e
        while e
        {
            .edge(e).prevInSEL = .edge(e).prevInAEL
            .edge(e).nextInSEL = .edge(e).nextInAEL
            .edge(e).curr.x    = .topX(e, topY)
            e           = .edge(e).nextInAEL
        }

        var isModified = true
        while isModified
        {
            isModified = false
            var ec = .sortedEdges
            while .edge(ec).nextInSEL
            {
                let eNext = .edge(ec).nextInSEL
                if .edge(ec).curr.x > .edge(eNext).curr.x
                {
                    var pt: IntPoint
                    .intersectPoint(ec, eNext, ref pt)
                    if pt.y < topY
                    {
                        pt = IntPoint{.topX(ec, topY), topY}
                    }

                    .intersectList.add({edge1: ec, edge2: eNext, pt})
                    .swapPositionsInSEL(ec, eNext)
                    isModified = true
                }
                else
                {
                    ec = eNext
                }
            }

            if not .edge(ec).prevInSEL
            {
                break
            }

            .edge(.edge(ec).prevInSEL).nextInSEL = 0
        }

        .sortedEdges = 0
    }

    mtd copyAELToSEL()
    {
        var e = .activeEdges
        .sortedEdges = e
        while e
        {
            .edge(e).prevInSEL = .edge(e).prevInAEL
            .edge(e).nextInSEL = .edge(e).nextInAEL
            e = .edge(e).nextInAEL
        }
    }

    mtd edgesAdjacent(inode: *const IntersectNode)->bool => (.edge(inode.edge1).nextInSEL == inode.edge2) or (.edge(inode.edge1).prevInSEL == inode.edge2)

    mtd fixupIntersectionOrder()->bool
    {
        // Bottom-most first. The list comes out of the bubble sort in the order the swaps were
        // discovered, which is not the order the intersections have to be applied in; the loop
        // below only repairs adjacency, and it takes the vertical order as given.
        .copyAELToSEL()
        .intersectList.sort(func||(left, right) => right.pt.y <=> left.pt.y)
        for i in (.intersectList).count
        {
            if not .edgesAdjacent(.intersectList[i])
            {
                var j = i + 1
                while j < .intersectList.count and not .edgesAdjacent(.intersectList[j])
                {
                    j += 1
                }

                if j == .intersectList.count
                {
                    return false
                }

                swap(ref .intersectList[i], ref .intersectList[j])
            }

            let iNode = .intersectList[i]
            .swapPositionsInSEL(iNode.edge1, iNode.edge2)
        }

        return true
    }

    mtd processIntersectList()
        where ends .points
        where ends .records
        where ends .polyOuts
        where ends .intersectList
    {
        for i in .intersectList.count
        {
            let iNode = .intersectList[i]
            .intersectEdges(iNode.edge1, iNode.edge2, iNode.pt)
            .swapPositionsInAEL(iNode.edge1, iNode.edge2)
        }

        .intersectList.clear()
    }

    mtd swapPositionsInSEL(edge1, edge2: EdgeId)
    {
        if not .edge(edge1).nextInSEL and not .edge(edge1).prevInSEL
        {
            return
        }

        if not .edge(edge2).nextInSEL and not .edge(edge2).prevInSEL
        {
            return
        }

        if .edge(edge1).nextInSEL == edge2
        {
            let next = .edge(edge2).nextInSEL
            if next
            {
                .edge(next).prevInSEL = edge1
            }

            let prev = .edge(edge1).prevInSEL
            if prev
            {
                .edge(prev).nextInSEL = edge2
            }

            .edge(edge2).prevInSEL = prev
            .edge(edge2).nextInSEL = edge1
            .edge(edge1).prevInSEL = edge2
            .edge(edge1).nextInSEL = next
        }
        else if .edge(edge2).nextInSEL == edge1
        {
            let next = .edge(edge1).nextInSEL
            if next
            {
                .edge(next).prevInSEL = edge2
            }

            let prev = .edge(edge2).prevInSEL
            if prev
            {
                .edge(prev).nextInSEL = edge1
            }

            .edge(edge1).prevInSEL = prev
            .edge(edge1).nextInSEL = edge2
            .edge(edge2).prevInSEL = edge1
            .edge(edge2).nextInSEL = next
        }
        else
        {
            let next = .edge(edge1).nextInSEL
            let prev = .edge(edge1).prevInSEL
            .edge(edge1).nextInSEL = .edge(edge2).nextInSEL
            if .edge(edge1).nextInSEL
            {
                .edge(.edge(edge1).nextInSEL).prevInSEL = edge1
            }

            .edge(edge1).prevInSEL = .edge(edge2).prevInSEL
            if .edge(edge1).prevInSEL
            {
                .edge(.edge(edge1).prevInSEL).nextInSEL = edge1
            }

            .edge(edge2).nextInSEL = next
            if .edge(edge2).nextInSEL
            {
                .edge(.edge(edge2).nextInSEL).prevInSEL = edge2
            }

            .edge(edge2).prevInSEL = prev
            if .edge(edge2).prevInSEL
            {
                .edge(.edge(edge2).prevInSEL).nextInSEL = edge2
            }
        }

        if not .edge(edge1).prevInSEL
        {
            .sortedEdges = edge1
        }
        else if not .edge(edge2).prevInSEL
        {
            .sortedEdges = edge2
        }
    }

    mtd intersectPoint(edge1, edge2: EdgeId, ip: *IntPoint)
    {
        var b1, b2: f64
        if .edge(edge1).dx == .edge(edge2).dx
        {
            ip.y = .edge(edge1).curr.y
            ip.x = .topX(edge1, ip.y)
            return
        }

        if .edge(edge1).dx == 0
        {
            ip.x = .edge(edge1).bot.x
            if .isHorizontal(edge2)
            {
                ip.y = .edge(edge2).bot.y
            }
            else
            {
                b2   = .edge(edge2).bot.y - (.edge(edge2).bot.x / .edge(edge2).dx)
                ip.y = cround(ip.x / .edge(edge2).dx + b2)
            }
        }
        else if .edge(edge2).dx == 0
        {
            ip.x = .edge(edge2).bot.x
            if .isHorizontal(edge1)
            {
                ip.y = .edge(edge1).bot.y
            }
            else
            {
                b1   = .edge(edge1).bot.y - (.edge(edge1).bot.x / .edge(edge1).dx)
                ip.y = cround(ip.x / .edge(edge1).dx + b1)
            }
        }
        else
        {
            b1 = .edge(edge1).bot.x - .edge(edge1).bot.y * .edge(edge1).dx
            b2 = .edge(edge2).bot.x - .edge(edge2).bot.y * .edge(edge2).dx
            let q = (b2 - b1) / (.edge(edge1).dx - .edge(edge2).dx)
            ip.y = cround(q)
            if Math.abs(.edge(edge1).dx) < Math.abs(.edge(edge2).dx)
            {
                ip.x = cround(.edge(edge1).dx * q + b1)
            }
            else
            {
                ip.x = cround(.edge(edge2).dx * q + b2)
            }
        }

        if ip.y < .edge(edge1).top.y or ip.y < .edge(edge2).top.y
        {
            if .edge(edge1).top.y > .edge(edge2).top.y
            {
                ip.y = .edge(edge1).top.y
            }
            else
            {
                ip.y = .edge(edge2).top.y
            }

            if Math.abs(.edge(edge1).dx) < Math.abs(.edge(edge2).dx)
            {
                ip.x = .topX(edge1, ip.y)
            }
            else
            {
                ip.x = .topX(edge2, ip.y)
            }
        }

        if ip.y > .edge(edge1).curr.y
        {
            ip.y = .edge(edge1).curr.y
            if Math.abs(.edge(edge1).dx) > Math.abs(.edge(edge2).dx)
            {
                ip.x = .topX(edge2, ip.y)
            }
            else
            {
                ip.x = .topX(edge1, ip.y)
            }
        }
    }

    mtd popLocalMinima(y: CInt, locMin: *LocalMinimum)->bool
    {
        if .currentLM == .minimaList.count or .minimaList[.currentLM].y != y
        {
            return false
        }

        deref locMin = .minimaList[.currentLM]
        .currentLM   += 1
        return true
    }

    #[Swag.Inline]
    func cround(val: f64)->CInt => cast(CInt, Math.round(val))

    mtd topX(edge: EdgeId, currentY: CInt)->CInt => currentY == .edge(edge).top.y ? .edge(edge).top.x : .edge(edge).bot.x + cround(.edge(edge).dx * (currentY - .edge(edge).bot.y))

    mtd e2InsertsBeforeE1(e1, e2: EdgeId)->bool
    {
        if .edge(e2).curr.x == .edge(e1).curr.x
        {
            if .edge(e2).top.y > .edge(e1).top.y
            {
                return .edge(e2).top.x < .topX(e1, .edge(e2).top.y)
            }
            else
            {
                return .edge(e1).top.x > .topX(e2, .edge(e1).top.y)
            }
        }
        else
        {
            return .edge(e2).curr.x < .edge(e1).curr.x
        }
    }

    mtd insertEdgeIntoAEL(edge: EdgeId, startE: EdgeId)
    {
        var startEdge = startE
        if not .activeEdges
        {
            .edge(edge).prevInAEL = 0
            .edge(edge).nextInAEL = 0
            .activeEdges   = edge
        }
        else if not startEdge and .e2InsertsBeforeE1(.activeEdges, edge)
        {
            .edge(edge).prevInAEL         = 0
            .edge(edge).nextInAEL         = .activeEdges
            .edge(.activeEdges).prevInAEL = edge
            .activeEdges           = edge
        }
        else
        {
            if not startEdge
            {
                startEdge = .activeEdges
            }

            var se = startEdge
            while .edge(se).nextInAEL and not .e2InsertsBeforeE1(.edge(se).nextInAEL, edge)
            {
                se = .edge(se).nextInAEL
            }

            .edge(edge).nextInAEL = .edge(se).nextInAEL
            let seNext = .edge(se).nextInAEL
            if seNext
            {
                .edge(seNext).prevInAEL = edge
            }

            .edge(edge).prevInAEL = se
            .edge(se).nextInAEL   = edge
        }
    }

    mtd isEvenOddFillType(edge: EdgeId)->bool
    {
        if .edge(edge).polyType == .Subject
        {
            return .subjFillType == .EvenOdd
        }

        return .clipFillType == .EvenOdd
    }

    mtd isEvenOddAltFillType(edge: EdgeId)->bool
    {
        if .edge(edge).polyType == .Subject
        {
            return .clipFillType == .EvenOdd
        }

        return .subjFillType == .EvenOdd
    }

    mtd setWindingCount(edge: EdgeId)
    {
        var e = .edge(edge).prevInAEL

        while e and ((.edge(e).polyType != .edge(edge).polyType) or (.edge(e).windDelta == 0))
        {
            e = .edge(e).prevInAEL
        }

        if not e
        {
            if .edge(edge).windDelta == 0
            {
                let pft = .edge(edge).polyType == .Subject ? .subjFillType : .clipFillType
                .edge(edge).windCnt = (pft == .Negative ? -1 : 1)
            }
            else
            {
                .edge(edge).windCnt = .edge(edge).windDelta
            }

            .edge(edge).windCnt2 = 0
            e = .activeEdges
        }
        else if .edge(edge).windDelta == 0 and .clipType != .Union
        {
            let en = e
            .edge(edge).windCnt  = 1
            .edge(edge).windCnt2 = .edge(en).windCnt2
            e = .edge(en).nextInAEL
        }
        else if .isEvenOddFillType(edge)
        {
            let en = e
            if .edge(edge).windDelta == 0
            {
                var inside = true
                var e2     = .edge(en).prevInAEL
                while e2
                {
                    if .edge(e2).polyType == .edge(en).polyType and .edge(e2).windDelta != 0
                    {
                        inside = not inside
                    }

                    e2 = .edge(e2).prevInAEL
                }

                .edge(edge).windCnt = inside ? 0 : 1
            }
            else
            {
                .edge(edge).windCnt = .edge(edge).windDelta
            }

            .edge(edge).windCnt2 = .edge(en).windCnt2
            e = .edge(en).nextInAEL
        }
        else
        {
            let en = e
            if .edge(en).windCnt * .edge(en).windDelta < 0
            {
                if Math.abs(.edge(en).windCnt) > 1
                {
                    if .edge(en).windDelta * .edge(edge).windDelta < 0
                    {
                        .edge(edge).windCnt = .edge(en).windCnt
                    }
                    else
                    {
                        .edge(edge).windCnt = .edge(en).windCnt + .edge(edge).windDelta
                    }
                }
                else
                {
                    .edge(edge).windCnt = .edge(edge).windDelta == 0 ? 1 : .edge(edge).windDelta
                }
            }
            else
            {
                if .edge(edge).windDelta == 0
                {
                    .edge(edge).windCnt = (.edge(en).windCnt < 0 ? .edge(en).windCnt - 1 : .edge(en).windCnt + 1)
                }
                else if .edge(en).windDelta * .edge(edge).windDelta < 0
                {
                    .edge(edge).windCnt = .edge(en).windCnt
                }
                else
                {
                    .edge(edge).windCnt = .edge(en).windCnt + .edge(edge).windDelta
                }
            }

            .edge(edge).windCnt2 = .edge(en).windCnt2
            e = .edge(en).nextInAEL
        }

        if .isEvenOddAltFillType(edge)
        {
            while e != edge
            {
                let ee = e
                if .edge(ee).windDelta != 0
                {
                    .edge(edge).windCnt2 = .edge(edge).windCnt2 == 0 ? 1 : 0
                }

                e = .edge(ee).nextInAEL
            }
        }
        else
        {
            while e != edge
            {
                let ee = e
                .edge(edge).windCnt2 += .edge(ee).windDelta
                e = .edge(ee).nextInAEL
            }
        }
    }

    mtd isContributing(edge: EdgeId)->bool
    {
        var pft, pft2: PolyFillType
        if .edge(edge).polyType == .Subject
        {
            pft  = .subjFillType
            pft2 = .clipFillType
        }
        else
        {
            pft  = .clipFillType
            pft2 = .subjFillType
        }

        switch pft
        {
        case .EvenOdd:
            if .edge(edge).windDelta == 0 and .edge(edge).windCnt != 1
            {
                return false
            }

        case .NonZero:
            if Math.abs(.edge(edge).windCnt) != 1
            {
                return false
            }

        case .Positive:
            if .edge(edge).windCnt != 1
            {
                return false
            }

        default:
            if .edge(edge).windCnt != -1
            {
                return false
            }
        }

        switch .clipType
        {
        case .Intersection:
            switch pft2
            {
            case .EvenOdd, .NonZero: return .edge(edge).windCnt2 != 0
            case .Positive: return .edge(edge).windCnt2 > 0
            default:        return .edge(edge).windCnt2 < 0
            }

        case .Union:
            switch pft2
            {
            case .EvenOdd, .NonZero: return .edge(edge).windCnt2 == 0
            case .Positive: return .edge(edge).windCnt2 <= 0
            default:        return .edge(edge).windCnt2 >= 0
            }

        case .Difference:
            if .edge(edge).polyType == .Subject
            {
                switch pft2
                {
                case .EvenOdd, .NonZero: return .edge(edge).windCnt2 == 0
                case .Positive: return .edge(edge).windCnt2 <= 0
                default:        return .edge(edge).windCnt2 >= 0
                }
            }
            else
            {
                switch pft2
                {
                case .EvenOdd, .NonZero: return .edge(edge).windCnt2 != 0
                case .Positive: return .edge(edge).windCnt2 > 0
                default:        return .edge(edge).windCnt2 < 0
                }
            }

        case .Xor:
            if .edge(edge).windDelta == 0
            {
                switch pft2
                {
                case .EvenOdd, .NonZero: return .edge(edge).windCnt2 == 0
                case .Positive: return .edge(edge).windCnt2 <= 0
                default:        return .edge(edge).windCnt2 >= 0
                }
            }
        }

        return true
    }

    mtd createOutRec()->RecordId
        where ends .records
        where ends .polyOuts
    {
        let result = .newOutRec()
        .polyOuts.add(result)
        .record(result).idx = cast(s32, (.polyOuts.count - 1))
        return result
    }

    mtd setHoleState(e: EdgeId, outrec: RecordId)
    {
        var e2 = .edge(e).prevInAEL
        var eTmp: EdgeId
        while e2
        {
            if .edge(e2).outIdx >= 0 and .edge(e2).windDelta != 0
            {
                if not eTmp
                {
                    eTmp = e2
                }
                else if .edge(eTmp).outIdx == .edge(e2).outIdx
                {
                    eTmp = 0
                }
            }

            e2 = .edge(e2).prevInAEL
        }

        if not eTmp
        {
            .record(outrec).firstLeft = 0
            .record(outrec).isHole    = false
        }
        else
        {
            let firstLeft = .polyOuts[.edge(eTmp).outIdx]
            .record(outrec).firstLeft = firstLeft
            .record(outrec).isHole    = not .record(firstLeft).isHole
        }
    }

    #[Swag.Discardable]
    mtd addOutPt(e: EdgeId, pt: IntPoint)->PointId
        where ends .points
        where ends .records
        where ends .polyOuts
    {
        if .edge(e).outIdx < 0
        {
            let outRec = .createOutRec()
            .record(outRec).isOpen = .edge(e).windDelta == 0
            let newOp = .newOutPt()
            .record(outRec).pts = newOp
            .point(newOp).idx  = .record(outRec).idx
            .point(newOp).pt   = pt
            .point(newOp).next = newOp
            .point(newOp).prev = newOp
            if not .record(outRec).isOpen
            {
                .setHoleState(e, outRec)
            }

            .edge(e).outIdx = .record(outRec).idx
            return newOp
        }
        else
        {
            let outRec = .polyOuts[.edge(e).outIdx]
            let op     = .record(outRec).pts

            let toFront = (.edge(e).side == .Left)
            if toFront and (pt == .point(op).pt)
            {
                return op
            }

            if not toFront and (pt == .point(.point(op).prev).pt)
            {
                return .point(op).prev
            }

            let newOp = .newOutPt()
            .point(newOp).idx  = .record(outRec).idx
            .point(newOp).pt   = pt
            .point(newOp).next = op
            .point(newOp).prev = .point(op).prev
            .point(.point(newOp).prev).next = newOp
            .point(op).prev    = newOp
            if toFront
            {
                .record(outRec).pts = newOp
            }

            return newOp
        }
    }

    #[Swag.Discardable]
    mtd addLocalMinPoly(e1, e2: EdgeId, pt: IntPoint)->PointId
        where ends .points
        where ends .records
    {
        var result: PointId
        var e:      EdgeId
        var prevE:  EdgeId

        if .isHorizontal(e2) or (.edge(e1).dx > .edge(e2).dx)
        {
            result    = .addOutPt(e1, pt)
            .edge(e2).outIdx = .edge(e1).outIdx
            .edge(e1).side   = .Left
            .edge(e2).side   = .Right
            e         = e1
            if .edge(e).prevInAEL == e2
            {
                prevE = .edge(e2).prevInAEL
            }
            else
            {
                prevE = .edge(e).prevInAEL
            }
        }
        else
        {
            result    = .addOutPt(e2, pt)
            .edge(e1).outIdx = .edge(e2).outIdx
            .edge(e1).side   = .Right
            .edge(e2).side   = .Left
            e         = e2
            if .edge(e).prevInAEL == e1
            {
                prevE = .edge(e1).prevInAEL
            }
            else
            {
                prevE = .edge(e).prevInAEL
            }
        }

        if prevE and .edge(prevE).outIdx >= 0 and .edge(prevE).top.y < pt.y and .edge(e).top.y < pt.y
        {
            let xPrev = .topX(prevE, pt.y)
            let xE    = .topX(e, pt.y)
            if xPrev == xE and
               (.edge(e).windDelta != 0) and
               (.edge(prevE).windDelta != 0) and
               .slopesEqual(IntPoint{xPrev, pt.y}, .edge(prevE).top, IntPoint{xE, pt.y}, .edge(e).top)
            {
                let outPt = .addOutPt(prevE, pt)
                .addJoin(result, outPt, .edge(e).top)
            }
        }

        return result
    }

    mtd addEdgeToSEL(edge: EdgeId)
    {
        if not .sortedEdges
        {
            .sortedEdges   = edge
            .edge(edge).prevInSEL = 0
            .edge(edge).nextInSEL = 0
        }
        else
        {
            .edge(edge).nextInSEL         = .sortedEdges
            .edge(edge).prevInSEL         = 0
            .edge(.sortedEdges).prevInSEL = edge
            .sortedEdges           = edge
        }
    }

    func horzSegmentsOverlap(s1a, s1b, s2a, s2b: CInt)->bool
    {
        var seg1a = s1a
        var seg1b = s1b
        var seg2a = s2a
        var seg2b = s2b
        if seg1a > seg1b
        {
            swap(ref seg1a, ref seg1b)
        }

        if seg2a > seg2b
        {
            swap(ref seg2a, ref seg2b)
        }

        return (seg1a < seg2b) and (seg2a < seg1b)
    }

    mtd outRec1RightOfOutRec2(o1, outRec2: RecordId)->bool
    {
        var outRec1: RecordId = o1
        while outRec1
        {
            outRec1 = .record(outRec1).firstLeft
            if outRec1 == outRec2
            {
                return true
            }
        }

        return false
    }

    func getDx(pt1, pt2: IntPoint)->f64 => (pt1.y == pt2.y) ? cast(f64, HorizontalVal) : cast(f64, (pt2.x - pt1.x)) / (pt2.y - pt1.y)

    mtd area(op1: PointId)->f64
    {
        var op      = op1
        let startOp = op

        var a = 0_f64
        for
        {
            let opc    = op
            let opPrev = .point(opc).prev
            a  += cast(f64, (.point(opPrev).pt.x + .point(opc).pt.x)) * cast(f64, (.point(opPrev).pt.y - .point(opc).pt.y))
            op = .point(opc).next
            if op == startOp
            {
                break
            }
        }

        return a * 0.5
    }

    mtd firstIsBottomPt(btmPt1, btmPt2: PointId)->bool
    {
        var p = .point(btmPt1).prev
        while (.point(p).pt == .point(btmPt1).pt) and (p != btmPt1)
        {
            p = .point(p).prev
        }

        let dx1p = Math.abs(getDx(.point(btmPt1).pt, .point(p).pt))
        p = .point(btmPt1).next
        while (.point(p).pt == .point(btmPt1).pt) and (p != btmPt1)
        {
            p = .point(p).next
        }

        let dx1n = Math.abs(getDx(.point(btmPt1).pt, .point(p).pt))

        p = .point(btmPt2).prev
        while (.point(p).pt == .point(btmPt2).pt) and (p != btmPt2)
        {
            p = .point(p).prev
        }

        let dx2p = Math.abs(getDx(.point(btmPt2).pt, .point(p).pt))
        p = .point(btmPt2).next
        while (.point(p).pt == .point(btmPt2).pt) and (p != btmPt2)
        {
            p = .point(p).next
        }

        let dx2n = Math.abs(getDx(.point(btmPt2).pt, .point(p).pt))

        if Math.max(dx1p, dx1n) == Math.max(dx2p, dx2n) and
           Math.min(dx1p, dx1n) == Math.min(dx2p, dx2n)
        {
            return .area(btmPt1) > 0
        }

        return (dx1p >= dx2p and dx1p >= dx2n) or (dx1n >= dx2p and dx1n >= dx2n)
    }

    mtd getBottomPt(pp1: PointId)->PointId
    {
        var dups: PointId
        var pp = pp1
        var p  = .point(pp).next
        while p != pp
        {
            if .point(p).pt.y > .point(pp).pt.y
            {
                pp   = p
                dups = 0
            }
            else if .point(p).pt.y == .point(pp).pt.y and .point(p).pt.x <= .point(pp).pt.x
            {
                if .point(p).pt.x < .point(pp).pt.x
                {
                    dups = 0
                    pp   = p
                }
                else
                {
                    if .point(p).next != pp and .point(p).prev != pp
                    {
                        dups = p
                    }
                }
            }

            p = .point(p).next
        }

        if dups
        {
            while dups != p
            {
                if not .firstIsBottomPt(p, dups)
                {
                    pp = dups
                }

                dups = .point(dups).next
                while .point(dups).pt != .point(pp).pt
                {
                    dups = .point(dups).next
                }
            }
        }

        return pp
    }

    mtd getLowermostRec(outRec1, outRec2: RecordId)->RecordId
    {
        if not .record(outRec1).bottomPt
        {
            .record(outRec1).bottomPt = .getBottomPt(.record(outRec1).pts)
        }

        if not .record(outRec2).bottomPt
        {
            .record(outRec2).bottomPt = .getBottomPt(.record(outRec2).pts)
        }

        let outPt1 = .record(outRec1).bottomPt
        let outPt2 = .record(outRec2).bottomPt
        if .point(outPt1).pt.y > .point(outPt2).pt.y
        {
            return outRec1
        }

        if .point(outPt1).pt.y < .point(outPt2).pt.y
        {
            return outRec2
        }

        if .point(outPt1).pt.x < .point(outPt2).pt.x
        {
            return outRec1
        }

        if .point(outPt1).pt.x > .point(outPt2).pt.x
        {
            return outRec2
        }

        if .point(outPt1).next == outPt1
        {
            return outRec2
        }

        if .point(outPt2).next == outPt2
        {
            return outRec1
        }

        if .firstIsBottomPt(outPt1, outPt2)
        {
            return outRec1
        }

        return outRec2
    }

    mtd reversePolyPtLinks(pp: PointId)
    {
        var pp1 = pp
        for
        {
            let pp2 = .point(pp1).next
            .point(pp1).next = .point(pp1).prev
            .point(pp1).prev = pp2
            pp1      = pp2
            if pp1 == pp
            {
                break
            }
        }
    }

    mtd appendPolygon(e1, e2: EdgeId)
    {
        let outRec1 = .polyOuts[.edge(e1).outIdx]
        let outRec2 = .polyOuts[.edge(e2).outIdx]

        var holeStateRec: RecordId
        if .outRec1RightOfOutRec2(outRec1, outRec2)
        {
            holeStateRec = outRec2
        }
        else if .outRec1RightOfOutRec2(outRec2, outRec1)
        {
            holeStateRec = outRec1
        }
        else
        {
            holeStateRec = .getLowermostRec(outRec1, outRec2)
        }

        let p1_lft = .record(outRec1).pts
        let p1_rt  = .point(p1_lft).prev
        let p2_lft = .record(outRec2).pts
        let p2_rt  = .point(p2_lft).prev

        if .edge(e1).side == .Left
        {
            if .edge(e2).side == .Left
            {
                .reversePolyPtLinks(p2_lft)
                .point(p2_lft).next = p1_lft
                .point(p1_lft).prev = p2_lft
                .point(p1_rt).next  = p2_rt
                .point(p2_rt).prev  = p1_rt
                .record(outRec1).pts = p2_rt
            }
            else
            {
                .point(p2_rt).next  = p1_lft
                .point(p1_lft).prev = p2_rt
                .point(p2_lft).prev = p1_rt
                .point(p1_rt).next  = p2_lft
                .record(outRec1).pts = p2_lft
            }
        }
        else
        {
            if .edge(e2).side == .Right
            {
                .reversePolyPtLinks(p2_lft)
                .point(p1_rt).next  = p2_rt
                .point(p2_rt).prev  = p1_rt
                .point(p2_lft).next = p1_lft
                .point(p1_lft).prev = p2_lft
            }
            else
            {
                .point(p1_rt).next  = p2_lft
                .point(p2_lft).prev = p1_rt
                .point(p1_lft).prev = p2_rt
                .point(p2_rt).next  = p1_lft
            }
        }

        .record(outRec1).bottomPt = 0
        if holeStateRec == outRec2
        {
            if .record(outRec2).firstLeft != outRec1
            {
                .record(outRec1).firstLeft = .record(outRec2).firstLeft
            }

            .record(outRec1).isHole = .record(outRec2).isHole
        }

        .record(outRec2).pts       = 0
        .record(outRec2).bottomPt  = 0
        .record(outRec2).firstLeft = outRec1

        let okIdx       = .edge(e1).outIdx
        let obsoleteIdx = .edge(e2).outIdx

        .edge(e1).outIdx = Unassigned
        .edge(e2).outIdx = Unassigned

        var e = .activeEdges
        while e
        {
            if .edge(e).outIdx == obsoleteIdx
            {
                .edge(e).outIdx = okIdx
                .edge(e).side   = .edge(e1).side
                break
            }

            e = .edge(e).nextInAEL
        }

        .record(outRec2).idx = .record(outRec1).idx
    }

    mtd addLocalMaxPoly(e1, e2: EdgeId, pt: IntPoint)
        where ends .points
        where ends .records
        where ends .polyOuts
    {
        .addOutPt(e1, pt)
        if .edge(e2).windDelta == 0
        {
            .addOutPt(e2, pt)
        }

        if .edge(e1).outIdx == .edge(e2).outIdx
        {
            .edge(e1).outIdx = Unassigned
            .edge(e2).outIdx = Unassigned
        }
        else if .edge(e1).outIdx < .edge(e2).outIdx
        {
            .appendPolygon(e1, e2)
        }
        else
        {
            .appendPolygon(e2, e1)
        }
    }

    mtd swapSides(edge1, edge2: EdgeId)
    {
        let side = .edge(edge1).side
        .edge(edge1).side = .edge(edge2).side
        .edge(edge2).side = side
    }

    mtd swapPolyIndexes(edge1, edge2: EdgeId)
    {
        let outIdx = .edge(edge1).outIdx
        .edge(edge1).outIdx = .edge(edge2).outIdx
        .edge(edge2).outIdx = outIdx
    }

    mtd intersectEdges(e1, e2: EdgeId, pt: IntPoint)
        where ends .points
        where ends .records
        where ends .polyOuts
    {
        let e1Contributing = .edge(e1).outIdx >= 0
        let e2Contributing = .edge(e2).outIdx >= 0

        if .edge(e1).polyType == .edge(e2).polyType
        {
            if .isEvenOddFillType(e1)
            {
                let oldE1WindCnt = .edge(e1).windCnt
                .edge(e1).windCnt = .edge(e2).windCnt
                .edge(e2).windCnt = oldE1WindCnt
            }
            else
            {
                if .edge(e1).windCnt + .edge(e2).windDelta == 0
                {
                    .edge(e1).windCnt = -.edge(e1).windCnt
                }
                else
                {
                    .edge(e1).windCnt += .edge(e2).windDelta
                }

                if .edge(e2).windCnt - .edge(e1).windDelta == 0
                {
                    .edge(e2).windCnt = -.edge(e2).windCnt
                }
                else
                {
                    .edge(e2).windCnt -= .edge(e1).windDelta
                }
            }
        }
        else
        {
            if not .isEvenOddFillType(e2)
            {
                .edge(e1).windCnt2 += .edge(e2).windDelta
            }
            else
            {
                .edge(e1).windCnt2 = (.edge(e1).windCnt2 == 0) ? 1 : 0
            }

            if not .isEvenOddFillType(e1)
            {
                .edge(e2).windCnt2 -= .edge(e1).windDelta
            }
            else
            {
                .edge(e2).windCnt2 = (.edge(e2).windCnt2 == 0) ? 1 : 0
            }
        }

        var e1FillType, e2FillType, e1FillType2, e2FillType2: PolyFillType
        if .edge(e1).polyType == .Subject
        {
            e1FillType  = .subjFillType
            e1FillType2 = .clipFillType
        }
        else
        {
            e1FillType  = .clipFillType
            e1FillType2 = .subjFillType
        }

        if .edge(e2).polyType == .Subject
        {
            e2FillType  = .subjFillType
            e2FillType2 = .clipFillType
        }
        else
        {
            e2FillType  = .clipFillType
            e2FillType2 = .subjFillType
        }

        var e1Wc, e2Wc: CInt
        switch e1FillType
        {
        case .Positive: e1Wc = .edge(e1).windCnt
        case .Negative: e1Wc = -.edge(e1).windCnt
        default:        e1Wc = Math.abs(.edge(e1).windCnt)
        }

        switch e2FillType
        {
        case .Positive: e2Wc = .edge(e2).windCnt
        case .Negative: e2Wc = -.edge(e2).windCnt
        default:        e2Wc = Math.abs(.edge(e2).windCnt)
        }

        if e1Contributing and e2Contributing
        {
            if (e1Wc != 0 and e1Wc != 1) or
               (e2Wc != 0 and e2Wc != 1) or
               (.edge(e1).polyType != .edge(e2).polyType and .clipType != .Xor)
            {
                .addLocalMaxPoly(e1, e2, pt)
            }
            else
            {
                .addOutPt(e1, pt)
                .addOutPt(e2, pt)
                .swapSides(e1, e2)
                .swapPolyIndexes(e1, e2)
            }
        }
        else if e1Contributing
        {
            if e2Wc == 0 or e2Wc == 1
            {
                .addOutPt(e1, pt)
                .swapSides(e1, e2)
                .swapPolyIndexes(e1, e2)
            }
        }
        else if e2Contributing
        {
            if e1Wc == 0 or e1Wc == 1
            {
                .addOutPt(e2, pt)
                .swapSides(e1, e2)
                .swapPolyIndexes(e1, e2)
            }
        }
        else if (e1Wc == 0 or e1Wc == 1) and (e2Wc == 0 or e2Wc == 1)
        {
            var e1Wc2, e2Wc2: CInt
            switch e1FillType2
            {
            case .Positive: e1Wc2 = .edge(e1).windCnt2
            case .Negative: e1Wc2 = -.edge(e1).windCnt2
            default:        e1Wc2 = Math.abs(.edge(e1).windCnt2)
            }

            switch e2FillType2
            {
            case .Positive: e2Wc2 = .edge(e2).windCnt2
            case .Negative: e2Wc2 = -.edge(e2).windCnt2
            default:        e2Wc2 = Math.abs(.edge(e2).windCnt2)
            }

            if .edge(e1).polyType != .edge(e2).polyType
            {
                .addLocalMinPoly(e1, e2, pt)
            }
            else if e1Wc == 1 and e2Wc == 1
            {
                switch .clipType
                {
                case .Intersection:
                    if e1Wc2 > 0 and e2Wc2 > 0
                    {
                        .addLocalMinPoly(e1, e2, pt)
                    }

                case .Union:
                    if e1Wc2 <= 0 and e2Wc2 <= 0
                    {
                        .addLocalMinPoly(e1, e2, pt)
                    }

                case .Difference:
                    if ((.edge(e1).polyType == .Clip) and (e1Wc2 > 0) and (e2Wc2 > 0)) or
                       ((.edge(e1).polyType == .Subject) and (e1Wc2 <= 0) and (e2Wc2 <= 0))
                    {
                        .addLocalMinPoly(e1, e2, pt)
                    }

                case .Xor:
                    .addLocalMinPoly(e1, e2, pt)
                }
            }
            else
            {
                .swapSides(e1, e2)
            }
        }
    }

    mtd insertLocalMinimaIntoAEL(botY: CInt)
        where ends .points
        where ends .records
    {
        var lm: LocalMinimum
        while .popLocalMinima(botY, ref lm)
        {
            let lb = lm.leftBound
            let rb = lm.rightBound

            var op1: PointId
            if not lb
            {
                .insertEdgeIntoAEL(rb, 0)
                .setWindingCount(rb)
                if .isContributing(rb)
                {
                    op1 = .addOutPt(rb, .edge(rb).bot)
                }
            }
            else if not rb
            {
                .insertEdgeIntoAEL(lb, 0)
                .setWindingCount(lb)
                if .isContributing(lb)
                {
                    op1 = .addOutPt(lb, .edge(lb).bot)
                }

                .insertScanbeam(.edge(lb).top.y)
            }
            else
            {
                .insertEdgeIntoAEL(lb, 0)
                .insertEdgeIntoAEL(rb, lb)
                .setWindingCount(lb)
                .edge(rb).windCnt  = .edge(lb).windCnt
                .edge(rb).windCnt2 = .edge(lb).windCnt2
                if .isContributing(lb)
                {
                    op1 = .addLocalMinPoly(lb, rb, .edge(lb).bot)
                }

                .insertScanbeam(.edge(lb).top.y)
            }

            if rb
            {
                if .isHorizontal(rb)
                {
                    .addEdgeToSEL(rb)
                    if .edge(rb).nextInLML
                    {
                        .insertScanbeam(.edge(.edge(rb).nextInLML).top.y)
                    }
                }
                else
                {
                    .insertScanbeam(.edge(rb).top.y)
                }
            }

            if not lb or not rb
            {
                continue
            }

            // if ? any output polygons share an edge, they'll need joining later ...
            if op1 and .isHorizontal(rb) and not .ghostJoinList.isEmpty() and (.edge(rb).windDelta != 0)
            {
                for i in .ghostJoinList.count
                {
                    let jr = .ghostJoinList[i]
                    if horzSegmentsOverlap(.point(jr.outPt1).pt.x, jr.offPt.x, .edge(rb).bot.x, .edge(rb).top.x)
                    {
                        .addJoin(jr.outPt1, op1, jr.offPt)
                    }
                }
            }

            if .edge(lb).outIdx >= 0 and
               .edge(lb).prevInAEL and
               .edge(.edge(lb).prevInAEL).curr.x == .edge(lb).bot.x and
               .edge(.edge(lb).prevInAEL).outIdx >= 0 and
               .slopesEqual(.edge(.edge(lb).prevInAEL).bot, .edge(.edge(lb).prevInAEL).top, .edge(lb).curr, .edge(lb).top) and
               (.edge(lb).windDelta != 0) and
               (.edge(.edge(lb).prevInAEL).windDelta != 0)
            {
                let op2 = .addOutPt(.edge(lb).prevInAEL, .edge(lb).bot)
                .addJoin(op1, op2, .edge(lb).top)
            }

            if .edge(lb).nextInAEL != rb
            {
                if .edge(rb).outIdx >= 0 and
                   .edge(.edge(rb).prevInAEL).outIdx >= 0 and
                   .slopesEqual(.edge(.edge(rb).prevInAEL).curr, .edge(.edge(rb).prevInAEL).top, .edge(rb).curr, .edge(rb).top) and
                   (.edge(rb).windDelta != 0) and
                   (.edge(.edge(rb).prevInAEL).windDelta != 0)
                {
                    let op2 = .addOutPt(.edge(rb).prevInAEL, .edge(rb).bot)
                    .addJoin(op1, op2, .edge(rb).top)
                }

                let e = .edge(lb).nextInAEL
                if e
                {
                    var en: EdgeId = e
                    while en != rb
                    {
                        .intersectEdges(rb, en, .edge(lb).curr)
                        en = .edge(en).nextInAEL
                    }
                }
            }
        }
    }

    mtd pointCount(pts: PointId)->s32
    {
        if not pts
        {
            return 0
        }

        var result    = 0
        var p: PointId = pts
        for
        {
            result += 1
            p      = .point(p).next
            if p == pts
            {
                break
            }
        }

        return result
    }

    mtd buildResult(polys: *ClipperPaths)
        where ends polys
    {
        polys.reserve(.polyOuts.count)
        for i in (.polyOuts).count
        {
            let outRec = .polyOuts[i]
            if not .record(outRec).pts
            {
                continue
            }

            var p   = .point(.record(outRec).pts).prev
            let cnt = .pointCount(p)
            if cnt < 2
            {
                continue
            }

            var pg: ClipperPath
            pg.reserve(cast(u64, cnt))
            for cnt
            {
                pg.add(.point(p).pt)
                p = .point(p).prev
            }

            polys.add(#move pg)
        }
    }

    mtd disposeAllOutRecs()
        where ends .points
        where ends .records
    {
        .polyOuts.clear()
        .records.clear()
        .points.clear()
    }

    mtd getBounds()->IntRect
    {
        var result: #returntype

        var lm = 0_u64
        if lm == .minimaList.count
        {
            return result
        }

        let firstLeftBound = .minimaList[lm].leftBound
        result.left   = .edge(firstLeftBound).bot.x
        result.top    = .edge(firstLeftBound).bot.y
        result.right  = .edge(firstLeftBound).bot.x
        result.bottom = .edge(firstLeftBound).bot.y

        while lm != .minimaList.count
        {
            let leftBound = .minimaList[lm].leftBound
            result.bottom = Math.max(result.bottom, .edge(leftBound).bot.y)
            var e = leftBound
            for
            {
                let bottomE = e
                while .edge(e).nextInLML
                {
                    if .edge(e).bot.x < result.left
                    {
                        result.left = .edge(e).bot.x
                    }

                    if .edge(e).bot.x > result.right
                    {
                        result.right = .edge(e).bot.x
                    }

                    e = .edge(e).nextInLML
                }

                result.left  = Math.min(result.left, .edge(e).bot.x)
                result.right = Math.max(result.right, .edge(e).bot.x)
                result.left  = Math.min(result.left, .edge(e).top.x)
                result.right = Math.max(result.right, .edge(e).top.x)
                result.top   = Math.min(result.top, .edge(e).top.y)
                if bottomE == .minimaList[lm].leftBound
                {
                    e = .minimaList[lm].rightBound
                }
                else
                {
                    break
                }
            }

            lm += 1
        }

        return result
    }
}
