#global internal

using Core, Core.Math, Assets

// A region of a dense primitive, with its own chain of levels. Nearby regions share a
// pack resource. Each region lists its box and levels, with the coarsest part first.
struct CookedMeshRegion
{
    bounds: Bounds
    mesh:   CookedMesh
}

namespace MeshPageCook
{
    const MinTriangles       = 32768
    const RegionTriangles    = 192_u64
    const RegionsPerResource = 16_u32
    const SharedRegion       = Swag.U32.Max

    func supports(primitive: *const Primitive)->bool
    {
        if not Math.isFinite(primitive.bounds().radius())
        {
            return false
        }

        for point in primitive.positions where not Math.isFinite(point.x) or not Math.isFinite(point.y) or not Math.isFinite(point.z)
        {
            return false
        }

        return true
    }

    func write(writer: *Streaming.Pack.Writer, primitive: *const Primitive, head: StreamedGeometry, geometry: GeometryView)
    {
        let bounds = primitive.bounds()
        let order  = sortTriangles(primitive, bounds)
        let fixed  = sharedVertices(primitive, order.toSlice())
        let source = ref geometry
        let header = ref head
        let count  = (order.count + RegionTriangles - 1) / RegionTriangles

        // Each job owns a region. Publish in spatial order, independently of job completion.
        var regions: Array!{CookedMeshRegion}
        regions.resize(count)
        let output = ref regions
        let sorted = order.toSlice()
        let shared = fixed.toSlice()
        parallel for |primitive, source, header, output, sorted, shared| region in count
        {
            let first = region * RegionTriangles
            let end   = Math.min(sorted.count, first + RegionTriangles)
            (deref output)[region] = cookRegion(primitive, source, deref header, sorted[first until end], shared)
        }

        var descriptor: Array!{u8}
        var parts:      Array!{[..] const u8}
        for group in (regions.count + RegionsPerResource - 1) / RegionsPerResource
        {
            descriptor.clear()
            parts.clear()
            let first = group * RegionsPerResource
            let end   = Math.min(first + RegionsPerResource, regions.count)
            for region in regions.toSlice()[first until end]
            {
                descriptor.add(Swag.makeSlice(cast([*] const u8, ref region.bounds), #sizeof(Bounds)))
                let levels = MeshCook.descriptorOf(region.mesh)
                descriptor.add(levels.toSlice())
                for index in region.mesh.levels.count
                {
                    parts.add(region.mesh.levels[region.mesh.levels.count - 1 - index].toSlice())
                }
            }

            writer.add(cast(u32, CookedSection.MeshRegions), Format.toString("regions.%", group), parts.toSlice(), descriptor.toSlice())
        }
    }

    private func spread(value: u32)->u32
    {
        var bits = (value | (value << 16)) & 0x0300_00FF
        bits = (bits | (bits << 8)) & 0x0300_F00F
        bits = (bits | (bits << 4)) & 0x030C_30C3
        return (bits | (bits << 2)) & 0x0924_9249
    }

    // Sorts triangle centers by Morton code. Breaks ties by source triangle, preserving
    // deterministic partitioning even on a plane or when many centers are coincident.
    private func sortTriangles(primitive: *const Primitive, bounds: Bounds)->Array!{u64}
    {
        let box    = bounds.size()
        let scaleX = box.x > 0 ? 1023 / cast(f64, box.x) : 0
        let scaleY = box.y > 0 ? 1023 / cast(f64, box.y) : 0
        let scaleZ = box.z > 0 ? 1023 / cast(f64, box.z) : 0
        var order: #returntype
        order.resize(primitive.triangleCount())
        for triangle in order.count
        {
            let a      = primitive.positions[primitive.indices[triangle * 3]]
            let b      = primitive.positions[primitive.indices[triangle * 3 + 1]]
            let c      = primitive.positions[primitive.indices[triangle * 3 + 2]]
            let center = a + ((b - a) + (c - a)) / 3 - bounds.min
            let x      = cast(u32, Math.clamp(cast(f64, center.x) * scaleX, 0, 1023))
            let y      = cast(u32, Math.clamp(cast(f64, center.y) * scaleY, 0, 1023))
            let z      = cast(u32, Math.clamp(cast(f64, center.z) * scaleZ, 0, 1023))
            let code   = spread(x) | (spread(y) << 1) | (spread(z) << 2)
            order[triangle] = (cast(u64, code) << 32) | triangle
        }

        order.sort()
        return order
    }

    // Marks a position shared by regions even if it is split by a UV or normal seam. The
    // original surface stays watertight when adjacent regions use different levels.
    private func sharedVertices(primitive: *const Primitive, order: [..] const u64)->Array!{bool}
    {
        var positions: HashTable!{[3] u32, u32}
        positions.reserve(primitive.positions.count)
        var canonical: Array!{u32}
        canonical.resize(primitive.positions.count)
        for point, vertex in primitive.positions
        {
            let key: [3] u32 = [point.x == 0 ? 0 : cast #bit (u32, point.x),
                                point.y == 0 ? 0 : cast #bit (u32, point.y),
                                point.z == 0 ? 0 : cast #bit (u32, point.z)]
            let found = positions.findOrAdd(key)
            if not found.value
            {
                found.value = cast(u32, vertex + 1)
            }

            canonical[vertex] = found.value - 1
        }

        var owners: Array!{u32}
        owners.resize(primitive.positions.count)
        for key, index in order
        {
            let region   = cast(u32, index / RegionTriangles + 1)
            let triangle = cast(u64, cast(u32, key & 0xFFFF_FFFF)) * 3
            for corner in 3
            {
                let vertex = canonical[primitive.indices[triangle + corner]]
                let owner  = ref owners[vertex]
                if not deref owner
                {
                    deref owner = region
                }
                else if deref owner != region
                {
                    deref owner = SharedRegion
                }
            }
        }

        var result: #returntype
        result.resize(canonical.count)
        for vertex in canonical.count
        {
            result[vertex] = owners[canonical[vertex]] == SharedRegion
        }

        return result
    }

    private func cookRegion(primitive: *const Primitive, source: *const GeometryView, head: StreamedGeometry, order: [..] const u64, shared: [..] const bool)->CookedMeshRegion
    {
        var streams = GeometryStreams{extraSets: source.extraSets, hasColors: source.hasColors, flatNormals: source.flatNormals}
        let stride  = source.extras.count / source.vertices.count
        var local:   HashTable!{u32, u32}
        var indices: Array!{u32}
        var locked:  Array!{bool}
        var result:  #returntype
        for key in order
        {
            let triangle = (key & 0xFFFF_FFFF) * 3
            for corner in 3
            {
                let vertex = primitive.indices[triangle + corner]
                let found  = local.findOrAdd(vertex)
                if not found.value
                {
                    streams.vertices.add(source.vertices[vertex])
                    streams.extras.add(source.extras[vertex * stride until (vertex + 1) * stride])
                    locked.add(shared[vertex])
                    result.bounds.add(source.vertices[vertex].position)
                    found.value = cast(u32, streams.vertices.count)
                }

                indices.add(found.value - 1)
            }
        }

        var header = head
        header.center = result.bounds.center()
        result.mesh   = MeshCook.cookLevels(header, streams, indices.toSlice(), result.bounds.radius(), locked.toSlice())
        return result
    }
}
