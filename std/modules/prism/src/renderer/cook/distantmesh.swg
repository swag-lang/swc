#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// An optional camera-only index range after the streamed root. Keep the
// original vertices and attributes. Each axis has a middle cell and two
// outer cells, so opposite sides and the middle of a surface stay distinct.
struct DistantMesh
{
    indices: Array!{u32}
    error: f32
}

impl DistantMesh
{
    private func cell(point: Vector3, third: Vector3, side: u32)->u32
    {
        if side != 3
        {
            func axis(value, step: f32, count: u32)->u32
            {
                if step <= 0
                {
                    return 0
                }

                return cast(u32, Math.clamp((value / step + count) * 0.5, 0.0, cast(f32, count - 1)))
            }

            return axis(point.x, third.x, side) + side * (axis(point.y, third.y, side) + side * axis(point.z, third.z, side))
        }

        let x = point.x < -third.x ? 0_u32 : point.x > third.x ? 2_u32 : 1_u32
        let y = point.y < -third.y ? 0_u32 : point.y > third.y ? 2_u32 : 1_u32
        let z = point.z < -third.z ? 0_u32 : point.z > third.z ? 2_u32 : 1_u32
        return x + y * 3 + z * 9
    }

    func build(view: GeometryView, center: Vector3, side = 3_u32)->DistantMesh
    {
        var result: #returntype
        var extent: Vector3
        for vertex in view.vertices
        {
            let delta = vertex.position - center
            extent = Vector3.max(extent, Vector3.max(delta, -delta))
        }

        let third = extent / cast(f32, side)
        let cells = cast(u64, side) * side * side
        var picks: Array!{u32}
        var radius: Array!{f32}
        picks.resize(cells)
        radius.resize(cells)
        for vertex, index in view.vertices
        {
            let delta = vertex.position - center
            let key = cell(delta, third, side)
            let square = delta.lengthSquared()
            if not picks[key] or square > radius[key]
            {
                radius[key] = square
                picks[key] = cast(u32, index + 1)
            }
        }

        var error2 = 0_f32
        var seen: HashSet!{u64}
        for triangle in view.indices.count / 3
        {
            var keys: [3] u32
            for corner in 3_u64
            {
                let position = view.vertices[view.indices[triangle * 3 + corner]].position
                let key = cell(position - center, third, side)
                let delta = view.vertices[picks[key] - 1].position - position
                error2 = Math.max(error2, delta.lengthSquared())
                keys[corner] = key
            }

            let a = keys[0]
            let b = keys[1]
            let c = keys[2]
            if a == b or a == c or b == c
            {
                continue
            }

            let key = a < b and a < c ? a + cells * (b + cells * c) :
                      b < c ? b + cells * (c + cells * a) : c + cells * (a + cells * b)
            if not seen.contains(key)
            {
                discard seen.add(key)
                for k in keys
                {
                    result.indices.add(picks[k] - 1)
                }
            }
        }

        result.error = Math.sqrt(error2)
        return result
    }
}
