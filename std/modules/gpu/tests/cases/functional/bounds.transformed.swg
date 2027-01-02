#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns the box of the eight transformed corners, which defines the result.
func cornersBox(box: Bounds, transform: Matrix4x4)->Bounds
{
    var result: Bounds
    for index in 8
    {
        result.add(transform.transformPoint(box.corner(index)))
    }

    return result
}

// Returns the largest distance that rounding can put between two ways to transform `box`.
func roundingOf(box: Bounds, transform: Matrix4x4)->f32
{
    let low    = box.min.absolute()
    let high   = box.max.absolute()
    let corner = [Math.max(low.x, high.x), Math.max(low.y, high.y), Math.max(low.z, high.z), 1]
    var largest = 0_f32
    for axis in 3
    {
        var sum = 0_f32
        for row in 4
        {
            sum += Math.abs(transform.m[row, axis]) * corner[row]
        }

        largest = Math.max(largest, sum)
    }

    return largest * 4 * ConstF32.Epsilon
}

// A transform without a projection takes a shorter path with the same result.
#test
{
    let boxes = [Bounds{min: {-1, -2, -3}, max: {4, 5, 6}},
                 Bounds{min: {0.1, 0.2, 0.3}, max: {0.1, 7.7, 0.30001}},
                 Bounds{min: {-12345.678, 1000.25, -0.001}, max: {-12345.5, 1000.75, 98765.4}}]
    for step in 48
    {
        let angle     = cast(f32, step) * 0.37
        let scale     = Matrix4x4.createScale({1.3, step % 2 ? -0.7_f32 : 0.01_f32, 2.9})
        let turn      = Matrix4x4.createLookAt({}, {Math.sin(angle), 0.3, Math.cos(angle)}, {0, 1, 0})
        let transform = scale.multiplied(turn).multiplied(Matrix4x4.createTranslation({101.3 * angle, -7.1, 1e4}))
        for box in boxes
        {
            let expected = cornersBox(box, transform)
            let actual   = box.transformed(transform)
            let rounding = roundingOf(box, transform)
            Swag.require(actual.min.isEqualEpsilon(expected.min, rounding))
            Swag.require(actual.max.isEqualEpsilon(expected.max, rounding))
        }
    }

    let empty: Bounds
    Swag.require(empty.transformed(Matrix4x4.createIdentity()).isEmpty())
}

// A projection still divides each corner by its own depth.
#test
{
    let projection = Matrix4x4.createPerspective(1, 1.5, 0.1, 100)
    let box        = Bounds{min: {-1, -1, -9}, max: {2, 1, -3}}
    let expected   = cornersBox(box, projection)
    let actual     = box.transformed(projection)
    Swag.require(actual.min == expected.min and actual.max == expected.max)
}
