// @LICENCE: BSL-1.0
// @ORIGIN: Clipper 6.4.2 by Angus Johnson, https://sourceforge.net/projects/polyclipping/
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#clipper

// This port exposes closed-path results. Open-path and PolyTree internals are retained for
// comparison with the reference, but no public operation enables them.

#global namespace Clipper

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

struct IntersectNode
{
    late edge1: *Edge
    late edge2: *Edge
    pt:         IntPoint
}

struct LocalMinimum
{
    y:          CInt
    leftBound:  maybe *Edge
    rightBound: maybe *Edge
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
    next:      maybe *Edge
    prev:      maybe *Edge
    nextInLML: maybe *Edge
    nextInAEL: maybe *Edge
    prevInAEL: maybe *Edge
    nextInSEL: maybe *Edge
    prevInSEL: maybe *Edge
}

struct OutRec
{
    idx:       s32
    isHole:    bool
    isOpen:    bool
    firstLeft: maybe *OutRec
    polyNd:    maybe *PolyNode
    pts:       maybe *OutPt
    bottomPt:  maybe *OutPt
}

struct OutPt
{
    idx:  s32
    pt:   IntPoint
    next: maybe *OutPt
    prev: maybe *OutPt
}

struct PolyNode
{
    index:    u32
    isOpen:   bool
    jointype: JoinType
    contour:  ClipperPath
    childs:   Array!{*PolyNode}
    parent:   maybe *PolyNode
}

impl PolyNode
{
    mtd addChild(child: *PolyNode)
        where .childs keeps child
        where child.parent keeps me
        where ends .childs
    {
        let cnt = cast(u32, .childs.count)
        .childs.add(child)
        child.parent = me
        child.index  = cnt
    }
}

struct Join
{
    late outPt1: *OutPt
    outPt2:      maybe *OutPt
    offPt:       IntPoint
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
        edgeList:          Array!{struct { edge: [*] Edge, rank: u64 }}     // Edge pool of the input paths.
        minimaList:        Array!{LocalMinimum}             // Local minima, in scanbeam order.
        polyOuts:          Array!{maybe *OutRec}            // Output records being stitched.
        joinList:          Array!{maybe *Join}              // Pending joins between output points.
        ghostJoinList:     Array!{maybe *Join}              // Joins deferred to a later scanbeam.
        intersectList:     Array!{maybe *IntersectNode}     // Intersections of the current scanbeam.
        scanBeamList:      Array!{CInt}                     // Scanbeam boundaries still to process.
        maximaList:        Array!{CInt}                     // Local maxima of the current scanbeam.
        clipFillType:      PolyFillType                     // Fill rule of the clip paths.
        subjFillType:      PolyFillType                     // Fill rule of the subject paths.
        clipType:          ClipType                         // Boolean operation being performed.
        currentLM:         u64                              // Index of the next local minimum to enter.
        activeEdges:       maybe *Edge                      // Active edge list of the current scanbeam.
        sortedEdges:       maybe *Edge                      // Sorted edge list used while resolving intersections.

        // Output records and points live exactly as long as one clipping operation: the sweep
        // creates them, tidying the result unlinks some of them, and the rest are released
        // together at the end. Handing every one to the allocator made releasing them cost
        // three times the sweep that produced them, so they are carved out of blocks the
        // transform owns and the whole set is reclaimed by resetting a cursor.
        outPtBlocks:   Array!{[*] OutPt}
        outPtBlock:    u64     // Block being carved from.
        outPtInBlock:  u64     // Records already carved out of it.
        outRecBlocks:  Array!{[*] OutRec}
        outRecBlock:   u64
        outRecInBlock: u64
    }
}

impl Transform
{
    #[Swag.Inline]
    func nnEdge(e: maybe *Edge)->*Edge => unwrap e
    #[Swag.Inline]
    func nnOutPt(p: maybe *OutPt)->*OutPt => unwrap p
    #[Swag.Inline]
    func nnOutRec(r: maybe *OutRec)->*OutRec => unwrap r
    #[Swag.Inline]
    func nnIntersect(n: maybe *IntersectNode)->*IntersectNode => unwrap n

    // Records carved per block. Large enough that a whole ordinary operation fits in one.
    private const RecordBlockSize = 512_u64

    // Releases edge and record storage owned by the transform.
    public mtd opDrop()
    {
        for it in .edgeList
        {
            Memory.delete(it.edge, it.rank)
        }

        for block in .outPtBlocks
        {
            Memory.delete(block, RecordBlockSize)
        }

        for block in .outRecBlocks
        {
            Memory.delete(block, RecordBlockSize)
        }
    }

    // Returns a zeroed output point from the current block.
    private mtd newOutPt()->*OutPt
    {
        if .outPtBlocks.isEmpty() or .outPtInBlock == RecordBlockSize
        {
            if not .outPtBlocks.isEmpty()
            {
                .outPtBlock += 1
            }

            if .outPtBlock == .outPtBlocks.count
            {
                .outPtBlocks.add(Memory.new!{OutPt}(RecordBlockSize))
            }

            .outPtInBlock = 0
        }

        let result = .outPtBlocks[.outPtBlock] + .outPtInBlock
        .outPtInBlock += 1
        Swag.init(result, 1)
        return result
    }

    // Returns a zeroed output record from the current block.
    private mtd newOutRec()->*OutRec
    {
        if .outRecBlocks.isEmpty() or .outRecInBlock == RecordBlockSize
        {
            if not .outRecBlocks.isEmpty()
            {
                .outRecBlock += 1
            }

            if .outRecBlock == .outRecBlocks.count
            {
                .outRecBlocks.add(Memory.new!{OutRec}(RecordBlockSize))
            }

            .outRecInBlock = 0
        }

        let result = .outRecBlocks[.outRecBlock] + .outRecInBlock
        .outRecInBlock += 1
        Swag.init(result, 1)
        return result
    }

    // Reclaims every record at once, keeping the blocks for the next operation.
    private mtd resetRecords()
    {
        .outPtBlock, .outPtInBlock   = 0
        .outRecBlock, .outRecInBlock = 0
    }

    // Runs one boolean operation over the paths added so far and replaces `solution` with its contours.
    //
    // A sweep that cannot order the intersections of one scanbeam is abandoned and the solution
    // comes back empty, which is what the reference library reports as a failed operation. That
    // needs three or more edges meeting so closely that no adjacent pair remains, and nothing has
    // yet produced one; the alternative — finishing the sweep on a beam that was never applied —
    // would hand back geometry no caller could tell apart from a good result.
    public mtd execute(clipT: ClipType, solution: *ClipperPaths, subjFillT, clipFillT: PolyFillType)
        where me keeps me
        where ends solution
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
        where me keeps me
    {
        var highI = cast(s64, pg.count) - 1
        if highI < 2
        {
            return
        }

        let pgBuf = pg.storage()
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

        var edges  = Memory.new!{Edge}(cast(u64, highI) + 1)
        var isFlat = true
        .edgeList.add({edge: edges, rank: cast(u64, highI) + 1})

        // 1. Basic (first) edge initialization ...
        edges[1].curr = pgBuf[1]
        .rangeTest(pgBuf[0])
        .rangeTest(pgBuf[highI])
        initEdge(ref edges[0], ref edges[1], ref edges[highI], pgBuf[0])
        initEdge(ref edges[highI], ref edges[0], ref edges[highI - 1], pgBuf[highI])
        for i in range(1_s64, highI).reversed()
        {
            .rangeTest(pgBuf[i])
            initEdge(ref edges[i], ref edges[i + 1], ref edges[i - 1], pgBuf[i])
        }

        var eStart = ref edges[0]

        // 2. Remove duplicate vertices, and (when closed) collinear edges ...
        var e:         *Edge = eStart
        var eLoopStop: *Edge = eStart
        for
        {
            let ec = e
            if ec.curr == nnEdge(ec.next).curr
            {
                if ec == ec.next
                {
                    break
                }

                if ec == eStart
                {
                    eStart = nnEdge(ec.next)
                }

                e         = removeEdge(ec)
                eLoopStop = e
                continue
            }

            if ec.prev == ec.next
            {
                break
            }

            if .slopesEqual(nnEdge(ec.prev).curr, ec.curr, nnEdge(ec.next).curr) and
               (not .preserveCollinear or not pt2IsBetweenPt1AndPt3(nnEdge(ec.prev).curr, ec.curr, nnEdge(ec.next).curr))
            {
                if ec == eStart
                {
                    eStart = nnEdge(ec.next)
                }

                let er = removeEdge(ec)
                e         = nnEdge(er.prev)
                eLoopStop = e
                continue
            }

            e = nnEdge(ec.next)
            if e == eLoopStop
            {
                break
            }
        }

        let eh = e
        if eh.prev == eh.next
        {
            return
        }

        // 3. Do second stage of edge initialization ...
        e = eStart
        for
        {
            let ec = e
            initEdge2(ec, polyType)
            e = nnEdge(ec.next)
            if isFlat and e.curr.y != eStart.curr.y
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
        if nnEdge(ef.prev).bot == nnEdge(ef.prev).top
        {
            e = nnEdge(ef.next)
        }

        var leftBoundIsForward: bool
        var eMin: maybe *Edge
        for
        {
            e = findNextLocMin(e)
            if e == eMin
            {
                break
            }
            else if not eMin
            {
                eMin = e
            }

            var locMin: LocalMinimum
            locMin.y = e.bot.y
            if e.dx < nnEdge(e.prev).dx
            {
                locMin.leftBound   = e.prev
                locMin.rightBound  = e
                leftBoundIsForward = false
            }
            else
            {
                locMin.leftBound   = e
                locMin.rightBound  = e.prev
                leftBoundIsForward = true
            }

            let leftBound  = nnEdge(locMin.leftBound)
            let rightBound = nnEdge(locMin.rightBound)
            if leftBound.next == locMin.rightBound
            {
                leftBound.windDelta = -1
            }
            else
            {
                leftBound.windDelta = 1
            }

            rightBound.windDelta = -leftBound.windDelta

            e = .processBound(leftBound, leftBoundIsForward)
            if e.outIdx == Skip
            {
                e = .processBound(e, leftBoundIsForward)
            }

            var e2 = .processBound(rightBound, not leftBoundIsForward)
            if e2.outIdx == Skip
            {
                e2 = .processBound(e2, not leftBoundIsForward)
            }

            if leftBound.outIdx == Skip
            {
                locMin.leftBound = null
            }
            else if rightBound.outIdx == Skip
            {
                locMin.rightBound = null
            }

            .minimaList.add(locMin)
            if not leftBoundIsForward
            {
                e = e2
            }
        }
    }

    func initEdge(e, eNext, ePrev: *Edge, pt: IntPoint)
        where e.next keeps eNext
        where e.prev keeps ePrev
    {
        e.next   = eNext
        e.prev   = ePrev
        e.curr   = pt
        e.outIdx = Unassigned
    }

    func initEdge2(e: *Edge, pt: PolyType)
    {
        let next = nnEdge(e.next)
        if e.curr.y >= next.curr.y
        {
            e.bot = e.curr
            e.top = next.curr
        }
        else
        {
            e.top = e.curr
            e.bot = next.curr
        }

        setDx(e)
        e.polyType = pt
    }

    func setDx(e: *Edge)
    {
        let dy = e.top.y - e.bot.y
        if dy == 0
        {
            e.dx = HorizontalVal
        }
        else
        {
            e.dx = cast(f64, (e.top.x - e.bot.x)) / dy
        }
    }

    func removeEdge(e: *Edge)->*Edge
    {
        let prev = nnEdge(e.prev)
        let next = nnEdge(e.next)
        prev.next = e.next
        next.prev = e.prev
        e.prev    = null
        return next
    }

    mtd addJoin(op1, op2: *OutPt, offPt: IntPoint)
        where ends .joinList
    {
        let j = Memory.new!{Join}()
        j.outPt1 = op1
        j.outPt2 = op2
        j.offPt  = offPt
        .joinList.add(j)
    }

    mtd slopesEqual(e1: *Edge, e2: *Edge)->bool
    {
        if .useFullRange
        {
            let v1 = Math.Int128.mul(e1.top.y - e1.bot.y, e2.top.x - e2.bot.x)
            let v2 = Math.Int128.mul(e1.top.x - e1.bot.x, e2.top.y - e2.bot.y)
            return v1 == v2
        }

        return (e1.top.y - e1.bot.y) * (e2.top.x - e2.bot.x) == (e1.top.x - e1.bot.x) * (e2.top.y - e2.bot.y)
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
    func isHorizontal(e: *Edge)->bool => e.dx == HorizontalVal

    #[Swag.Inline]
    func reverseHorizontal(e: *Edge)
    {
        swap(ref e.top.x, ref e.bot.x)
    }

    func findNextLocMin(edge: *Edge)->*Edge
    {
        var e = edge
        for
        {
            while e.bot != nnEdge(e.prev).bot or e.curr == e.top
            {
                e = nnEdge(e.next)
            }

            if not isHorizontal(e) and not isHorizontal(nnEdge(e.prev))
            {
                break
            }

            while isHorizontal(nnEdge(e.prev))
            {
                e = nnEdge(e.prev)
            }

            let e2 = e
            while isHorizontal(e)
            {
                e = nnEdge(e.next)
            }

            if e.top.y == nnEdge(e.prev).bot.y
            {
                continue
            }

            if nnEdge(e2.prev).bot.x < e.bot.x
            {
                e = e2
            }

            break
        }

        return e
    }

    mtd processBound(edge: *Edge, nextIsForward: bool)->*Edge
    {
        var e      = edge
        var result = e

        if e.outIdx == Skip
        {
            if nextIsForward
            {
                while e.top.y == nnEdge(e.next).bot.y
                {
                    e = nnEdge(e.next)
                }

                while e != result and isHorizontal(e)
                {
                    e = nnEdge(e.prev)
                }
            }
            else
            {
                while e.top.y == nnEdge(e.prev).bot.y
                {
                    e = nnEdge(e.prev)
                }

                while e != result and isHorizontal(e)
                {
                    e = nnEdge(e.next)
                }
            }

            if e == result
            {
                if nextIsForward
                {
                    result = nnEdge(e.next)
                }
                else
                {
                    result = nnEdge(e.prev)
                }
            }
            else
            {
                if nextIsForward
                {
                    e = nnEdge(result.next)
                }
                else
                {
                    e = nnEdge(result.prev)
                }

                let locMin = LocalMinimum{y: e.bot.y, rightBound: e}
                e.windDelta = 0
                result      = .processBound(e, nextIsForward)
                .minimaList.add(locMin)
            }

            return nnEdge(result)
        }

        var eStart: *Edge
        if isHorizontal(e)
        {
            if nextIsForward
            {
                eStart = nnEdge(e.prev)
            }
            else
            {
                eStart = nnEdge(e.next)
            }

            if isHorizontal(eStart)
            {
                if eStart.bot.x != e.bot.x and eStart.top.x != e.bot.x
                {
                    reverseHorizontal(e)
                }
            }
            else if eStart.bot.x != e.bot.x
            {
                reverseHorizontal(e)
            }
        }

        eStart = e
        if nextIsForward
        {
            while result.top.y == nnEdge(result.next).bot.y and nnEdge(result.next).outIdx != Skip
            {
                result = nnEdge(result.next)
            }

            if isHorizontal(nnEdge(result)) and nnEdge(result.next).outIdx != Skip
            {
                var horz = result
                while isHorizontal(nnEdge(horz.prev))
                {
                    horz = nnEdge(horz.prev)
                }

                if nnEdge(horz.prev).top.x > nnEdge(result.next).top.x
                {
                    result = nnEdge(horz.prev)
                }
            }

            while e != result
            {
                e.nextInLML = e.next
                if isHorizontal(e) and e != eStart and e.bot.x != nnEdge(e.prev).top.x
                {
                    reverseHorizontal(e)
                }

                e = nnEdge(e.next)
            }

            if isHorizontal(e) and e != eStart and e.bot.x != nnEdge(e.prev).top.x
            {
                reverseHorizontal(e)
            }

            result = nnEdge(result.next)
        }
        else
        {
            while result.top.y == nnEdge(result.prev).bot.y and nnEdge(result.prev).outIdx != Skip
            {
                result = nnEdge(result.prev)
            }

            if isHorizontal(nnEdge(result)) and nnEdge(result.prev).outIdx != Skip
            {
                var horz = result
                while isHorizontal(nnEdge(horz.next))
                {
                    horz = nnEdge(horz.next)
                }

                if nnEdge(horz.next).top.x == nnEdge(result.prev).top.x or nnEdge(horz.next).top.x > nnEdge(result.prev).top.x
                {
                    result = nnEdge(horz.next)
                }
            }

            while e != result
            {
                e.nextInLML = e.prev
                if isHorizontal(e) and e != eStart and e.bot.x != nnEdge(e.next).top.x
                {
                    reverseHorizontal(e)
                }

                e = nnEdge(e.prev)
            }

            if isHorizontal(e) and e != eStart and e.bot.x != nnEdge(e.next).top.x
            {
                reverseHorizontal(e)
            }

            result = nnEdge(result.prev)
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
        for lm in .minimaList
        {
            .insertScanbeam(lm.y)
            var e = lm.leftBound
            if e
            {
                e.curr   = e.bot
                e.side   = .Left
                e.outIdx = Unassigned
            }

            e = lm.rightBound
            if e
            {
                e.curr   = e.bot
                e.side   = .Right
                e.outIdx = Unassigned
            }
        }

        .activeEdges = null
        .currentLM   = 0
    }

    #[Swag.Inline]
    mtd localMinimaPending()->bool => .currentLM != .minimaList.count

    mtd deleteFromSEL(e: *Edge)
        where .sortedEdges keeps e
    {
        let selPrev = e.prevInSEL
        let selNext = e.nextInSEL
        if not selPrev and not selNext and e != .sortedEdges
        {
            return
        }

        if selPrev
        {
            selPrev.nextInSEL = selNext
        }
        else
        {
            .sortedEdges = selNext
        }

        if selNext
        {
            selNext.prevInSEL = selPrev
        }

        e.nextInSEL, e.prevInSEL = null
    }

    mtd popEdgeFromSEL(edge: *maybe *Edge)->bool
        where edge keeps me
    {
        if not .sortedEdges
        {
            return false
        }

        deref edge = .sortedEdges
        .deleteFromSEL(nnEdge(.sortedEdges))
        return true
    }

    mtd processHorizontals()
    {
        var horzEdge: maybe *Edge
        while .popEdgeFromSEL(ref horzEdge)
        {
            .processHorizontal(nnEdge(horzEdge))
        }
    }

    func getHorzDirection(horzEdge: *Edge, dir: *Direction, left, right: *CInt)
    {
        if horzEdge.bot.x < horzEdge.top.x
        {
            deref left  = horzEdge.bot.x
            deref right = horzEdge.top.x
            deref dir   = .LeftToRight
        }
        else
        {
            deref left  = horzEdge.top.x
            deref right = horzEdge.bot.x
            deref dir   = .RightToLeft
        }
    }

    func getMaximaPair(e: *Edge)->maybe *Edge
    {
        let next = nnEdge(e.next)
        let prev = nnEdge(e.prev)
        if (next.top == e.top) and not next.nextInLML
        {
            return e.next
        }
        else if (prev.top == e.top) and not prev.nextInLML
        {
            return e.prev
        }

        return null
    }

    func getNextInAEL(e: *Edge, dir: Direction)->maybe *Edge => dir == .LeftToRight ? e.nextInAEL : e.prevInAEL

    mtd getLastOutPt(e: *Edge)->*OutPt
    {
        let outRec = nnOutRec(.polyOuts[e.outIdx])
        if e.side == .Left
        {
            return nnOutPt(outRec.pts)
        }
        else
        {
            return nnOutPt(nnOutPt(outRec.pts).prev)
        }
    }

    mtd addGhostJoin(op: *OutPt, offPt: IntPoint)
        where ends .ghostJoinList
    {
        let j = Memory.new!{Join}()
        j.outPt1 = op
        j.outPt2 = null
        j.offPt  = offPt
        .ghostJoinList.add(j)
    }

    mtd processHorizontal(hE: *Edge)
    {
        var horzEdge: *Edge = hE

        var dir: Direction
        var horzLeft, horzRight: CInt

        let isOpen = (horzEdge.windDelta == 0)
        getHorzDirection(horzEdge, ref dir, ref horzLeft, ref horzRight)

        var eLastHorz: *Edge = hE
        while eLastHorz.nextInLML and isHorizontal(nnEdge(eLastHorz.nextInLML))
        {
            eLastHorz = nnEdge(eLastHorz.nextInLML)
        }

        var eMaxPair: maybe *Edge
        if not eLastHorz.nextInLML
        {
            eMaxPair = getMaximaPair(eLastHorz)
        }

        var maxIt, maxRit: u64
        if not .maximaList.isEmpty()
        {
            let maximaBuf = .maximaList.storage()
            if dir == .LeftToRight
            {
                maxIt = 0
                while maxIt != .maximaList.count and maximaBuf[maxIt] <= horzEdge.bot.x
                {
                    maxIt += 1
                }

                if maxIt != .maximaList.count and maximaBuf[maxIt] >= eLastHorz.top.x
                {
                    maxIt = .maximaList.count
                }
            }
            else
            {
                maxRit = .maximaList.count - #wrap 1
                while maxRit != Swag.U64.Max and maximaBuf[maxRit] > horzEdge.bot.x
                {
                    maxRit = maxRit - #wrap 1
                }

                if maxRit != Swag.U64.Max and maximaBuf[maxRit] <= eLastHorz.top.x
                {
                    maxRit = Swag.U64.Max
                }
            }
        }

        var op1: maybe *OutPt
        for
        {
            let isLastHorz = (horzEdge == eLastHorz)
            var e = getNextInAEL(horzEdge, dir)
            while e
            {
                if not .maximaList.isEmpty()
                {
                    let maximaBuf = .maximaList.storage()
                    if dir == .LeftToRight
                    {
                        while maxIt != .maximaList.count and maximaBuf[maxIt] < e.curr.x
                        {
                            if horzEdge.outIdx >= 0 and not isOpen
                            {
                                .addOutPt(horzEdge, IntPoint{maximaBuf[maxIt], horzEdge.bot.y})
                            }

                            maxIt += 1
                        }
                    }
                    else
                    {
                        while maxRit != Swag.U64.Max and maximaBuf[maxRit] > e.curr.x
                        {
                            if horzEdge.outIdx >= 0 and not isOpen
                            {
                                .addOutPt(horzEdge, IntPoint{maximaBuf[maxRit], horzEdge.bot.y})
                            }

                            maxRit = maxRit - #wrap 1
                        }
                    }
                }

                if (dir == .LeftToRight and e.curr.x > horzRight) or (dir == .RightToLeft and e.curr.x < horzLeft)
                {
                    break
                }

                if e.curr.x == horzEdge.top.x and horzEdge.nextInLML and e.dx < horzEdge.nextInLML.dx
                {
                    break
                }

                if horzEdge.outIdx >= 0 and not isOpen
                {
                    op1 = .addOutPt(horzEdge, e.curr)
                    var eNextHorz = .sortedEdges
                    while eNextHorz
                    {
                        if eNextHorz.outIdx >= 0 and
                           horzSegmentsOverlap(horzEdge.bot.x, horzEdge.top.x, eNextHorz.bot.x, eNextHorz.top.x)
                        {
                            let op2 = .getLastOutPt(nnEdge(eNextHorz))
                            .addJoin(nnOutPt(op2), nnOutPt(op1), eNextHorz.top)
                        }

                        eNextHorz = eNextHorz.nextInSEL
                    }

                    .addGhostJoin(nnOutPt(op1), horzEdge.bot)
                }

                if e == eMaxPair and isLastHorz and eMaxPair
                {
                    if horzEdge.outIdx >= 0
                    {
                        .addLocalMaxPoly(horzEdge, nnEdge(eMaxPair), horzEdge.top)
                    }

                    .deleteFromAEL(horzEdge)
                    .deleteFromAEL(nnEdge(eMaxPair))
                    return
                }

                if dir == .LeftToRight
                {
                    let pt = IntPoint{e.curr.x, horzEdge.curr.y}
                    .intersectEdges(horzEdge, nnEdge(e), pt)
                }
                else
                {
                    let pt = IntPoint{e.curr.x, horzEdge.curr.y}
                    .intersectEdges(nnEdge(e), horzEdge, pt)
                }

                let eNext = getNextInAEL(nnEdge(e), dir)
                .swapPositionsInAEL(horzEdge, nnEdge(e))
                e = eNext
            }

            if not horzEdge.nextInLML or not isHorizontal(nnEdge(horzEdge.nextInLML))
            {
                break
            }

            horzEdge = .updateEdgeIntoAEL(horzEdge)
            if horzEdge.outIdx >= 0
            {
                .addOutPt(horzEdge, horzEdge.bot)
            }

            getHorzDirection(horzEdge, ref dir, ref horzLeft, ref horzRight)
        }

        if horzEdge.outIdx >= 0 and not op1
        {
            op1 = .getLastOutPt(horzEdge)
            var eNextHorz = .sortedEdges
            while eNextHorz
            {
                if eNextHorz.outIdx >= 0 and
                   horzSegmentsOverlap(horzEdge.bot.x, horzEdge.top.x, eNextHorz.bot.x, eNextHorz.top.x)
                {
                    let op2 = .getLastOutPt(nnEdge(eNextHorz))
                    .addJoin(nnOutPt(op2), nnOutPt(op1), eNextHorz.top)
                }

                eNextHorz = eNextHorz.nextInSEL
            }

            .addGhostJoin(nnOutPt(op1), horzEdge.top)
        }

        if horzEdge.nextInLML
        {
            if horzEdge.outIdx >= 0
            {
                op1      = .addOutPt(horzEdge, horzEdge.top)
                horzEdge = .updateEdgeIntoAEL(horzEdge)
                if horzEdge.windDelta == 0
                {
                    return
                }

                let ePrev = horzEdge.prevInAEL
                let eNext = horzEdge.nextInAEL
                if ePrev and
                   ePrev.curr.x == horzEdge.bot.x and
                   ePrev.curr.y == horzEdge.bot.y and
                   ePrev.windDelta != 0 and
                   ePrev.outIdx >= 0 and
                   ePrev.curr.y > ePrev.top.y and
                   .slopesEqual(horzEdge, nnEdge(ePrev))
                {
                    let op2 = .addOutPt(nnEdge(ePrev), horzEdge.bot)
                    .addJoin(nnOutPt(op1), op2, horzEdge.top)
                }
                else if eNext and
                        eNext.curr.x == horzEdge.bot.x and
                        eNext.curr.y == horzEdge.bot.y and
                        eNext.windDelta != 0 and
                        eNext.outIdx >= 0 and
                        eNext.curr.y > eNext.top.y and
                        .slopesEqual(horzEdge, nnEdge(eNext))
                {
                    let op2 = .addOutPt(nnEdge(eNext), horzEdge.bot)
                    .addJoin(nnOutPt(op1), op2, horzEdge.top)
                }
            }
            else
            {
                horzEdge = .updateEdgeIntoAEL(horzEdge)
            }
        }
        else
        {
            if horzEdge.outIdx >= 0
            {
                .addOutPt(horzEdge, horzEdge.top)
            }

            .deleteFromAEL(horzEdge)
        }
    }

    mtd updateEdgeIntoAEL(e: *Edge)->*Edge
        where result from e
        where .activeEdges keeps e
        where ends .scanBeamList
    {
        let eNew = unwrap e.nextInLML
        eNew.outIdx = e.outIdx
        let aelPrev = e.prevInAEL
        let aelNext = e.nextInAEL
        if aelPrev
        {
            aelPrev.nextInAEL = e.nextInLML
        }
        else
        {
            .activeEdges = e.nextInLML
        }

        if aelNext
        {
            aelNext.prevInAEL = e.nextInLML
        }

        eNew.side      = e.side
        eNew.windDelta = e.windDelta
        eNew.windCnt   = e.windCnt
        eNew.windCnt2  = e.windCnt2
        eNew.curr      = eNew.bot
        eNew.prevInAEL = aelPrev
        eNew.nextInAEL = aelNext
        if not isHorizontal(eNew)
        {
            .insertScanbeam(eNew.top.y)
        }

        return eNew
    }

    mtd swapPositionsInAEL(edge1, edge2: *Edge)
        where .activeEdges keeps edge1
        where .activeEdges keeps edge2
        where edge1.nextInAEL keeps edge2
        where edge1.nextInAEL.prevInAEL keeps edge2
        where edge1.prevInAEL keeps edge2
        where edge1.prevInAEL.nextInAEL keeps edge2
        where edge2.nextInAEL keeps edge1
        where edge2.nextInAEL.prevInAEL keeps edge1
        where edge2.prevInAEL keeps edge1
        where edge2.prevInAEL.nextInAEL keeps edge1
    {
        if edge1.nextInAEL == edge1.prevInAEL or edge2.nextInAEL == edge2.prevInAEL
        {
            return
        }

        if edge1.nextInAEL == edge2
        {
            let next = edge2.nextInAEL
            if next
            {
                next.prevInAEL = edge1
            }

            let prev = edge1.prevInAEL
            if prev
            {
                prev.nextInAEL = edge2
            }

            edge2.prevInAEL = prev
            edge2.nextInAEL = edge1
            edge1.prevInAEL = edge2
            edge1.nextInAEL = next
        }
        else if edge2.nextInAEL == edge1
        {
            let next = edge1.nextInAEL
            if next
            {
                next.prevInAEL = edge2
            }

            let prev = edge2.prevInAEL
            if prev
            {
                prev.nextInAEL = edge1
            }

            edge1.prevInAEL = prev
            edge1.nextInAEL = edge2
            edge2.prevInAEL = edge1
            edge2.nextInAEL = next
        }
        else
        {
            let next = edge1.nextInAEL
            let prev = edge1.prevInAEL
            edge1.nextInAEL = edge2.nextInAEL
            if edge1.nextInAEL
            {
                edge1.nextInAEL.prevInAEL = edge1
            }

            edge1.prevInAEL = edge2.prevInAEL
            if edge1.prevInAEL
            {
                edge1.prevInAEL.nextInAEL = edge1
            }

            edge2.nextInAEL = next
            if edge2.nextInAEL
            {
                edge2.nextInAEL.prevInAEL = edge2
            }

            edge2.prevInAEL = prev
            if edge2.prevInAEL
            {
                edge2.prevInAEL.nextInAEL = edge2
            }
        }

        if not edge1.prevInAEL
        {
            .activeEdges = edge1
        }
        else if not edge2.prevInAEL
        {
            .activeEdges = edge2
        }
    }

    mtd deleteFromAEL(e: *Edge)
        where .activeEdges keeps e
    {
        let aelPrev = e.prevInAEL
        let aelNext = e.nextInAEL
        if not aelPrev and not aelNext and e != .activeEdges
        {
            return
        }

        if aelPrev
        {
            aelPrev.nextInAEL = aelNext
        }
        else
        {
            .activeEdges = aelNext
        }

        if aelNext
        {
            aelNext.prevInAEL = aelPrev
        }

        e.nextInAEL = null
        e.prevInAEL = null
    }

    mtd clearJoins()
    {
        for p in .joinList
        {
            Memory.delete(p)
        }

        .joinList.clear()
    }

    mtd clearGhostJoins()
    {
        for p in .ghostJoinList
        {
            Memory.delete(p)
        }

        .ghostJoinList.clear()
    }

    // Sweeps the scanbeams and stitches the output records. Reports whether every scanbeam was
    // applied; nothing having to be swept at all is not a failure.
    mtd executeInternal()->bool
    {
        .reset()
        .maximaList.clear()
        .sortedEdges = null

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
            for outRecIt in .polyOuts
            {
                let outRec = nnOutRec(outRecIt)
                if not outRec.pts or outRec.isOpen
                {
                    continue
                }

                if (outRec.isHole != .reverseOutput) == (area(nnOutPt(outRec.pts)) > 0)
                {
                    reversePolyPtLinks(nnOutPt(outRec.pts))
                }
            }

            if .joinList.count
            {
                .joinCommonEdges()
            }

            for outRecIt in .polyOuts
            {
                let outRec = nnOutRec(outRecIt)
                if not outRec.pts
                {
                    continue
                }

                if outRec.isOpen
                {
                    fixupOutPolyline(outRec)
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
        where ends .outRecBlocks
        where ends .polyOuts
    {
        var outrecIndex = 0_u64
        while outrecIndex < .polyOuts.count
        {
            let outrec = nnOutRec(.polyOuts[outrecIndex])
            defer outrecIndex += 1

            var op = outrec.pts
            if not op or outrec.isOpen
            {
                continue
            }

            var opn: *OutPt = op
            for
            {
                var op2 = nnOutPt(opn.next)
                while op2 != outrec.pts
                {
                    if opn.pt == op2.pt and op2.next != opn and op2.prev != opn
                    {
                        let op3 = nnOutPt(opn.prev)
                        let op4 = nnOutPt(op2.prev)
                        opn.prev = op4
                        op4.next = opn
                        op2.prev = op3
                        op3.next = op2

                        outrec.pts = opn
                        let outrec2 = .createOutRec()
                        outrec2.pts = op2
                        updateOutPtIdxs(outrec2)
                        if poly2ContainsPoly1(outrec2.pts, outrec.pts)
                        {
                            outrec2.isHole    = not outrec.isHole
                            outrec2.firstLeft = outrec
                            if .usingPolyTree
                            {
                                .fixupFirstLefts2(outrec2, nnOutRec(outrec))
                            }
                        }
                        else if poly2ContainsPoly1(outrec.pts, outrec2.pts)
                        {
                            outrec2.isHole    = outrec.isHole
                            outrec.isHole     = not outrec2.isHole
                            outrec2.firstLeft = outrec.firstLeft
                            outrec.firstLeft  = outrec2
                            if .usingPolyTree
                            {
                                .fixupFirstLefts2(nnOutRec(outrec), outrec2)
                            }
                        }
                        else
                        {
                            outrec2.isHole    = outrec.isHole
                            outrec2.firstLeft = outrec.firstLeft
                            if .usingPolyTree
                            {
                                .fixupFirstLefts1(nnOutRec(outrec), outrec2)
                            }
                        }

                        op2 = opn
                    }

                    op2 = nnOutPt(op2.next)
                }

                opn = nnOutPt(opn.next)
                if opn == outrec.pts
                {
                    break
                }
            }
        }
    }

    func fixupOutPolyline(outrec: *OutRec)
    {
        var pp     = nnOutPt(outrec.pts)
        var lastpp = nnOutPt(pp.prev)
        while pp != lastpp
        {
            pp = nnOutPt(pp.next)
            if pp.pt == nnOutPt(pp.prev).pt
            {
                if pp == lastpp
                {
                    lastpp = nnOutPt(pp.prev)
                }

                let tmppp = nnOutPt(pp.prev)
                tmppp.next = pp.next
                nnOutPt(pp.next).prev = tmppp
                pp         = tmppp
            }
        }

        if pp == pp.prev
        {
            outrec.pts = null
        }
    }

    mtd fixupOutPolygon(outrec: *OutRec)
    {
        outrec.bottomPt = null
        var pp = nnOutPt(outrec.pts)
        let preserveCol = .preserveCollinear or .strictSimple

        var lastOK: maybe *OutPt
        for
        {
            if pp.prev == pp or pp.prev == pp.next
            {
                outrec.pts = null
                return
            }

            let ppPrev = nnOutPt(pp.prev)
            let ppNext = nnOutPt(pp.next)
            if (pp.pt == ppNext.pt) or
               (pp.pt == ppPrev.pt) or
               (.slopesEqual(ppPrev.pt, pp.pt, ppNext.pt) and
                (not preserveCol or not pt2IsBetweenPt1AndPt3(ppPrev.pt, pp.pt, ppNext.pt)))
            {
                lastOK      = null
                ppPrev.next = pp.next
                ppNext.prev = pp.prev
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

        outrec.pts = pp
    }

    mtd getOutRec(idx: s32)->*OutRec
    {
        var outrec = nnOutRec(.polyOuts[idx])
        while outrec != .polyOuts[outrec.idx]
        {
            outrec = nnOutRec(.polyOuts[outrec.idx])
        }

        return outrec
    }

    mtd joinPoints(j: *Join, outRec1, outRec2: *OutRec)->bool
    {
        var op1 = nnOutPt(j.outPt1)
        var op2 = nnOutPt(j.outPt2)

        let isHorizontal = (op1.pt.y == j.offPt.y)

        var op1b, op2b: *OutPt
        if isHorizontal and (j.offPt == op1.pt) and (j.offPt == op2.pt)
        {
            if outRec1 != outRec2
            {
                return false
            }

            op1b = nnOutPt(op1.next)
            while op1b != op1 and (op1b.pt == j.offPt)
            {
                op1b = nnOutPt(op1b.next)
            }

            let reverse1 = (op1b.pt.y > j.offPt.y)
            op2b = nnOutPt(op2.next)
            while op2b != op2 and (op2b.pt == j.offPt)
            {
                op2b = nnOutPt(op2b.next)
            }

            let reverse2 = (op2b.pt.y > j.offPt.y)
            if reverse1 == reverse2
            {
                return false
            }

            if reverse1
            {
                op1b      = .dupOutPt(op1, false)
                op2b      = .dupOutPt(op2, true)
                op1.prev  = op2
                op2.next  = op1
                op1b.next = op2b
                op2b.prev = op1b
                j.outPt1  = op1
                j.outPt2  = op1b
                return true
            }

            op1b      = .dupOutPt(op1, true)
            op2b      = .dupOutPt(op2, false)
            op1.next  = op2
            op2.prev  = op1
            op1b.prev = op2b
            op2b.next = op1b
            j.outPt1  = op1
            j.outPt2  = op1b
            return true
        }

        if isHorizontal
        {
            op1b = op1
            while nnOutPt(op1.prev).pt.y == op1.pt.y and op1.prev != op1b and op1.prev != op2
            {
                op1 = nnOutPt(op1.prev)
            }

            while nnOutPt(op1b.next).pt.y == op1b.pt.y and op1b.next != op1 and op1b.next != op2
            {
                op1b = nnOutPt(op1b.next)
            }

            if op1b.next == op1 or op1b.next == op2
            {
                return false
            }

            op2b = op2
            while nnOutPt(op2.prev).pt.y == op2.pt.y and op2.prev != op2b and op2.prev != op1b
            {
                op2 = nnOutPt(op2.prev)
            }

            while nnOutPt(op2b.next).pt.y == op2b.pt.y and op2b.next != op2 and op2b.next != op1
            {
                op2b = nnOutPt(op2b.next)
            }

            if op2b.next == op2 or op2b.next == op1
            {
                return false
            }

            var left, right: CInt
            if not getOverlap(op1.pt.x, op1b.pt.x, op2.pt.x, op2b.pt.x, ref left, ref right)
            {
                return false
            }

            var pt: IntPoint
            var discardLeftSide: bool
            if op1.pt.x >= left and op1.pt.x <= right
            {
                pt = op1.pt
                discardLeftSide = (op1.pt.x > op1b.pt.x)
            }
            else if op2.pt.x >= left and op2.pt.x <= right
            {
                pt = op2.pt
                discardLeftSide = (op2.pt.x > op2b.pt.x)
            }
            else if op1b.pt.x >= left and op1b.pt.x <= right
            {
                pt = op1b.pt
                discardLeftSide = op1b.pt.x > op1.pt.x
            }
            else
            {
                pt = op2b.pt
                discardLeftSide = (op2b.pt.x > op2.pt.x)
            }

            j.outPt1 = op1
            j.outPt2 = op2
            return .joinHorz(op1, op1b, op2, op2b, pt, discardLeftSide)
        }

        op1b = nnOutPt(op1.next)
        while (op1b.pt == op1.pt) and (op1b != op1)
        {
            op1b = nnOutPt(op1b.next)
        }

        let reverse1 = ((op1b.pt.y > op1.pt.y) or not .slopesEqual(op1.pt, op1b.pt, j.offPt))
        if reverse1
        {
            op1b = nnOutPt(op1.prev)
            while (op1b.pt == op1.pt) and (op1b != op1)
            {
                op1b = nnOutPt(op1b.prev)
            }

            if (op1b.pt.y > op1.pt.y) or not .slopesEqual(op1.pt, op1b.pt, j.offPt)
            {
                return false
            }
        }

        op2b = nnOutPt(op2.next)
        while (op2b.pt == op2.pt) and (op2b != op2)
        {
            op2b = nnOutPt(op2b.next)
        }

        let reverse2 = ((op2b.pt.y > op2.pt.y) or not .slopesEqual(op2.pt, op2b.pt, j.offPt))
        if reverse2
        {
            op2b = nnOutPt(op2.prev)
            while (op2b.pt == op2.pt) and (op2b != op2)
            {
                op2b = nnOutPt(op2b.prev)
            }

            if (op2b.pt.y > op2.pt.y) or not .slopesEqual(op2.pt, op2b.pt, j.offPt)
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
            op1.prev  = op2
            op2.next  = op1
            op1b.next = op2b
            op2b.prev = op1b
            j.outPt1  = op1
            j.outPt2  = op1b
            return true
        }

        op1b      = .dupOutPt(op1, true)
        op2b      = .dupOutPt(op2, false)
        op1.next  = op2
        op2.prev  = op1
        op1b.prev = op2b
        op2b.next = op1b
        j.outPt1  = op1
        j.outPt2  = op1b
        return true
    }

    mtd joinHorz(op1P, op1bP, op2P, op2bP: *OutPt, pt: IntPoint, discardLeft: bool)->bool
    {
        var op1  = op1P
        var op1b = op1bP
        var op2  = op2P
        var op2b = op2bP

        let dir1 = op1.pt.x > op1b.pt.x ? Direction.RightToLeft : Direction.LeftToRight
        let dir2 = op2.pt.x > op2b.pt.x ? Direction.RightToLeft : Direction.LeftToRight
        if dir1 == dir2
        {
            return false
        }

        if dir1 == .LeftToRight
        {
            while nnOutPt(op1.next).pt.x <= pt.x and
                  nnOutPt(op1.next).pt.x >= op1.pt.x and
                  nnOutPt(op1.next).pt.y == pt.y
            {
                op1 = nnOutPt(op1.next)
            }

            if discardLeft and (op1.pt.x != pt.x)
            {
                op1 = nnOutPt(op1.next)
            }

            op1b = .dupOutPt(op1, not discardLeft)
            if op1b.pt != pt
            {
                op1    = op1b
                op1.pt = pt
                op1b   = .dupOutPt(op1, not discardLeft)
            }
        }
        else
        {
            while nnOutPt(op1.next).pt.x >= pt.x and
                  nnOutPt(op1.next).pt.x <= op1.pt.x and
                  nnOutPt(op1.next).pt.y == pt.y
            {
                op1 = nnOutPt(op1.next)
            }

            if not discardLeft and (op1.pt.x != pt.x)
            {
                op1 = nnOutPt(op1.next)
            }

            op1b = .dupOutPt(op1, discardLeft)
            if op1b.pt != pt
            {
                op1    = op1b
                op1.pt = pt
                op1b   = .dupOutPt(op1, discardLeft)
            }
        }

        if dir2 == .LeftToRight
        {
            while nnOutPt(op2.next).pt.x <= pt.x and
                  nnOutPt(op2.next).pt.x >= op2.pt.x and
                  nnOutPt(op2.next).pt.y == pt.y
            {
                op2 = nnOutPt(op2.next)
            }

            if discardLeft and (op2.pt.x != pt.x)
            {
                op2 = nnOutPt(op2.next)
            }

            op2b = .dupOutPt(op2, not discardLeft)
            if op2b.pt != pt
            {
                op2    = op2b
                op2.pt = pt
                op2b   = .dupOutPt(op2, not discardLeft)
            }
        }
        else
        {
            while nnOutPt(op2.next).pt.x >= pt.x and
                  nnOutPt(op2.next).pt.x <= op2.pt.x and
                  nnOutPt(op2.next).pt.y == pt.y
            {
                op2 = nnOutPt(op2.next)
            }

            if not discardLeft and (op2.pt.x != pt.x)
            {
                op2 = nnOutPt(op2.next)
            }

            op2b = .dupOutPt(op2, discardLeft)
            if op2b.pt != pt
            {
                op2    = op2b
                op2.pt = pt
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
            op1.prev  = op2
            op2.next  = op1
            op1b.next = op2b
            op2b.prev = op1b
        }
        else
        {
            op1.next  = op2
            op2.prev  = op1
            op1b.prev = op2b
            op2b.next = op1b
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

    mtd dupOutPt(outPt: *OutPt, insertAfter: bool)->*OutPt
        where .outPtBlocks keeps outPt
        where outPt.next keeps me
        where outPt.next.prev keeps me
        where outPt.prev keeps me
        where outPt.prev.next keeps me
        where ends .outPtBlocks
    {
        let result = .newOutPt()
        result.pt  = outPt.pt
        result.idx = outPt.idx
        if insertAfter
        {
            let oldNext = nnOutPt(outPt.next)
            result.next  = outPt.next
            result.prev  = outPt
            oldNext.prev = result
            outPt.next   = result
        }
        else
        {
            let oldPrev = nnOutPt(outPt.prev)
            result.prev  = outPt.prev
            result.next  = outPt
            oldPrev.next = result
            outPt.prev   = result
        }

        return result
    }

    func updateOutPtIdxs(outrec: *OutRec)
    {
        var op = nnOutPt(outrec.pts)
        for
        {
            op.idx = outrec.idx
            op     = nnOutPt(op.prev)
            if op == outrec.pts
            {
                break
            }
        }
    }

    func pointInPolygon(pt: IntPoint, outPoints: *OutPt)->s32
    {
        var op      = outPoints
        var result  = 0
        let startOp = op
        for
        {
            let opNext = nnOutPt(op.next)
            if opNext.pt.y == pt.y
            {
                if (opNext.pt.x == pt.x) or (op.pt.y == pt.y and ((opNext.pt.x > pt.x) == (op.pt.x < pt.x)))
                {
                    return -1
                }
            }

            if (op.pt.y < pt.y) != (opNext.pt.y < pt.y)
            {
                if op.pt.x >= pt.x
                {
                    if opNext.pt.x > pt.x
                    {
                        result = 1 - result
                    }
                    else
                    {
                        let d = cast(f64, (op.pt.x - pt.x)) * (opNext.pt.y - pt.y) - cast(f64, (opNext.pt.x - pt.x)) * (op.pt.y - pt.y)
                        if d == 0
                        {
                            return -1
                        }

                        if (d > 0) == (opNext.pt.y > op.pt.y)
                        {
                            result = 1 - result
                        }
                    }
                }
                else
                {
                    if opNext.pt.x > pt.x
                    {
                        let d = cast(f64, (op.pt.x - pt.x)) * (opNext.pt.y - pt.y) - cast(f64, (opNext.pt.x - pt.x)) * (op.pt.y - pt.y)
                        if d == 0
                        {
                            return -1
                        }

                        if (d > 0) == (opNext.pt.y > op.pt.y)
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

    func poly2ContainsPoly1(outPt1, outPt2: maybe *OutPt)->bool
    {
        var op = nnOutPt(outPt1)
        for
        {
            let res = pointInPolygon(op.pt, nnOutPt(outPt2))
            if res >= 0
            {
                return res > 0
            }

            op = nnOutPt(op.next)
            if op == outPt1
            {
                break
            }
        }

        return true
    }

    func parseFirstLeft(fl: maybe *OutRec)->maybe *OutRec
    {
        var firstLeft: maybe *OutRec = fl
        while firstLeft and not firstLeft.pts
        {
            firstLeft = firstLeft.firstLeft
        }

        return firstLeft
    }

    mtd fixupFirstLefts2(innerOutRec, outerOutRec: *OutRec)
        where .polyOuts keeps innerOutRec
        where .polyOuts keeps outerOutRec
    {
        let orfl = outerOutRec.firstLeft
        for outRecIt in .polyOuts
        {
            let outRec = nnOutRec(outRecIt)
            if not outRec.pts or outRec == outerOutRec or outRec == innerOutRec
            {
                continue
            }

            let firstLeft = parseFirstLeft(outRec.firstLeft)
            if firstLeft != orfl and firstLeft != innerOutRec and firstLeft != outerOutRec
            {
                continue
            }

            if poly2ContainsPoly1(outRec.pts, innerOutRec.pts)
            {
                outRec.firstLeft = innerOutRec
            }
            else if poly2ContainsPoly1(outRec.pts, outerOutRec.pts)
            {
                outRec.firstLeft = outerOutRec
            }
            else if outRec.firstLeft == innerOutRec or outRec.firstLeft == outerOutRec
            {
                outRec.firstLeft = orfl
            }
        }
    }

    mtd fixupFirstLefts1(oldOutRec, newOutRec: *OutRec)
        where .polyOuts keeps newOutRec
    {
        for outRecIt in .polyOuts
        {
            let outRec    = nnOutRec(outRecIt)
            let firstLeft = parseFirstLeft(outRec.firstLeft)
            if outRec.pts and firstLeft == oldOutRec
            {
                if poly2ContainsPoly1(outRec.pts, newOutRec.pts)
                {
                    outRec.firstLeft = newOutRec
                }
            }
        }
    }

    mtd fixupFirstLefts3(oldOutRec, newOutRec: *OutRec)
        where .polyOuts keeps newOutRec
    {
        for outRecIt in .polyOuts
        {
            let outRec    = nnOutRec(outRecIt)
            let firstLeft = parseFirstLeft(outRec.firstLeft)
            if outRec.pts and firstLeft == oldOutRec
            {
                outRec.firstLeft = newOutRec
            }
        }
    }

    mtd joinCommonEdges()
    {
        for join in .joinList
        {
            let jn      = unwrap join
            let outRec1 = .getOutRec(nnOutPt(jn.outPt1).idx)
            var outRec2 = .getOutRec(nnOutPt(jn.outPt2).idx)

            if not outRec1.pts or not outRec2.pts
            {
                continue
            }

            if outRec1.isOpen or outRec2.isOpen
            {
                continue
            }

            var holeStateRec = outRec1
            if outRec1 != outRec2
            {
                if outRec1RightOfOutRec2(outRec1, outRec2)
                {
                    holeStateRec = outRec2
                }
                else if outRec1RightOfOutRec2(outRec2, outRec1)
                {
                    holeStateRec = outRec1
                }
                else
                {
                    holeStateRec = getLowermostRec(outRec1, outRec2)
                }
            }

            if not .joinPoints(jn, outRec1, outRec2)
            {
                continue
            }

            if outRec1 == outRec2
            {
                outRec1.pts      = jn.outPt1
                outRec1.bottomPt = null
                outRec2          = .createOutRec()
                outRec2.pts      = jn.outPt2
                updateOutPtIdxs(outRec2)

                if poly2ContainsPoly1(outRec2.pts, outRec1.pts)
                {
                    outRec2.isHole    = not outRec1.isHole
                    outRec2.firstLeft = outRec1
                    if .usingPolyTree
                    {
                        .fixupFirstLefts2(outRec2, outRec1)
                    }

                    if (outRec2.isHole != .reverseOutput) == (area(nnOutPt(outRec2.pts)) > 0)
                    {
                        reversePolyPtLinks(nnOutPt(outRec2.pts))
                    }
                }
                else if poly2ContainsPoly1(outRec1.pts, outRec2.pts)
                {
                    outRec2.isHole    = outRec1.isHole
                    outRec1.isHole    = not outRec2.isHole
                    outRec2.firstLeft = outRec1.firstLeft
                    outRec1.firstLeft = outRec2
                    if .usingPolyTree
                    {
                        .fixupFirstLefts2(outRec1, outRec2)
                    }

                    if (outRec1.isHole != .reverseOutput) == (area(nnOutPt(outRec1.pts)) > 0)
                    {
                        reversePolyPtLinks(nnOutPt(outRec1.pts))
                    }
                }
                else
                {
                    outRec2.isHole    = outRec1.isHole
                    outRec2.firstLeft = outRec1.firstLeft
                    if .usingPolyTree
                    {
                        .fixupFirstLefts1(outRec1, outRec2)
                    }
                }
            }
            else
            {
                outRec2.pts      = null
                outRec2.bottomPt = null
                outRec2.idx      = outRec1.idx

                outRec1.isHole = holeStateRec.isHole
                if holeStateRec == outRec2
                {
                    outRec1.firstLeft = outRec2.firstLeft
                }

                outRec2.firstLeft = outRec1

                if .usingPolyTree
                {
                    .fixupFirstLefts3(outRec2, outRec1)
                }
            }
        }
    }

    #[Swag.Inline]
    func isMaxima(e: *Edge, y: CInt)->bool => e.top.y == y and not e.nextInLML

    func getMaximaPairEx(e: *Edge)->maybe *Edge
    {
        let result = getMaximaPair(e)
        if result and
           (result.outIdx == Skip or
            (result.nextInAEL == result.prevInAEL and not isHorizontal(nnEdge(result))))
        {
            return null
        }

        return result
    }

    #[Swag.Inline]
    func isIntermediate(e: *Edge, y: CInt)->bool => e.top.y == y and e.nextInLML

    mtd doMaxima(e: *Edge)
    {
        let eMaxPair = getMaximaPairEx(nnEdge(e))
        if not eMaxPair
        {
            if e.outIdx >= 0
            {
                .addOutPt(nnEdge(e), nnEdge(e).top)
            }

            .deleteFromAEL(e)
            return
        }

        var eNext = e.nextInAEL
        while eNext and eNext != eMaxPair
        {
            .intersectEdges(nnEdge(e), nnEdge(eNext), e.top)
            .swapPositionsInAEL(e, nnEdge(eNext))
            eNext = e.nextInAEL
        }

        if e.outIdx == Unassigned and eMaxPair.outIdx == Unassigned
        {
            .deleteFromAEL(e)
            .deleteFromAEL(nnEdge(eMaxPair))
        }
        else if e.outIdx >= 0 and eMaxPair.outIdx >= 0
        {
            if e.outIdx >= 0
            {
                .addLocalMaxPoly(e, nnEdge(eMaxPair), e.top)
            }

            .deleteFromAEL(e)
            .deleteFromAEL(nnEdge(eMaxPair))
        }
        else
        {
            Swag.assert(false)
        }
    }

    mtd processEdgesAtTopOfScanbeam(topY: CInt)
    {
        var e = .activeEdges
        while e
        {
            // 1. process maxima, treating them as if they're 'bent' horizontal edges,
            //    but exclude maxima with horizontal edges. nb: e can't be a horizontal.
            var isMaximaEdge = isMaxima(nnEdge(e), topY)
            if isMaximaEdge
            {
                let eMaxPair = getMaximaPairEx(nnEdge(e))
                isMaximaEdge = not eMaxPair or not isHorizontal(nnEdge(eMaxPair))
            }

            if isMaximaEdge
            {
                if .strictSimple
                {
                    .maximaList.add(e.top.x)
                }

                let ePrev = e.prevInAEL
                .doMaxima(nnEdge(e))
                if not ePrev
                {
                    e = .activeEdges
                }
                else
                {
                    e = ePrev.nextInAEL
                }
            }
            else
            {
                // 2. promote horizontal edges, otherwise update curr.x and curr.y ...
                if isIntermediate(nnEdge(e), topY) and isHorizontal(nnEdge(nnEdge(e).nextInLML))
                {
                    e = .updateEdgeIntoAEL(e)
                    if e.outIdx >= 0
                    {
                        .addOutPt(nnEdge(e), nnEdge(e).bot)
                    }

                    .addEdgeToSEL(nnEdge(e))
                }
                else
                {
                    let ec2 = e
                    ec2.curr.x = topX(ec2, topY)
                    ec2.curr.y = topY
                }

                // When StrictlySimple and 'e' is being touched by another edge, then
                // make sure both edges have a vertex here ...
                if .strictSimple
                {
                    let en    = e
                    let ePrev = en.prevInAEL
                    if (en.outIdx >= 0) and
                       (en.windDelta != 0) and
                       ePrev and
                       (ePrev.outIdx >= 0) and
                       (ePrev.curr.x == en.curr.x) and
                       (ePrev.windDelta != 0)
                    {
                        let pt  = en.curr
                        let op  = .addOutPt(nnEdge(ePrev), pt)
                        let op2 = .addOutPt(en, pt)
                        .addJoin(op, op2, pt)
                    }
                }

                e = nnEdge(e).nextInAEL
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
            if isIntermediate(nnEdge(e), topY)
            {
                var op: maybe *OutPt
                if e.outIdx >= 0
                {
                    op = .addOutPt(nnEdge(e), nnEdge(e).top)
                }

                e = .updateEdgeIntoAEL(e)

                let ePrev = e.prevInAEL
                let eNext = e.nextInAEL
                if ePrev and
                   ePrev.curr.x == e.bot.x and
                   ePrev.curr.y == e.bot.y and
                   op and
                   ePrev.outIdx >= 0 and
                   ePrev.curr.y > ePrev.top.y and
                   .slopesEqual(e.curr, e.top, ePrev.curr, ePrev.top) and
                   (e.windDelta != 0) and
                   (ePrev.windDelta != 0)
                {
                    let op2 = .addOutPt(nnEdge(ePrev), e.bot)
                    .addJoin(nnOutPt(op), op2, e.top)
                }
                else if eNext and
                        eNext.curr.x == e.bot.x and
                        eNext.curr.y == e.bot.y and
                        op and
                        eNext.outIdx >= 0 and
                        eNext.curr.y > eNext.top.y and
                        .slopesEqual(e.curr, e.top, eNext.curr, eNext.top) and
                        (e.windDelta != 0) and
                        (eNext.windDelta != 0)
                {
                    let op2 = .addOutPt(nnEdge(eNext), nnEdge(e).bot)
                    .addJoin(nnOutPt(op), op2, e.top)
                }
            }

            e = e.nextInAEL
        }
    }

    // Applies every intersection of the scanbeam ending at `topY`, and reports whether it could.
    //
    // The nodes are owned by this list until one of the two exits releases them: leaving them
    // behind would let the next scanbeam append to a list that still names edge pairs from a beam
    // already behind it, and replay them.
    mtd processIntersections(topY: CInt)->bool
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
            .sortedEdges = null
            return false
        }

        .processIntersectList()
        .sortedEdges = null
        return true
    }

    // Releases the intersections of a scanbeam that will not be applied.
    mtd disposeIntersectNodes()
    {
        for node in .intersectList
        {
            Memory.delete(node)
        }

        .intersectList.clear()
    }

    mtd buildIntersectList(topY: CInt)
    {
        if not .activeEdges
        {
            return
        }

        var e = .activeEdges
        .sortedEdges = e
        while e
        {
            e.prevInSEL = e.prevInAEL
            e.nextInSEL = e.nextInAEL
            e.curr.x    = topX(nnEdge(e), topY)
            e           = e.nextInAEL
        }

        var isModified = true
        while isModified
        {
            isModified = false
            var ec = unwrap .sortedEdges
            while ec.nextInSEL
            {
                let eNext = nnEdge(ec.nextInSEL)
                if ec.curr.x > eNext.curr.x
                {
                    var pt: IntPoint
                    intersectPoint(ec, eNext, ref pt)
                    if pt.y < topY
                    {
                        pt = IntPoint{topX(ec, topY), topY}
                    }

                    let newNode = Memory.new!{IntersectNode}()
                    newNode.edge1 = ec
                    newNode.edge2 = eNext
                    newNode.pt    = pt
                    .intersectList.add(newNode)
                    .swapPositionsInSEL(ec, eNext)
                    isModified = true
                }
                else
                {
                    ec = eNext
                }
            }

            if not ec.prevInSEL
            {
                break
            }

            nnEdge(ec.prevInSEL).nextInSEL = null
        }

        .sortedEdges = null
    }

    mtd copyAELToSEL()
    {
        var e = .activeEdges
        .sortedEdges = e
        while e
        {
            e.prevInSEL = e.prevInAEL
            e.nextInSEL = e.nextInAEL
            e = e.nextInAEL
        }
    }

    func edgesAdjacent(inode: *IntersectNode)->bool => (inode.edge1.nextInSEL == inode.edge2) or (inode.edge1.prevInSEL == inode.edge2)

    mtd fixupIntersectionOrder()->bool
    {
        // Bottom-most first. The list comes out of the bubble sort in the order the swaps were
        // discovered, which is not the order the intersections have to be applied in; the loop
        // below only repairs adjacency, and it takes the vertical order as given.
        .copyAELToSEL()
        .intersectList.sort(func||(left, right) => right!.pt.y <=> left!.pt.y)
        for i in (.intersectList).count
        {
            if not edgesAdjacent(nnIntersect(.intersectList[i]))
            {
                var j = i + 1
                while j < .intersectList.count and not edgesAdjacent(nnIntersect(.intersectList[j]))
                {
                    j += 1
                }

                if j == .intersectList.count
                {
                    return false
                }

                swap(unwrap (.intersectList.buffer + i), unwrap (.intersectList.buffer + j))
            }

            let iNode = nnIntersect(.intersectList[i])
            .swapPositionsInSEL(nnEdge(iNode.edge1), nnEdge(iNode.edge2))
        }

        return true
    }

    mtd processIntersectList()
        where ends .outPtBlocks
        where ends .outRecBlocks
        where ends .polyOuts
    {
        for iNodeIt in .intersectList
        {
            let iNode = nnIntersect(iNodeIt)
            .intersectEdges(nnEdge(iNode.edge1), nnEdge(iNode.edge2), iNode.pt)
            .swapPositionsInAEL(nnEdge(iNode.edge1), nnEdge(iNode.edge2))
            Memory.delete(iNodeIt)
        }

        .intersectList.clear()
    }

    mtd swapPositionsInSEL(edge1, edge2: *Edge)
        where .sortedEdges keeps edge1
        where .sortedEdges keeps edge2
        where edge1.nextInSEL keeps edge2
        where edge1.nextInSEL.prevInSEL keeps edge2
        where edge1.prevInSEL keeps edge2
        where edge1.prevInSEL.nextInSEL keeps edge2
        where edge2.nextInSEL keeps edge1
        where edge2.nextInSEL.prevInSEL keeps edge1
        where edge2.prevInSEL keeps edge1
        where edge2.prevInSEL.nextInSEL keeps edge1
    {
        if not edge1.nextInSEL and not edge1.prevInSEL
        {
            return
        }

        if not edge2.nextInSEL and not edge2.prevInSEL
        {
            return
        }

        if edge1.nextInSEL == edge2
        {
            let next = edge2.nextInSEL
            if next
            {
                next.prevInSEL = edge1
            }

            let prev = edge1.prevInSEL
            if prev
            {
                prev.nextInSEL = edge2
            }

            edge2.prevInSEL = prev
            edge2.nextInSEL = edge1
            edge1.prevInSEL = edge2
            edge1.nextInSEL = next
        }
        else if edge2.nextInSEL == edge1
        {
            let next = edge1.nextInSEL
            if next
            {
                next.prevInSEL = edge2
            }

            let prev = edge2.prevInSEL
            if prev
            {
                prev.nextInSEL = edge1
            }

            edge1.prevInSEL = prev
            edge1.nextInSEL = edge2
            edge2.prevInSEL = edge1
            edge2.nextInSEL = next
        }
        else
        {
            let next = edge1.nextInSEL
            let prev = edge1.prevInSEL
            edge1.nextInSEL = edge2.nextInSEL
            if edge1.nextInSEL
            {
                edge1.nextInSEL.prevInSEL = edge1
            }

            edge1.prevInSEL = edge2.prevInSEL
            if edge1.prevInSEL
            {
                edge1.prevInSEL.nextInSEL = edge1
            }

            edge2.nextInSEL = next
            if edge2.nextInSEL
            {
                edge2.nextInSEL.prevInSEL = edge2
            }

            edge2.prevInSEL = prev
            if edge2.prevInSEL
            {
                edge2.prevInSEL.nextInSEL = edge2
            }
        }

        if not edge1.prevInSEL
        {
            .sortedEdges = edge1
        }
        else if not edge2.prevInSEL
        {
            .sortedEdges = edge2
        }
    }

    func intersectPoint(edge1, edge2: *Edge, ip: *IntPoint)
    {
        var b1, b2: f64
        if edge1.dx == edge2.dx
        {
            ip.y = edge1.curr.y
            ip.x = topX(edge1, ip.y)
            return
        }

        if edge1.dx == 0
        {
            ip.x = edge1.bot.x
            if isHorizontal(edge2)
            {
                ip.y = edge2.bot.y
            }
            else
            {
                b2   = edge2.bot.y - (edge2.bot.x / edge2.dx)
                ip.y = cround(ip.x / edge2.dx + b2)
            }
        }
        else if edge2.dx == 0
        {
            ip.x = edge2.bot.x
            if isHorizontal(edge1)
            {
                ip.y = edge1.bot.y
            }
            else
            {
                b1   = edge1.bot.y - (edge1.bot.x / edge1.dx)
                ip.y = cround(ip.x / edge1.dx + b1)
            }
        }
        else
        {
            b1 = edge1.bot.x - edge1.bot.y * edge1.dx
            b2 = edge2.bot.x - edge2.bot.y * edge2.dx
            let q = (b2 - b1) / (edge1.dx - edge2.dx)
            ip.y = cround(q)
            if Math.abs(edge1.dx) < Math.abs(edge2.dx)
            {
                ip.x = cround(edge1.dx * q + b1)
            }
            else
            {
                ip.x = cround(edge2.dx * q + b2)
            }
        }

        if ip.y < edge1.top.y or ip.y < edge2.top.y
        {
            if edge1.top.y > edge2.top.y
            {
                ip.y = edge1.top.y
            }
            else
            {
                ip.y = edge2.top.y
            }

            if Math.abs(edge1.dx) < Math.abs(edge2.dx)
            {
                ip.x = topX(edge1, ip.y)
            }
            else
            {
                ip.x = topX(edge2, ip.y)
            }
        }

        if ip.y > edge1.curr.y
        {
            ip.y = edge1.curr.y
            if Math.abs(edge1.dx) > Math.abs(edge2.dx)
            {
                ip.x = topX(edge2, ip.y)
            }
            else
            {
                ip.x = topX(edge1, ip.y)
            }
        }
    }

    mtd popLocalMinima(y: CInt, locMin: *maybe *const LocalMinimum)->bool
        where locMin keeps me
    {
        if .currentLM == .minimaList.count or .minimaList[.currentLM].y != y
        {
            return false
        }

        deref locMin = ref .minimaList[.currentLM]
        .currentLM   += 1
        return true
    }

    #[Swag.Inline]
    func cround(val: f64)->CInt => cast(CInt, Math.round(val))

    func topX(edge: *Edge, currentY: CInt)->CInt => currentY == edge.top.y ? edge.top.x : edge.bot.x + cround(edge.dx * (currentY - edge.bot.y))

    func e2InsertsBeforeE1(e1, e2: *Edge)->bool
    {
        if e2.curr.x == e1.curr.x
        {
            if e2.top.y > e1.top.y
            {
                return e2.top.x < topX(e1, e2.top.y)
            }
            else
            {
                return e1.top.x > topX(e2, e1.top.y)
            }
        }
        else
        {
            return e2.curr.x < e1.curr.x
        }
    }

    mtd insertEdgeIntoAEL(edge: *Edge, startE: maybe *Edge)
        where .activeEdges keeps edge
        where .activeEdges.nextInAEL keeps edge
        where .activeEdges.prevInAEL keeps edge
        where edge.nextInAEL keeps me
        where edge.nextInAEL keeps startE
        where edge.prevInAEL keeps me
        where edge.prevInAEL keeps startE
        where me keeps edge
        where startE keeps edge
        where startE.nextInAEL keeps edge
        where startE.nextInAEL.nextInAEL keeps edge
        where startE.nextInAEL.prevInAEL keeps edge
    {
        var startEdge = startE
        if not .activeEdges
        {
            edge.prevInAEL = null
            edge.nextInAEL = null
            .activeEdges   = edge
        }
        else if not startEdge and e2InsertsBeforeE1(nnEdge(.activeEdges), edge)
        {
            edge.prevInAEL         = null
            edge.nextInAEL         = .activeEdges
            .activeEdges.prevInAEL = edge
            .activeEdges           = edge
        }
        else
        {
            if not startEdge
            {
                startEdge = .activeEdges
            }

            var se = unwrap startEdge
            while se.nextInAEL and not e2InsertsBeforeE1(nnEdge(se.nextInAEL), edge)
            {
                se = nnEdge(se.nextInAEL)
            }

            edge.nextInAEL = se.nextInAEL
            let seNext = se.nextInAEL
            if seNext
            {
                seNext.prevInAEL = edge
            }

            edge.prevInAEL = se
            se.nextInAEL   = edge
        }
    }

    mtd isEvenOddFillType(edge: *Edge)->bool
    {
        if edge.polyType == .Subject
        {
            return .subjFillType == .EvenOdd
        }

        return .clipFillType == .EvenOdd
    }

    mtd isEvenOddAltFillType(edge: *Edge)->bool
    {
        if edge.polyType == .Subject
        {
            return .clipFillType == .EvenOdd
        }

        return .subjFillType == .EvenOdd
    }

    mtd setWindingCount(edge: *Edge)
    {
        var e = edge.prevInAEL

        while e and ((e.polyType != edge.polyType) or (e.windDelta == 0))
        {
            e = e.prevInAEL
        }

        if not e
        {
            if edge.windDelta == 0
            {
                let pft = edge.polyType == .Subject ? .subjFillType : .clipFillType
                edge.windCnt = (pft == .Negative ? -1 : 1)
            }
            else
            {
                edge.windCnt = edge.windDelta
            }

            edge.windCnt2 = 0
            e = .activeEdges
        }
        else if edge.windDelta == 0 and .clipType != .Union
        {
            let en = e
            edge.windCnt  = 1
            edge.windCnt2 = en.windCnt2
            e = en.nextInAEL
        }
        else if .isEvenOddFillType(edge)
        {
            let en = e
            if edge.windDelta == 0
            {
                var inside = true
                var e2     = en.prevInAEL
                while e2
                {
                    if e2.polyType == en.polyType and e2.windDelta != 0
                    {
                        inside = not inside
                    }

                    e2 = e2.prevInAEL
                }

                edge.windCnt = inside ? 0 : 1
            }
            else
            {
                edge.windCnt = edge.windDelta
            }

            edge.windCnt2 = en.windCnt2
            e = en.nextInAEL
        }
        else
        {
            let en = e
            if en.windCnt * en.windDelta < 0
            {
                if Math.abs(en.windCnt) > 1
                {
                    if en.windDelta * edge.windDelta < 0
                    {
                        edge.windCnt = en.windCnt
                    }
                    else
                    {
                        edge.windCnt = en.windCnt + edge.windDelta
                    }
                }
                else
                {
                    edge.windCnt = edge.windDelta == 0 ? 1 : edge.windDelta
                }
            }
            else
            {
                if edge.windDelta == 0
                {
                    edge.windCnt = (en.windCnt < 0 ? en.windCnt - 1 : en.windCnt + 1)
                }
                else if en.windDelta * edge.windDelta < 0
                {
                    edge.windCnt = en.windCnt
                }
                else
                {
                    edge.windCnt = en.windCnt + edge.windDelta
                }
            }

            edge.windCnt2 = en.windCnt2
            e = en.nextInAEL
        }

        if .isEvenOddAltFillType(edge)
        {
            while e != edge
            {
                let ee = nnEdge(e)
                if ee.windDelta != 0
                {
                    edge.windCnt2 = edge.windCnt2 == 0 ? 1 : 0
                }

                e = nnEdge(ee.nextInAEL)
            }
        }
        else
        {
            while e != edge
            {
                let ee = nnEdge(e)
                edge.windCnt2 += ee.windDelta
                e = nnEdge(ee.nextInAEL)
            }
        }
    }

    mtd isContributing(edge: *Edge)->bool
    {
        var pft, pft2: PolyFillType
        if edge.polyType == .Subject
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
            if edge.windDelta == 0 and edge.windCnt != 1
            {
                return false
            }

        case .NonZero:
            if Math.abs(edge.windCnt) != 1
            {
                return false
            }

        case .Positive:
            if edge.windCnt != 1
            {
                return false
            }

        default:
            if edge.windCnt != -1
            {
                return false
            }
        }

        switch .clipType
        {
        case .Intersection:
            switch pft2
            {
            case .EvenOdd, .NonZero: return edge.windCnt2 != 0
            case .Positive: return edge.windCnt2 > 0
            default:        return edge.windCnt2 < 0
            }

        case .Union:
            switch pft2
            {
            case .EvenOdd, .NonZero: return edge.windCnt2 == 0
            case .Positive: return edge.windCnt2 <= 0
            default:        return edge.windCnt2 >= 0
            }

        case .Difference:
            if edge.polyType == .Subject
            {
                switch pft2
                {
                case .EvenOdd, .NonZero: return edge.windCnt2 == 0
                case .Positive: return edge.windCnt2 <= 0
                default:        return edge.windCnt2 >= 0
                }
            }
            else
            {
                switch pft2
                {
                case .EvenOdd, .NonZero: return edge.windCnt2 != 0
                case .Positive: return edge.windCnt2 > 0
                default:        return edge.windCnt2 < 0
                }
            }

        case .Xor:
            if edge.windDelta == 0
            {
                switch pft2
                {
                case .EvenOdd, .NonZero: return edge.windCnt2 == 0
                case .Positive: return edge.windCnt2 <= 0
                default:        return edge.windCnt2 >= 0
                }
            }
        }

        return true
    }

    mtd createOutRec()->*OutRec
        where ends .outRecBlocks
        where ends .polyOuts
    {
        let result = .newOutRec()
        .polyOuts.add(result)
        result.idx = cast(s32, (.polyOuts.count - 1))
        return nnOutRec(result)
    }

    mtd setHoleState(e: *Edge, outrec: *OutRec)
        where outrec.firstLeft keeps me
    {
        var e2 = e.prevInAEL
        var eTmp: maybe *Edge
        while e2
        {
            if e2.outIdx >= 0 and e2.windDelta != 0
            {
                if not eTmp
                {
                    eTmp = e2
                }
                else if eTmp.outIdx == e2.outIdx
                {
                    eTmp = null
                }
            }

            e2 = e2.prevInAEL
        }

        if not eTmp
        {
            outrec.firstLeft = null
            outrec.isHole    = false
        }
        else
        {
            let firstLeft = nnOutRec(.polyOuts[eTmp.outIdx])
            outrec.firstLeft = firstLeft
            outrec.isHole    = not firstLeft.isHole
        }
    }

    #[Swag.Discardable]
    mtd addOutPt(e: *Edge, pt: IntPoint)->*OutPt
        where ends .outPtBlocks
        where ends .outRecBlocks
        where ends .polyOuts
    {
        if e.outIdx < 0
        {
            let outRec = .createOutRec()
            outRec.isOpen = e.windDelta == 0
            let newOp = .newOutPt()
            outRec.pts = newOp
            newOp.idx  = outRec.idx
            newOp.pt   = pt
            newOp.next = newOp
            newOp.prev = newOp
            if not outRec.isOpen
            {
                .setHoleState(e, outRec)
            }

            e.outIdx = outRec.idx
            return newOp
        }
        else
        {
            let outRec = nnOutRec(.polyOuts[e.outIdx])
            let op     = nnOutPt(outRec.pts)

            let toFront = (e.side == .Left)
            if toFront and (pt == op.pt)
            {
                return op
            }

            if not toFront and (pt == nnOutPt(op.prev).pt)
            {
                return nnOutPt(op.prev)
            }

            let newOp = .newOutPt()
            newOp.idx  = outRec.idx
            newOp.pt   = pt
            newOp.next = op
            newOp.prev = op.prev
            nnOutPt(newOp.prev).next = newOp
            op.prev    = newOp
            if toFront
            {
                outRec.pts = newOp
            }

            return newOp
        }
    }

    #[Swag.Discardable]
    mtd addLocalMinPoly(e1, e2: *Edge, pt: IntPoint)->*OutPt
    {
        var result: *OutPt
        var e:      *Edge
        var prevE:  maybe *Edge

        if isHorizontal(e2) or (e1.dx > e2.dx)
        {
            result    = .addOutPt(e1, pt)
            e2.outIdx = e1.outIdx
            e1.side   = .Left
            e2.side   = .Right
            e         = e1
            if e.prevInAEL == e2
            {
                prevE = e2.prevInAEL
            }
            else
            {
                prevE = e.prevInAEL
            }
        }
        else
        {
            result    = .addOutPt(e2, pt)
            e1.outIdx = e2.outIdx
            e1.side   = .Right
            e2.side   = .Left
            e         = e2
            if e.prevInAEL == e1
            {
                prevE = e1.prevInAEL
            }
            else
            {
                prevE = e.prevInAEL
            }
        }

        if prevE and prevE.outIdx >= 0 and prevE.top.y < pt.y and e.top.y < pt.y
        {
            let xPrev = topX(nnEdge(prevE), pt.y)
            let xE    = topX(e, pt.y)
            if xPrev == xE and
               (e.windDelta != 0) and
               (prevE.windDelta != 0) and
               .slopesEqual(IntPoint{xPrev, pt.y}, prevE.top, IntPoint{xE, pt.y}, e.top)
            {
                let outPt = .addOutPt(nnEdge(prevE), pt)
                .addJoin(result, outPt, e.top)
            }
        }

        return result
    }

    mtd addEdgeToSEL(edge: *Edge)
        where .sortedEdges keeps edge
        where .sortedEdges.prevInSEL keeps edge
        where edge.nextInSEL keeps me
    {
        if not .sortedEdges
        {
            .sortedEdges   = edge
            edge.prevInSEL = null
            edge.nextInSEL = null
        }
        else
        {
            edge.nextInSEL         = .sortedEdges
            edge.prevInSEL         = null
            .sortedEdges.prevInSEL = edge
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

    func outRec1RightOfOutRec2(o1, outRec2: *OutRec)->bool
    {
        var outRec1: maybe *OutRec = o1
        while outRec1
        {
            outRec1 = outRec1.firstLeft
            if outRec1 == outRec2
            {
                return true
            }
        }

        return false
    }

    func getDx(pt1, pt2: IntPoint)->f64 => (pt1.y == pt2.y) ? cast(f64, HorizontalVal) : cast(f64, (pt2.x - pt1.x)) / (pt2.y - pt1.y)

    func area(op1: *OutPt)->f64
    {
        var op      = op1
        let startOp = op

        var a = 0_f64
        for
        {
            let opc    = nnOutPt(op)
            let opPrev = nnOutPt(opc.prev)
            a  += cast(f64, (opPrev.pt.x + opc.pt.x)) * cast(f64, (opPrev.pt.y - opc.pt.y))
            op = nnOutPt(opc.next)
            if op == startOp
            {
                break
            }
        }

        return a * 0.5
    }

    func firstIsBottomPt(btmPt1, btmPt2: *OutPt)->bool
    {
        var p = nnOutPt(btmPt1.prev)
        while (p.pt == btmPt1.pt) and (p != btmPt1)
        {
            p = nnOutPt(p.prev)
        }

        let dx1p = Math.abs(getDx(btmPt1.pt, p.pt))
        p = nnOutPt(btmPt1.next)
        while (p.pt == btmPt1.pt) and (p != btmPt1)
        {
            p = nnOutPt(p.next)
        }

        let dx1n = Math.abs(getDx(btmPt1.pt, p.pt))

        p = nnOutPt(btmPt2.prev)
        while (p.pt == btmPt2.pt) and (p != btmPt2)
        {
            p = nnOutPt(p.prev)
        }

        let dx2p = Math.abs(getDx(btmPt2.pt, p.pt))
        p = nnOutPt(btmPt2.next)
        while (p.pt == btmPt2.pt) and (p != btmPt2)
        {
            p = nnOutPt(p.next)
        }

        let dx2n = Math.abs(getDx(btmPt2.pt, p.pt))

        if Math.max(dx1p, dx1n) == Math.max(dx2p, dx2n) and
           Math.min(dx1p, dx1n) == Math.min(dx2p, dx2n)
        {
            return area(btmPt1) > 0
        }

        return (dx1p >= dx2p and dx1p >= dx2n) or (dx1n >= dx2p and dx1n >= dx2n)
    }

    func getBottomPt(pp1: *OutPt)->*OutPt
    {
        var dups: maybe *OutPt
        var pp = pp1
        var p  = nnOutPt(pp.next)
        while p != pp
        {
            if p.pt.y > pp.pt.y
            {
                pp   = p
                dups = null
            }
            else if p.pt.y == pp.pt.y and p.pt.x <= pp.pt.x
            {
                if p.pt.x < pp.pt.x
                {
                    dups = null
                    pp   = p
                }
                else
                {
                    if p.next != pp and p.prev != pp
                    {
                        dups = p
                    }
                }
            }

            p = nnOutPt(p.next)
        }

        if dups
        {
            while dups != p
            {
                if not firstIsBottomPt(p, nnOutPt(dups))
                {
                    pp = nnOutPt(dups)
                }

                dups = nnOutPt(dups).next
                while nnOutPt(dups).pt != pp.pt
                {
                    dups = nnOutPt(dups).next
                }
            }
        }

        return pp
    }

    func getLowermostRec(outRec1, outRec2: *OutRec)->*OutRec
        where result from outRec1 or outRec2
    {
        outRec1.bottomPt = outRec1.bottomPt orelse getBottomPt(nnOutPt(outRec1.pts))
        outRec2.bottomPt = outRec2.bottomPt orelse getBottomPt(nnOutPt(outRec2.pts))
        let outPt1 = outRec1.bottomPt
        let outPt2 = outRec2.bottomPt
        if outPt1.pt.y > outPt2.pt.y
        {
            return outRec1
        }

        if outPt1.pt.y < outPt2.pt.y
        {
            return outRec2
        }

        if outPt1.pt.x < outPt2.pt.x
        {
            return outRec1
        }

        if outPt1.pt.x > outPt2.pt.x
        {
            return outRec2
        }

        if outPt1.next == outPt1
        {
            return outRec2
        }

        if outPt2.next == outPt2
        {
            return outRec1
        }

        if firstIsBottomPt(nnOutPt(outPt1), nnOutPt(outPt2))
        {
            return outRec1
        }

        return outRec2
    }

    func reversePolyPtLinks(pp: *OutPt)
    {
        var pp1 = pp
        for
        {
            let pp2 = pp1.next
            pp1.next = pp1.prev
            pp1.prev = pp2
            pp1      = nnOutPt(pp2)
            if pp1 == pp
            {
                break
            }
        }
    }

    mtd appendPolygon(e1, e2: *Edge)
    {
        let outRec1 = nnOutRec(.polyOuts[e1.outIdx])
        let outRec2 = nnOutRec(.polyOuts[e2.outIdx])

        var holeStateRec: *OutRec
        if outRec1RightOfOutRec2(outRec1, outRec2)
        {
            holeStateRec = outRec2
        }
        else if outRec1RightOfOutRec2(outRec2, outRec1)
        {
            holeStateRec = outRec1
        }
        else
        {
            holeStateRec = getLowermostRec(outRec1, outRec2)
        }

        let p1_lft = nnOutPt(outRec1.pts)
        let p1_rt  = nnOutPt(p1_lft.prev)
        let p2_lft = nnOutPt(outRec2.pts)
        let p2_rt  = nnOutPt(p2_lft.prev)

        if e1.side == .Left
        {
            if e2.side == .Left
            {
                reversePolyPtLinks(nnOutPt(p2_lft))
                p2_lft.next = p1_lft
                p1_lft.prev = p2_lft
                p1_rt.next  = p2_rt
                p2_rt.prev  = p1_rt
                outRec1.pts = p2_rt
            }
            else
            {
                p2_rt.next  = p1_lft
                p1_lft.prev = p2_rt
                p2_lft.prev = p1_rt
                p1_rt.next  = p2_lft
                outRec1.pts = p2_lft
            }
        }
        else
        {
            if e2.side == .Right
            {
                reversePolyPtLinks(nnOutPt(p2_lft))
                p1_rt.next  = p2_rt
                p2_rt.prev  = p1_rt
                p2_lft.next = p1_lft
                p1_lft.prev = p2_lft
            }
            else
            {
                p1_rt.next  = p2_lft
                p2_lft.prev = p1_rt
                p1_lft.prev = p2_rt
                p2_rt.next  = p1_lft
            }
        }

        outRec1.bottomPt = null
        if holeStateRec == outRec2
        {
            if outRec2.firstLeft != outRec1
            {
                outRec1.firstLeft = outRec2.firstLeft
            }

            outRec1.isHole = outRec2.isHole
        }

        outRec2.pts       = null
        outRec2.bottomPt  = null
        outRec2.firstLeft = outRec1

        let okIdx       = e1.outIdx
        let obsoleteIdx = e2.outIdx

        e1.outIdx = Unassigned
        e2.outIdx = Unassigned

        var e = .activeEdges
        while e
        {
            if e.outIdx == obsoleteIdx
            {
                e.outIdx = okIdx
                e.side   = e1.side
                break
            }

            e = e.nextInAEL
        }

        outRec2.idx = outRec1.idx
    }

    mtd addLocalMaxPoly(e1, e2: *Edge, pt: IntPoint)
        where ends .outPtBlocks
        where ends .outRecBlocks
        where ends .polyOuts
    {
        .addOutPt(e1, pt)
        if e2.windDelta == 0
        {
            .addOutPt(e2, pt)
        }

        if e1.outIdx == e2.outIdx
        {
            e1.outIdx = Unassigned
            e2.outIdx = Unassigned
        }
        else if e1.outIdx < e2.outIdx
        {
            .appendPolygon(e1, e2)
        }
        else
        {
            .appendPolygon(e2, e1)
        }
    }

    func swapSides(edge1, edge2: *Edge)
    {
        let side = edge1.side
        edge1.side = edge2.side
        edge2.side = side
    }

    func swapPolyIndexes(edge1, edge2: *Edge)
    {
        let outIdx = edge1.outIdx
        edge1.outIdx = edge2.outIdx
        edge2.outIdx = outIdx
    }

    mtd intersectEdges(e1, e2: *Edge, pt: IntPoint)
        where ends .outPtBlocks
        where ends .outRecBlocks
        where ends .polyOuts
    {
        let e1Contributing = e1.outIdx >= 0
        let e2Contributing = e2.outIdx >= 0

        if e1.polyType == e2.polyType
        {
            if .isEvenOddFillType(e1)
            {
                let oldE1WindCnt = e1.windCnt
                e1.windCnt = e2.windCnt
                e2.windCnt = oldE1WindCnt
            }
            else
            {
                if e1.windCnt + e2.windDelta == 0
                {
                    e1.windCnt = -e1.windCnt
                }
                else
                {
                    e1.windCnt += e2.windDelta
                }

                if e2.windCnt - e1.windDelta == 0
                {
                    e2.windCnt = -e2.windCnt
                }
                else
                {
                    e2.windCnt -= e1.windDelta
                }
            }
        }
        else
        {
            if not .isEvenOddFillType(e2)
            {
                e1.windCnt2 += e2.windDelta
            }
            else
            {
                e1.windCnt2 = (e1.windCnt2 == 0) ? 1 : 0
            }

            if not .isEvenOddFillType(e1)
            {
                e2.windCnt2 -= e1.windDelta
            }
            else
            {
                e2.windCnt2 = (e2.windCnt2 == 0) ? 1 : 0
            }
        }

        var e1FillType, e2FillType, e1FillType2, e2FillType2: PolyFillType
        if e1.polyType == .Subject
        {
            e1FillType  = .subjFillType
            e1FillType2 = .clipFillType
        }
        else
        {
            e1FillType  = .clipFillType
            e1FillType2 = .subjFillType
        }

        if e2.polyType == .Subject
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
        case .Positive: e1Wc = e1.windCnt
        case .Negative: e1Wc = -e1.windCnt
        default:        e1Wc = Math.abs(e1.windCnt)
        }

        switch e2FillType
        {
        case .Positive: e2Wc = e2.windCnt
        case .Negative: e2Wc = -e2.windCnt
        default:        e2Wc = Math.abs(e2.windCnt)
        }

        if e1Contributing and e2Contributing
        {
            if (e1Wc != 0 and e1Wc != 1) or
               (e2Wc != 0 and e2Wc != 1) or
               (e1.polyType != e2.polyType and .clipType != .Xor)
            {
                .addLocalMaxPoly(e1, e2, pt)
            }
            else
            {
                .addOutPt(e1, pt)
                .addOutPt(e2, pt)
                swapSides(e1, e2)
                swapPolyIndexes(e1, e2)
            }
        }
        else if e1Contributing
        {
            if e2Wc == 0 or e2Wc == 1
            {
                .addOutPt(e1, pt)
                swapSides(e1, e2)
                swapPolyIndexes(e1, e2)
            }
        }
        else if e2Contributing
        {
            if e1Wc == 0 or e1Wc == 1
            {
                .addOutPt(e2, pt)
                swapSides(e1, e2)
                swapPolyIndexes(e1, e2)
            }
        }
        else if (e1Wc == 0 or e1Wc == 1) and (e2Wc == 0 or e2Wc == 1)
        {
            var e1Wc2, e2Wc2: CInt
            switch e1FillType2
            {
            case .Positive: e1Wc2 = e1.windCnt2
            case .Negative: e1Wc2 = -e1.windCnt2
            default:        e1Wc2 = Math.abs(e1.windCnt2)
            }

            switch e2FillType2
            {
            case .Positive: e2Wc2 = e2.windCnt2
            case .Negative: e2Wc2 = -e2.windCnt2
            default:        e2Wc2 = Math.abs(e2.windCnt2)
            }

            if e1.polyType != e2.polyType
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
                    if ((e1.polyType == .Clip) and (e1Wc2 > 0) and (e2Wc2 > 0)) or
                       ((e1.polyType == .Subject) and (e1Wc2 <= 0) and (e2Wc2 <= 0))
                    {
                        .addLocalMinPoly(e1, e2, pt)
                    }

                case .Xor:
                    .addLocalMinPoly(e1, e2, pt)
                }
            }
            else
            {
                swapSides(e1, e2)
            }
        }
    }

    mtd insertLocalMinimaIntoAEL(botY: CInt)
    {
        var lm: maybe *const LocalMinimum
        while .popLocalMinima(botY, ref lm)
        {
            let lmn = unwrap lm
            let lb  = lmn.leftBound
            let rb  = lmn.rightBound

            var op1: maybe *OutPt
            if not lb
            {
                .insertEdgeIntoAEL(nnEdge(rb), null)
                .setWindingCount(nnEdge(rb))
                if .isContributing(nnEdge(rb))
                {
                    op1 = .addOutPt(nnEdge(rb), nnEdge(rb).bot)
                }
            }
            else if not rb
            {
                .insertEdgeIntoAEL(nnEdge(lb), null)
                .setWindingCount(nnEdge(lb))
                if .isContributing(nnEdge(lb))
                {
                    op1 = .addOutPt(nnEdge(lb), nnEdge(lb).bot)
                }

                .insertScanbeam(lb.top.y)
            }
            else
            {
                .insertEdgeIntoAEL(nnEdge(lb), null)
                .insertEdgeIntoAEL(nnEdge(rb), lb)
                .setWindingCount(nnEdge(lb))
                rb.windCnt  = lb.windCnt
                rb.windCnt2 = lb.windCnt2
                if .isContributing(nnEdge(lb))
                {
                    op1 = .addLocalMinPoly(nnEdge(lb), nnEdge(rb), nnEdge(lb).bot)
                }

                .insertScanbeam(lb.top.y)
            }

            if rb
            {
                if isHorizontal(nnEdge(rb))
                {
                    .addEdgeToSEL(nnEdge(rb))
                    if rb.nextInLML
                    {
                        .insertScanbeam(rb.nextInLML.top.y)
                    }
                }
                else
                {
                    .insertScanbeam(rb.top.y)
                }
            }

            if not lb or not rb
            {
                continue
            }

            // if ? any output polygons share an edge, they'll need joining later ...
            if op1 and isHorizontal(nnEdge(rb)) and not .ghostJoinList.isEmpty() and (rb.windDelta != 0)
            {
                for i in .ghostJoinList.count
                {
                    let jr = unwrap .ghostJoinList[i]
                    if horzSegmentsOverlap(nnOutPt(jr.outPt1).pt.x, jr.offPt.x, rb.bot.x, rb.top.x)
                    {
                        .addJoin(jr.outPt1, nnOutPt(op1), jr.offPt)
                    }
                }
            }

            if lb.outIdx >= 0 and
               lb.prevInAEL and
               lb.prevInAEL.curr.x == lb.bot.x and
               lb.prevInAEL.outIdx >= 0 and
               .slopesEqual(lb.prevInAEL.bot, lb.prevInAEL.top, lb.curr, lb.top) and
               (lb.windDelta != 0) and
               (lb.prevInAEL.windDelta != 0)
            {
                let op2 = .addOutPt(nnEdge(lb.prevInAEL), nnEdge(lb).bot)
                .addJoin(nnOutPt(op1), op2, lb.top)
            }

            if lb.nextInAEL != rb
            {
                if rb.outIdx >= 0 and
                   nnEdge(rb.prevInAEL).outIdx >= 0 and
                   .slopesEqual(nnEdge(rb.prevInAEL).curr, nnEdge(rb.prevInAEL).top, rb.curr, rb.top) and
                   (rb.windDelta != 0) and
                   (nnEdge(rb.prevInAEL).windDelta != 0)
                {
                    let op2 = .addOutPt(nnEdge(rb.prevInAEL), nnEdge(rb).bot)
                    .addJoin(nnOutPt(op1), op2, rb.top)
                }

                let e = lb.nextInAEL
                if e
                {
                    var en: *Edge = e
                    while en != rb
                    {
                        .intersectEdges(nnEdge(rb), en, nnEdge(lb).curr)
                        en = nnEdge(en.nextInAEL)
                    }
                }
            }
        }
    }

    func pointCount(pts: maybe *OutPt)->s32
    {
        if not pts
        {
            return 0
        }

        var result    = 0
        var p: *OutPt = pts
        for
        {
            result += 1
            p      = nnOutPt(p.next)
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
            let outRec = nnOutRec(.polyOuts[i])
            if not outRec.pts
            {
                continue
            }

            var p   = nnOutPt(nnOutPt(outRec.pts).prev)
            let cnt = pointCount(p)
            if cnt < 2
            {
                continue
            }

            var pg: ClipperPath
            pg.reserve(cast(u64, cnt))
            for _ in cnt
            {
                pg.add(p.pt)
                p = nnOutPt(p.prev)
            }

            polys.add(#move pg)
        }
    }

    mtd disposeAllOutRecs()
    {
        .polyOuts.clear()
        .resetRecords()
    }

    mtd getBounds()->IntRect
    {
        var result: #returntype

        var lm = 0_u64
        if lm == .minimaList.count
        {
            return result
        }

        let firstLeftBound = nnEdge(.minimaList[lm].leftBound)
        result.left   = firstLeftBound.bot.x
        result.top    = firstLeftBound.bot.y
        result.right  = firstLeftBound.bot.x
        result.bottom = firstLeftBound.bot.y

        while lm != .minimaList.count
        {
            let leftBound = nnEdge(.minimaList[lm].leftBound)
            result.bottom = Math.max(result.bottom, leftBound.bot.y)
            var e = leftBound
            for
            {
                let bottomE = e
                while e.nextInLML
                {
                    if e.bot.x < result.left
                    {
                        result.left = e.bot.x
                    }

                    if e.bot.x > result.right
                    {
                        result.right = e.bot.x
                    }

                    e = nnEdge(e.nextInLML)
                }

                result.left  = Math.min(result.left, e.bot.x)
                result.right = Math.max(result.right, e.bot.x)
                result.left  = Math.min(result.left, e.top.x)
                result.right = Math.max(result.right, e.top.x)
                result.top   = Math.min(result.top, e.top.y)
                if bottomE == .minimaList[lm].leftBound
                {
                    e = nnEdge(.minimaList[lm].rightBound)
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
