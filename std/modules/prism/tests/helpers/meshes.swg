#global internal

using Core, Core.Math

// Builders of the meshes, scenes and documents the simplification, mesh streaming and traced
// lighting tests read.

// A unit sphere subdivided from an icosahedron `levels` times: closed, consistently oriented, each
// position held by one vertex.
func icosphere(levels: u32)->struct {positions: Array!{Vector3}, indices: Array!{u32}}
{
    var result:  #returntype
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
    for _ in levels
    {
        var middles: HashTable!{u64, u32}
        var finer:   Array!{u32}
        for triangle in result.indices.count / 3
        {
            var mids: [3] u32
            for corner in 3_u32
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
    var bytes:     Array!{u8}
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
        nodes     += separator
        nodes     += Format.toString("{\"mesh\": %, \"translation\": [%, 0, 0]}", index, cast(f32, index) * SphereSpacing)
        meshes    += separator
        meshes    += Format.toString("{\"primitives\": [{\"attributes\": {\"POSITION\": %, \"NORMAL\": %}, \"indices\": %}]}", first, first + 1, first + 2)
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
                               roots,
                               nodes,
                               meshes,
                               accessors,
                               views,
                               bytes.count)
    return files.write("spheres.gltf", json.toSlice())
}

// Writes a glTF document of one square of 2 by 2 units in the XZ plane, cut into `cells` by
// `cells` squares, its height rippled by waves of `height` units, with its normals, in one buffer
// file; returns its path. Its levels of detail flatten the waves, so a coarse level lies above
// the valleys of the finest one. A nonzero `triangles` keeps that many of its first triangles.
// Its mesh lists the square as `primitives` primitives, each streamed on its own.
func writeWavesDocument(files: *DocumentFiles, cells: u32, height: f32, triangles: u32 = 0, primitives: u32 = 1, embedded = false)->String
{
    const Frequency = 6_f32
    let side = cells + 1
    var positions: Array!{f32}
    var normals:   Array!{f32}
    for row in side
    {
        for column in side
        {
            let x = cast(f32, column) * 2 / cells - 1
            let z = cast(f32, row) * 2 / cells - 1
            let y = height * Math.sin(Frequency * x) * Math.sin(Frequency * z)

            // The normal of y = f(x, z) is (-df/dx, 1, -df/dz), normalized.
            let dx     = height * Frequency * Math.cos(Frequency * x) * Math.sin(Frequency * z)
            let dz     = height * Frequency * Math.sin(Frequency * x) * Math.cos(Frequency * z)
            let normal = Vector3{-dx, 1, -dz}.normalized()
            positions.add([x, y, z])
            normals.add([normal.x, normal.y, normal.z])
        }
    }

    // Counter-clockwise seen from above.
    var indices: Array!{u32}
    for row in cells
    {
        for column in cells
        {
            let a = row * side + column
            indices.add([a, a + side, a + 1, a + 1, a + side, a + side + 1])
        }
    }

    if triangles
    {
        indices.resize(cast(u64, triangles) * 3)
    }

    let vertexBytes = positions.count * #sizeof(f32)
    let indexBytes  = indices.count * #sizeof(u32)
    var bytes: Array!{u8}
    bytes.add(bytesOf(positions.toSlice()))
    bytes.add(bytesOf(normals.toSlice()))
    bytes.add(Swag.makeSlice(cast([*] const u8, indices.storage()), indexBytes))

    let count = side * side
    var json  = String.from("{\"asset\": {\"version\": \"2.0\"}, \"scenes\": [{\"nodes\": [0]}], \"nodes\": [{\"mesh\": 0}], ")
    json += "\"meshes\": [{\"primitives\": ["
    for primitive in primitives
    {
        json += primitive ? ", " : ""
        json += "{\"attributes\": {\"POSITION\": 0, \"NORMAL\": 1}, \"indices\": 2}"
    }

    json += "]}], "
    json += Format.toString("\"accessors\": [{\"bufferView\": 0, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\", \"min\": [-1, %, -1], \"max\": [1, %, 1]}, ", count, -height, height)
    json += Format.toString("{\"bufferView\": 1, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\"}, ", count)
    json += Format.toString("{\"bufferView\": 2, \"componentType\": 5125, \"count\": %, \"type\": \"SCALAR\"}], ", indices.count)
    json += Format.toString("\"bufferViews\": [{\"buffer\": 0, \"byteOffset\": 0, \"byteLength\": %}, ", vertexBytes)
    json += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", vertexBytes, vertexBytes)
    json += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}], ", vertexBytes * 2, indexBytes)
    if embedded
    {
        json += Format.toString("\"buffers\": [{\"byteLength\": %}]}", bytes.count)
        let glb = binaryGlb(json, bytes.toSlice())
        return files.write("waves.glb", glb.toSlice())
    }

    discard files.write("waves.bin", bytes.toSlice())
    json += Format.toString("\"buffers\": [{\"byteLength\": %, \"uri\": \"waves.bin\"}]}", bytes.count)
    return files.write("waves.gltf", json.toSlice())
}

// Returns a checker of `side` by `side` texels whose cells of `cell` texels alternate an opaque
// and a clear texel. Each level of detail averages blocks of whole texels, so that down to cells
// of one texel its alpha crosses one half on the same lines in every level, and between two of
// them: a masked pixel is covered the same whichever level of detail its lookup takes.
func checkerAlpha(side, cell: u32)->Pixel.Image
{
    var result = Pixel.Image.create(side, side, .RGBA8)
    let texels = cast([*] u8, result.pixels.storage())
    for y in side
    {
        for x in side
        {
            let texel  = (y * side + x) * 4
            let opaque = (x / cell + y / cell) % 2 == 0
            texels[texel]     = 230
            texels[texel + 1] = opaque ? 200 : 60
            texels[texel + 2] = 110
            texels[texel + 3] = opaque ? 255 : 0
        }
    }

    return result
}

// Writes a glTF document of the square of `writeWavesDocument`, `cells` by `cells` squares rippled
// by waves of `height` units, whose first coordinates span the checker of `checkerAlpha` once,
// with one double-sided material that masks its alpha at one half,
// filtered through linear texels and mipmaps when `filtered` is set and through the nearest
// texel otherwise, in one buffer file and one image file; returns its path.
func writeMaskedWavesDocument(files: *DocumentFiles, cells: u32, height: f32, filtered: bool)->String
{
    const Frequency = 6_f32
    let side = cells + 1
    var positions:   Array!{f32}
    var normals:     Array!{f32}
    var coordinates: Array!{f32}
    for row in side
    {
        for column in side
        {
            let x = cast(f32, column) * 2 / cells - 1
            let z = cast(f32, row) * 2 / cells - 1
            let y = height * Math.sin(Frequency * x) * Math.sin(Frequency * z)

            // The normal of y = f(x, z) is (-df/dx, 1, -df/dz), normalized.
            let dx     = height * Frequency * Math.cos(Frequency * x) * Math.sin(Frequency * z)
            let dz     = height * Frequency * Math.sin(Frequency * x) * Math.cos(Frequency * z)
            let normal = Vector3{-dx, 1, -dz}.normalized()
            positions.add([x, y, z])
            normals.add([normal.x, normal.y, normal.z])
            coordinates.add([(x + 1) * 0.5, (z + 1) * 0.5])
        }
    }

    // Counter-clockwise seen from above.
    var indices: Array!{u32}
    for row in cells
    {
        for column in cells
        {
            let a = row * side + column
            indices.add([a, a + side, a + 1, a + 1, a + side, a + side + 1])
        }
    }

    let vertexBytes     = positions.count * #sizeof(f32)
    let coordinateBytes = coordinates.count * #sizeof(f32)
    let indexBytes      = indices.count * #sizeof(u32)
    var bytes: Array!{u8}
    bytes.add(bytesOf(positions.toSlice()))
    bytes.add(bytesOf(normals.toSlice()))
    bytes.add(bytesOf(coordinates.toSlice()))
    bytes.add(Swag.makeSlice(cast([*] const u8, indices.storage()), indexBytes))
    discard files.write("maskedwaves.bin", bytes.toSlice())

    let image = Path.combine(files.directory, "maskedwaves.png")
    expect checkerAlpha(128, 16).save(image.toString())
    files.names.add("maskedwaves.png")

    // Nearest is 9728, linear 9729 and linear between linear mipmaps 9987.
    let magFilter = filtered ? 9729 : 9728
    let minFilter = filtered ? 9987 : 9728
    let count     = side * side
    var json      = String.from("{\"asset\": {\"version\": \"2.0\"}, \"scenes\": [{\"nodes\": [0]}], \"nodes\": [{\"mesh\": 0}], ")
    json += "\"meshes\": [{\"primitives\": [{\"attributes\": {\"POSITION\": 0, \"NORMAL\": 1, \"TEXCOORD_0\": 2}, \"indices\": 3, \"material\": 0}]}], "
    json += "\"materials\": [{\"pbrMetallicRoughness\": {\"baseColorTexture\": {\"index\": 0}, \"metallicFactor\": 0, \"roughnessFactor\": 0.7}, \"alphaMode\": \"MASK\", \"alphaCutoff\": 0.5, \"doubleSided\": true}], "
    json += Format.toString("\"samplers\": [{\"magFilter\": %, \"minFilter\": %}], \"textures\": [{\"source\": 0, \"sampler\": 0}], \"images\": [{\"uri\": \"maskedwaves.png\"}], ", magFilter, minFilter)
    json += Format.toString("\"accessors\": [{\"bufferView\": 0, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\", \"min\": [-1, %, -1], \"max\": [1, %, 1]}, ", count, -height, height)
    json += Format.toString("{\"bufferView\": 1, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\"}, ", count)
    json += Format.toString("{\"bufferView\": 2, \"componentType\": 5126, \"count\": %, \"type\": \"VEC2\"}, ", count)
    json += Format.toString("{\"bufferView\": 3, \"componentType\": 5125, \"count\": %, \"type\": \"SCALAR\"}], ", indices.count)
    json += Format.toString("\"bufferViews\": [{\"buffer\": 0, \"byteOffset\": 0, \"byteLength\": %}, ", vertexBytes)
    json += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", vertexBytes, vertexBytes)
    json += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", vertexBytes * 2, coordinateBytes)
    json += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}], ", vertexBytes * 2 + coordinateBytes, indexBytes)
    json += Format.toString("\"buffers\": [{\"byteLength\": %, \"uri\": \"maskedwaves.bin\"}]}", bytes.count)
    return files.write("maskedwaves.gltf", json.toSlice())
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

// What a wait for a streamed view holds between its frames.
struct StreamedView
{
    renderer: *Prism.Renderer
    world:    *const Prism.RenderWorld
    camera:   Prism.OrbitCamera
    target:   Prism.TargetHandle
    done:     func(*Prism.Renderer)->bool
    idle:     u32     // Consecutive frames that found the streaming settled and `done`.
}

impl StreamedView
{
    // Draws one frame, and reports whether `done` held and the streaming stayed settled over
    // enough frames for what a frame measured to come back and ask for more: an empty loader alone
    // does not mean that nothing is missing, above all for a primitive that has just read its
    // cluster hierarchy, and for the clusters a cut on the GPU asks for with its frame slot.
    mtd step()->bool
    {
        expect .renderer.render(.world, .camera, .target, {0, 0, 0, 1})
        .idle = .done(.renderer) and .renderer.isStreamingSettled() ? .idle + 1 : 0
        return .idle >= .renderer.frames.count() + 2
    }

    // Draws until [[StreamedView.step]] holds.
    mtd settle()
    {
        .idle = 0
        let view = me
        Threading.waitUntil("the streamed view settles", func|view|()->bool => view.step())
    }

    // Draws until two settled runs of frames in a row load and release no cluster: the demand of a
    // cut on the GPU comes back a few frames late, and may ask for more after a settled run.
    mtd settleClusters()
    {
        let view = me
        Threading.waitUntil("a settled run of frames loads and releases no cluster", func|view|()->bool
        {
            view.settle()
            let before = view.renderer.meshStreamingStats()
            view.settle()
            let after = view.renderer.meshStreamingStats()
            return after.loadedRegions == before.loadedRegions and after.releasedRegions == before.releasedRegions
        })
    }
}

// Draws frames of `world` seen by `camera` into `target` until `done` holds and the streaming
// stays settled.
func drawMeshesUntil(renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, done: func(*Prism.Renderer)->bool)
{
    var view = StreamedView{renderer: renderer, world: world, camera: camera, target: target, done: done}
    view.settle()
}

// Wait for the finest representation of one mesh at zero allowed error.
// A paged primitive draws the leaves directly without assembling every classic level.
func finestMeshReady(renderer: *Prism.Renderer)->bool
{
    let stats = renderer.meshStreamingStats()
    let mesh = ref (unwrap renderer.meshStreaming).meshes[0]
    if mesh.cuts and not mesh.packless
    {
        return stats.drawnRegions > 0 and stats.drawnTriangles == mesh.levels[0].indexCount / 3
    }

    return stats.levels > 0 and stats.residentLevels == stats.levels
}

// Draws as [[drawMeshesUntil]], until settled runs of frames load and release no cluster either.
func drawClustersUntil(renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, done: func(*Prism.Renderer)->bool)
{
    var view = StreamedView{renderer: renderer, world: world, camera: camera, target: target, done: done}
    view.settleClusters()
}

// One flat face of `writeFacesDocument`: a rectangle centered on `center`, spanning `u` and `v`
// from it both ways, facing along `v` cross `u`, of material `material`.
struct DocumentFace
{
    center:   Vector3
    u:        Vector3
    v:        Vector3
    material: u32
}

// Writes a glTF document of one mesh whose primitives are `faces`, each cut into `cells` by
// `cells` squares with its normals, in one buffer file, and whose materials are `materials`, the
// JSON objects of its `materials` array; returns its path. A flat face of many triangles cooks
// into levels of detail of no error.
func writeFacesDocument(files: *DocumentFiles, faces: [..] const DocumentFace, cells: u32, materials: [..] const string)->String
{
    let side = cells + 1
    var bytes:      Array!{u8}
    var primitives: String
    var accessors:  String
    var views:      String
    for face, index in faces
    {
        let normal = face.v.cross(face.u).normalized()
        var positions: Array!{f32}
        var normals:   Array!{f32}
        var box:       Bounds
        for j in side
        {
            for i in side
            {
                let s        = cast(f32, i) * 2 / cells - 1
                let t        = cast(f32, j) * 2 / cells - 1
                let position = face.center + face.u * s + face.v * t
                positions.add([position.x, position.y, position.z])
                normals.add([normal.x, normal.y, normal.z])
                box.add(position)
            }
        }

        // The winding of `giQuad`: counter-clockwise seen from the side the normal faces.
        var indices: Array!{u32}
        for j in cells
        {
            for i in cells
            {
                let a = j * side + i
                indices.add([a, a + side + 1, a + 1, a, a + side, a + side + 1])
            }
        }

        let first = cast(u32, index) * 3
        let base  = bytes.count
        bytes.add(bytesOf(positions.toSlice()))
        bytes.add(bytesOf(normals.toSlice()))
        bytes.add(Swag.makeSlice(cast([*] const u8, indices.storage()), indices.count * #sizeof(u32)))
        let vertexBytes = positions.count * #sizeof(f32)
        let separator   = index ? ", " : ""
        primitives += separator
        primitives += Format.toString("{\"attributes\": {\"POSITION\": %, \"NORMAL\": %}, \"indices\": %, \"material\": %}", first, first + 1, first + 2, face.material)
        accessors  += separator
        accessors  += Format.toString("{\"bufferView\": %, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\", \"min\": [%, %, %], \"max\": [%, %, %]}, ",
                                      first,
                                      side * side,
                                      box.min.x,
                                      box.min.y,
                                      box.min.z,
                                      box.max.x,
                                      box.max.y,
                                      box.max.z)
        accessors += Format.toString("{\"bufferView\": %, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\"}, ", first + 1, side * side)
        accessors += Format.toString("{\"bufferView\": %, \"componentType\": 5125, \"count\": %, \"type\": \"SCALAR\"}", first + 2, indices.count)
        views     += separator
        views     += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", base, vertexBytes)
        views     += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", base + vertexBytes, vertexBytes)
        views     += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}", base + vertexBytes * 2, indices.count * #sizeof(u32))
    }

    var listed: String
    for material, index in materials
    {
        listed += index ? ", " : ""
        listed += material
    }

    discard files.write("faces.bin", bytes.toSlice())
    let json = Format.toString("{\"asset\": {\"version\": \"2.0\"}, \"extensionsUsed\": [\"KHR_materials_emissive_strength\"], \"scenes\": [{\"nodes\": [0]}], \"nodes\": [{\"mesh\": 0}], \"meshes\": [{\"primitives\": [%]}], \"materials\": [%], \"accessors\": [%], \"bufferViews\": [%], \"buffers\": [{\"byteLength\": %, \"uri\": \"faces.bin\"}]}",
                               primitives,
                               listed,
                               accessors,
                               views,
                               bytes.count)
    return files.write("faces.gltf", json.toSlice())
}

// Adds a mesh of one axis-aligned box from `low` to `high`, with flat normals and the first
// material, and a node placing it.
func addBoxNode(scene: *Prism.Scene, low, high: Vector3)
{
    var primitive: Prism.Primitive
    let normals:   [6] Vector3 = [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}]
    for normal in normals
    {
        // Two axes across the face, ordered so that their cross product is the normal.
        var u = Vector3{normal.y + normal.z, 0, normal.x}
        if normal.y != 0
        {
            u = {0, 0, normal.y}
        }

        let v      = normal.cross(u)
        let center = (low + high) * 0.5
        let half   = (high - low) * 0.5
        let first  = cast(u32, primitive.positions.count)
        for corner in 4
        {
            let su: f32 = (corner == 1 or corner == 2) ? 1 : -1
            let sv: f32 = corner >= 2 ? 1 : -1
            let p       = normal + u * su + v * sv
            primitive.positions.add(center + Vector3{p.x * half.x, p.y * half.y, p.z * half.z})
            primitive.normals.add(normal)
        }

        let indices: [6] u32 = [first, first + 1, first + 2, first, first + 2, first + 3]
        primitive.indices.add(indices)
    }

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: cast(u32, scene.meshes.count - 1)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// Returns a turned piece, closed and consistently oriented, with smooth normals and one texture
// coordinate set that wraps around its axis, so that its seam holds two vertices per position:
// a base, a stem, a collar and a head, finely grooved, `segments` around the Y axis. Every system
// gets the same bits: the sines are rounded from double precision, because the C libraries round
// some of the single precision ones apart and one such bit changes which edges a cook collapses.
func lathePrimitive(segments: u32)->Primitive
{
    // Radius and height of the profile, from the bottom pole to the top one.
    let corners: [16] Vector2 = [{0, 0}, {0.95, 0}, {1.0, 0.05}, {1.0, 0.12}, {0.9, 0.18}, {0.55, 0.3}, {0.38, 0.6}, {0.3, 1.0},
                                 {0.28, 1.3}, {0.5, 1.38}, {0.5, 1.45}, {0.3, 1.5}, {0.42, 1.7}, {0.5, 1.95}, {0.38, 2.25}, {0, 2.4}]
    const Steps = 6_u32
    var profile: Array!{Vector2}
    for corner in corners.count - 1
    {
        for step in Steps
        {
            let along = cast(f32, step) / cast(f32, Steps)
            var point = corners[corner] * (1 - along) + corners[corner + 1] * along
            point.x *= 1 + 0.02 * cast(f32, Math.sin(cast(f64, 40 * point.y)))
            profile.add(point)
        }
    }

    profile.add(corners[corners.count - 1])

    var result: Primitive
    var uvs:    Array!{Vector2}
    for point in profile
    {
        for segment in segments + 1
        {
            let along = cast(f32, segment) / cast(f32, segments)
            let angle = cast(f64, along * Math.ConstF32.TwoPi)
            result.positions.add({point.x * cast(f32, Math.cos(angle)), point.y, point.x * cast(f32, Math.sin(angle))})
            uvs.add({along, point.y / 2.4})
        }
    }

    let columns = segments + 1
    for ring in profile.count - 1
    {
        for segment in segments
        {
            let a = cast(u32, ring * columns + segment)
            let b = a + 1
            let c = a + columns
            let d = c + 1
            if ring != 0
            {
                result.indices.add([a, c, b])
            }

            if ring != profile.count - 2
            {
                result.indices.add([b, c, d])
            }
        }
    }

    result.normals.resize(result.positions.count)
    for triangle in result.indices.count / 3
    {
        let a      = result.indices[triangle * 3]
        let b      = result.indices[triangle * 3 + 1]
        let c      = result.indices[triangle * 3 + 2]
        let normal = (result.positions[b] - result.positions[a]).cross(result.positions[c] - result.positions[a])
        result.normals[a] += normal
        result.normals[b] += normal
        result.normals[c] += normal
    }

    for index in result.normals.count
    {
        result.normals[index] = result.normals[index].normalizedOrZero()
    }

    result.texCoordSets.add(#move uvs)
    return result
}

// Units apart along X of the pieces of `writeTurnedDocument`.
const TurnedSpacing = 2.6_f32

// Writes a glTF document of `count` turned pieces ([[lathePrimitive]] of `segments` around their
// axis), each its own mesh with its positions, normals and indices in one buffer file, placed
// `TurnedSpacing` units apart along X; returns its path. A piece of a few thousand triangles
// cooks to levels from its full detail down to a few tens of triangles.
func writeTurnedDocument(files: *DocumentFiles, count, segments: u32)->String
{
    let piece = lathePrimitive(segments)
    var positions, normals: Array!{f32}
    var low   = Vector3{Swag.F32.Max, Swag.F32.Max, Swag.F32.Max}
    var high  = Vector3{-Swag.F32.Max, -Swag.F32.Max, -Swag.F32.Max}
    for point, index in piece.positions
    {
        positions.add(point.x)
        positions.add(point.y)
        positions.add(point.z)
        normals.add(piece.normals[index].x)
        normals.add(piece.normals[index].y)
        normals.add(piece.normals[index].z)
        low  = Vector3{Math.min(low.x, point.x), Math.min(low.y, point.y), Math.min(low.z, point.z)}
        high = Vector3{Math.max(high.x, point.x), Math.max(high.y, point.y), Math.max(high.z, point.z)}
    }

    let vertexBytes = positions.count * #sizeof(f32)
    let indexBytes  = piece.indices.count * #sizeof(u32)
    let stride      = vertexBytes * 2 + indexBytes
    var bytes:     Array!{u8}
    var nodes:     String
    var meshes:    String
    var accessors: String
    var views:     String
    var roots:     String
    for index in count
    {
        bytes.add(bytesOf(positions.toSlice()))
        bytes.add(bytesOf(normals.toSlice()))
        bytes.add(Swag.makeSlice(cast([*] const u8, piece.indices.storage()), indexBytes))
        let separator = index ? ", " : ""
        let first     = index * 3
        nodes     += separator
        nodes     += Format.toString("{\"mesh\": %, \"translation\": [%, 0, 0]}", index, cast(f32, index) * TurnedSpacing)
        meshes    += separator
        meshes    += Format.toString("{\"primitives\": [{\"attributes\": {\"POSITION\": %, \"NORMAL\": %}, \"indices\": %}]}", first, first + 1, first + 2)
        roots     += separator
        roots     += Format.toString("%", index)
        accessors += separator
        accessors += Format.toString("{\"bufferView\": %, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\", \"min\": [%, %, %], \"max\": [%, %, %]}, ",
                                     first,
                                     piece.positions.count,
                                     low.x,
                                     low.y,
                                     low.z,
                                     high.x,
                                     high.y,
                                     high.z)
        accessors += Format.toString("{\"bufferView\": %, \"componentType\": 5126, \"count\": %, \"type\": \"VEC3\"}, ", first + 1, piece.positions.count)
        accessors += Format.toString("{\"bufferView\": %, \"componentType\": 5125, \"count\": %, \"type\": \"SCALAR\"}", first + 2, piece.indices.count)
        let base = index * stride
        views += separator
        views += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", base, vertexBytes)
        views += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}, ", base + vertexBytes, vertexBytes)
        views += Format.toString("{\"buffer\": 0, \"byteOffset\": %, \"byteLength\": %}", base + vertexBytes * 2, indexBytes)
    }

    discard files.write("turned.bin", bytes.toSlice())
    let json = Format.toString("{\"asset\": {\"version\": \"2.0\"}, \"scenes\": [{\"nodes\": [%]}], \"nodes\": [%], \"meshes\": [%], \"accessors\": [%], \"bufferViews\": [%], \"buffers\": [{\"byteLength\": %, \"uri\": \"turned.bin\"}]}",
                               roots,
                               nodes,
                               meshes,
                               accessors,
                               views,
                               bytes.count)
    return files.write("turned.gltf", json.toSlice())
}
