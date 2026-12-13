#global internal
#global namespace Viewers.Model

using Core, Core.Math, Core.Math.Geometry

private struct CursorRange
{
    first, count: u32
}

// A bounded copy of the scene for selecting a navigation pivot without waiting for the GPU.
struct CursorGeometry
{
    private struct Part
    {
        bounds: Bounds3
        triangles: CursorRange
    }

    private struct Placement
    {
        toLocal: Matrix4x4
        parts: CursorRange
    }

    private parts: Array!{Part}
    private placements: Array!{Placement}
    private triangles: Array!{{a, b, c: Vector3}}
}

impl CursorGeometry
{
    private const MaxPlacements = 8192
    private const MaxParts = 8192
    private const MaxTriangles = 32768
    private const MaxPartTests = 32768
    private const MaxTriangleTests = 65536

    func build(scene: *const Prism.Scene)->CursorGeometry
    {
        var result: #returntype
        var ranges: Array!{CursorRange}
        ranges.resize(scene.meshes.count)
        var pending: Array!{{node: u32, parent: Matrix4x4}}
        for root in scene.roots
        {
            pending.add({root, Matrix4x4.createIdentity()})
        }

        while not pending.isEmpty() and result.placements.count < MaxPlacements
        {
            let next  = pending.popBack()
            let node  = ref scene.nodes[next.node]
            if not node.visible
            {
                continue
            }

            let world = node.localTransform().multiplied(next.parent)
            for child in node.children
            {
                pending.add({child, world})
            }

            if node.mesh == Prism.NoMesh
            {
                continue
            }

            let range = ref ranges[node.mesh]
            if not range.count
            {
                deref range = result.addMesh(ref scene.meshes[node.mesh])
            }

            if node.instances.isEmpty()
            {
                result.addPlacement(world, deref range)
            }
            else
            {
                for instance in node.instances
                {
                    if result.placements.count >= MaxPlacements
                    {
                        break
                    }

                    result.addPlacement(instance.toMatrix4x4().multiplied(world), deref range)
                }
            }
        }

        return result
    }

    private mtd addMesh(mesh: *const Prism.Mesh)->CursorRange
    {
        let first = cast(u32, .parts.count)
        for ref primitive in mesh.primitives
        {
            if .parts.count >= MaxParts
            {
                break
            }

            let bounds = primitive.bounds()
            if bounds.isEmpty()
            {
                continue
            }

            let triangleStart = cast(u32, .triangles.count)
            // Deferred or expensive geometry keeps the bounds the importer already provides.
            if primitive.influences.isEmpty() and primitive.targets.isEmpty() and
               primitive.triangleCount() <= MaxTriangles - .triangles.count
            {
                for index in primitive.triangleCount()
                {
                    let offset = index * 3
                    .triangles.add({primitive.positions[primitive.indices[offset]],
                                    primitive.positions[primitive.indices[offset + 1]],
                                    primitive.positions[primitive.indices[offset + 2]]})
                }
            }

            .parts.add({{bounds.min, bounds.max}, {triangleStart, cast(u32, .triangles.count) - triangleStart}})
        }

        return {first, cast(u32, .parts.count) - first}
    }

    private mtd addPlacement(world: Matrix4x4, parts: CursorRange)
    {
        if parts.count and world.determinant() != 0
        {
            .placements.add({world.inverted(), parts})
        }
    }

    mtd const hitDistance(ray: Ray3, nearDistance, farDistance: f32)->f32
    {
        var nearest = farDistance
        var testedParts: u32
        var testedTriangles: u32
        for ref placement in .placements
        {
            // Keep the ray parameter in world units after the affine transform.
            let local = Ray3{placement.toLocal.transformPoint(ray.origin), placement.toLocal.transformDirection(ray.direction)}
            for i in placement.parts.first until placement.parts.first + placement.parts.count
            {
                if testedParts >= MaxPartTests
                {
                    return nearest
                }

                testedParts += 1
                let part = ref .parts[i]
                let boxHit = part.bounds.intersect(local)
                if not boxHit.intersects or (boxHit.distance >= nearest and not part.bounds.contains(local.origin))
                {
                    continue
                }

                let range = part.triangles
                if range.count == 0 or testedTriangles + range.count > MaxTriangleTests
                {
                    if boxHit.distance >= nearDistance
                    {
                        nearest = Math.min(nearest, boxHit.distance)
                    }

                    continue
                }

                testedTriangles += range.count
                for triangle in range.first until range.first + range.count
                {
                    let face = ref .triangles[triangle]
                    let hit = Geometry.intersectRayTriangle(local, face.a, face.b, face.c)
                    if hit.intersects and hit.distance >= nearDistance
                    {
                        nearest = Math.min(nearest, hit.distance)
                    }
                }
            }
        }

        return nearest
    }
}
