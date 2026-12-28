#global #[Swag.StrictSafety]
#global internal
#global namespace Metafile

using Core

// Coordinates stay below this size, so that a hostile record cannot overflow a row or a column number.
private const Farthest = 10_000_000.0_f64

struct Spot
{
    x, y: f64
}

impl Spot
{
    mtd const isNear(other: Spot)->bool => Math.abs(.x - other.x) < 1e-6 and Math.abs(.y - other.y) < 1e-6
}

struct Box
{
    left, top, right, bottom: f64
}

impl Box
{
    mtd const width()->f64    => .right - .left
    mtd const height()->f64   => .bottom - .top
    mtd const isEmpty()->bool => .right <= .left or .bottom <= .top

    mtd const intersected(other: Box)->Box => {Math.max(.left, other.left), Math.max(.top, other.top), Math.min(.right, other.right), Math.min(.bottom, other.bottom)}

    // Clockwise from the top left corner.
    mtd const corners()->[4] Spot => [{.left, .top}, {.right, .top}, {.right, .bottom}, {.left, .bottom}]
}

// An affine transform with the layout of the `XFORM` structure: `x' = x * m11 + y * m21 + dx`.
struct Matrix
{
    m11: f64 = 1
    m12: f64
    m21: f64
    m22: f64 = 1
    dx:  f64
    dy:  f64
}

impl Matrix
{
    mtd const determinant()->f64 => .m11 * .m22 - .m12 * .m21

    // Whether every coefficient is a number that later products keep finite.
    mtd const isBounded()->bool
    {
        for value in [.m11, .m12, .m21, .m22, .dx, .dy]
        {
            if not Math.isFinite(value) or Math.abs(value) > 1e12
            {
                return false
            }
        }

        return true
    }

    mtd const isNear(other: Matrix)->bool
    {
        return Math.abs(.m11 - other.m11) < 1e-6 and
               Math.abs(.m12 - other.m12) < 1e-6 and
               Math.abs(.m21 - other.m21) < 1e-6 and
               Math.abs(.m22 - other.m22) < 1e-6 and
               Math.abs(.dx - other.dx) < 0.01 and
               Math.abs(.dy - other.dy) < 0.01
    }

    // The mean size of a unit after the transform.
    mtd const scale()->f64 => Math.sqrt(Math.abs(.determinant()))

    mtd const apply(point: Spot)->Spot
    {
        func bounded(value: f64)->f64 => Math.isFinite(value) ? Math.clamp(value, -Farthest, Farthest) : 0.0

        return {bounded(point.x * .m11 + point.y * .m21 + .dx), bounded(point.x * .m12 + point.y * .m22 + .dy)}
    }

    // The transform that applies this one and then `next`.
    mtd const followedBy(next: Matrix)->Matrix
    {
        return {.m11 * next.m11 + .m12 * next.m21,
                .m11 * next.m12 + .m12 * next.m22,
                .m21 * next.m11 + .m22 * next.m21,
                .m21 * next.m12 + .m22 * next.m22,
                .dx * next.m11 + .dy * next.m21 + next.dx,
                .dx * next.m12 + .dy * next.m22 + next.dy}
    }

    // The reverse transform, or one that sends every point to the origin when there is none.
    mtd const inverse()->Matrix
    {
        let determinant = .determinant()
        if not Math.isFinite(determinant) or Math.abs(determinant) < 1e-12
        {
            return {m11: 0, m22: 0}
        }

        let m11 = .m22 / determinant
        let m12 = -.m12 / determinant
        let m21 = -.m21 / determinant
        let m22 = .m11 / determinant
        return {m11, m12, m21, m22, -(.dx * m11 + .dy * m21), -(.dx * m12 + .dy * m22)}
    }

    // The transform that sends the box from (0, 0) to (1, 1) to `box`.
    func fromUnit(box: Box)->Matrix => {box.width(), 0, 0, box.height(), box.left, box.top}
}

// What the next points of an outline draw.
enum Verb: u8
{
    Move      // One point, which starts a contour.
    Line      // One point.
    Curve     // Two control points and the end of a cubic curve.
    Close     // No point.
}

// The contours of a drawing, made of lines and cubic curves.
struct Outline
{
    verbs:  Array!{Verb}
    points: Array!{Spot}
}

impl Outline
{
    mtd const isEmpty()->bool => .points.isEmpty()

    mtd clear()
        where ends .points
        where ends .verbs
    {
        .verbs.clear()
        .points.clear()
    }

    mtd move(point: Spot)
        where ends .points
        where ends .verbs
    {
        // Only the last of several moves draws something.
        if .verbs.count and .verbs.back() == .Move
        {
            .points.removeBack()
            .verbs.removeBack()
        }

        .verbs.add(.Move)
        .points.add(point)
    }

    mtd line(point: Spot)
        where ends .points
        where ends .verbs
    {
        .verbs.add(.Line)
        .points.add(point)
    }

    mtd curve(control0, control1, end: Spot)
        where ends .points
        where ends .verbs
    {
        .verbs.add(.Curve)
        .points.add(control0)
        .points.add(control1)
        .points.add(end)
    }

    mtd close()
        where ends .verbs
    {
        if .verbs.count and .verbs.back() != .Close
        {
            .verbs.add(.Close)
        }
    }

    mtd addOpen(points: [..] const Spot)
        where ends .points
        where ends .verbs
    {
        for point, index in points
        {
            if index
            {
                .line(point)
            }
            else
            {
                .move(point)
            }
        }
    }

    mtd addClosed(points: [..] const Spot)
        where ends .points
        where ends .verbs
    {
        if points.count
        {
            .addOpen(points)
            .close()
        }
    }

    // Appends another outline as `transform` places it.
    mtd append(other: *const Outline, transform: Matrix)
        where ends .points
        where ends .verbs
    {
        .verbs.add(other.verbs.toSlice())
        .points.reserve(.points.count + other.points.count)
        for point in other.points
        {
            .points.add(transform.apply(deref point))
        }
    }

    // The box around every point, control points included.
    mtd const bounds()->Box
    {
        if .points.isEmpty()
        {
            return {}
        }

        let first  = .points[0]
        var result = Box{first.x, first.y, first.x, first.y}
        for point in .points
        {
            result.left   = Math.min(result.left, point.x)
            result.top    = Math.min(result.top, point.y)
            result.right  = Math.max(result.right, point.x)
            result.bottom = Math.max(result.bottom, point.y)
        }

        return result
    }

    // The box that the outline is, when it is one upright rectangle.
    mtd const asBox()->struct {box: Box, isBox: bool}
    {
        if .points.count != 4 or .verbs.count != 5 or .verbs[4] != .Close
        {
            return {{}, false}
        }

        for index in 1 to 3 where .verbs[index] != .Line
        {
            return {{}, false}
        }

        let points = .points.toSlice()
        let flat   = isLevel(points[0].y, points[1].y) and
                     isLevel(points[1].x, points[2].x) and
                     isLevel(points[2].y, points[3].y) and
                     isLevel(points[3].x, points[0].x)
        let steep = isLevel(points[0].x, points[1].x) and
                    isLevel(points[1].y, points[2].y) and
                    isLevel(points[2].x, points[3].x) and
                    isLevel(points[3].y, points[0].y)
        return {.bounds(), flat or steep}
    }

    // Adds a part of the ellipse around `center`, whose angles are in radians and grow from the first axis to the
    // second one. The part continues the contour when `joined`, and starts one otherwise.
    mtd addArc(center: Spot, radiusX, radiusY, begin, sweep: f64, joined: bool)
        where ends .points
        where ends .verbs
    {
        const Quarter = 1.5707963267948966_f64

        func at(center: Spot, x, y: f64)->Spot => {center.x + x, center.y + y}

        let count = Math.clamp(Math.ceil(Math.abs(sweep) / Quarter - 0.0001), 1.0, 4.0)
        let step  = sweep / count
        let reach = 4.0 / 3.0 * Math.tan(step / 4)
        let first = at(center, Math.cos(begin) * radiusX, Math.sin(begin) * radiusY)
        if joined
        {
            .line(first)
        }
        else
        {
            .move(first)
        }

        for index in cast(u64, count)
        {
            let from = begin + step * index
            let last = begin + step * (index + 1)
            let cos0 = Math.cos(from)
            let sin0 = Math.sin(from)
            let cos1 = Math.cos(last)
            let sin1 = Math.sin(last)
            .curve(at(center, (cos0 - reach * sin0) * radiusX, (sin0 + reach * cos0) * radiusY),
                   at(center, (cos1 + reach * sin1) * radiusX, (sin1 - reach * cos1) * radiusY),
                   at(center, cos1 * radiusX, sin1 * radiusY))
        }
    }
}

// An angle in degrees, without its whole turns.
func withinTurn(angle: f64)->f64 => angle - Math.trunc(angle / 360) * 360

private func isLevel(first, second: f64)->bool => Math.abs(first - second) < 0.01

// A point of a cubic curve, at a part between 0 and 1.
func curvePoint(begin, control0, control1, end: Spot, part: f64)->Spot
{
    let rest = 1 - part
    let a    = rest * rest * rest
    let b    = 3 * rest * rest * part
    let c    = 3 * rest * part * part
    let d    = part * part * part
    return {begin.x * a + control0.x * b + control1.x * c + end.x * d, begin.y * a + control0.y * b + control1.y * c + end.y * d}
}
