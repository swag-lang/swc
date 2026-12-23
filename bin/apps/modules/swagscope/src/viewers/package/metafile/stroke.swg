#global internal
#global namespace Viewers.Package.Metafile

using Core

enum LineCap
{
    Round
    Square
    Flat
}

enum LineJoin
{
    Round
    Bevel
    Miter
}

// The shape of a line, in pixels of the surface.
struct StrokeStyle
{
    half:       f64 = 0.5
    cap:        LineCap
    join:       LineJoin
    miterLimit: f64 = 10
    dashes:     Array!{f64}     // Marks and gaps. A solid line has none.
}

private const StrokePointLimit = 4 * 1024 * 1024_u64

impl StrokeStyle
{
    // The area that the line covers, to fill with the nonzero rule.
    mtd const outline(line: *const Outline)->Outline
    {
        var result: #returntype
        for index in line.contours.count
        {
            // A repeated point has no direction.
            var points: Array!{Spot}
            for point in line.contour(index) where points.isEmpty() or not points.back().isNear(deref point)
            {
                points.add(deref point)
            }

            var closed = line.contours[index].closed
            if closed and points.count > 1 and points.front().isNear(points.back())
            {
                points.removeBack()
            }

            closed = closed and points.count > 2
            if points.isEmpty()
            {
                continue
            }

            if .dashes.isEmpty()
            {
                .addLine(ref result, points.toSlice(), closed)
            }
            else
            {
                if closed
                {
                    points.add(points.front())
                }

                .addDashes(ref result, points.toSlice())
            }
        }

        return result
    }

    private mtd const addDashes(result: *Outline, points: [..] const Spot)
    {
        var piece: Array!{Spot}
        piece.add(points[0])
        var dash = 0_u64
        var left = .dashes[0]
        for index in 1 until points.count
        {
            let from   = points[index - 1]
            let last   = points[index]
            let length = distance(from, last)
            var done   = 0.0_f64
            while length - done > left and result.points.count < StrokePointLimit
            {
                done += left
                let at = Spot{from.x + (last.x - from.x) * done / length, from.y + (last.y - from.y) * done / length}
                if not (dash & 1)
                {
                    piece.add(at)
                    .addLine(result, piece.toSlice(), false)
                }

                piece.clear()
                piece.add(at)
                dash = (dash + 1) % .dashes.count
                left = .dashes[dash]
            }

            left -= length - done
            piece.add(last)
        }

        if not (dash & 1)
        {
            .addLine(result, piece.toSlice(), false)
        }
    }

    private mtd const addLine(result: *Outline, points: [..] const Spot, closed: bool)
    {
        if result.points.count > StrokePointLimit
        {
            return
        }

        if points.count == 1
        {
            .addDisc(result, points[0], .cap != .Round)
            return
        }

        let segments = closed ? points.count : points.count - 1
        for index in segments
        {
            var from  = points[index]
            var last  = points[(index + 1) % points.count]
            let size  = distance(from, last)
            let along = size > 0 ? Spot{(last.x - from.x) / size * .half, (last.y - from.y) / size * .half} : Spot{.half, 0}
            if .cap == .Square and not closed
            {
                if index == 0
                {
                    from = {from.x - along.x, from.y - along.y}
                }

                if index + 1 == segments
                {
                    last = {last.x + along.x, last.y + along.y}
                }
            }

            addPolygon(result, [Spot{from.x + along.y, from.y - along.x},
                                Spot{last.x + along.y, last.y - along.x},
                                Spot{last.x - along.y, last.y + along.x},
                                Spot{from.x - along.y, from.y + along.x}])
        }

        // Joins too thin to see are left out.
        if .half > 0.75
        {
            for index in closed ? 0_u64 : 1_u64 until closed ? points.count : points.count - 1
            {
                .addJoin(result, points[(index + points.count - 1) % points.count], points[index], points[(index + 1) % points.count])
            }
        }

        if .cap == .Round and not closed and .half > 0.75
        {
            .addDisc(result, points[0], false)
            .addDisc(result, points[points.count - 1], false)
        }
    }

    private mtd const addJoin(result: *Outline, before, at, after: Spot)
    {
        if .join == .Round
        {
            .addDisc(result, at, false)
            return
        }

        let inSize  = distance(before, at)
        let outSize = distance(at, after)
        if inSize <= 0 or outSize <= 0
        {
            return
        }

        let into  = Spot{(at.x - before.x) / inSize, (at.y - before.y) / inSize}
        let out   = Spot{(after.x - at.x) / outSize, (after.y - at.y) / outSize}
        let turn  = into.x * out.y - into.y * out.x
        let side  = turn > 0 ? .half : -.half
        let first = Spot{at.x + into.y * side, at.y - into.x * side}
        let last  = Spot{at.x + out.y * side, at.y - out.x * side}

        // The tip of a miter stands `1 / cos(half the turn)` half widths away from the corner.
        let cosine = Math.sqrt(Math.max((1 + into.x * out.x + into.y * out.y) / 2, 0.0))
        if .join == .Miter and cosine * .miterLimit >= 1
        {
            let middle = Spot{(first.x + last.x) / 2 - at.x, (first.y + last.y) / 2 - at.y}
            let size   = Math.sqrt(middle.x * middle.x + middle.y * middle.y)
            if size > 0
            {
                let reach = .half / cosine / size
                addPolygon(result, [at, first, Spot{at.x + middle.x * reach, at.y + middle.y * reach}, last])
                return
            }
        }

        addPolygon(result, [at, first, last])
    }

    // A round dot, or a square one.
    private mtd const addDisc(result: *Outline, center: Spot, square: bool)
    {
        let half = .half
        if square
        {
            addPolygon(result, squareAround(center, half))
            return
        }

        let sides = cast(u64, Math.clamp(Math.sqrt(half) * 6, 8.0, 64.0))
        result.start()
        for index in sides
        {
            let angle = 6.283185307179586 * index / sides
            result.add({center.x + Math.cos(angle) * half, center.y + Math.sin(angle) * half})
        }

        result.close()
    }
}

private func distance(from, target: Spot)->f64
{
    let x = target.x - from.x
    let y = target.y - from.y
    return Math.sqrt(x * x + y * y)
}

// Adds a polygon in the direction that every part of a line shares, so that overlaps stay filled.
private func addPolygon(result: *Outline, points: [..] const Spot)
{
    var area = 0.0_f64
    for index in points.count
    {
        let next = points[(index + 1) % points.count]
        area += points[index].x * next.y - next.x * points[index].y
    }

    result.start()
    for index in points.count
    {
        result.add(points[area < 0 ? points.count - 1 - index : index])
    }

    result.close()
}
