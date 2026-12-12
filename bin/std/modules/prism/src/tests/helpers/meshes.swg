#global if #command == Swag.CompilerCommand.Test
#global internal

using Core, Core.Math

// Builders of the meshes and documents the simplification and mesh streaming tests read.

// A unit sphere subdivided from an icosahedron `levels` times: closed, consistently oriented, each
// position held by one vertex.
func icosphere(levels: u32)->{positions: Array!{Vector3}, indices: Array!{u32}}
{
    var result: #returntype
    let t = (1 + Math.sqrt(5_f32)) / 2
    let corners: [12] Vector3 = [{-1, t, 0}, {1, t, 0}, {-1, -t, 0}, {1, -t, 0},
                                 {0, -1, t}, {0, 1, t}, {0, -1, -t}, {0, 1, -t},
                                 {t, 0, -1}, {t, 0, 1}, {-t, 0, -1}, {-t, 0, 1}]
    for corner in corners
    {
        result.positions.add(corner.normalized())
    }

    let faces: [60] u32 = [0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
                           1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
                           3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
                           4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
    result.indices.add(faces)
    for levels
    {
        var middles: HashTable!{u64, u32}
        var finer:   Array!{u32}
        for triangle in result.indices.count / 3
        {
            var mids: [3] u32
            for corner in 3
            {
                let a   = result.indices[triangle * 3 + corner]
                let b   = result.indices[triangle * 3 + (corner + 1) % 3]
                let key = (cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)
                if let found = middles.tryFind(key)
                {
                    mids[corner] = found.value
                    continue
                }

                let middle = ((result.positions[a] + result.positions[b]) * 0.5).normalized()
                mids[corner] = cast(u32, result.positions.count)
                result.positions.add(middle)
                middles.add(key, mids[corner])
            }

            let a = result.indices[triangle * 3]
            let b = result.indices[triangle * 3 + 1]
            let c = result.indices[triangle * 3 + 2]
            let split: [12] u32 = [a, mids[0], mids[2], b, mids[1], mids[0], c, mids[2], mids[1], mids[0], mids[1], mids[2]]
            finer.add(split)
        }

        result.indices = #move finer
    }

    return result
}

// Writes a glTF document of `count` unit spheres subdivided `levels` times from an icosahedron,
// each its own mesh with its own positions, normals and indices in one buffer file, placed
// `SphereSpacing` units apart along X; returns its path.
func writeSpheresDocument(files: *DocumentFiles, count: u32, levels: u32)->String
{
    let sphere = icosphere(levels)
    var floats: Array!{f32}
    for position in sphere.positions
    {
        floats.add(position.x)
        floats.add(position.y)
        floats.add(position.z)
    }

    let vertexBytes = floats.count * #sizeof(f32)
    let indexBytes  = sphere.indices.count * #sizeof(u32)
    let stride      = vertexBytes * 2 + indexBytes
    var bytes: Array!{u8}
    var nodes:     String
    var meshes:    String
    var accessors: String
    var views:     String
    for index in count
    {
        // Unit sphere: its normals are its positions.
        bytes.add(bytesOf(floats.toSlice()))
        bytes.add(bytesOf(floats.toSlice()))
        bytes.add(Swag.makeSlice(cast([*] const u8, sphere.indices.storage()), indexBytes))
        let separator = index ? ", " : ""
        let first     = index * 3
        nodes += separator
        nodes += Format.toString("{\"mesh\": %, \"translation\": [%, 0, 0]}", index, cast(f32, index) * SphereSpacing)
        meshes += separator
        meshes += Format.toString("{\"primitives\": [{\"attributes\": {\"POSITION\": %, \"NORMAL\": %}, \"indices\": %}]}", first, first + 1, first + 2)
        accessors += separator
        accessors += Format.toString("{\"bufferView\": %, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\", \"min\": [-1, -1, -1], \"max\": [1, 1, 1]}, ", first, sphere.positions.count)
        accessors += Format.toString("{\"bufferView\": %, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\"}, ", first + 1, sphere.positions.count)
        accessors += Format.toString("{\"bufferView\": %, \"componentType\": 5125, \"count\": %, \"type\": \"SCALAR\"}", first + 2, sphere.indices.count)
        let base = index * stride
        views += separator
        views += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", base, vertexBytes)
        views += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", base + vertexBytes, vertexBytes)
        views += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}", base + vertexBytes * 2, indexBytes)
    }

    discard files.write("spheres.bin", bytes.toSlice())
    var roots: String
    for index in count
    {
        roots += index ? ", " : ""
        roots += Format.toString("%", index)
    }

    let json = Format.toString("{\"asset\": {\"version\": \"2.0\"}, \"scenes\": [{\"nodes\": [%]}], \"nodes\": [%], \"meshes\": [%], \"accessors\": [%], \"bufferViews\": [%], \"buffers\": [{\"byteLength\": %, \"uri\": \"spheres.bin\"}]}",
                               roots, nodes, meshes, accessors, views, bytes.count)
    return files.write("spheres.gltf", json.toSlice())
}

// Distance between the centers of two spheres of `writeSpheresDocument`.
const SphereSpacing = 10_f32

// Returns an empty directory of its own for cooked packs, under the temporary directory.
func cookDirectory()->String
{
    let result = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-meshcook-%{X016}", Guid64.random().value))
    expect Directory.create(result, true)
    return result
}

// Draws frames of `world` seen by `camera` into `target` until `done` holds and the loader of
// the primitives reads and decodes nothing.
func drawMeshesUntil(renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, done: func(*Prism.Renderer)->bool)
{
    // The demand a frame measures is requested by the next one.
    for frame in 10000
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        let stats = renderer.meshStreamingStats().loader
        if frame >= 2 and done(renderer) and stats.queued == 0 and stats.reading == 0 and stats.waiting == 0 and stats.decoding == 0
        {
            return
        }

        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }

    Swag.require(false, "the streamed primitives did not settle")
}
