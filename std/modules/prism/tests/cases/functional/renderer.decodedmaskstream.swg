#global private

using Core

impl Renderer
{
    mtd testStreamingOverlap()->bool => .streamingAllowsOverlap(ref .settings)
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
    renderer.interactiveTextureCooking = true
    defer renderer.deviceThread = null
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    expect renderer.upload(ref scene)
    let images = unwrap renderer.imageStreaming
    images.loader.release(images.images[0].whole)
    images.images[0].whole = images.loader.request({decode: func||(_: *Streaming.DecodeContext) fail
    {
        fail Errors.InvalidFormatError{"injected mask cook failure"}
    }})
    Threading.waitUntil("the failed mask cook retires", func|renderer = ref renderer, images|()->bool
    {
        discard expect renderer.serviceStreaming()
        return images.images[0].stage == .Idle
    })
    Swag.require(images.images[0].stage == .Idle)
    Swag.require(images.active.items.isEmpty() and images.imageCount == 0)
}

// Standalone upload still returns the complete authored mask chain.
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
    Swag.require(renderer.imageStreaming == null)
    Swag.require(renderer.colorTextures[0].isValid())
    Swag.require(device.writes.count > 1)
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
    renderer.interactiveTextureCooking = true
    Swag.require(renderer.deviceThread == null)
    expect renderer.upload(ref scene)
    Swag.require(renderer.imageStreaming!.images[0].stage == .Whole)
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]))
    Threading.waitUntil("the borrowed view publishes the decoded mask", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.imageStreaming!.images[0].stage == .Idle
    })
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
}

// Interactive upload admits a decoded mask through the streaming loader, while a
// standalone upload retains its synchronous texture contract.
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
    renderer.interactiveTextureCooking = true
    defer renderer.deviceThread = null

    expect renderer.upload(ref scene)
    Swag.require(renderer.imageStreaming != null)
    Swag.require(renderer.imageStreaming.images[0].stage == .Whole)
    Swag.require(renderer.isImagePlaceholder(renderer.colorEntries[0]))
    renderer.setImagePriority(0, 0)
    renderer.setImageStreamingActive(0, false)
    Swag.require(renderer.imageStreaming.images[0].stage == .Whole)
    scene.images.clear()

    let streams: *ImageStreaming = renderer.imageStreaming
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
    renderer.interactiveTextureCooking = true
    defer renderer.deviceThread = null

    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    expect renderer.upload(ref scene)
    let old = renderer.imageStreaming!.images[0].whole

    // The second scene has no streamed images and must retain its authored texture.
    scene.materials[0].alphaMode = .Opaque
    expect renderer.upload(ref scene)
    let current = renderer.colorTextures[0]
    Threading.waitUntil("the cancelled mask cook retires", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.imageStreaming!.loader.isIdle()
    })
    Swag.require(renderer.imageStreaming!.loader.state(old) == .Released)
    Swag.require(renderer.colorTextures[0] == current)
    Swag.require(not renderer.isImagePlaceholder(renderer.colorEntries[0]))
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
    renderer.interactiveTextureCooking = true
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
