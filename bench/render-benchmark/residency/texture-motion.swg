#global private

using Core, Core.Math

const SourceSide = 2048_u32
const TargetSide = 256_u32
const Levels = 12_u32
const Positions = 25_u32
const Cycle = 80_u32
const Budget = 2 * 1024 * 1024
const Capacity = 30_u32

func sourceImage()->Pixel.Image
{
    var image = Pixel.Image.create(SourceSide, SourceSide, .RGBA8)
    for y in cast(u64, SourceSide)
    {
        for x in cast(u64, SourceSide)
        {
            let at = (y * SourceSide + x) * 4
            let detail = ((x / 2 + y / 2) & 1) * 128
            image.pixels[at]     = cast(u8, 24 + (x / 128 * 37 + y / 128 * 13) % 80 + detail)
            image.pixels[at + 1] = cast(u8, 32 + (x / 64 * 11 + y / 128 * 17) % 112)
            image.pixels[at + 2] = cast(u8, 120 + (x / 128 * 23 + y / 64 * 7) % 112)
            image.pixels[at + 3] = 255
        }
    }

    return image
}

func appendLittle(bytes: *Array!{u8}, value: u64, size: u32)
{
    for index in size
    {
        bytes.add(cast(u8, (value >> (index * 8)) & 0xFF))
    }
}

// Pixel images store the bottom row first. The KTX2 level payload starts at the top.
func storeMip(target: [*] u8, image: *const Pixel.Image)
{
    let pitch = cast(u64, image.rowStride)
    let rows = cast(u64, image.height)
    for row in rows
    {
        Memory.copy(target + row * pitch, image.pixels.storage() + (rows - row - 1) * pitch, pitch)
    }
}

// Use the same linear-light mip filter as the virtual pack and keep complete RGBA8 mips in
// KTX2 so the ordinary renderer can stream them independently of texture cooking.
func writeMipChain(path: string, image: *const Pixel.Image) fail
{
    var sketch = try Pixel.Image.create(1, 1, .RGBA8).encode("header.ktx2")
    sketch.makeLinear()
    let encoded = unwrap sketch.toSlice()
    let head = cast([*] const u32, encoded.buffer)
    let dfd = encoded[head[12] until head[12] + head[13]]
    const DfdStart = 80 + Levels * 24
    let firstData = (cast(u64, DfdStart) + dfd.count + 3) & ~3_u64
    var offsets: [Levels] u64
    var end = firstData
    for level in Levels
    {
        let mip = Levels - level - 1
        offsets[mip] = end
        let side = cast(u64, SourceSide >> mip)
        end += 4 * side * side
    }

    var bytes: Array!{u8}
    bytes.reserve(end)
    bytes.add(encoded[until 20])
    for word in [SourceSide, SourceSide, 0, 0, 1, Levels, 0, DfdStart, cast(u32, dfd.count), 0, 0, 0, 0, 0, 0]
    {
        appendLittle(ref bytes, word, 4)
    }

    for offset, level in offsets
    {
        let side = cast(u64, SourceSide >> level)
        let size = 4 * side * side
        appendLittle(ref bytes, offset, 8)
        appendLittle(ref bytes, size, 8)
        appendLittle(ref bytes, size, 8)
    }

    Swag.require(bytes.count == DfdStart)
    bytes.add(dfd)
    bytes.resize(end)
    storeMip(bytes.storage() + offsets[0], image)
    var level = halveTextureLevel(image, true)
    for mip in 1 until Levels
    {
        storeMip(bytes.storage() + offsets[mip], ref level)
        if mip + 1 < Levels
        {
            level = halveTextureLevel(ref level, true)
        }
    }

    discard try File.writeAllBytes(path, bytes.toSlice())
}

func facade(mipFile = "")->Scene fail
{
    var scene: Scene
    var primitive: Primitive
    primitive.positions.add([Vector3{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}])
    for _ in 4
    {
        primitive.normals.add({0, 0, 1})
    }

    var uv: Array!{Vector2}
    uv.add([Vector2{0, 1}, {1, 1}, {1, 0}, {0, 0}])
    primitive.texCoordSets.add(#move uv)
    primitive.indices.add([0_u32, 1, 2, 0, 2, 3])
    primitive.material = 0
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    var material = Material{unlit: true}
    material.setTexture(.BaseColor, {texture: 0})
    scene.materials.add(material)
    scene.textures.add({image: mipFile.count ? 0_u32 : NoImage})
    if mipFile.count
    {
        let info = try File.info(mipFile)
        scene.images.add(Pixel.Image{})
        scene.imageFiles.add({path: mipFile, size: info.size, ktx2: true})
    }
    scene.nodes.add({mesh: 0})
    scene.roots.add(0)
    return scene
}

func cameraAt(position: u32)->OrbitCamera
    => {target: {-0.75 + 1.5 * cast(f32, position) / (Positions - 1), 0.015625, 0},
        distance: 4, sceneRadius: 2, halfHeight: 0.125}

func positionAt(frame: u32)->u32
{
    let step = frame % Cycle
    if step < Positions
    {
        return step
    }
    if step < 32
    {
        return Positions - 1
    }
    if step < 56
    {
        return 55 - step
    }
    return step < 64 ? 0 : 18
}

func elapsedMs(start: u64)->f64
    => 1000 * cast(f64, Time.monotonicTicks() - start) / cast(f64, Time.monotonicFrequency())

func rendererFor(gpu: IDevice)->Renderer fail
{
    var renderer = try Renderer.create(gpu, {quality: .Reference, preparePipelines: false, pacing: .Fixed,
                                             cook: {enabled: false}, brdfTableSize: 16, brdfTableSamples: 16})
    renderer.settings.toneMapper = .Clamp
    renderer.settings.samples = 1
    renderer.settings.shadows.enabled = false
    return renderer
}

func referenceFrames(gpu: IDevice, target: TargetHandle, image: *const Pixel.Image)->Array!{Pixel.Image} fail
{
    var scene = try facade()
    scene.textures[0].image = 0
    scene.images.add(deref image)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = try rendererFor(gpu)
    try renderer.upload(ref scene)
    var images: Array!{Pixel.Image}
    for position in Positions
    {
        try renderer.render(ref world, cameraAt(position), target, {0, 0, 0, 1})
        images.add(try Prism.readTarget(gpu, target))
    }
    return images
}

func rgbError(actual, reference: *const Pixel.Image)->f64
{
    var sum = 0_u64
    for pixel in cast(u64, TargetSide) * TargetSide
    {
        let at = pixel * 4
        for channel in 3_u64
        {
            sum += cast(u64, Math.abs(cast(s32, actual.pixels[at + channel]) - cast(s32, reference.pixels[at + channel])))
        }
    }
    return cast(f64, sum) / (TargetSide * TargetSide * 3)
}

func checkMipSource(gpu: IDevice, target: TargetHandle, mipFile: string, reference: [..] const Pixel.Image) fail
{
    let scene = try facade(mipFile)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = try rendererFor(gpu)
    renderer.setImageMemoryBudget(32 * 1024 * 1024)
    try renderer.upload(ref scene)
    let deadline = Time.monotonicMilliseconds() + 5000
    while not renderer.imageStreamingStats().complete and Time.monotonicMilliseconds() < deadline
    {
        try renderer.render(ref world, cameraAt(0), target, {0, 0, 0, 1})
        discard try Prism.readTarget(gpu, target)
    }

    Swag.require(renderer.imageStreamingStats().complete == 1, "the unbounded mip chain never loaded its finest level")
    for position in [0_u32, Positions - 1]
    {
        try renderer.render(ref world, cameraAt(position), target, {0, 0, 0, 1})
        let image = try Prism.readTarget(gpu, target)
        let error = rgbError(ref image, ref reference[position])
        Console.printf("reference % %\n", position, error)
        Swag.require(error <= 0.1, "the streamed full-resolution source differs from the eager reference")
    }
}

// At this orthographic scale one output pixel covers one mip-zero texel. Weight each
// intersected page by its visible area, including fractional page coverage during a pan.
func virtualDetail(atlas: *const Streaming.VirtualTextureAtlas, camera: OrbitCamera)
                   ->struct {mipDeficit, fineCoverage: f64}
{
    const Page = Cook.VirtualTexture.PageTexels
    let size = cast(f32, SourceSide)
    let span = camera.halfHeight * size
    let left = (1 + camera.target.x - camera.halfHeight) * 0.5 * size
    let top  = (1 - camera.target.y - camera.halfHeight) * 0.5 * size
    let right = left + span
    let bottom = top + span
    var weightedMip, fine: f64
    for y in cast(u32, top) / Page until cast(u32, bottom) / Page + 1
    {
        let height = Math.min(bottom, cast(f32, (y + 1) * Page)) - Math.max(top, cast(f32, y * Page))
        for x in cast(u32, left) / Page until cast(u32, right) / Page + 1
        {
            let width = Math.min(right, cast(f32, (x + 1) * Page)) - Math.max(left, cast(f32, x * Page))
            let area = cast(f64, width * height)
            var mip = 0_u32
            while mip + 1 < Levels and not atlas.isResident({mip, x >> mip, y >> mip})
            {
                mip += 1
            }

            weightedMip += area * mip
            fine += mip == 0 ? area : 0
        }
    }

    let area = cast(f64, span * span)
    return {weightedMip / area, fine / area}
}

func replay(gpu: IDevice, vulkan: maybe *VulkanDevice, target: TargetHandle, mipFile, pageFile: string,
            reference: [..] const Pixel.Image, leg, frames: u32, virtualPages: bool) fail
{
    let scene = try facade(virtualPages ? "" : mipFile)

    var world: RenderWorld
    world.extract(ref scene)
    var renderer = try rendererFor(gpu)
    renderer.setImageMemoryBudget(Budget)
    try renderer.upload(ref scene)
    var committed: u64
    if virtualPages
    {
        try renderer.bindVirtualBaseColor(0, pageFile, Capacity, Budget, shareFinePages: true)
        committed = renderer.virtualTextureAssets[0].atlas.allocatedBytes()
        Swag.require(committed > Budget * 9 / 10 and committed <= Budget)
    }

    // Warm shader pipelines at the starting camera. Both policies see the same draws.
    for _ in 24
    {
        try renderer.render(ref world, cameraAt(0), target, {0, 0, 0, 1})
        discard try Prism.readTarget(gpu, target)
        if virtualPages
        {
            discard try renderer.streamVirtualBaseColorPages()
        }
    }

    if not virtualPages
    {
        Swag.require(renderer.imageStreamingStats().drawable == 1)
    }

    var mipBytes: [Levels] u64
    for frame in frames
    {
        let position = positionAt(frame)
        let camera = cameraAt(position)
        let start = Time.monotonicTicks()
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let submitted = elapsedMs(start)
        let image = try Prism.readTarget(gpu, target)
        let drawAndRead = elapsedMs(start)
        var resident = committed
        var mipDeficit, fineCoverage: f64
        if virtualPages
        {
            let detail = virtualDetail(ref renderer.virtualTextureAssets[0].atlas, camera)
            mipDeficit   = detail.mipDeficit
            fineCoverage = detail.fineCoverage
        }
        else
        {
            let mip = (unwrap renderer.imageStreaming).images[0].resident
            Swag.require(mip < Levels)
            mipDeficit   = cast(f64, mip)
            fineCoverage = mip == 0 ? 1 : 0
            if not mipBytes[mip]
            {
                let side = SourceSide >> mip
                let desc = TextureDesc{width: side, height: side, format: .Rgba8Srgb, levels: Levels - mip}
                mipBytes[mip] = (try gpu.textureMemory(desc)).size
            }
            resident = mipBytes[mip]
        }
        let beginService = Time.monotonicTicks()
        let service = virtualPages ? try renderer.streamVirtualBaseColorPages() : VirtualBaseColorStreaming{}
        let serviceMs = elapsedMs(beginService)
        let stats = renderer.imageStreamingStats()
        Swag.require(not service.failed and not stats.failed)
        Swag.require(resident and resident <= Budget)
        let used = vulkan?.stats().usedBytes orelse 0
        Console.printf("sample % % % % % % % % % % % % % % %\n",
                       leg, virtualPages ? "pages" : "mips", frame, position, submitted, drawAndRead,
                       serviceMs, rgbError(ref image, ref reference[position]), resident, used,
                       service.requested, service.published, service.outstanding, mipDeficit, fineCoverage)
    }
}

func measure(gpu: IDevice, vulkan: maybe *VulkanDevice, frames: u32, output: string) fail
{
    Swag.require(gpu.features().fragmentStores)
    let image = sourceImage()
    let mipFile = Path.combine(output, "facade.ktx2")
    let pageFile = Path.combine(output, "facade.swagpack")
    let start = Time.monotonicTicks()
    try writeMipChain(mipFile.toString(), ref image)
    let mipMs = elapsedMs(start)
    let cookStart = Time.monotonicTicks()
    try Cook.VirtualTexture.cook(pageFile.toString(), ref image, {usage: .Color})
    Console.printf("prepare % % % %\n", Budget, frames, mipMs, elapsedMs(cookStart))

    let target = try gpu.createTarget({width: TargetSide, height: TargetSide})
    defer gpu.destroyTarget(target)
    let reference = try referenceFrames(gpu, target, ref image)
    try checkMipSource(gpu, target, mipFile.toString(), reference.toSlice())
    for pages, leg in [false, true, true, false]
    {
        try replay(gpu, vulkan, target, mipFile.toString(), pageFile.toString(), reference.toSlice(), cast(u32, leg), frames, pages)
    }
}

#test
{
    let backend = Env.variable("PRISM_TEXTURE_MOTION_BACKEND")
    let output = Env.variable("PRISM_TEXTURE_MOTION_OUTPUT")
    let frames = expect StrConv.toU32(Env.variable("PRISM_TEXTURE_MOTION_FRAMES"))
    Swag.require(frames and output.count)
    if backend == "cpu"
    {
        let gpu: IDevice = expect Prism.openCpuDevice()
        defer closeDevice(gpu)
        expect measure(gpu, null, frames, output)
    }
    else
    {
        Swag.require(backend == "vulkan")
        let cache = Path.combine(output, "shaders")
        let validation = Env.variable("SWAG_PRISM_VALIDATION") == "1"
        let gpu = expect Prism.openVulkanDevice({shaderFallbacks: false, cacheDirectory: cache.toString(), validation})
        defer VulkanDevice.close(gpu)
        expect measure(gpu, gpu, frames, output)
        let stats = gpu.stats()
        Swag.require(not stats.validationMessages and not stats.stateMismatches)
    }
}
