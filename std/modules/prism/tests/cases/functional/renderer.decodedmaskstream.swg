#global private

using Core

impl Renderer
{
    mtd testStreamingOverlap()->bool => .streamingAllowsOverlap(ref .settings)
}

// Disabling cooking keeps the source image as level zero and reports no cook,
// while its pixel conversion still happens away from upload.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    let expected = scene.images[0].flipped()
    var activity: ViewActivityLog
    var renderer = expect Renderer.create(gpu, {cook: {enabled: false}})
    renderer.activity = ref activity
    expect renderer.upload(ref scene)
    let streams = unwrap renderer.imageStreaming
    Swag.require(streams.images[0].stage == .WaitingCook and renderer.isImagePlaceholder(renderer.colorEntries[0]))
    let workspace = Cook.addWorkingBytes(0, cast(u64, expected.width) * cast(u64, expected.height), 32)
    Threading.waitUntil("the uncooked image workspace is available", func|workspace|()->bool
                        => Cook.availableCookMemory(Cook.DefaultMemoryBudget, .Textures) >= workspace)
    streams.readDeliveries()
    let request = streams.images[0].whole
    var delivered: Array!{Streaming.Request}
    Threading.waitUntil("the uncooked image is ready", func|streams, request, delivered = ref delivered|()->bool
    {
        streams.loader.pump(delivered)
        return streams.loader.state(request) == .Ready
    })
    let bytes = streams.loader.data(request)
    let head = readLevelsHeader(bytes)
    Swag.require(head.levels == 0 and bytes[#sizeof(StreamedLevels) until] == expected.pixels.toSlice())
    Swag.require(activity.cooks[cast(u32, ViewCook.Textures)].queued == 0)
    Swag.require(activity.cooks[cast(u32, ViewCook.Textures)].cooked == 0)
    Threading.waitUntil("the uncooked image is published", func|renderer = ref renderer, streams|()->bool
    {
        discard expect renderer.serviceStreaming()
        return streams.images[0].stage == .Idle
    })
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
}

// Borrowed ordinary images are snapshotted and cooked after upload returns;
// clearing the caller's scene cannot invalidate the queued source.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    var renderer = expect Renderer.create(gpu)
    expect renderer.upload(ref scene)
    let streams = unwrap renderer.imageStreaming
    Swag.require(streams.images[0].stage == .WaitingCook and renderer.isImagePlaceholder(renderer.colorEntries[0]))
    scene.images.clear()
    Threading.waitUntil("the borrowed color image is published", func|renderer = ref renderer, streams|()->bool
    {
        discard expect renderer.serviceStreaming()
        return streams.images[0].stage == .Idle
    })
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
}

// An owned ordinary color image also arrives asynchronously, with the same
// linear-light mip chain as the texture cooker.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    let cook = TextureCook.create(false, .Rgba8, linearLight: true)
    let expected = expect cook.cook(scene.images[0])
    var renderer = expect Renderer.create(gpu)
    expect renderer.uploadOwned(#move scene)
    let streams = unwrap renderer.imageStreaming
    Swag.require(streams.images[0].stage == .WaitingCook and renderer.isImagePlaceholder(renderer.colorEntries[0]))
    let workspace = Cook.addWorkingBytes(0, cast(u64, expected.width) * expected.height, 32)
    Threading.waitUntil("the color image workspace is available", func|workspace|()->bool
                        => Cook.availableCookMemory(Cook.DefaultMemoryBudget, .Textures) >= workspace)
    streams.readDeliveries()
    let request = streams.images[0].whole
    var delivered: Array!{Streaming.Request}
    Threading.waitUntil("the color image cook finishes", func|streams, request, delivered = ref delivered|()->bool
    {
        streams.loader.pump(delivered)
        return streams.loader.state(request) == .Ready
    })
    let bytes = streams.loader.data(request)
    let head = readLevelsHeader(bytes)
    Swag.require(head.levels == expected.levels.count and head.colorFirst == expected.colorFirst)
    var offset = cast(u64, #sizeof(StreamedLevels))
    for level in expected.levels
    {
        Swag.require(bytes[offset until offset + level.count] == level.toSlice())
        offset += level.count
    }
    Swag.require(offset == bytes.count)
    Threading.waitUntil("the color image is published", func|renderer = ref renderer, streams|()->bool
    {
        discard expect renderer.serviceStreaming()
        return streams.images[0].stage == .Idle
    })
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
}

// An owned image used as both color and data stays neutral while memory is
// unavailable, then publishes distinct linear-light and data mip chains.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].setTexture(.Occlusion, {texture: 0})
    var cook = TextureCook.create(false, .Rgba8, linearLight: false)
    cook.splitColor = true
    let expected = expect cook.cook(scene.images[0])

    var renderer = expect Renderer.create(gpu)
    renderer.assetDecodeBudget = 1
    expect renderer.uploadOwned(#move scene)
    let streams = unwrap renderer.imageStreaming
    Swag.require(streams.images[0].stage == .WaitingCook)
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]))
    Swag.require(renderer.isImagePlaceholder(renderer.dataEntries[0]))
    discard expect renderer.serviceStreaming()
    Swag.require(streams.images[0].stage == .WaitingCook and streams.images[0].pendingImage != null)

    streams.decodeBudget = Cook.DefaultMemoryBudget
    let workspace = Cook.addWorkingBytes(0, cast(u64, expected.width) * expected.height, 48)
    Threading.waitUntil("the shared image workspace is available", func|workspace|()->bool
                        => Cook.availableCookMemory(Cook.DefaultMemoryBudget, .Textures) >= workspace)
    streams.readDeliveries()
    let request = streams.images[0].whole
    var delivered: Array!{Streaming.Request}
    Threading.waitUntil("the shared image cook finishes", func|streams, request, delivered = ref delivered|()->bool
    {
        streams.loader.pump(delivered)
        return streams.loader.state(request) == .Ready
    })
    let bytes = streams.loader.data(request)
    let head = readLevelsHeader(bytes)
    Swag.require(head.levels == expected.levels.count and head.colorFirst == expected.colorFirst)
    var offset = cast(u64, #sizeof(StreamedLevels))
    for level in expected.levels
    {
        Swag.require(bytes[offset until offset + level.count] == level.toSlice())
        offset += level.count
    }
    Swag.require(offset == bytes.count)
    Threading.waitUntil("the shared image is published", func|renderer = ref renderer, streams|()->bool
    {
        discard expect renderer.serviceStreaming()
        return streams.images[0].stage == .Idle
    })
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
    Swag.require(not renderer.isImagePlaceholder(renderer.dataEntries[0]))
}

// Moving a scene keeps its source without a snapshot, even when no cook
// workspace fits yet. Restoring memory lets the cook finish later.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    var renderer = expect Renderer.create(gpu)
    renderer.assetDecodeBudget = 1
    expect renderer.uploadOwned(#move scene)
    let streams = unwrap renderer.imageStreaming
    Swag.require(streams.texelScales.count == 1 and streams.texelScales[0] == [0, 0, 0, 0])
    Swag.require(streams.images[0].stage == .WaitingCook)
    discard expect renderer.serviceStreaming()
    Swag.require(streams.images[0].stage == .WaitingCook and streams.images[0].pendingImage != null)
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]))
    streams.decodeBudget = Cook.DefaultMemoryBudget
    Threading.waitUntil("the owned mask resumes after memory returns", func|renderer = ref renderer, streams|()->bool
    {
        discard expect renderer.serviceStreaming()
        return streams.images[0].stage == .Idle
    })
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
}

// Dedicated texture lanes can execute independent decodes at the same time.
#test
{
    let workers = ImageStreaming.decodeWorkerCount()
    if Swag.jit() or workers < 2
    {
        return
    }

    var firstEntered = Sync.Event.create()
    var secondEntered = Sync.Event.create()
    var firstLeave = Sync.Event.create()
    var secondLeave = Sync.Event.create()
    let caller = Env.Process.currentThreadId()
    var firstThread, secondThread: u64
    var loader = Streaming.Loader.create({submitOnWorker: true}, "Texture concurrency", decodeWorkers: workers)
    defer
    {
        firstLeave.signal()
        secondLeave.signal()
    }

    let first = loader.request({decode: func|ref firstEntered, ref firstLeave, ref firstThread|(_: *Streaming.DecodeContext)
    {
        firstThread = Env.Process.currentThreadId()
        firstEntered.signal()
        firstLeave.wait()
    }})
    Swag.require(expect firstEntered.waitFor(30_s))
    let second = loader.request({decode: func|ref secondEntered, ref secondLeave, ref secondThread|(_: *Streaming.DecodeContext)
    {
        secondThread = Env.Process.currentThreadId()
        secondEntered.signal()
        secondLeave.wait()
    }})
    Swag.require(expect secondEntered.waitFor(30_s))
    Swag.require(firstThread != caller and secondThread != caller and firstThread != secondThread)
    firstLeave.signal()
    secondLeave.signal()
    loader.waitFor(first)
    loader.waitFor(second)
    loader.release(first)
    loader.release(second)
}

// Every cook that fits is admitted in one pass, rather than serializing the
// batch when the machine has enough workspace.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(2, {})
    let image = maskMipChart()
    for index in 2
    {
        scene.images.add(image)
        scene.materials[index].alphaMode = .Mask
        scene.materials[index].alphaCutoff = 0.75
    }

    let owner = Shared!{Scene}.create(#move scene)
    var renderer = expect Renderer.create(gpu)
    let pixels = cast(u64, image.width) * cast(u64, image.height)
    renderer.assetDecodeBudget = Cook.addWorkingBytes(0, pixels, 64)
    expect renderer.uploadScene(unwrap owner.get(), sharedScene: owner)
    let streams = unwrap renderer.imageStreaming
    let budget = renderer.assetDecodeBudget
    // A previous mesh request can temporarily reserve its fair share. Wait
    // for that process-wide state before testing the case where both fit.
    Cook.waitForCookMemory(.Meshes)
    Threading.waitUntil("the parallel cook budget is available", func|budget|()->bool
                        => Cook.availableCookMemory(budget, .Textures) >= budget)
    streams.readDeliveries()
    Swag.require(streams.images[0].stage == .Whole and streams.images[1].stage == .Whole)
    Swag.require(streams.images[0].whole.isValid() and streams.images[1].whole.isValid())
    Threading.waitUntil("the parallel masks finish", func|renderer = ref renderer, streams|()->bool
    {
        discard expect renderer.serviceStreaming()
        return streams.images[0].stage == .Idle and streams.images[1].stage == .Idle
    })
}

// Memory pressure queues the second cook instead of cooking it on the caller.
// Once the first delivery releases its workspace, the second makes progress.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(2, {})
    let image = maskMipChart()
    for index in 2
    {
        scene.images.add(image)
        scene.materials[index].alphaMode = .Mask
        scene.materials[index].alphaCutoff = 0.75
    }

    var owner = Shared!{Scene}.create(#move scene)
    var renderer = expect Renderer.create(gpu)
    let pixels = cast(u64, image.width) * cast(u64, image.height)
    renderer.assetDecodeBudget = Cook.addWorkingBytes(0, pixels, 32)
    expect renderer.uploadScene(unwrap owner.get(), sharedScene: owner)
    let streams = unwrap renderer.imageStreaming
    Swag.require(streams.images[0].stage == .WaitingCook and streams.images[1].stage == .WaitingCook)
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]) and renderer.isImagePlaceholder(renderer.colorEntries[1]))
    owner = {}

    let budget = renderer.assetDecodeBudget
    Threading.waitUntil("the single cook budget is available", func|budget|()->bool
                        => Cook.availableCookMemory(budget, .Textures) >= budget)
    streams.readDeliveries()
    Swag.require(streams.images[0].stage == .Whole and streams.images[1].stage == .WaitingCook)
    Swag.require(streams.images[1].pendingImage != null)
    Threading.waitUntil("the queued masks finish", func|renderer = ref renderer, streams|()->bool
    {
        discard expect renderer.serviceStreaming()
        return streams.images[0].stage == .Idle and streams.images[1].stage == .Idle
    })
    Swag.require(streams.active.items.isEmpty())
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]) and not renderer.isImagePlaceholder(renderer.colorEntries[1]))
}

// A failed decoded cook cannot leave a permanent active stream behind.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start("Abandoned decoded mask")
    defer executor.close()
    var renderer = expect Renderer.create(gpu)
    renderer.deviceThread = ref executor
    defer renderer.deviceThread = null
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    expect renderer.upload(ref scene)
    let images = unwrap renderer.imageStreaming
    images.stop(ref images.images[0])
    images.images[0].stage = .Whole
    images.images[0].whole = images.loader.request({decode: func||(_: *Streaming.DecodeContext) fail
    {
        fail Errors.InvalidFormatError{"injected mask cook failure"}
    }})
    Threading.waitUntil("the failed mask cook retires", func|renderer = ref renderer, images|()->bool
    {
        discard expect renderer.serviceStreaming()
        return images.images[0].stage == .Idle
    })
    Swag.require(images.images[0].stage == .Idle and not images.images[0].decodedReady)
    Swag.require(images.active.items.isEmpty() and images.imageCount == 0)
}

// Standalone upload also defers a mask cook.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    var renderer = expect Renderer.create(gpu)
    expect renderer.upload(ref scene)
    Swag.require(renderer.imageStreaming!.images[0].stage == .WaitingCook)
    Swag.require(renderer.colorTextures[0].isValid())
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]))
}

// A borrowed source that cannot be snapshotted fails atomically: it neither cooks
// synchronously nor replaces the scene that was already drawable.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu)
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    expect renderer.upload(ref scene)
    Threading.waitUntil("the original image is published", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.isStreamingSettled()
    })
    let previous = renderer.colorTextures[0]
    let previousStreaming = renderer.imageStreaming
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    renderer.assetDecodeBudget = 1
    requireError(try renderer.upload(ref scene), Cook.MemoryBudgetError,
                 message: "the decoded image snapshot exceeds the available cook memory")
    Swag.require(renderer.colorTextures[0] == previous)
    Swag.require(renderer.imageStreaming == previousStreaming)
}

// A borrowed view owns no device executor, but still publishes the mask later.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    var renderer = expect Renderer.create(gpu)
    Swag.require(renderer.deviceThread == null)
    let owner = Shared!{Scene}.create(#move scene)
    expect renderer.uploadScene(unwrap owner.get(), sharedScene: owner)
    Swag.require(renderer.imageStreaming!.images[0].stage == .WaitingCook)
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]))
    Threading.waitUntil("the borrowed view publishes the decoded mask", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.imageStreaming!.images[0].stage == .Idle
    })
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
}

// Interactive and standalone uploads both admit decoded mask cooks through the loader.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    var cook = TextureCook.create(false, .Rgba8, linearLight: true)
    cook.maskCutoffs.add(192)
    let expected = expect cook.cook(scene.images[0])

    var executor: Swag.Executor
    executor.start("Decoded mask test")
    defer executor.close()
    var activity: ViewActivityLog
    var renderer = expect Renderer.create(gpu)
    renderer.activity = ref activity
    renderer.deviceThread = ref executor
    defer renderer.deviceThread = null

    expect renderer.upload(ref scene)
    Swag.require(renderer.imageStreaming != null)
    Swag.require(renderer.imageStreaming.images[0].stage == .WaitingCook)
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]))
    renderer.setImagePriority(0, 0)
    renderer.setImageStreamingActive(0, false)
    Swag.require(renderer.imageStreaming.images[0].stage == .WaitingCook)
    scene.images.clear()

    let streams: *ImageStreaming = renderer.imageStreaming
    streams.readDeliveries()
    Swag.require(streams.images[0].stage == .Whole)
    let request = streams.images[0].whole
    var delivered: Array!{Streaming.Request}
    Threading.waitUntil("the decoded mask cook is ready", func|streams, request, delivered = ref delivered|()->bool
    {
        streams.loader.pump(delivered)
        return streams.loader.state(request) == .Ready
    })
    let bytes = streams.loader.data(request)
    let head = readLevelsHeader(bytes)
    Swag.require(head.levels == expected.levels.count and head.width == expected.width and head.height == expected.height)
    var offset = cast(u64, #sizeof(StreamedLevels))
    for level in expected.levels
    {
        Swag.require(bytes[offset until offset + level.count] == level.toSlice())
        offset += level.count
    }
    Swag.require(offset == bytes.count)

    Threading.waitUntil("the decoded mask is published", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.imageStreaming!.images[0].stage == .Idle
    })
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
    Swag.require(renderer.imageStreaming!.active.items.isEmpty())
    Swag.require(renderer.uploadedTextureBytes > 0)
    Swag.require(renderer.testStreamingOverlap())
    Swag.require(activity.cooks[cast(u32, ViewCook.Textures)].cooked == 1)
    Swag.require(activity.cooks[cast(u32, ViewCook.Textures)].cooking == 0)
    Swag.require(device.writes.count > 1)
    let texture = renderer.colorTextures[0]
    renderer.setImageStreamingActive(0, false)
    renderer.setImageStreamingActive(0, true)
    Swag.require(renderer.colorTextures[0] == texture)
}

// Replacing a scene releases its pending request without letting the old cook
// publish over the new scene's texture.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start("Decoded mask replacement test")
    defer executor.close()
    var renderer = expect Renderer.create(gpu)
    renderer.deviceThread = ref executor
    defer renderer.deviceThread = null

    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    var replacement = scene
    replacement.materials[0].alphaMode = .Opaque
    expect renderer.uploadOwned(#move scene)
    renderer.imageStreaming!.readDeliveries()
    let old = renderer.imageStreaming.images[0].whole

    // The replacement also streams its decoded image. Its cook must be the one
    // that publishes after the previous scene is cancelled.
    expect renderer.uploadOwned(#move replacement)
    Threading.waitUntil("the cancelled mask cook retires", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.imageStreaming!.images[0].stage == .Idle and renderer.imageStreaming.loader.isIdle()
    })
    Swag.require(renderer.imageStreaming!.loader.state(old) == .Released)
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
    let current = renderer.colorTextures[0]
    discard expect renderer.serviceStreaming()
    Swag.require(renderer.colorTextures[0] == current)
}

// When a scene carries both pixels and a file for an image, the streamed file
// owns the binding; no eager texture or duplicate mask cook is needed.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "mask.png")
    let image = maskMipChart()
    discard expect File.writeAllBytes(path.toString(), expect image.encode("mask.png"))
    var scene = texturedSquares(1, {})
    addImageFile(ref scene, path)
    scene.images[0] = image
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu)
    let first = device.textures.count
    expect renderer.upload(ref scene)
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]))
    for texture in device.textures.toSlice()[first until device.textures.count]
    {
        Swag.require(texture.desc.width != cast(u32, image.width) or texture.desc.height != cast(u32, image.height))
    }
}

// Completed authored masks leave the active list without removing a separate
// file stream, even when removing one moves another mask's dense slot.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "stream.png")
    let chart = maskMipChart()
    discard expect File.writeAllBytes(path.toString(), expect chart.encode("stream.png"))
    var scene = texturedSquares(3, {})
    scene.images.add(chart)
    scene.imageFiles.add({})
    addImageFile(ref scene, path)
    scene.images.add(chart)
    for index in [0_u32, 2]
    {
        scene.materials[index].alphaMode = .Mask
        scene.materials[index].alphaCutoff = 0.75
    }

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start("Mixed image streams")
    defer executor.close()
    var renderer = expect Renderer.create(gpu)
    renderer.deviceThread = ref executor
    defer renderer.deviceThread = null
    expect renderer.upload(ref scene)
    Threading.waitUntil("the authored masks are published", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        let images = unwrap renderer.imageStreaming
        return images.images[0].stage == .Idle and images.images[2].stage == .Idle
    })

    let images = unwrap renderer.imageStreaming
    Swag.require(images.imageCount == 1 and images.active.items.count == 1)
    Swag.require(images.active.items[0] == 1 and images.active.positions[1] == 1)
    Swag.require(images.active.positions[0] == 0 and images.active.positions[2] == 0)
    Swag.require(renderer.uploadedTextureBytes > 0)
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[2]))
}
