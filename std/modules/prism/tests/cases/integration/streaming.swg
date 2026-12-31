#global private

using Core, Core.Math

// Draws the uploaded `scene` once into `target` and reads the result.
func drawFrame(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene, target: Prism.TargetHandle)->Pixel.Image
{
    var world: Prism.RenderWorld
    world.extract(scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    return expect Prism.readTarget(gpu, target)
}

// Draws frames of the uploaded `scene` until `done` holds of the streaming counters, and returns
// the last frame.
func drawUntil(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene, target: Prism.TargetHandle, done: func(Prism.ImageStreamingStats)->bool)->Pixel.Image
{
    var world: Prism.RenderWorld
    world.extract(scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let draw = func|renderer, world = ref world, camera = ref camera, target, done|()->bool
    {
        expect renderer.render(world, deref camera, target, {0, 0, 0, 1})
        return done(renderer.imageStreamingStats())
    }

    Threading.waitUntil("the streamed images arrive", draw)
    return expect Prism.readTarget(gpu, target)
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

struct ImagePlanGate
{
    release: Sync.Event
}

// A loader lock held during retirement must not stop another Vulkan batch.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    var source: Prism.Streaming.MemorySource
    source.add("payload", "data")
    var loader  = Prism.Streaming.Loader.create({submitOnWorker: true})
    let request = loader.request({source: ref source, resource: "payload", size: 4})
    loader.waitFor(request)

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    device.setTransferCapture(true)
    let first = expect gpu.createBuffer({size: 4, usage: .Storage}, "data")
    defer gpu.destroyBuffer(first)
    expect Prism.keepStreamRead(device, ref loader, request)
    loader.release(request)
    Swag.require(loader.stats().ready == 1, "the submitted transfer did not retain the delivery")
    let sequence = device.transferSequence()
    device.sealStreamBatch()

    var entered = Sync.Event.create()
    var release = Sync.Event.create()
    var worker: Swag.Work
    let locks   = ref loader
    worker.submit(func|locks, ref entered, ref release|()
    {
        let admitted = expect locks.tryBatch(func|ref entered, ref release|() fail
        {
            entered.signal()
            release.wait()
        })
        Swag.require(admitted)
    })

    defer
    {
        release.signal()
        worker.wait()
        device.drainStreamTransfers()
    }

    entered.wait()

    func collected(device: *Prism.VulkanDevice, sequence: u64)
    {
        Threading.waitUntil("the stream transfer completes", func|device, sequence|()->bool
        {
            device.collectStreamTransfers()
            return device.streamDone(sequence)
        })
    }

    collected(device, sequence)
    Swag.require(device.completedTransferRecordings() == 1)
    let second = expect gpu.createBuffer({size: 4, usage: .Storage}, "next")
    defer gpu.destroyBuffer(second)
    let nextSequence = device.transferSequence()
    device.sealStreamBatch()
    collected(device, nextSequence)
    release.signal()
    worker.wait()
    device.drainStreamTransfers()
    Swag.require(loader.stats().ready == 0, "the retired transfer still holds its delivery")
}

// Streaming can admit, copy and publish a texture before the first draw of its scene.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    if Swag.jit()
    {
        return
    }

    let gpu: Prism.IDevice = device
    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    var scene    = texturedSquare({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    let size     = expect File.info(path.toString())
    scene.images.add(Pixel.Image{})
    scene.imageFiles.add(Prism.ImageFile{path, 0, size.size})
    expect renderer.upload(ref scene)
    Swag.require(renderer.imageStreamingStats().drawable == 0)

    // A header finishing after an empty harvest must wake service even when
    // a publication step runs before the image worker can return its plan.
    let images = unwrap renderer.imageStreaming
    waitForStreamLoader(ref images.loader)
    Swag.require(images.loader.stats().completed > 0)
    let planner   = unwrap images.planner
    let scheduler = unwrap planner.scheduler
    planner.work.wait()
    let gate = Memory.new!{ImagePlanGate}()
    defer Memory.delete(gate)
    gate.release.init()
    scheduler.submit(ref planner.work, func|gate|()
    {
        gate.release.wait()
    })
    scheduler.nextService = 0
    let serviced = expect renderer.serviceStreaming()
    gate.release.signal()
    planner.work.wait()
    Swag.require(serviced)
    Swag.require(renderer.streamingNeedsService(), "the loader still holds a completed image header")

    Threading.waitUntil("an asset reaches full detail without a frame request", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.imageStreamingStats().complete != 0
    })

    Swag.require(renderer.imageStreamingStats().complete == 1)
    Swag.require(device.latestTransferSequence() != 0 and device.streamDone(device.latestTransferSequence()))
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

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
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

    // Keep an unrelated job ahead of the plan. Frames must still draw the current texture.
    if not Swag.jit()
    {
        let planner = unwrap renderer.imageStreaming!.planner
        let gate    = Memory.new!{ImagePlanGate}()
        gate.release.init()
        defer Memory.delete(gate)
        var blocker: Swag.Work
        let scheduler = unwrap planner.scheduler
        scheduler.submit(ref blocker, func|gate|()
        {
            gate.release.wait()
        })
        defer
        {
            gate.release.signal()
            blocker.wait()
        }

        discard drawFrame(gpu, ref renderer, ref scene, target)
        discard drawFrame(gpu, ref renderer, ref scene, target)
        Swag.require(planner.work.isPending())
        Swag.require(renderer.imageStreamingStats().images == 1 and renderer.imageStreamingStats().drawable == 0)
    }

    // Block transfer recording after planning. Rendering continues with the last texture
    // while the first replacement has a ticket but no commands ready for the graphics queue.
    if not Swag.jit()
    {
        var gate: ImagePlanGate
        gate.release.init()
        var blocker: Swag.Work
        let waiting = ref gate
        Gpu.Diagnostics.submitTransferWork(device, ref blocker, func|waiting|()
        {
            waiting.release.wait()
        })
        defer
        {
            gate.release.signal()
            blocker.wait()
        }

        let image   = ref renderer.imageStreaming!.images[0]
        let records = func|gpu = ref gpu, renderer = ref renderer, scene = ref scene, target, image|()->bool
        {
            discard drawFrame(deref gpu, renderer, scene, target)
            return image.transfer.sequence != 0
        }

        Threading.waitUntil("the first replacement gets a transfer ticket", records)

        Swag.require(image.transfer.sequence != 0 and not device.streamDone(image.transfer.sequence))
        discard drawFrame(gpu, ref renderer, ref scene, target)
        Swag.require(renderer.imageStreamingStats().drawable == 0)
    }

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
    requireLevels(gpu, ref renderer, 0, 0, 0)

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

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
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
    for _ in 20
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

// Reversing demand after a replacement acquires a ticket leaves the published tail drawable.
func checkAbandonedImage(pausing: bool)
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper = .Clamp
    renderer.setImageUploadBudget(1)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var scene = texturedSquare({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    let size = expect File.info(path.toString())
    scene.images.add(Pixel.Image{})
    scene.imageFiles.add(Prism.ImageFile{path, 0, size.size})
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    var views: [1] Prism.RenderView = [{view: renderer.createView(), camera: camera, target: target,
                                        settings: renderer.settings, background: {0, 0, 0, 1}}]
    defer renderer.destroyView(views[0].view)
    let draw = func|renderer = ref renderer, world = ref world, views = ref views|()
    {
        expect renderer.renderViews(world, deref views)
        (unwrap renderer.imageStreaming!.planner).work.wait()
    }

    Threading.waitUntil("the original tail is drawable", func|draw = ref draw, renderer = ref renderer|()->bool
    {
        (deref draw)()
        return renderer.imageStreamingStats().drawable == 1
    })
    let tail = expect Prism.readTarget(gpu, target)
    Swag.require(centerDistance(tail, levelColor(1)) <= 2)
    let published = renderer.colorTextures[0]
    let publishedEntry = renderer.colorEntries[0]

    var gate: ImagePlanGate
    gate.release.init()
    var blocker: Swag.Work
    let waiting = ref gate
    Gpu.Diagnostics.submitTransferWork(device, ref blocker, func|waiting|() { waiting.release.wait() })
    defer
    {
        gate.release.signal()
        blocker.wait()
    }

    let budget = renderer.imageMemoryBudget
    let streaming = unwrap renderer.imageStreaming
    let image = ref streaming.images[0]
    var candidates: [2] Prism.TextureHandle
    var sequences: [2] u64
    for reversal in 2
    {
        Threading.waitUntil("a finer replacement owns a Vulkan transfer", func|draw = ref draw, image|()->bool
        {
            (deref draw)()
            return image.transfer.sequence != 0
        })
        let sequence = image.transfer.sequence
        let candidate = image.transfer.textures[0].texture
        Swag.require(image.transfer.first == 0 and candidate.isValid() and candidate.id != published.id and not device.streamDone(sequence))
        sequences[reversal] = sequence
        candidates[reversal] = candidate
        if reversal and not pausing
        {
            let format = image.transfer.format == .Bc7 ? Prism.TextureFormat.Rgba8 : Prism.TextureFormat.Bc7
            var replacements: [2] Prism.ImageReplacement
            Swag.require(not expect renderer.takeImageTransfer(image, 0, false, format, false, ref replacements))
            Swag.require(not image.transfer.sequence, "the old format still owns a transfer")
        }

        if pausing
        {
            renderer.setImagePriority(0, 0)
        }
        else
        {
            renderer.setImageMemoryBudget(image.residentBytes)
        }

        Threading.waitUntil("the finer replacement is abandoned", func|draw = ref draw, image, pausing|()->bool
        {
            (deref draw)()
            let coarse = pausing ? image.stage == .Paused : image.target == image.resident
            return coarse and not image.transfer.sequence
        })
        requireSameFrame(tail, expect Prism.readTarget(gpu, target))
        Swag.require(not device.streamDone(sequence))
        if not reversal
        {
            let previous = views[0].view
            views[0].view = renderer.createView()
            renderer.destroyView(previous)
            renderer.setImageMemoryBudget(budget)
            renderer.setImagePriority(0, 1)
        }
    }

    Swag.require(sequences[1] > sequences[0] and candidates[0].id != candidates[1].id)
    Swag.require(not device.streamDone(sequences[0]))
    let before = device.stats().usedBytes
    gate.release.signal()
    blocker.wait()
    Threading.waitUntil("Vulkan retires both finer transfers", func|draw = ref draw, device, last = sequences[1]|()->bool
    {
        (deref draw)()
        return device.streamDone(last)
    })
    for _ in 3
    {
        draw()
        requireSameFrame(tail, expect Prism.readTarget(gpu, target))
    }

    Swag.require(renderer.colorTextures[0].id == published.id and renderer.colorEntries[0].index == publishedEntry.index)
    let after = device.stats().usedBytes
    Console.printf("abandoned image: paused %, two transfers, Vulkan used bytes % to %\n", pausing, before, after)
    Swag.require(not image.transfer.sequence)
    for candidate in candidates
    {
        var error: Swag.Error
        let entry = catch gpu.createTextureDescriptor(candidate) into error orelse Prism.Descriptor{}
        gpu.destroyDescriptor(entry)
        Swag.require(error.value() != null)
    }

    Swag.require(after < before)
    renderer.setImageMemoryBudget(budget)
    renderer.setImagePriority(0, 1)
    Threading.waitUntil("the finer mip is needed again", func|draw = ref draw, renderer = ref renderer|()->bool
    {
        (deref draw)()
        return renderer.imageStreamingStats().complete == 1
    })
    let full = expect Prism.readTarget(gpu, target)
    Swag.require(centerDistance(full, levelColor(0)) <= 2)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    checkAbandonedImage(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    checkAbandonedImage(false)
}

// Requires each level of the color texture of image `image` to hold the codes of the color of
// the file level it comes from: `first` is the file level of its level zero.
func requireLevels(gpu: Prism.IDevice, renderer: *Prism.Renderer, image, first, tint: u32)
{
    let texture = renderer.colorTextures[image]
    for level in LevelsFileLevels - first
    {
        let read = expect Prism.readTexture(gpu, {texture, level})
        Swag.require(read.width == cast(s32, LevelsFileSide >> (first + level)))
        let color = levelColor(first + level, tint)
        requireTexel(read, 0, 0, {color[0] / 255.0, color[1] / 255.0, color[2] / 255.0, 1}, 0.002)
    }
}

// Under a memory budget that holds both tails and one level zero, the image the camera sees gets
// its level zero. When the camera turns to the other image, the first drops its level zero on
// the GPU, its other levels copied intact, and gains it again, read anew, when the camera comes
// back: each frame shows the finest level resident, and every level holds its own content.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper = .Clamp
    let budget = 2 * 87_380_u64 + 262_144 + 4096
    renderer.setImageMemoryBudget(budget)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var scene = texturedSquares(2, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    addImageFile(ref scene, first)
    addImageFile(ref scene, second)
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, budget, func(renderer: *Prism.Renderer)->bool => streamed(renderer, 0).stage == .Complete and streamed(renderer, 1).resident == 1)
    Swag.require(centerDistance(expect Prism.readTarget(gpu, target), levelColor(0, 0)) <= 2)
    requireLevels(gpu, ref renderer, 0, 0, 0)
    requireLevels(gpu, ref renderer, 1, 1, 1)

    camera.fit(squareBounds(1))
    drawViewUntil(ref renderer, ref world, camera, target, budget, func(renderer: *Prism.Renderer)->bool => streamed(renderer, 1).stage == .Complete)
    Swag.require(centerDistance(expect Prism.readTarget(gpu, target), levelColor(0, 1)) <= 2)
    Swag.require(renderer.imageStreamingStats().evicted == 1)
    requireLevels(gpu, ref renderer, 0, 1, 0)
    requireLevels(gpu, ref renderer, 1, 0, 1)

    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, budget, func(renderer: *Prism.Renderer)->bool => streamed(renderer, 0).stage == .Complete)
    Swag.require(centerDistance(expect Prism.readTarget(gpu, target), levelColor(0, 0)) <= 2)
    Swag.require(renderer.imageStreamingStats().evicted == 2)
    requireLevels(gpu, ref renderer, 0, 0, 0)
    requireLevels(gpu, ref renderer, 1, 1, 1)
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

#[Swag.CallingConvention(.C)]
func refuseStreamedImageCreate(_: Gpu.Vulkan.VkDevice, _: maybe *const Gpu.Vulkan.VkImageCreateInfo,
                               _: maybe *const Gpu.Vulkan.VkAllocationCallbacks, _: maybe *Gpu.Vulkan.VkImage)->Gpu.Vulkan.VkResult
{
    return .VK_ERROR_OUT_OF_DEVICE_MEMORY
}

// A PNG streamed by a renderer with a cache directory is cooked once, on a worker, into a pack of
// its levels in the block format the device samples, and drawn whole; a second renderer streams
// the pack by level, tail first, one change a frame, to the same final frame, which equals the
// one drawn from the cooked blocks uploaded at once. A truncated pack is cooked again.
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
    var cold:     Pixel.Image
    var packPath: String
    var packKey:  Cook.Key
    scope
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        var scene    = streamedSquare(path)
        expect renderer.upload(ref scene)
        let cache = unwrap renderer.cookCache
        cold     = drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)
        packKey  = renderer.imageStreaming!.images[0].cook.key
        packPath = cache.localPath(TextureCook.cooker(), packKey)
        cache.waitPublications()
        Swag.require(renderer.imageStreamingStats().changes == 1 and File.exists(packPath))
    }

    // The levels are those of the cook, smallest first, in BC7 where the device samples it.
    let blocks  = gpu.features().samplesFormat(.Bc7) and gpu.features().samplesFormat(.Bc7Srgb)
    let index   = expect Streaming.Pack.Index.load(packPath)
    let texture = index.find("texture")
    Swag.require(index.producer == TextureCook.cooker().producer() and index.partCount(texture) == 8)
    let detail = expect Streaming.Pack.Index.load(Path.combine(directory, Cook.Cache.fileName(TextureCook.mip0Cooker(), packKey)))
    let mip0 = detail.find(TextureCook.Resource)
    Swag.require(detail.producer == TextureCook.mip0Cooker().producer() and detail.partCount(mip0) == 1)
    let cook = TextureCook.create(true, blocks ? .Bc7 : .Rgba8, linearLight: true)
    Swag.require(index.key == packKey.value64())
    let source = expect Pixel.Image.decode((expect File.readAllBytes(path.toString())).toSlice())
    let cooked = expect cook.cook(source)
    Swag.require(cooked.format == (blocks ? Prism.TextureFormat.Bc7 : .Rgba8) and cooked.levels.count == 9)

    // The second renderer streams the pack: the tail (levels 2 to 8), then levels 1 and 0.
    scope
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        renderer.setImageUploadBudget(1)
        var scene = streamedSquare(path)
        expect renderer.upload(ref scene)

        // Make the remaining requests wait for the buffer used by the preceding upload.
        renderer.imageStreaming!.uploads.budget = 4096
        discard drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.drawable == 1)
        Swag.require(renderer.imageStreamingStats().changes == 1)
        let warm  = drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)
        let stats = renderer.imageStreamingStats()
        Swag.require(stats.changes == 3 and stats.failed == 0)
        Swag.require(stats.mappedUploadBytes == index.resourceSize(texture) + detail.resourceSize(mip0))
        requireSameFrame(cold, warm)

        let detailBytes = detail.resourceSize(mip0)
        renderer.setImageMemoryBudget(stats.resident - detailBytes)
        discard drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.evicted == 1)
        let lowered = renderer.imageStreamingStats()
        Swag.require(lowered.drawable == 1 and lowered.complete == 0)
        Swag.require(lowered.resident == stats.resident - detailBytes)
        Swag.require(lowered.mappedUploadBytes == stats.mappedUploadBytes)

        renderer.setImageMemoryBudget(stats.resident)
        requireSameFrame(warm, drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1))
        let restored = renderer.imageStreamingStats()
        Swag.require(restored.mappedUploadBytes - lowered.mappedUploadBytes == detailBytes,
                     "reopening mip zero staged bytes that could be mapped")

        // The same drop must release the entire texture if the smaller replacement cannot be allocated.
        scope
        {
            renderer.finishFrames()
            let create = Gpu.Diagnostics.exchangeImageCreateEntry(device, ref refuseStreamedImageCreate)
            defer discard Gpu.Diagnostics.exchangeImageCreateEntry(device, create)
            renderer.setImageMemoryBudget(stats.resident - detailBytes)
            let released = func|renderer = ref renderer|()->bool
            {
                discard expect renderer.serviceStreaming()
                return renderer.imageStreamingStats().evicted > 1
            }

            Threading.waitUntil("the denied mip drop releases the old image", released)
            Swag.require(renderer.imageStreamingStats().drawable == 0 and renderer.imageStreamingStats().resident == 0)
            Swag.require(renderer.imageStreamingStats().evicted == 1 + cooked.levels.count)
        }

        renderer.setImageMemoryBudget(stats.resident)
        requireSameFrame(warm, drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1))
        let reloaded = renderer.imageStreamingStats()
        Swag.require(reloaded.mappedUploadBytes - restored.mappedUploadBytes == stats.mappedUploadBytes,
                     "reopening all mips staged bytes that could be mapped")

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
    }

    // Close the reader before truncating the pack. The next renderer cooks it to the same frame.
    var bytes = expect File.readAllBytes(packPath.toString())
    bytes.resize(bytes.count - 1)
    discard expect File.writeAllBytes(packPath.toString(), bytes.toSlice())
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    var damaged  = streamedSquare(path)
    expect renderer.upload(ref damaged)
    renderer.setImageUploadBudget(64 * 1024 * 1024)
    let again = drawUntil(gpu, ref renderer, ref damaged, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1 or stats.failed == 1)
    Swag.require(renderer.imageStreamingStats().failed == 0)
    requireSameFrame(cold, again)
}

// A successful Vulkan cook publishes its own pack and streams the same result on the next run.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let directory    = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = writeCookFile(directory, 37, 19)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var scene = streamedSquare(path)
    var cold: Pixel.Image

    scope
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 60_000, vulkanBc7: true}})
        expect renderer.upload(ref scene)
        renderer.imageStreaming!.vulkanBc7!.validation = true
        cold = drawUntil(gpu, ref renderer, ref scene, target, func(stats: ImageStreamingStats)->bool => stats.complete == 1)
        let image = streamed(ref renderer, 0)
        let cache = unwrap renderer.cookCache
        cache.waitPublications()
        let verified = cache.stats().sources
        Swag.require(verified.hashed == 1 and verified.bytesHashed == scene.imageFiles[0].size)
        Swag.require(not image.cook.cpuKey.isEmpty() and image.cook.key != image.cook.cpuKey)
        Swag.require(File.exists(cache.localPath(TextureCook.cooker(), image.cook.key)))
        Swag.require(not File.exists(cache.localPath(TextureCook.cooker(), image.cook.cpuKey)))
        Swag.require(renderer.imageStreaming!.vulkanBc7!.device!.stats().validationMessages == 0)
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 60_000, vulkanBc7: true}})
    expect renderer.upload(ref scene)
    let warm = drawUntil(gpu, ref renderer, ref scene, target, func(stats: ImageStreamingStats)->bool => stats.complete == 1)
    Swag.require(streamed(ref renderer, 0).pack != null)
    Swag.require(not renderer.imageStreaming!.vulkanBc7!.opened)
    requireSameFrame(cold, warm)
}

// Already cached texture mips can become resident while a cold Vulkan BC7 encode is held.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    const ColdImages = 4_u32
    var scene = texturedSquares(ColdImages + 1, {})
    for index in ColdImages + 1
    {
        let input = Path.combine(directory, Format.toString("input-%", index))
        addImageFile(ref scene, writeCookFile(input.toString(), 47 + cast(s32, index), 28))
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {directory: directory, racyWindow: 0, vulkanBc7: true}})
    expect renderer.upload(ref scene)
    let images = unwrap renderer.imageStreaming
    let encoder = unwrap images.vulkanBc7
    let warm = ref images.images[0]
    renderer.setImageStreamingActive(0, true)
    Threading.waitUntil("the test texture is cooked", func|renderer = ref renderer, warm|()->bool
    {
        discard expect renderer.serviceStreaming()
        return warm.stage == .Complete
    })
    renderer.cookCache!.waitPublications()
    renderer.setImageStreamingActive(0, false)
    Threading.waitUntil("the test texture is dormant again", func|renderer = ref renderer, warm|()->bool
    {
        discard expect renderer.serviceStreaming()
        return warm.stage == .Dormant and warm.residentBytes == 0
    })

    let slots = Math.min(ColdImages, images.loader.options.maxDecodesInFlight)
    var resident = false
    var blocked, queued: u32
    var tailMicros: u64
    scope
    {
        // Hold the same lock as an encoder waiting for submission and readback.
        encoder.mutex.lock()
        defer encoder.mutex.unlock()
        for index in 1 until slots + 1
        {
            renderer.setImageStreamingActive(index, true)
            let cold = ref images.images[index]
            Threading.waitUntil("the cold texture has missed both recipe lookups", func|renderer = ref renderer, cold|()->bool
            {
                discard expect renderer.serviceStreaming()
                return cold.stage != .Dormant and cold.stage != .Paused and cold.stage != .Header
            })
        }

        renderer.setImagePriority(0, 64)
        renderer.setImageStreamingActive(0, true)
        var timer: Time.Stopwatch
        timer.start()
        while timer.elapsedMicroseconds() < 3_000_000 and warm.residentBytes == 0
        {
            discard expect renderer.serviceStreaming(viewDemandOnly: true)
            Threading.Thread.sleep(1_ms)
        }

        tailMicros = timer.elapsedMicroseconds()
        resident = warm.residentBytes != 0 and warm.pack != null
        for index in 1 until slots + 1
        {
            let state = images.loader.state(images.images[index].whole)
            if state == .Decoding
            {
                blocked += 1
            }
            else if state == .Queued
            {
                queued += 1
            }
        }
    }

    Swag.require(resident, Format.toString("a cached tail starved behind % decoding requests", blocked))
    Swag.require(blocked == 1 and queued == slots - 1, "other BC7 cooks consumed texture staging or decode slots")
    Console.printf("Vulkan BC7 held: cached tail resident after % us with % encoding and % queued\n", tailMicros, blocked, queued)

    Threading.waitUntil("the queued BC7 cooks complete after release", func|renderer = ref renderer, images, slots|()->bool
    {
        discard expect renderer.serviceStreaming(viewDemandOnly: true)
        for index in 1 until slots + 1
        {
            if images.images[index].stage != .Complete
            {
                return false
            }
        }

        return true
    })
}

// An image streamed whole from a file without levels, by a renderer without a cache, gets every
// smaller level its sampler reads: they hold what the device builds for an image uploaded with
// the scene.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-levels-%{X016}", Guid64.random().value))
    defer catch Directory.delete(directory, true)
    let path   = writeCookFile(directory, 300, 200)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var streamed = streamedSquare(path)
    expect renderer.upload(ref streamed)
    discard drawUntil(gpu, ref renderer, ref streamed, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)

    var reference = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var uploaded  = texturedSquare({})
    uploaded.images.add(expect Pixel.Image.decode((expect File.readAllBytes(path.toString())).toSlice()))
    expect reference.upload(ref uploaded)
    discard drawFrame(gpu, ref reference, ref uploaded, target)
    for level in 9_u32
    {
        let actual   = expect Prism.readTexture(gpu, {renderer.colorTextures[0], level})
        let expected = expect Prism.readTexture(gpu, {reference.colorTextures[0], level})
        Swag.require(actual.width == Math.max(300 >> level, 1) and
                     actual.width == expected.width and
                     actual.height == expected.height)
        Swag.require(actual.pixels.toSlice() == expected.pixels.toSlice(), Format.toString("level % of the streamed image differs", level))
    }
}

// A source referenced as both color and material data must keep separate filtered RGB mips.
// A warm pack must produce the same two chains as the cold cook.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "shared-checker.png")
    expect Directory.create(directory, true)
    var image = Pixel.Image.create(128, 8, .RGBA8)
    let texels = image.pixels.storage()
    for y in cast(u32, image.height)
    {
        for x in cast(u32, image.width)
        {
            let light = (x + y) & 1
            let level = light ? 255_u8 : 0_u8
            let alpha = light ? 192_u8 : 64_u8
            let start = (cast(u64, y) * cast(u32, image.width) + x) * 4
            texels[start]     = level
            texels[start + 1] = level
            texels[start + 2] = level
            texels[start + 3] = alpha
        }
    }

    discard expect File.writeAllBytes(path.toString(), expect image.encode("shared-checker.png"))
    let target = expect gpu.createTarget({width: 192, height: 192})
    defer gpu.destroyTarget(target)
    var scene = streamedSquare(path)
    scene.materials[0].setTexture(.MetallicRoughness, {texture: 0})
    for pass in 2
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {directory: directory, racyWindow: 0}})
        expect renderer.upload(ref scene)
        let stream = ref renderer.imageStreaming!.images[0]
        Swag.require(stream.colorUse and stream.dataUse)
        stream.cook.format = .Rgba8
        renderer.setImageStreamingActive(0, true)
        discard drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)
        Swag.require((streamed(ref renderer, 0).pack != null) == (pass == 1))
        if pass == 1
        {
            let stats = renderer.imageStreamingStats()
            Swag.require(stats.mappedUploadBytes + 128 * 8 * 4 == stats.resident,
                         "the warm pack should store the shared base once and both filtered mips")
        }

        renderer.cookCache!.waitPublications()

        let color = expect Prism.readTexture(gpu, {renderer.colorTextures[0], level: 1})
        let data = expect Prism.readTexture(gpu, {renderer.dataTextures[0], level: 1})
        requireTexel(color, 0, 0, {188.0 / 255, 188.0 / 255, 188.0 / 255, 128.0 / 255}, 0.002)
        requireTexel(data, 0, 0, {128.0 / 255, 128.0 / 255, 128.0 / 255, 128.0 / 255}, 0.002)
        let colorBase = expect Prism.readTexture(gpu, {renderer.colorTextures[0]})
        let dataBase = expect Prism.readTexture(gpu, {renderer.dataTextures[0]})
        requireSameFrame(colorBase, dataBase)
    }

    let authoredPath = writeLevelsFile()
    defer catch File.delete(authoredPath)
    var authored = streamedSquare(authoredPath)
    authored.materials[0].setTexture(.MetallicRoughness, {texture: 0})
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    expect renderer.upload(ref authored)
    discard drawUntil(gpu, ref renderer, ref authored, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)
    requireLevels(gpu, ref renderer, 0, 0, 0)
    let color = expect Prism.readTexture(gpu, {renderer.colorTextures[0], level: 1})
    let data  = expect Prism.readTexture(gpu, {renderer.dataTextures[0], level: 1})
    requireSameFrame(color, data)
}

// A settled texture can drop and regain detail when only streaming service is called.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let path = writeLevelsFile()
    defer catch File.delete(path)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var scene = streamedSquare(path)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    discard drawUntil(gpu, ref renderer, ref scene, target, func(stats: Prism.ImageStreamingStats)->bool => stats.complete == 1)
    renderer.finishFrames()

    let quiet = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming())
    Threading.waitUntil("the full texture settles", quiet)
    let fine = renderer.imageStreamingStats()
    renderer.setImageMemoryBudget(1)
    Swag.require(expect renderer.serviceStreaming(), "the new image budget was ignored while idle")
    Threading.waitUntil("the texture sheds detail without another draw", quiet)
    let small = renderer.imageStreamingStats()
    Swag.require(small.drawable == 1 and small.resident < fine.resident and small.evicted > fine.evicted)
    Swag.require(small.tailBytes == small.resident and small.minimumResidentBytes == small.tailBytes)
    Swag.require(small.budgetDeficit == small.tailBytes - 1)
    requireLevels(gpu, ref renderer, 0, 1, 0)
    for _ in 8
    {
        Swag.require(not (expect renderer.serviceStreaming()))
    }

    let held = renderer.imageStreamingStats()
    Swag.require(held.changes == small.changes and held.loader.bytesRead == small.loader.bytesRead)

    renderer.setImageMemoryBudget(fine.resident)
    Swag.require(expect renderer.serviceStreaming())
    Threading.waitUntil("the texture regains mip zero without another draw", quiet)
    let recovered = renderer.imageStreamingStats()
    Swag.require(recovered.complete == 1 and recovered.budgetDeficit == 0 and renderer.isStreamingSettled())
    requireLevels(gpu, ref renderer, 0, 0, 0)
}

// A single camera change or a priority edit can request detail with every loader idle.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let path = writeLevelsFile()
    defer catch File.delete(path)
    let target = expect gpu.createTarget({width: 384, height: 384})
    defer gpu.destroyTarget(target)
    let scene = streamedSquare(path)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var near: Prism.OrbitCamera
    near.fit(scene.bounds())
    var far = near
    far.distance    *= 32
    far.sceneRadius *= 32

    for moveCamera in [false, true]
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
        expect renderer.upload(ref scene)
        renderer.setImageStreamingActive(0, true)
        let quiet = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming(viewDemandOnly: true))
        Threading.waitUntil("the texture tail settles without a view", quiet)
        let planner = unwrap renderer.imageStreaming!.planner
        for _ in 3
        {
            expect renderer.render(ref world, far, target, {})
            renderer.finishFrames()
            planner.work.wait()
        }

        Threading.waitUntil("the distant view needs only the texture tail", quiet)
        let tail = renderer.imageStreamingStats()
        Swag.require(tail.drawable == 1 and tail.complete == 0 and tail.visible == 1)

        if moveCamera
        {
            expect renderer.render(ref world, near, target, {})
            renderer.finishFrames()
            planner.work.wait()
        }
        else
        {
            renderer.setImagePriority(0, 256)
        }

        Swag.require(expect renderer.serviceStreaming(viewDemandOnly: true), "new image demand was ignored while streaming was idle")
        Threading.waitUntil("the texture reaches mip zero without another draw", quiet)
        Swag.require(renderer.imageStreamingStats().complete == 1)

        let camera = moveCamera ? near : far
        expect renderer.render(ref world, camera, target, {})
        renderer.finishFrames()
        planner.work.wait()
        Swag.require(renderer.isStreamingSettled(), "an identical view must stay settled")
    }
}

// A surface culled and measured only on the GPU can request new texture detail in the final frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.Renderer.supportsInstanceCulling(gpu.features())
    {
        return
    }

    let path = writeLevelsFile()
    defer catch File.delete(path)
    let target = expect gpu.createTarget({width: 768, height: 768})
    defer gpu.destroyTarget(target)
    let scene = streamedSquare(path)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var near: Prism.OrbitCamera
    near.fit(scene.bounds())
    var far = near
    far.distance    *= 32
    far.sceneRadius *= 32

    let feed = expect gpu.createTarget({width: 32, height: 32, sampled: true})
    defer gpu.destroyTarget(feed)
    for borrowed in [false, true]
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
        renderer.settings.gpuCulling = true
        expect renderer.upload(ref scene)
        renderer.setImageStreamingActive(0, true)
        let quiet = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming(viewDemandOnly: true))
        Threading.waitUntil("the texture tail settles without a view", quiet)
        for _ in 6
        {
            expect renderer.render(ref world, far, target, {})
        }

        renderer.finishFrames()
        Threading.waitUntil("the distant GPU view needs only the texture tail", quiet)
        let tail = renderer.imageStreamingStats()
        Swag.require(tail.visible == 1 and tail.drawable == 1 and tail.complete == 0)

        var state = ref renderer.viewState
        var nearView, farView: Prism.RenderViewHandle
        defer
        {
            if borrowed
            {
                renderer.destroyView(nearView)
                renderer.destroyView(farView)
            }
        }

        if borrowed
        {
            nearView = renderer.createView()
            farView = renderer.createView()
            let bindings: [1] Prism.ViewTexture = [{material: 0, target: feed}]
            var views: [2] Prism.RenderView = [{view: farView, camera: far, target: feed, settings: renderer.settings},
                                               {view: nearView, camera: near, target: target, settings: renderer.settings, textures: bindings}]
            expect renderer.renderViews(ref world, views)
            expect renderer.frames.waitIdle(gpu)
            Threading.waitUntil("the batch with an overridden near texture settles", quiet)
            Swag.require(renderer.imageStreamingStats().complete == 0,
                         "the near view should not request detail for an image it overrides")
            views[1].textures = []
            expect renderer.renderViews(ref world, views)
            state = unwrap renderer.stateOf(nearView)
        }
        else
        {
            expect renderer.render(ref world, near, target, {})
        }

        renderer.finishFrames()
        expect renderer.frames.waitIdle(gpu)
        let culling = ref state.gpuCulling
        Swag.require(culling.instanced)
        let buffer = ref culling.buffers[culling.current]
        Swag.require(buffer.imageDemand and buffer.demandPrimitives == 1)
        expect gpu.invalidateBuffer(buffer.readback, 0, Prism.GpuCulling.DemandWords * #sizeof(u32))
        Swag.require(cast #bit (f32, buffer.readbackData[0]) > 0)

        Threading.waitUntil("the texture from the final GPU view settles without another draw", quiet)
        Swag.require(renderer.imageStreamingStats().complete == 1,
                     "the final instance demand did not request mip zero")
        Swag.require(renderer.isStreamingSettled())
    }
}

// A released texture read can return its pack lease after the last image has stopped streaming.
struct RetiringTextureRead
{
    source:      Prism.Streaming.MemorySource
    entered:     Swag.AtomicFlag
    read:        maybe *Prism.Streaming.Read
    completions: maybe *Prism.Streaming.CompletionQueue
}

impl Prism.Streaming.ISource for RetiringTextureRead
{
    mtd impl decompresses(_: Prism.Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Prism.Streaming.Read), completions: *Prism.Streaming.CompletionQueue)
    {
        Swag.require(reads.count == 1)
        .read = reads[0]
        .completions = completions
        discard .entered.raise()
    }
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    expect Prism.Cook.enablePackLeases(directory.toString())
    let path = Path.combine(directory, "texture.pack")
    var writer = Prism.Streaming.Pack.Writer.create(7, 42)
    let payload: [1] [..] const u8 = [cast([..] const u8, "mip0")]
    writer.addRaw(7, "texture", payload, [], 1)
    let bytes = writer.finish()
    let index = expect Prism.Streaming.Pack.Index.parse(bytes.toSlice())
    var storage: RetiringTextureRead
    storage.source.add(path, bytes.toSlice())

    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Prism.Renderer.create(device, {quality: .Reference, streamOnUpload: false})
    let gpu: Prism.IDevice = device
    let images = Prism.ImageStreaming.create(gpu.features(), null, false, device: device, scheduler: renderer.streamingScheduler())
    renderer.imageStreaming = images
    images.images.resize(1)
    let texture = ref images.images[0]
    let pack = Memory.new!{Prism.Streaming.Pack.Source}()
    pack.open(index, path, ref storage, localCook: true)
    Swag.require(pack.packLease.slot != null)
    texture.pack = pack
    texture.whole = images.loader.request({source: pack, resource: "texture", size: 4})
    Threading.waitUntil("the texture pack has an outstanding read", func|storage = ref storage|()->bool => storage.entered.isRaised())
    images.stop(texture)
    images.retirePack(texture)
    Swag.require(images.retiredPacks.count == 1 and not pack.isIdle())
    Swag.require(expect renderer.serviceStreaming(viewDemandOnly: true))

    let read = unwrap storage.read
    let reads: [1] *Prism.Streaming.Read = [read]
    let memory: Prism.Streaming.ISource = ref storage.source
    memory.submit(reads, unwrap storage.completions)
    Threading.waitUntil("the cancelled read completed without a delivery", func|images, pack|()->bool => images.loader.isIdle() and pack.isIdle())
    Swag.require(expect renderer.serviceStreaming(viewDemandOnly: true), "the retired source still holds its pack lease")
    let idle = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming(viewDemandOnly: true))
    Threading.waitUntil("deferred service releases the last texture pack", idle)
    Swag.require(images.retiredPacks.isEmpty() and renderer.isStreamingSettled())
    let lease = expect Prism.Cook.lockPackConversion(path)
    Swag.require(lease.isOpen())
}

// Mesh pack destruction runs on the planner's executor, at most one source per pass.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    expect Prism.Cook.enablePackLeases(directory.toString())
    let first = Path.combine(directory, "first.pack")
    let second = Path.combine(directory, "second.pack")
    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Prism.Renderer.create(device, {quality: .Reference, streamOnUpload: false})
    let scene = expect Prism.Scene.load(testFixturePath("cube.glb"), {deferMeshBuffers: true})
    expect renderer.upload(ref scene)
    let idle = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming())
    Threading.waitUntil("the inactive mesh stream settles", idle)

    let meshes  = unwrap renderer.meshStreaming
    let planner = unwrap meshes.planner
    let mesh    = ref meshes.meshes[0]
    for path in [first.toString(), second.toString()]
    {
        let pack = Memory.new!{Prism.Streaming.Pack.Source}()
        pack.packLease = expect Prism.Cook.PackLease.pin(path)
        Swag.require(pack.packLease.slot != null)
        mesh.pack = pack
        meshes.retireLevelPack(mesh)
    }

    var gate = Sync.Event.create()
    var work: Swag.Work
    planner.scheduler!.submit(ref work, func|gate = ref gate|() { gate.wait() })
    defer
    {
        gate.signal()
        work.wait()
    }

    Swag.require(expect renderer.serviceStreaming(), "deferred service ignored two idle mesh pack sources")
    Threading.waitUntil("the first source is handed to the retirement worker", func|renderer = ref renderer, meshes|()->bool
    {
        Swag.require(expect renderer.serviceStreaming())
        return meshes.retiredPacks.count == 1
    })
    Swag.require(planner.retireWork.isPending() and not renderer.isStreamingSettled())
    gate.signal()
    Threading.waitUntil("both mesh packs retire without another render", idle)
    Swag.require(meshes.retiredPacks.isEmpty() and not planner.retireWork.isPending() and renderer.isStreamingSettled())
    for path in [first.toString(), second.toString()]
    {
        let lease = expect Prism.Cook.lockPackConversion(path)
        Swag.require(lease.isOpen())
    }
}

// A repaired chain replaces its old tail within the logical budget. The tail stays drawable
// during the recook and must not evict detail from a second image when the final sizes fit.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let source = writeCookFile(directory, 512, 512)
    let otherSource = writeLevelsFile()
    defer catch File.delete(otherSource)
    var scene = texturedSquares(2, {})
    addImageFile(ref scene, source)
    addImageFile(ref scene, otherSource)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 512, height: 512})
    defer gpu.destroyTarget(target)

    var packPath: String
    var repairedBytes = 0_u64
    scope
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        expect renderer.upload(ref scene)
        let quiet = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming())
        Threading.waitUntil("the cold texture cook settles", quiet)
        let image = streamed(ref renderer, 0)
        let cache = unwrap renderer.cookCache
        cache.waitPublications()
        packPath      = cache.localPath(TextureCook.cooker(), image.cook.key)
        repairedBytes = image.residentBytes
    }

    // The main pack puts its largest separate mip (level one) in its last chunk.
    var packed = expect File.readAllBytes(packPath)
    let index = expect Streaming.Pack.Index.parse(packed.toSlice())
    let resource = index.find(TextureCook.Resource)
    let chunks = index.resourceChunks(resource)
    let damaged = index.chunk(chunks.first + chunks.count - 1)
    let mip = index.part(resource, index.partCount(resource) - 1)
    Swag.require(damaged.start >= mip.offset and damaged.start < mip.offset + mip.size)
    packed[damaged.fileOffset + damaged.storedSize / 2] ^= 1
    discard expect File.writeAllBytes(packPath, packed.toSlice())

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {directory: directory, racyWindow: 0}})
    renderer.settings.gpuCulling = false
    expect renderer.upload(ref scene)
    renderer.setImageStreamingActive(0, true)
    renderer.setImageStreamingActive(1, true)
    let quiet = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming(viewDemandOnly: true))
    Threading.waitUntil("both texture tails are drawable", quiet)
    let repair = streamed(ref renderer, 0)
    let other  = streamed(ref renderer, 1)
    Swag.require(repair.pack != null and repair.resident == repair.tailFirst and repair.tailFirst > 1)
    // Verify the warmed pack's payload as the source would for a shared pack.
    repair.pack.localCook = false
    let tailBytes = repair.residentBytes
    Swag.require(tailBytes > 0 and tailBytes < repairedBytes)

    var camera: OrbitCamera
    camera.fit(squareBounds(1))
    expect renderer.render(ref world, camera, target, {})
    renderer.finishFrames()
    Threading.waitUntil("the unaffected image has all its mips", quiet)
    Swag.require(other.resident == 0)
    let keptBytes = other.residentBytes
    renderer.setImageMemoryBudget(repairedBytes + keptBytes)
    Threading.waitUntil("the exact logical budget settles with both images", quiet)
    let before = renderer.imageStreamingStats()
    Swag.require(other.residentBytes == keptBytes and repair.residentBytes == tailBytes)

    camera.fit(squareBounds(0))
    camera.distance *= 0.4
    renderer.setImagePriority(0, 32)
    expect renderer.render(ref world, camera, target, {})
    renderer.finishFrames()
    Threading.waitUntil("the damaged fine mip is repaired", quiet)
    let images = unwrap renderer.imageStreaming
    Swag.require(images.loader.stats().failed > 0,
                 Format.toString("the damaged mip never failed: resident %, target %, repaired % bytes", repair.resident, repair.target, repair.residentBytes))
    Swag.require(repair.residentBytes == repairedBytes and renderer.imageStreamingStats().failed == 0)
    Swag.require(other.residentBytes == keptBytes and renderer.imageStreamingStats().evicted == before.evicted,
                 "a replacement that fits evicted detail from the unaffected texture")
    Swag.require(repair.pack != null and repair.levels.levelCount > 1 and renderer.memoryReport().imageFixed == 0,
                 "the repaired image kept its full chain as fixed residency")
    let failed = images.loader.stats().failed
    expect renderer.render(ref world, camera, target, {})
    let full = expect Prism.readTarget(gpu, target)
    renderer.finishFrames()

    renderer.setImageStreamingActive(1, false)
    renderer.setImageMemoryBudget(tailBytes)
    Threading.waitUntil("the repaired texture can evict its fine levels in the same activation", quiet)
    Swag.require(repair.residentBytes == tailBytes and repair.resident == repair.tailFirst)

    renderer.setImageMemoryBudget(repairedBytes)
    Threading.waitUntil("the repaired pack supplies its evicted mips again", quiet)
    Swag.require(repair.residentBytes == repairedBytes and repair.resident == 0)
    Swag.require(images.loader.stats().failed == failed)
    expect renderer.render(ref world, camera, target, {})
    requireSameFrame(full, expect Prism.readTarget(gpu, target))
    renderer.finishFrames()
    Threading.waitUntil("the repaired texture settles after the last draw", quiet)
    Swag.require(renderer.isStreamingSettled())
}

func checkMappedAdmission(device: *VulkanDevice, largeCount, passes: u32)
{
    const MiB = 1024 * 1024_u64
    const KiB = 1024_u64
    var source: Prism.Streaming.MemorySource
    let larger = "large-texture.pack"
    let small  = "small-texture.pack"
    var bytes: Array!{u8}
    bytes.resize(64 * KiB)
    bytes[0] = 0x29
    var largeWriter = Prism.Streaming.Pack.Writer.create(7, 42)
    largeWriter.addRaw(7, TextureCook.Resource, [bytes.toSlice()], [], 1)
    let largeFile = largeWriter.finish()
    source.add(larger, largeFile.toSlice())
    var smallWriter = Prism.Streaming.Pack.Writer.create(7, 43)
    smallWriter.addRaw(7, TextureCook.Resource, [bytes.toSlice()[0 until 4 * KiB]], [], 1)
    let smallFile = smallWriter.finish()
    source.add(small, smallFile.toSlice())
    let largeIndex = expect Prism.Streaming.Pack.Index.parse(largeFile.toSlice())
    let smallIndex = expect Prism.Streaming.Pack.Index.parse(smallFile.toSlice())

    var renderer = expect Prism.Renderer.create(device, {quality: .Reference, streamOnUpload: false})
    let images = Prism.ImageStreaming.create(device.features(), null, false, device: device, scheduler: renderer.streamingScheduler())
    renderer.imageStreaming = images
    images.untimed = true
    images.uploads.budget = 128 * KiB
    let held = unwrap expect images.uploads.acquire(112 * KiB)
    defer discard held.released.raise()
    images.images.resize(largeCount + 1)
    images.imageCount = largeCount + 1
    let plan = unwrap images.planner
    plan.sample.resize(largeCount + 1)
    for ref image, number in images.images
    {
        let large = number < largeCount
        let path = large ? larger : small
        let size = large ? 64 * KiB : 4 * KiB
        let side = large ? 256_u32 : 64_u32
        let pack = Memory.new!{Prism.Streaming.Pack.Source}()
        pack.open(large ? largeIndex : smallIndex, path, ref source, localCook: true)
        image.pack = pack
        image.levels = {side, side, 2, .Rgba8}
        image.levels.ranges.add({})
        image.levels.ranges.add({offset: 0, size: size})
        image.stage = .Levels
        image.priority = 1
        image.tailFirst = 1
        image.resident = 2
        image.colorUse = true
        images.openLevelRequests(image)
        images.active.add(cast(u32, number))
    }

    let fitting = ref images.images[largeCount]
    for pass in passes
    {
        images.buildPlan(plan, 8 * MiB, MiB)
        Swag.require(plan.mapped.count == largeCount + 1 and plan.mapped.back() == largeCount)
        expect renderer.takeImagePlan(images, plan, 8 * MiB, MiB, false)
        Swag.require(fitting.requests[1].isValid() == (pass + 1 == passes))
        Swag.require(images.requestAttempts <= ImageStreaming.ImageRequestAttemptsPerFrame)
    }

    Swag.require(images.requestsMade == 1 and images.uploads.bytes == 116 * KiB)
    Swag.require(not images.images[0].requests[1].isValid())
    images.loader.waitFor(fitting.requests[1])
    let fitted = images.loader.data(fitting.requests[1])
    Swag.require(fitted.count == 4 * KiB and fitted[0] == 0x29)
    Console.printf("mapped admission: 4 KiB tail starts in % pass(es) behind % refused tails\n", passes, largeCount)

    discard held.released.raise()
    images.buildPlan(plan, 8 * MiB, MiB)
    expect renderer.takeImagePlan(images, plan, 8 * MiB, MiB, false)
    var resumed: Streaming.Request
    for image in images.images.toSlice()[0 until largeCount] where image.requests[1].isValid()
    {
        resumed = image.requests[1]
        break
    }

    Swag.require(resumed.isValid())
    images.loader.waitFor(resumed)
    let recovered = images.loader.data(resumed)
    Swag.require(recovered.count == 64 * KiB and recovered[0] == 0x29)
}

// A fitting tail can progress both inside the scan window and beyond it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    checkMappedAdmission(device, 48, 1)
    checkMappedAdmission(device, 132, 2)
}

// A ready small tail can publish while an unrelated drop is still preparing its replacement.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    const KiB = 1024_u64
    const DeviceCap = 256 * 1024 * KiB
    var files = documentFiles()
    let original = writeLevelsFile(0)
    let larger   = writeLevelsFile(1)
    defer catch File.delete(original.toString())
    defer catch File.delete(larger.toString())
    var pixels = Pixel.Image.create(16, 16, .RGBA8)
    pixels.fill(Pixel.Color.fromRgb(255, 0, 0))
    let encoded = expect pixels.encode("small.ktx2")
    let smaller = files.write("small.ktx2", unwrap encoded.toSlice())
    var scene = texturedSquares(3, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    addImageFile(ref scene, original)
    addImageFile(ref scene, larger)
    addImageFile(ref scene, smaller)

    let device = openTestDevice({validation: true, memoryBudget: DeviceCap})
    defer closeTestDevice(device)
    var snapshot: ProfileSnapshot
    snapshot.durationMs = 60_000
    snapshot.collecting.store(snapshotNow())
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.settings.shadows.enabled = false
    expect renderer.upload(ref scene)
    let images = unwrap renderer.imageStreaming
    images.loader.profileCapture = ref snapshot
    renderer.setImageStreamingActive(0, true)
    let planner = unwrap images.planner
    let old = ref images.images[0]
    let large = ref images.images[1]
    let small = ref images.images[2]
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, renderer.imageMemoryBudget,
                  func(renderer: *Renderer)->bool => streamed(renderer, 0).stage == .Complete)
    renderer.finishFrames()

    images.invalidatePlan()
    const FreeBytes = 4 * KiB
    let budget = old.residentBytes + FreeBytes
    renderer.setImageMemoryBudget(budget)
    renderer.setImageStreamingActive(1, true)
    renderer.setImageStreamingActive(2, true)

    func delivery(image: *const StreamedImage)->Streaming.Request
    {
        if image.stage == .Whole
        {
            return image.whole
        }

        return image.stage == .Levels and image.tailFirst < image.requests.count ? image.requests[image.tailFirst] : Streaming.Request{}
    }

    Threading.waitUntil("both incoming tails have decoded bytes", func|images, budget, large, small|()->bool
    {
        images.prepareReads(budget)
        return images.loader.state(delivery(large)) == .Ready and images.loader.state(delivery(small)) == .Ready
    })

    for image in [large, small]
    {
        let head = readLevelsHeader(images.loader.data(delivery(image)))
        let desc = TextureDesc{width: head.width, height: head.height, format: head.format, levels: head.levels}
        var replacements: [2] ImageReplacement
        Swag.require(not expect images.prepareReplacement(image, image.tailFirst, false, desc, head.normalZ, ref replacements))
        let prepared = unwrap image.preparation
        prepared.waitForPreparation()
        Swag.require(not expect images.prepareReplacement(image, image.tailFirst, false, desc, head.normalZ, ref replacements))
        prepared.waitForPreparation()
        Swag.require(prepared.needsViews())
    }

    var gate = Sync.Event.create()
    var worker: Swag.Work
    Gpu.Diagnostics.submitImageWork(device, ref worker, func|ref gate|() { gate.wait() })
    defer
    {
        gate.signal()
        worker.wait()
    }

    let smallLoad = images.loader.readyProfile(delivery(small), "inspect fixture load").work.loadId
    let largeLoad = images.loader.readyProfile(delivery(large), "inspect fixture load").work.loadId
    Swag.require(smallLoad and largeLoad and smallLoad != largeLoad)
    func publications(snapshot: *ProfileSnapshot, loadId: u64)->u32
    {
        Sync.scopedLock(ref snapshot.streamMutex)
        var count = 0_u32
        for ref span in snapshot.streaming where span.loadId == loadId and span.name == "Publish streamed texture"
        {
            Swag.require(span.assetType == .Texture)
            count += 1
        }

        return count
    }

    var passes = 0_u32
    for _ in 32 where not small.residentBytes
    {
        discard expect renderer.serviceStreaming()
        planner.work.wait()
        if small.transfer.sequence
        {
            Swag.require(publications(ref snapshot, smallLoad) == 0)
            let sequence = small.transfer.sequence
            Threading.waitUntil("the independent transfer completes", func|device, sequence|()->bool
            {
                device.collectStreamTransfers()
                return device.streamDone(sequence)
            })
        }

        passes += 1
    }

    Console.printf("independent texture tail: drop pending %, small bytes %, large bytes %, service passes %\n",
                   images.dropsPending, small.residentBytes, large.residentBytes, passes)
    Swag.require(images.dropsPending and old.preparation and old.preparation.isPending())
    Swag.require(old.resident == 0 and small.residentBytes > 0 and not large.residentBytes)
    Swag.require(images.residentBytes <= budget)
    Swag.require(publications(ref snapshot, smallLoad) == 1 and publications(ref snapshot, largeLoad) == 0)
    let texels = expect Prism.readTexture(gpu, {renderer.colorTextures[2]})
    requireTexel(texels, 0, 0, {1, 0, 0, 1}, 0.002)
    gate.signal()
    worker.wait()
    Threading.waitUntil("the larger image publishes after the drop", func|renderer = ref renderer, large|()->bool
    {
        discard expect renderer.serviceStreaming()
        return large.residentBytes != 0
    })
    Swag.require(old.resident >= old.tailFirst and small.residentBytes > 0 and images.residentBytes <= budget)
    Swag.require(device.stats().peakAllocatedBytes <= DeviceCap)
    Swag.require(publications(ref snapshot, largeLoad) == 1)
}

// A whole image cannot monopolize the per-frame upload allowance while the
// Vulkan heap has room for only the other image's authored tail.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const MiB = 1024 * 1024_u64
    const Budget = 64 * MiB
    const TailUpload = 87_380_u64
    var files = documentFiles()
    var pixel = Pixel.Image.create(1024, 1024, .RGBA8)
    pixel.fill(Pixel.Color.fromRgb(255, 0, 0))
    var encoded = expect pixel.encode("whole.png")
    encoded.makeLinear()
    let whole = files.write("whole.png", unwrap encoded.toSlice())
    let tail = writeLevelsFile()
    defer catch File.delete(tail.toString())
    var scene = texturedSquares(2, {})
    addImageFile(ref scene, whole)
    addImageFile(ref scene, tail)

    let device = openTestDevice({validation: true, shaderFallbacks: false, memoryBudget: Budget})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.setImageUploadBudget(TailUpload)
    renderer.setImageMemoryBudget(TailUpload)
    expect renderer.upload(ref scene)
    let images  = unwrap renderer.imageStreaming
    let planner = unwrap images.planner
    waitForStreamLoader(ref images.loader)
    images.prepareReads(Swag.U64.Max)
    waitForStreamLoader(ref images.loader)
    let large = ref images.images[0]
    let small = ref images.images[1]
    Swag.require(images.loader.state(large.whole) == .Ready and images.loader.state(small.requests[small.tailFirst]) == .Ready)
    planner.demandFrame = 1
    planner.demand[0] = {1, 8, 1}
    planner.demand[1] = {1, 8, 0.25}
    planner.demanded.add(0)
    planner.demanded.add(1)

    const Room = 3 * MiB
    let initial = device.stats()
    var filler = expect gpu.createBuffer({size: Budget - initial.allocatedBytes - Room, usage: .Storage}, [])
    defer gpu.destroyBuffer(filler)

    Threading.waitUntil("the tail publishes while Vulkan denies the whole texture", func|renderer = ref renderer, small, device, denied = initial.budgetDenials|()->bool
    {
        discard expect renderer.serviceStreaming()
        return small.resident == small.tailFirst and device.stats().budgetDenials > denied
    })

    Swag.require(large.stage == .Whole and large.baseUploadRetryFrame != 0)
    Swag.require(renderer.imageStreamingStats().resident == TailUpload)

    let firstPlan = images.frame
    let before = device.stats().budgetDenials
    let read = images.loader.stats().bytesRead
    Threading.waitUntil("streaming services 24 plans while the heap is full", func|renderer = ref renderer, images, planner, large, firstPlan|()->bool
    {
        Swag.require(expect renderer.serviceStreaming())
        planner.work.wait()
        large.preparation?.waitForPreparation()
        return images.frame >= firstPlan + 24
    })
    let denied = device.stats().budgetDenials - before
    Console.printf("refused Vulkan whole image: % denials in % plans, % tail bytes resident under a % byte cap\n",
                   denied, images.frame - firstPlan, TailUpload, Budget)
    Swag.require(denied > 0 and denied <= 6 and images.loader.stats().bytesRead == read)
    Swag.require(large.stage == .Whole and small.resident == small.tailFirst)

    gpu.destroyBuffer(filler)
    filler = {}

    // The read back needs room of its own, and no service has run since the heap was full.
    requireLevels(gpu, ref renderer, 1, 1, 0)
    Threading.waitUntil("the whole texture publishes when Vulkan has room", func|renderer = ref renderer, large|()->bool
    {
        discard expect renderer.serviceStreaming()
        return large.stage == .Complete
    })

    Swag.require(renderer.imageStreamingStats().drawable == 2 and device.stats().peakAllocatedBytes <= Budget)
}
