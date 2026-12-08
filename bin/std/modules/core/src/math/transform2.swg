#global #[Swag.Proven(.BoundCheck | .Overflow)]
#global namespace Math
#global public

// Stores a 2D affine transform as a 3 by 2 matrix applied to row vectors.
//
// A point (x, y) maps to (x * m11 + y * m21 + tx, x * m12 + y * m22 + ty): the first two rows
// rotate, scale, and skew, and the last row translates.
struct Transform2
{
    public
    {
        m11, m12: f32     // First row of the linear part, where the X axis goes
        m21, m22: f32     // Second row of the linear part, where the Y axis goes
        m31, m32: f32     // Translation, also reachable as tx and ty

        #[Swag.Offset("m11")]
        m: [2, 2] f32     // Linear part as an array indexed by row, then column
        #[Swag.Offset("m31")]
        tx: f32     // Translation along the X axis, stored in m31
        #[Swag.Offset("m32")]
        ty: f32     // Translation along the Y axis, stored in m32
    }
}

impl Transform2
{
    const Identity = Transform2{1, 0, 0, 1, 0, 0}     // Identity transform, which leaves every point in place

    // Resets this transform to the identity.
    mtd setIdentity()
    {
        deref me = Identity
    }

    // Returns whether this transform is exactly the identity.
    mtd const isIdentity()->bool => .m11 == 1 and .m12 == 0 and .m21 == 0 and .m22 == 1 and .tx == 0 and .ty == 0

    // Returns whether the linear part is exactly the identity, so the transform only translates.
    //
    // An axis-aligned shape stays axis aligned and pixel-snapped under such a transform.
    mtd const isTranslationOnly()->bool => .m11 == 1 and .m12 == 0 and .m21 == 0 and .m22 == 1

    // Creates a rotation by `angle` radians about the point (`centerX`, `centerY`).
    //
    // A positive angle turns the X axis toward the Y axis.
    func createRotation(angle: f32, centerX, centerY: f32)->Transform2
    {
        let sine           = Math.sin(angle)
        let cosine         = Math.cos(angle)
        let oneMinusCosine = 1.0 - cosine

        with var result: #returntype
        {
            .tx  = (centerX * oneMinusCosine) + (centerY * sine)
            .ty  = (centerY * oneMinusCosine) - (centerX * sine)
            .m11 = cosine
            .m12 = sine
            .m21 = -sine
            .m22 = cosine
        }

        return result
    }

    // Creates a scale by `scaleX` and `scaleY` about the point (`centerX`, `centerY`).
    //
    // The center stays in place, and a negative factor mirrors across it.
    func createScale(scaleX, scaleY: f32, centerX, centerY: f32)->Transform2
    {
        with var result: #returntype
        {
            .m11 = scaleX
            .m12 = 0
            .m21 = 0
            .m22 = scaleY
            .tx  = centerX - scaleX * centerX
            .ty  = centerY - scaleY * centerY
        }

        return result
    }

    // Creates a translation by `x` along the X axis and `y` along the Y axis.
    func createTranslation(x, y: f32)->Transform2
    {
        with var result: #returntype
        {
            .m11 = 1
            .m12 = 0
            .m21 = 0
            .m22 = 1
            .tx  = x
            .ty  = y
        }

        return result
    }

    // Replaces the translation with `translation`, keeping the linear part.
    mtd setTranslation(translation: Vector2)
    {
        .tx = translation.x
        .ty = translation.y
    }

    // Returns the translation components.
    mtd const translation()->Vector2 => Vector2{.tx, .ty}

    // Returns `point` mapped through this transform.
    mtd const transformPoint(point: Vector2)->Vector2
    {
        let rx = point.x * .m11 + point.y * .m21 + .tx
        let ry = point.x * .m12 + point.y * .m22 + .ty
        return Vector2{rx, ry}
    }

    // Returns `vector` mapped through the linear part of this transform, without the translation.
    //
    // Use it for directions and offsets, which a translation must not move, and
    // [[Core.Math.Transform2.transformPoint]] for positions.
    mtd const transformVector(vector: Vector2)->Vector2
    {
        with var result: #returntype
        {
            .x = vector.x * me.m11 + vector.y * me.m21
            .y = vector.x * me.m12 + vector.y * me.m22
        }

        return result
    }

    // Returns how much the transform stretches each axis: the lengths of the transformed unit X
    // and unit Y vectors.
    //
    // A rotation or a reflection leaves both at 1; the translation plays no part.
    mtd const axisScale()->Vector2
    {
        with var result: #returntype
        {
            .x = Vector2{me.m11, me.m12}.length()
            .y = Vector2{me.m21, me.m22}.length()
        }

        return result
    }

    // Returns the axis-aligned rectangle enclosing `rect` once transformed.
    //
    // The four corners are mapped, because a rotated or skewed rectangle is no longer
    // described by an origin and an extent. The result is the smallest rectangle holding the
    // transformed shape, which is what a caller rejecting work against a viewport needs.
    //
    // ```swag
    // if not viewport.intersects(transform.transformBounds(item.bounds))
    // {
    //     continue
    // }
    // ```
    mtd const transformBounds(rect: Rectangle)->Rectangle
    {
        let p0  = .transformPoint(Vector2{rect.x, rect.y})
        let p1  = .transformPoint(Vector2{rect.right(), rect.y})
        let p2  = .transformPoint(Vector2{rect.x, rect.bottom()})
        let p3  = .transformPoint(Vector2{rect.right(), rect.bottom()})
        let min = Vector2.min(Vector2.min(p0, p1), Vector2.min(p2, p3))
        let max = Vector2.max(Vector2.max(p0, p1), Vector2.max(p2, p3))
        return Rectangle{min.x, min.y, max.x - min.x, max.y - min.y}
    }

    // Returns the transform that maps every transformed point back to where it came from.
    //
    // A singular transform — one that flattens the plane onto a line or a point — has no
    // inverse. The identity is returned when the inverse cannot be represented by finite f32
    // components, so a caller mapping through the result still gets finite coordinates. The
    // determinant is evaluated in f64 to preserve inverses of very small or very large f32 scales.
    //
    // ```swag
    // let local = placement.inverse().transformPoint(pagePoint)
    // ```
    mtd const inverse()->Transform2
    {
        let m11         = cast(f64, .m11)
        let m12         = cast(f64, .m12)
        let m21         = cast(f64, .m21)
        let m22         = cast(f64, .m22)
        let determinant = m11 * m22 - m12 * m21
        if determinant == 0
        {
            return Identity
        }

        let inverseM11 = m22 / determinant
        let inverseM12 = -m12 / determinant
        let inverseM21 = -m21 / determinant
        let inverseM22 = m11 / determinant
        let inverseTx  = -(cast(f64, .tx) * inverseM11 + cast(f64, .ty) * inverseM21)
        let inverseTy  = -(cast(f64, .tx) * inverseM12 + cast(f64, .ty) * inverseM22)
        let maxF32     = cast(f64, Swag.F32.Max)
        if not Math.isFinite(inverseM11) or
           Math.abs(inverseM11) > maxF32 or
           not Math.isFinite(inverseM12) or
           Math.abs(inverseM12) > maxF32 or
           not Math.isFinite(inverseM21) or
           Math.abs(inverseM21) > maxF32 or
           not Math.isFinite(inverseM22) or
           Math.abs(inverseM22) > maxF32 or
           not Math.isFinite(inverseTx) or
           Math.abs(inverseTx) > maxF32 or
           not Math.isFinite(inverseTy) or
           Math.abs(inverseTy) > maxF32
        {
            return Identity
        }

        with var result: #returntype
        {
            .m11 = cast(f32, inverseM11)
            .m12 = cast(f32, inverseM12)
            .m21 = cast(f32, inverseM21)
            .m22 = cast(f32, inverseM22)
            .tx  = cast(f32, inverseTx)
            .ty  = cast(f32, inverseTy)
        }

        return result
    }

    // Composes `other` after this transform, in place.
    //
    // The result applies this transform first and `other` second: it maps a point `p` to
    // `other.transformPoint(transformPoint(p))`. Use `multiplyBorrowed(ref transform)` to compose a
    // transform with itself.
    mtd multiply(other: Transform2)->void => .multiplyBorrowed(ref other)

    // Composes a borrowed transform after this transform, in place.
    //
    // `other` may point to this transform. The pointer is not retained.
    mtd multiplyBorrowed(other: *const Transform2)
    {
        // `other` is read through its address and can alias `me`: every product is computed
        // before the first field is written.
        let m11 = .m11 * other.m11 + .m12 * other.m21
        let m12 = .m11 * other.m12 + .m12 * other.m22
        let m21 = .m21 * other.m11 + .m22 * other.m21
        let m22 = .m21 * other.m12 + .m22 * other.m22
        let tx  = .tx * other.m11 + .ty * other.m21 + other.tx
        let ty  = .tx * other.m12 + .ty * other.m22 + other.ty
        deref me = {m11, m12, m21, m22, tx, ty}
    }
}
