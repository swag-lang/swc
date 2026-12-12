#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Side of level zero of the written texture, and its levels: 256 down to 1.
const StreamedSide   = 256_u32
const StreamedLevels = 9_u32

// Returns the color every texel of level `level` of the written texture holds.
func levelColor(level: u32)->[4] u8 => [cast(u8, 20 + level * 26), cast(u8, 230 - level * 24), cast(u8, (level * 97) % 256), 255]

// Appends `value` to `bytes`, least significant byte first.
func appendLittle(bytes: *Array!{u8}, value: u64, size: u32)
{
    for index in size
    {
        bytes.add(cast(u8, (value >> (index * 8)) & 0xFF))
    }
}

// Writes a KTX2 file of RGBA8 texels, `StreamedSide` texels wide with `StreamedLevels` levels,
// each level of one color, stored smallest first as KTX2 writers store them, and returns its
// path. Its data format descriptor is the one Pixel writes for an RGBA8 image.
func writeLevelsFile()->String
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
    appendLittle(ref bytes, StreamedSide, 4)
    appendLittle(ref bytes, StreamedSide, 4)
    appendLittle(ref bytes, 0, 4)
    appendLittle(ref bytes, 0, 4)
    appendLittle(ref bytes, 1, 4)
    appendLittle(ref bytes, StreamedLevels, 4)
    appendLittle(ref bytes, 0, 4)
    let newDfdOffset = 80 + StreamedLevels * 24
    appendLittle(ref bytes, newDfdOffset, 4)
    appendLittle(ref bytes, dfdLength, 4)
    appendLittle(ref bytes, 0, 4)
    appendLittle(ref bytes, 0, 4)
    appendLittle(ref bytes, 0, 8)
    appendLittle(ref bytes, 0, 8)

    // Levels follow the descriptor, smallest first.
    var offsets: [StreamedLevels] u64
    var offset = (cast(u64, newDfdOffset + dfdLength) + 3) & ~3_u64
    for index in StreamedLevels
    {
        let level = StreamedLevels - 1 - index
        let side  = cast(u64, StreamedSide >> level)
        offsets[level] = offset
        offset += side * side * 4
    }

    for level in StreamedLevels
    {
        let side = cast(u64, StreamedSide >> level)
        appendLittle(ref bytes, offsets[level], 8)
        appendLittle(ref bytes, side * side * 4, 8)
        appendLittle(ref bytes, side * side * 4, 8)
    }

    bytes.add(Swag.makeSlice(cast([*] const u8, raw) + dfdOffset, dfdLength))
    while bytes.count < offsets[StreamedLevels - 1]
    {
        bytes.add(0)
    }

    for index in StreamedLevels
    {
        let level = StreamedLevels - 1 - index
        let side  = StreamedSide >> level
        let color = levelColor(level)
        for side * side
        {
            bytes.add(color)
        }
    }

    discard expect File.writeAllBytes(path.toString(), bytes.toSlice())
    return path
}

// Builds a scene of one unlit square facing +Z, two units wide, whose base color reads image
// zero through `sampler`.
func texturedSquare(sampler: Prism.Sampler)->Prism.Scene
{
    var result: #returntype
    var primitive: Prism.Primitive
    let corners: [4] Vector3 = [{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]
    primitive.positions.add(corners)
    for 4
    {
        primitive.normals.add({0, 0, 1})
    }

    let upright: [4] Vector2 = [{0, 1}, {1, 1}, {1, 0}, {0, 0}]
    var coordinates: Array!{Vector2}
    coordinates.add(upright)
    primitive.texCoordSets.add(#move coordinates)
    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    primitive.indices.add(indices)
    primitive.material = 0

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    var material = Prism.Material{unlit: true}
    material.setTexture(.BaseColor, {texture: 0})
    result.materials.add(material)
    result.samplers.add(sampler)
    result.textures.add(Prism.Texture{image: 0, sampler: 0})
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Draws the uploaded `scene` once into `target` and reads the result.
func drawFrame(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene, target: Prism.TargetHandle)->Pixel.Image
{
    var world: Prism.RenderWorld
    world.extract(scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    return expect gpu.readTarget(target)
}

// Draws frames of the uploaded `scene` until `done` holds of the streaming counters, and returns
// the last frame.
func drawUntil(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene, target: Prism.TargetHandle, done: func(Prism.ImageStreamingStats)->bool)->Pixel.Image
{
    var world: Prism.RenderWorld
    world.extract(scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    for 10000
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        if done(renderer.imageStreamingStats())
        {
            return expect gpu.readTarget(target)
        }

        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }

    Swag.require(false, "the streamed images did not arrive")
    return {}
}

// Returns the largest channel distance between the center pixel of `image` and `color`.
func centerDistance(image: Pixel.Image, color: [4] u8)->s32
{
    let pixel = image.pixelColor(32, 32)
    let red   = Math.abs(cast(s32, pixel.r) - color[0])
    let green = Math.abs(cast(s32, pixel.g) - color[1])
    let blue  = Math.abs(cast(s32, pixel.b) - color[2])
    return Math.max(red, Math.max(green, blue))
}

// Requires two frames to hold the same pixels.
func requireSameFrame(a, b: Pixel.Image)
{
    Swag.require(a.width == b.width and a.height == b.height and a.pixelFormat == b.pixelFormat)
    Swag.require(a.pixels.toSlice() == b.pixels.toSlice(), "the streamed frame differs from the synchronous one")
}

// A KTX2 texture streamed by level is drawn with a neutral texel, then with its tail, whose
// largest level is 128 texels wide, then with level zero, one change per frame under a budget of
// one byte; the last frame equals the one drawn from the same image decoded before the upload.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let path = writeLevelsFile()
    defer catch File.delete(path.toString())

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.toneMapper = .Clamp
    renderer.setImageUploadBudget(1)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    // Base levels only: each frame shows the largest level resident.
    var scene = texturedSquare({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    let size  = expect File.info(path.toString())
    scene.images.add(Pixel.Image{})
    scene.imageFiles.add(Prism.ImageFile{path, 0, size.size})
    expect renderer.upload(ref scene)
    var stats = renderer.imageStreamingStats()
    Swag.require(stats.images == 1 and stats.drawable == 0 and stats.complete == 0)

    let coarse = drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.drawable == 1)
    stats = renderer.imageStreamingStats()
    Swag.require(stats.complete == 0 and stats.changes == 1)
    Swag.require(centerDistance(coarse, levelColor(1)) <= 2)

    let full = drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)
    stats = renderer.imageStreamingStats()
    Swag.require(stats.changes == 2 and stats.failed == 0)
    Swag.require(centerDistance(full, levelColor(0)) <= 2)

    // Each level of the final texture holds the codes of its own color: the delivered levels
    // were written and the resident ones copied.
    let texture = renderer.colorTextures[0]
    for level in StreamedLevels
    {
        let image = expect gpu.readTexture({texture, level})
        Swag.require(image.width == cast(s32, StreamedSide >> level))
        let color = levelColor(level)
        requireTexel(image, 0, 0, {color[0] / 255.0, color[1] / 255.0, color[2] / 255.0, 1}, 0.002)
    }

    // Every level was read once, and nothing stays held.
    Swag.require(stats.loader.completed == 3 and stats.loader.stagingBytes == 0)

    var decoded   = texturedSquare({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    let fileBytes = expect File.readAllBytes(path.toString())
    decoded.images.add(expect Pixel.Image.decode(fileBytes.toSlice()))
    expect renderer.upload(ref decoded)
    requireSameFrame(full, drawFrame(gpu, ref renderer, ref decoded, target))
}

// A texture that is not needed any more stops streaming: its finer levels are cancelled and the
// tail stays drawn until it is needed again.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let path = writeLevelsFile()
    defer catch File.delete(path.toString())

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.toneMapper = .Clamp
    renderer.setImageUploadBudget(1)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var scene = texturedSquare({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    let size  = expect File.info(path.toString())
    scene.images.add(Pixel.Image{})
    scene.imageFiles.add(Prism.ImageFile{path, 0, size.size})
    expect renderer.upload(ref scene)
    discard drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.drawable == 1)

    renderer.setImagePriority(0, 0)
    let paused = drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.loader.reading == 0 and stats.loader.decoding == 0 and stats.loader.queued == 0)
    for 20
    {
        discard drawFrame(gpu, ref renderer, ref scene, target)
    }

    var stats = renderer.imageStreamingStats()
    Swag.require(stats.complete == 0 and stats.changes == 1)
    Swag.require(centerDistance(paused, levelColor(1)) <= 2)
    Swag.require(centerDistance(drawFrame(gpu, ref renderer, ref scene, target), levelColor(1)) <= 2)

    // Only the header stays held while the texture waits.
    Swag.require(stats.loader.ready <= 1)

    renderer.setImagePriority(0, 1)
    let full = drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)
    Swag.require(centerDistance(full, levelColor(0)) <= 2)

    // Uploading another scene releases what streams.
    var empty = texturedSquare({})
    expect renderer.upload(ref empty)
    Swag.require(renderer.imageStreamingStats().images == 0)
}

// A block-compressed KTX2 texture streamed through the loader is drawn as the one the importer
// transcodes: same blocks, same levels, same frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let compression = gpu.features().preferredTextureCompression()
    if compression == .None
    {
        return
    }

    var renderer = expect Prism.Renderer.create(gpu)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    let path  = testFixturePath("flighthelmet-lenses-basecolor.ktx2")
    let bytes = expect File.readAllBytes(path.toString())
    var scene = texturedSquare({})
    scene.images.add(Pixel.Image{})
    scene.imageFiles.add(Prism.ImageFile{path, 0, bytes.count})
    expect renderer.upload(ref scene)
    let streamed = drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)

    var decoded = texturedSquare({})
    decoded.images.add(expect Pixel.Image.decode(bytes.toSlice()))
    decoded.compressedImages.add(Prism.Gltf.blockImage(bytes.toSlice(), compression, {}))
    Swag.require(decoded.compressedImages[0].levels == 7)
    expect renderer.upload(ref decoded)
    requireSameFrame(streamed, drawFrame(gpu, ref renderer, ref decoded, target))
}

// Writes a PNG of `width` by `height` texels of smooth gradients crossed by a checker, and
// returns its path.
func writeCookFile(directory: string, width, height: s32)->String
{
    var image  = Pixel.Image.create(width, height, .RGBA8)
    let texels = image.pixels.storage()
    for y in height
    {
        for x in width
        {
            let index = cast(u64, y * width + x) * 4
            texels[index]     = cast(u8, (x * 255) / (width - 1))
            texels[index + 1] = cast(u8, (y * 255) / (height - 1))
            texels[index + 2] = (x / 16 + y / 16) % 2 ? 220 : 30
            texels[index + 3] = 255
        }
    }

    let path = Path.combine(directory, "cooked-source.png")
    expect Directory.create(directory, true)
    discard expect File.writeAllBytes(path.toString(), expect image.encode("cooked-source.png"))
    return path
}

// Returns a textured square whose image streams from the file at `path`.
func streamedSquare(path: string)->Prism.Scene
{
    var result = texturedSquare({})
    let info   = expect File.info(path)
    result.images.add(Pixel.Image{})
    result.imageFiles.add(Prism.ImageFile{String.from(path), 0, info.size, info.lastWriteTime})
    return result
}

// A PNG streamed by a renderer with a cache directory is cooked once, on a worker, into a pack of
// its levels in the block format the device samples, and drawn whole; a second renderer streams
// the pack by level, tail first, one change a frame, to the same final frame, which equals the
// one drawn from the cooked blocks uploaded at once. A damaged pack is cooked again.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-cooked-%{X016}", Guid64.random().value))
    defer catch Directory.delete(directory, true)
    let path   = writeCookFile(directory, 300, 200)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    // The first renderer cooks the PNG and draws its cooked levels at once.
    var cold: Pixel.Image
    var packPath: String
    scope
    {
        var renderer = expect Prism.Renderer.create(gpu, {cacheDirectory: directory})
        var scene    = streamedSquare(path)
        expect renderer.upload(ref scene)
        packPath = renderer.imageStreaming!.cookPath(ref renderer.imageStreaming.images[0])
        cold = drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)
        Swag.require(renderer.imageStreamingStats().changes == 1 and File.exists(packPath))
    }

    // The levels are those of the cook, smallest first, in BC7 where the device samples it.
    let blocks = gpu.features().samplesFormat(.Bc7) and gpu.features().samplesFormat(.Bc7Srgb)
    let index  = expect Streaming.PackIndex.load(packPath)
    let texture = index.find("texture")
    Swag.require(index.producer == cookedProducer() and index.partCount(texture) == 9)
    let cook   = TextureCook.create(true, streamedSquare(path).imageFiles[0], blocks, true, false)
    Swag.require(index.key == cook.key)
    let source = expect Pixel.Image.decode((expect File.readAllBytes(path.toString())).toSlice())
    let cooked = expect cook.cook(source)
    Swag.require(cooked.format == (blocks ? Prism.TextureFormat.Bc7 : .Rgba8) and cooked.levels.count == 9)

    // The second renderer streams the pack: the tail (levels 2 to 8), then levels 1 and 0.
    var renderer = expect Prism.Renderer.create(gpu, {cacheDirectory: directory})
    renderer.setImageUploadBudget(1)
    var scene = streamedSquare(path)
    expect renderer.upload(ref scene)
    discard drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.drawable == 1)
    Swag.require(renderer.imageStreamingStats().changes == 1)
    let warm  = drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)
    let stats = renderer.imageStreamingStats()
    Swag.require(stats.changes == 3 and stats.failed == 0)
    requireSameFrame(cold, warm)

    // The same blocks, uploaded with the scene.
    if blocks
    {
        var uploaded = texturedSquare({})
        uploaded.images.add(source)
        var copy = Prism.CompressedImage{format: .Bc7, width: 300, height: 200, levels: 9}
        for level in cooked.levels
        {
            copy.blocks.add(level.toSlice())
        }

        uploaded.compressedImages.add(#move copy)
        expect renderer.upload(ref uploaded)
        requireSameFrame(warm, drawFrame(gpu, ref renderer, ref uploaded, target))
    }

    // A damaged pack reads as a miss: the image is cooked again, whole, to the same frame.
    var bytes = expect File.readAllBytes(packPath.toString())
    bytes[index.chunk(0).fileOffset + 10] ^= 0x20
    discard expect File.writeAllBytes(packPath.toString(), bytes.toSlice())
    var damaged = streamedSquare(path)
    expect renderer.upload(ref damaged)
    renderer.setImageUploadBudget(64 * 1024 * 1024)
    let again = drawUntil(gpu, ref renderer, ref damaged, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1 or stats.failed == 1)
    Swag.require(renderer.imageStreamingStats().failed == 0)
    requireSameFrame(cold, again)
}
