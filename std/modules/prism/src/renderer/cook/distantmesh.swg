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
    private func cell(point: Vector3, third: Vector3)->u32
    {
        let x = point.x < -third.x ? 0_u32 : point.x > third.x ? 2_u32 : 1_u32
        let y = point.y < -third.y ? 0_u32 : point.y > third.y ? 2_u32 : 1_u32
        let z = point.z < -third.z ? 0_u32 : point.z > third.z ? 2_u32 : 1_u32
        return x + y * 3 + z * 9
    }

    func build(view: GeometryView, center: Vector3)->DistantMesh
    {
        var result: #returntype
        var extent: Vector3
        for vertex in view.vertices
        {
            let delta = vertex.position - center
            extent = Vector3.max(extent, Vector3.max(delta, -delta))
        }

        let third = extent / 3
        var picks: [27] u32
        var radius: [27] f32
        for vertex, index in view.vertices
        {
            let delta = vertex.position - center
            let key = cell(delta, third)
            let square = delta.lengthSquared()
            if not picks[key] or square > radius[key]
            {
                radius[key] = square
                picks[key] = cast(u32, index + 1)
            }
        }

        var error2 = 0_f32
        var seen: HashSet!{u32}
        for triangle in view.indices.count / 3
        {
            var keys: [3] u32
            for corner in 3_u64
            {
                let position = view.vertices[view.indices[triangle * 3 + corner]].position
                let key = cell(position - center, third)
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

            let key = a < b and a < c ? a + 27 * (b + 27 * c) :
                      b < c ? b + 27 * (c + 27 * a) : c + 27 * (a + 27 * b)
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
