#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// An actual triangle of an opaque draw, and optionally its neighbour across one edge.
// The boundary of a pair follows the winding of both triangles.
struct OccluderSurface
{
    corners: [4] Vector3
    count:   u32
}

impl OccluderSurface
{
    // Sample a bounded prefix at upload. One large triangle and its largest neighbour
    // keep the render-time test small, even for an occluder with many triangles.
    func of(geometry: GeometryView)->OccluderSurface
    {
        let indices   = geometry.indices
        let vertices  = geometry.vertices
        let triangles = Math.min(indices.count / 3, 512)
        var largest   = 0_f32
        var first     = Swag.U32.Max
        for index in triangles
        {
            let a = indices[index * 3]
            let b = indices[index * 3 + 1]
            let c = indices[index * 3 + 2]
            if a >= vertices.count or b >= vertices.count or c >= vertices.count
            {
                continue
            }

            let edge = vertices[b].position - vertices[a].position
            let area = edge.cross(vertices[c].position - vertices[a].position).lengthSquared()
            if area > largest
            {
                largest = area
                first   = cast(u32, index)
            }
        }

        if first == Swag.U32.Max
        {
            return {}
        }

        let main: [3] u32 = [indices[first * 3], indices[first * 3 + 1], indices[first * 3 + 2]]
        var result        = OccluderSurface{[vertices[main[0]].position, vertices[main[1]].position, vertices[main[2]].position, {}], 3}
        var neighbourArea = 0_f32
        for index in triangles where index != first
        {
            for edge in 3
            {
                let a = main[edge]
                let b = main[(edge + 1) % 3]
                for corner in 3_u32 where indices[index * 3 + corner] == b and indices[index * 3 + (corner + 1) % 3] == a
                {
                    let opposite = indices[index * 3 + (corner + 2) % 3]
                    if opposite >= vertices.count or opposite == main[(edge + 2) % 3]
                    {
                        continue
                    }

                    let p    = vertices[a].position
                    let q    = vertices[b].position
                    let r    = vertices[opposite].position
                    let area = (p - q).cross(r - q).lengthSquared()
                    if area > neighbourArea
                    {
                        neighbourArea = area
                        result        = OccluderSurface{[p, r, q, vertices[main[(edge + 2) % 3]].position], 4}
                    }
                }
            }
        }

        return result
    }

    // Projects only fully depth-clipped surfaces. For a pair, convexity and consistent
    // winding ensure that its boundary contains exactly the union of the two triangles.
    mtd const project(model, viewProjection: Matrix4x4, mirrored, doubleSided: bool)->DrawOccluder
    {
        var result:  DrawOccluder
        var corners: [4] Vector2
        result.low  = {1, 1}
        result.high = {-1, -1}
        for index in .count
        {
            let corner = .corners[index]
            let world  = model.transformVector({corner.x, corner.y, corner.z, 1})
            let clip   = viewProjection.transformVector(world)
            if clip.w <= 0 or Math.abs(clip.z) >= clip.w
            {
                return {}
            }

            let point = Vector2{clip.x / clip.w, clip.y / clip.w}
            corners[index]  = point
            result.low      = {Math.max(-1, Math.min(result.low.x, point.x)), Math.max(-1, Math.min(result.low.y, point.y))}
            result.high     = {Math.min(1, Math.max(result.high.x, point.x)), Math.min(1, Math.max(result.high.y, point.y))}
            result.farthest = Math.max(result.farthest, clip.z / clip.w * 0.5 + 0.5)
        }

        let first = corners[1] - corners[0]
        let side  = first.cross(corners[2] - corners[1])
        let sign  = side > 0 ? 1_f32 : -1_f32
        if not doubleSided and (side < 0) != mirrored
        {
            return {}
        }

        for index in .count
        {
            let a = corners[index]
            let b = corners[(index + 1) % .count]
            let c = corners[(index + 2) % .count]
            if not ((b - a).cross(c - b) * sign > 1e-8)
            {
                return {}
            }

            let edge   = (b - a) * sign
            let normal = Vector2{-edge.y, edge.x}
            result.edges[index] = {normal.x, normal.y, -normal.dot(a)}
        }

        let size = result.high - result.low
        result.score = Math.max(size.x, 0) * Math.max(size.y, 0)
        result.count = .count
        return result
    }
}

// A conservative rectangle around a draw's actual vertex bounds in the current camera.
struct OccludedDrawBounds
{
    low, high: Vector2
    nearest:   f32
}

impl OccludedDrawBounds
{
    func of(box: WorldBox, model, viewProjection: Matrix4x4)->OccludedDrawBounds
    {
        var result = OccludedDrawBounds{{1, 1}, {-1, -1}, 1}
        for corner in 8
        {
            let x     = corner & 1 ? box.extent.x : -box.extent.x
            let y     = corner & 2 ? box.extent.y : -box.extent.y
            let z     = corner & 4 ? box.extent.z : -box.extent.z
            let p     = box.center + Vector3{x, y, z}
            let world = model.transformVector({p.x, p.y, p.z, 1})
            let clip  = viewProjection.transformVector(world)
            if clip.w <= 0 or clip.z <= -clip.w
            {
                return {}
            }

            let px = clip.x / clip.w
            let py = clip.y / clip.w
            result.low     = {Math.min(result.low.x, px), Math.min(result.low.y, py)}
            result.high    = {Math.max(result.high.x, px), Math.max(result.high.y, py)}
            result.nearest = Math.min(result.nearest, clip.z / clip.w * 0.5 + 0.5)
        }

        return result
    }
}

struct DrawOccluder
{
    edges:     [4] Vector3
    low, high: Vector2
    farthest:  f32
    score:     f32     // Area of its screen rectangle, used only to choose which proofs to try.
    count:     u32
}

impl DrawOccluder
{
    mtd const covers(bounds: OccludedDrawBounds, padding: Vector2)->bool
    {
        if not (bounds.nearest > .farthest + 0.0001 and
                bounds.low.x >= .low.x and
                bounds.low.y >= .low.y and
                bounds.high.x <= .high.x and
                bounds.high.y <= .high.y)
        {
            return false
        }

        // A rectangle is wholly inside an edge if its least inward corner is inside.
        // Inset the proof by two pixels to allow for rasterization and projection rounding.
        for index in .count
        {
            let edge  = .edges[index]
            let x     = edge.x >= 0 ? bounds.low.x : bounds.high.x
            let y     = edge.y >= 0 ? bounds.low.y : bounds.high.y
            let inset = Math.abs(edge.x) * padding.x + Math.abs(edge.y) * padding.y
            if not (edge.x * x + edge.y * y + edge.z > inset)
            {
                return false
            }
        }

        return true
    }
}
