#global private

using Swag

struct ReproVector
{
    x, y: f32
}

impl ReproVector
{
    #[Swag.Inline]
    mtd const opBinary!{op: Swag.Operator}(other: ReproVector)->ReproVector
        where op == .Sub
    {
        return ReproVector{.x - other.x, .y - other.y}
    }

    #[Swag.Inline]
    mtd const opBinary!{op: Swag.Operator}(value: f32)->ReproVector
        where op == .Mul
    {
        return ReproVector{.x * value, .y * value}
    }
}

struct ReproTransform
{
    scale: f32
}

impl ReproTransform
{
    mtd const transformPoint(point: ReproVector)->ReproVector => point * .scale
}

#[Swag.Optimize(true)]
func localInlineBranch(points: [..] ReproVector, transform: *const ReproTransform, density: f32, origin: ReproVector, uniform: bool)->f32
{
    #[Swag.Inline]
    func project(point: ReproVector, target: *const ReproTransform, density: f32, offset: ReproVector, uniform: bool)->ReproVector
    {
        if uniform
        {
            return point * target.scale - offset
        }

        return target.transformPoint(point) * density - offset
    }

    var result: f32
    for point in points
    {
        result += project(point, transform, density, origin, uniform).x
    }
    return result
}

#[Swag.NoInline]
func callLocalInlineBranch(points: [..] ReproVector, transform: *const ReproTransform, density: f32, origin: ReproVector, uniform: bool)->f32
    => localInlineBranch(points, transform, density, origin, uniform)

#test
{
    var points    = [ReproVector{1, 1}, ReproVector{2, 2}, ReproVector{3, 3}]
    let transform = ReproTransform{2}
    Swag.require(callLocalInlineBranch(points, ref transform, 3, ReproVector{1, 1}, false) == 33)
    Swag.require(callLocalInlineBranch(points, ref transform, 3, ReproVector{1, 1}, true) == 9)
}
