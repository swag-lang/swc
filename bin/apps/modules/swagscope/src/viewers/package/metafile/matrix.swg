#global internal
#global namespace Viewers.Package.Metafile

using Core

// Coordinates stay below this size, so that a hostile record cannot overflow a row or a column number.
private const Farthest = 10_000_000.0_f64

struct Spot
{
    x, y: f64
}

impl Spot
{
    mtd const isNear(other: Spot)->bool => Math.abs(.x - other.x) < 0.001 and Math.abs(.y - other.y) < 0.001
}

// The corners of a square, given its center and half its side.
func squareAround(center: Spot, half: f64)->[4] Spot => Box{center.x - half, center.y - half, center.x + half, center.y + half}.corners()

struct Box
{
    left, top, right, bottom: f64
}

impl Box
{
    mtd const width()->f64        => .right - .left
    mtd const height()->f64       => .bottom - .top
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

// The contours of a drawing.
struct Outline
{
    points:   Array!{Spot}
    contours: Array!{Contour}
}

struct Contour
{
    first:  u64
    closed: bool
}

impl Outline
{
    mtd start()
    {
        if .contours.count and .contours.back().first == .points.count
        {
            .contours.removeBack()
        }

        .contours.add(Contour{.points.count, false})
    }

    mtd add(point: Spot) => .points.add(point)

    mtd close()
    {
        if .contours.count
        {
            .contours.backPtr().closed = true
        }
    }

    mtd addClosed(points: [..] const Spot)
    {
        .start()
        .points.add(points)
        .close()
    }

    mtd clear()
    {
        .points.clear()
        .contours.clear()
    }

    mtd const contour(index: u64)->[..] const Spot
    {
        let first = .contours[index].first
        let end   = index + 1 < .contours.count ? .contours[index + 1].first : .points.count
        return .points.toSlice()[first until end]
    }

    // Appends the curve from the last point, which is the caller's to have added.
    mtd addCurve(control0, control1, end: Spot)
    {
        const Steps = 24
        let begin = .points.back()
        for step in 1 to Steps
        {
            let t = cast(f64, step) / Steps
            let s = 1 - t
            let a = s * s * s
            let b = 3 * s * s * t
            let c = 3 * s * t * t
            let d = t * t * t
            .points.add(Spot{begin.x * a + control0.x * b + control1.x * c + end.x * d,
                             begin.y * a + control0.y * b + control1.y * c + end.y * d})
        }
    }
}
