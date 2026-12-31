#global private

using Core

// Interactive admission follows elapsed work. Fixed pacing keeps reproducible counts.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false})
    let images = ImageStreaming.create(device.features(), null, false, device: device, scheduler: renderer.streamingScheduler())
    renderer.imageStreaming = images
    images.requestsMade = ImageStreaming.ImageRequestsPerFrame
    images.requestAttempts = ImageStreaming.ImageRequestAttemptsPerFrame
    images.updates = ImageStreaming.ImageUpdatesPerFrame
    images.sliceMicros = 100
    Swag.require(images.canRequestImages() and images.canUpdateImages())
    images.requestMicros = 100
    images.updateMicros = 100
    Swag.require(not images.canRequestImages() and not images.canUpdateImages())
    images.sliceMicros = 200
    Swag.require(images.canRequestImages() and images.canUpdateImages())
    images.untimed = true
    Swag.require(not images.canRequestImages() and not images.canUpdateImages())
}

// Read admission uses one turn per eligible texture before requesting detail.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    const Count = 16_u32
    const Tail = 4_u32
    const Budget = 8 * 1024 * 1024_u64
    var source: Streaming.MemorySource
    let resource = "prefetch.pack"
    var bytes: Array!{u8}
    var levels = LevelIndex{2048, 1, Tail + 1, .Rgba8}
    levels.ranges.resize(Tail + 1)
    for offset in Tail + 1
    {
        let level = Tail - cast(u32, offset)
        let size = levels.levelWidth(level) * 4
        levels.ranges[level] = {offset: bytes.count, size: size}
        bytes.resize(bytes.count + size)
        bytes[levels.ranges[level].offset] = 0x37
    }

    var writer = Streaming.Pack.Writer.create(7, 45)
    writer.addRaw(7, TextureCook.Resource, [bytes.toSlice()], [], 1)
    let file = writer.finish()
    source.add(resource, file.toSlice())
    let index = expect Streaming.Pack.Index.parse(file.toSlice())

    let device = openTestDevice()
    defer closeTestDevice(device)
    for mapped in [false, true]
    {
        var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false})
        let images = ImageStreaming.create(device.features(), null, false, device: device, scheduler: renderer.streamingScheduler())
        renderer.imageStreaming = images
        images.untimed = true
        images.images.resize(Count)
        images.imageCount = Count
        let plan = unwrap images.planner
        plan.sampleFrame = 1
        plan.sample.resize(Count)
        for ref image, number in images.images
        {
            let pack = Memory.new!{Streaming.Pack.Source}()
            pack.open(index, resource, ref source, localCook: true)
            image.pack = pack
            image.packFormat = .Rgba8
            image.levels = levels
            image.stage = .Levels
            image.priority = 1
            image.tailFirst = Tail
            image.resident = Tail + 1
            image.colorUse = true
            images.openLevelRequests(image)
            if not mapped
            {
                image.mapped.clear()
            }

            plan.sample[number] = {frame: 1, scale: BaseLevelDemand, coverage: 1}
            images.active.add(cast(u32, number))
        }

        images.buildPlan(plan, Budget, Budget)
        let ordinary = images.requestsMade
        expect renderer.takeImagePlan(images, plan, Budget, Budget, false)
        let admitted = mapped ? images.requestsMade : ordinary
        var tails = 0_u32
        var details = 0_u32
        for image in images.images
        {
            if image.requests[Tail].isValid()
            {
                tails += 1
                images.loader.waitFor(image.requests[Tail])
                Swag.require(images.loader.data(image.requests[Tail]).count >= levels.ranges[Tail].size)
            }

            for request in image.requests.toSlice()[0 until Tail] where request.isValid()
            {
                details += 1
            }
        }

        Console.printf("prefetch mapped=% tails=% detail=% admitted=%\n", mapped, tails, details, admitted)
        Swag.require(tails == Count and details == 0)
        Swag.require(admitted == Count)
    }
}

// The ordinary file path admits every cold tail and makes the materials drawable.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    const Count = 32_u32
    const Budget = 16 * 1024 * 1024_u64
    var paths: Array!{String}
    defer
    {
        for path in paths
        {
            catch File.delete(path.toString())
        }
    }

    var scene = texturedSquares(Count, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    for image in Count
    {
        let path = writeLevelsFile(cast(u32, image))
        addImageFile(ref scene, path)
        paths.add(path)
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.setImageMemoryBudget(Budget)
    expect renderer.upload(ref scene)
    let images = unwrap renderer.imageStreaming
    images.untimed = true
    var timer: Time.Stopwatch
    timer.start()
    for image in Count
    {
        renderer.setImageStreamingActive(cast(u32, image), true)
    }

    for image in images.images
    {
        images.loader.waitFor(image.head)
    }

    images.prepareReads(Budget)
    var tails = 0_u32
    for image in images.images where image.stage == .Levels and image.requests[image.tailFirst].isValid()
    {
        tails += 1
    }

    Console.printf("raw prefetch: %/% tails, % total reads in the first service\n", tails, Count, images.requestsMade)
    Swag.require(tails == Count and images.requestsMade == Count)

    var passes = 0_u32
    Threading.waitUntil("every prefetched texture becomes drawable", func|renderer = ref renderer, ref passes|()->bool
    {
        passes += 1
        discard expect renderer.serviceStreaming()
        return renderer.imageStreamingStats().drawable == Count
    })
    Console.printf("raw prefetch: % drawable materials after % service passes, % ms including header reads\n",
                   Count, passes, timer.elapsedMilliseconds())

    (unwrap images.planner).work.wait()
    let last = ref images.images[Count - 1]
    let color = levelColor(last.resident, Count - 1)
    let read = expect Prism.readTexture(gpu, {renderer.colorTextures[Count - 1]})
    let sampled = read.pixelColor(0, 0)
    Swag.require(sampled.r == color[0] and sampled.g == color[1] and sampled.b == color[2])
}
