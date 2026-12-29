#global internal

using Core, Core.Math

// Builders of the files and scenes the image streaming tests read.

// Waits for an asset stream loader to become idle, failing if it does not settle.
func waitForStreamLoader(loader: *Prism.Streaming.Loader)
{
    Threading.waitUntil("the streaming loader is idle", func|loader|()->bool
    {
        discard Swag.drainWork()
        return loader.isIdle()
    })
}

// Distance between the centers of two squares of `texturedSquares`: far enough that a camera
// framing one does not see the next.
const SquareSpacing = 100_f32

// Side of level zero of the written texture, and its levels: 256 down to 1.
const LevelsFileSide   = 256_u32
const LevelsFileLevels = 9_u32

// Returns the color every texel of level `level` of a written texture holds; `tint` tells the
// textures of one scene apart.
func levelColor(level: u32, tint: u32 = 0)->[4] u8 => [cast(u8, 20 + level * 26), cast(u8, 230 - level * 24), cast(u8, (level * 97 + tint * 41) % 256), 255]

// Appends `value` to `bytes`, least significant byte first.
func appendLittle(bytes: *Array!{u8}, value: u64, size: u32)
{
    for index in size
    {
        bytes.add(cast(u8, (value >> (index * 8)) & 0xFF))
    }
}

// Writes a KTX2 file of RGBA8 texels, `LevelsFileSide` texels wide with `LevelsFileLevels` levels,
// each level of one color, stored smallest first as KTX2 writers store them, and returns its
// path. Its data format descriptor is the one Pixel writes for an RGBA8 image. Its colors are
// those of `levelColor` with `tint`.
func writeLevelsFile(tint: u32 = 0)->String
{
    let single  = Pixel.Image.create(1, 1, .RGBA8)
    let encoded = expect single.encode("single.ktx2")
    let path    = Path.combine(Env.getSpecialDirectory(Env.SpecialDirectory.Temp).toString(), Format.toString("swag_prism_streaming_%.ktx2", Guid64.random().toString()))
    discard expect File.writeAllBytes(path.toString(), encoded)
    let original  = expect File.readAllBytes(path.toString())
    let raw       = unwrap original.buffer
    let header    = cast([*] const u32, raw)
    let dfdOffset = header[12]
    let dfdLength = header[13]

    var bytes: Array!{u8}
    bytes.add(Swag.makeSlice(cast([*] const u8, raw), 12))
    appendLittle(ref bytes, header[3], 4)
    appendLittle(ref bytes, header[4], 4)
    appendLittle(ref bytes, LevelsFileSide, 4)
    appendLittle(ref bytes, LevelsFileSide, 4)
    appendLittle(ref bytes, 0, 4)
    appendLittle(ref bytes, 0, 4)
    appendLittle(ref bytes, 1, 4)
    appendLittle(ref bytes, LevelsFileLevels, 4)
    appendLittle(ref bytes, 0, 4)
    let newDfdOffset = 80 + LevelsFileLevels * 24
    appendLittle(ref bytes, newDfdOffset, 4)
    appendLittle(ref bytes, dfdLength, 4)
    appendLittle(ref bytes, 0, 4)
    appendLittle(ref bytes, 0, 4)
    appendLittle(ref bytes, 0, 8)
    appendLittle(ref bytes, 0, 8)

    // Levels follow the descriptor, smallest first.
    var offsets: [LevelsFileLevels] u64
    var offset = (cast(u64, newDfdOffset + dfdLength) + 3) & ~3_u64
    for index in LevelsFileLevels
    {
        let level = LevelsFileLevels - 1 - index
        let side  = cast(u64, LevelsFileSide >> level)
        offsets[level] = offset
        offset         += side * side * 4
    }

    for level in LevelsFileLevels
    {
        let side = cast(u64, LevelsFileSide >> level)
        appendLittle(ref bytes, offsets[level], 8)
        appendLittle(ref bytes, side * side * 4, 8)
        appendLittle(ref bytes, side * side * 4, 8)
    }

    bytes.add(Swag.makeSlice(cast([*] const u8, raw) + dfdOffset, dfdLength))
    while bytes.count < offsets[LevelsFileLevels - 1]
    {
        bytes.add(0)
    }

    for index in LevelsFileLevels
    {
        let level = LevelsFileLevels - 1 - index
        let side  = LevelsFileSide >> level
        let color = levelColor(level, tint)
        for _ in side * side
        {
            bytes.add(color)
        }
    }

    discard expect File.writeAllBytes(path.toString(), bytes.toSlice())
    return path
}

// Builds a scene of one unlit square facing +Z, two units wide, whose base color reads image
// zero through `sampler`.
func texturedSquare(sampler: Prism.Sampler)->Prism.Scene => texturedSquares(1, sampler)

// Selects UV0 by default and UV1, UV2 or UV3 through the three variants. Their chart scales
// relative to UV0 are sixteen, one and four.
func textureDemandSquare(sampler: Prism.Sampler = {})->Prism.Scene
{
    var scene = texturedSquare(sampler)
    scene.variants.add(["UV1", "UV2", "UV3"])
    let primitive = ref scene.meshes[0].primitives[0]
    for repeats, variant in [16_f32, 1, 4]
    {
        var coordinates: Array!{Vector2}
        for uv in primitive.texCoords()
        {
            coordinates.add(uv * repeats)
        }

        primitive.texCoordSets.add(#move coordinates)
        let material = cast(u32, variant + 1)
        // A copy: the array may move while it grows, and its own element would move with it.
        let first = scene.materials[0]
        scene.materials.add(first)
        scene.materials[material].setTexture(.BaseColor, {texture: 0, texCoord: material})
        primitive.variants.add({cast(u32, variant), material})
    }

    return scene
}

// Builds a scene of `count` unlit squares facing +Z, two units wide, square `i` centered at
// `i * SquareSpacing` along X, whose base color reads image `i` through `sampler`. The images
// are left to the caller.
func texturedSquares(count: u32, sampler: Prism.Sampler)->Prism.Scene
{
    var result: #returntype
    result.samplers.add(sampler)
    for square in count
    {
        var primitive: Prism.Primitive
        let corners:   [4] Vector3 = [{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]
        primitive.positions.add(corners)
        for _ in 4
        {
            primitive.normals.add({0, 0, 1})
        }

        let upright:     [4] Vector2 = [{0, 1}, {1, 1}, {1, 0}, {0, 0}]
        var coordinates: Array!{Vector2}
        coordinates.add(upright)
        primitive.texCoordSets.add(#move coordinates)
        let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
        primitive.indices.add(indices)
        primitive.material = square

        var mesh: Prism.Mesh
        mesh.primitives.add(#move primitive)
        result.meshes.add(#move mesh)
        var material = Prism.Material{unlit: true}
        material.setTexture(.BaseColor, {texture: square})
        result.materials.add(material)
        result.textures.add(Prism.Texture{image: square, sampler: 0})
        result.nodes.add(Prism.Node{translation: {cast(f32, square) * SquareSpacing, 0, 0}, mesh: square})
        result.roots.add(square)
    }

    return result
}

// Returns the bounds of square `square` of a scene of `texturedSquares`.
func squareBounds(square: u32)->Prism.Bounds
{
    var result: #returntype
    let center = Vector3{cast(f32, square) * SquareSpacing, 0, 0}
    result.add(center - Vector3{1, 1, 0})
    result.add(center + Vector3{1, 1, 0})
    return result
}

// Adds image file `path` to `scene` as its next image, to stream.
func addImageFile(scene: *Prism.Scene, path: String)
{
    let info = expect File.info(path.toString())
    scene.images.add(Pixel.Image{})
    scene.imageFiles.add(Prism.ImageFile{path, 0, info.size})
}

// Writes a one-mesh world pack with an embedded, single-level sampled image.
func writeWorldPack(files: *DocumentFiles, name: string, side: u32, tint: u8, minimumJsonBytes = 0_u64, cells: [..] const WorldPack.Cell = [])->String
{
    var image = Pixel.Image.create(side, side, .RGBA8)
    image.fill(Pixel.Color.fromRgb(tint, 90, 180))
    var ktx = expect image.encode("cell.ktx2")
    ktx.makeLinear()
    let encoded = unwrap ktx.toSlice()

    let positions: [12] f32 = [-1, -1, 0, 1, -1, 0, 1, 1, 0, -1, 1, 0]
    let texCoords: [8] f32  = [0, 1, 1, 1, 1, 0, 0, 0]
    let indices:   [6] u32  = [0, 1, 2, 0, 2, 3]
    var binary:    Array!{u8}
    binary.add(Swag.makeSlice(cast([*] const u8, ref positions[0]), #sizeof(positions)))
    binary.add(Swag.makeSlice(cast([*] const u8, ref texCoords[0]), #sizeof(texCoords)))
    binary.add(Swag.makeSlice(cast([*] const u8, ref indices[0]), #sizeof(indices)))
    let imageOffset = binary.count
    binary.add(encoded)
    while binary.count % 4
    {
        binary.add(0)
    }

    let json      = Format.toString(#raw """

        {"asset":{"version":"2.0"},"buffers":[{"byteLength":%}],
        "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":48},
        {"buffer":0,"byteOffset":48,"byteLength":32},
        {"buffer":0,"byteOffset":80,"byteLength":24},
        {"buffer":0,"byteOffset":%,"byteLength":%}],
        "accessors":[{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","min":[-1,-1,0],"max":[1,1,0]},
        {"bufferView":1,"componentType":5126,"count":4,"type":"VEC2"},
        {"bufferView":2,"componentType":5125,"count":6,"type":"SCALAR"}],
        "images":[{"bufferView":3,"mimeType":"image/ktx2"}],"textures":[{"source":0}],
        "materials":[{"extensions":{"KHR_materials_unlit":{}},"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}],
        "meshes":[{"primitives":[{"attributes":{"POSITION":0,"TEXCOORD_0":1},"indices":2,"material":0}]}]}

        """, binary.count, imageOffset, encoded.count)
    let glb = binaryGlb(json, binary.toSlice(), minimumJsonBytes)
    let path = Path.combine(files.directory, name)
    expect Prism.WorldPack.write(path.toString(), glb.toSlice(), cells)
    return path
}

// Wraps glTF metadata and an aligned buffer in a self-contained GLB fixture.
func binaryGlb(json: string, binary: [..] const u8, minimumJsonBytes = 0_u64)->Array!{u8}
{
    let jsonBytes = (Math.max(json.count, minimumJsonBytes) + 3) & ~3_u64
    var glb: Array!{u8}
    appendLittle(ref glb, 0x4654_6C67, 4)
    appendLittle(ref glb, 2, 4)
    appendLittle(ref glb, 28 + jsonBytes + binary.count, 4)
    appendLittle(ref glb, jsonBytes, 4)
    appendLittle(ref glb, 0x4E4F_534A, 4)
    glb.add(json)
    for _ in jsonBytes - json.count
    {
        glb.add(' ')
    }

    appendLittle(ref glb, binary.count, 4)
    appendLittle(ref glb, 0x004E_4942, 4)
    glb.add(binary)
    return glb
}

// Returns the state of image `image` the renderer streams.
func streamed(renderer: *Prism.Renderer, image: u32)->*StreamedImage
{
    let streaming = unwrap renderer.imageStreaming
    streaming.planner?.work.wait()
    return ref streaming.images[image]
}

// What a wait of [[drawViewUntil]] holds between its frames.
struct DrawnView
{
    renderer:          *Prism.Renderer
    world:             *const Prism.RenderWorld
    camera:            Prism.OrbitCamera
    target:            Prism.TargetHandle
    budget:            u64
    done:              func(*Prism.Renderer)->bool
    expectedMeshBytes: maybe *const u64
    waitForLoader:     bool
    idle:              u32
}

impl DrawnView
{
    // Draws one frame and returns whether the wait is over.
    mtd step()->bool
    {
        expect .renderer.render(.world, .camera, .target, {0, 0, 0, 1})
        Swag.require(.renderer.imageStreamingStats().resident <= .budget, "the streamed images exceed their memory budget")
        var reached = .done(.renderer)
        if let expectedBytes = .expectedMeshBytes
        {
            reached = reached and .renderer.meshStreamingStats().residentBytes == deref expectedBytes
        }

        if not .waitForLoader
        {
            return reached
        }

        .idle = reached and .renderer.isStreamingSettled() ? .idle + 1 : 0
        return .idle >= .renderer.frames.count() + 2
    }
}

// Draws frames of `world` seen by `camera` into `target` until `done` and the optional mesh byte
// count hold, requiring after each frame that the streamed images hold at most `budget` bytes.
// The streaming also settles by default; `waitForLoader` may be false when only residency matters.
func drawViewUntil(renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, budget: u64, done: func(*Prism.Renderer)->bool, expectedMeshBytes: maybe *const u64 = null, waitForLoader: bool = true)
{
    var view = DrawnView{renderer: renderer, world: world, camera: camera, target: target, budget: budget, done: done, expectedMeshBytes: expectedMeshBytes, waitForLoader: waitForLoader}
    Threading.waitUntil("the requested streaming state settles", func|view = ref view|()->bool => view.step())
}
