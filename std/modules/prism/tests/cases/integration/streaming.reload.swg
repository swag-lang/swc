#global private

using Core

func replaceableImage(files: *DocumentFiles, name: string, color: Pixel.Color)->String
{
    var pixels = Pixel.Image.create(32, 32, .RGBA8)
    pixels.fill(color)
    let encoded = expect pixels.encode("replacement.bmp")
    return files.write(name, unwrap encoded.toSlice())
}

// Reload an equal-sized external image without recreating the renderer or the file source.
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
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    for backend in fileSourceBackends()
    {
        for cooking in [false, true]
        {
            var files = documentFiles()
            let path = replaceableImage(ref files, "scene.bmp", Pixel.Color.fromRgb(255, 0, 0))
            let replacement = replaceableImage(ref files, "new.bmp", Pixel.Color.fromRgb(0, 0, 255))
            Swag.require((expect File.info(path.toString())).size == (expect File.info(replacement.toString())).size)
            let directory = cookDirectory()
            defer catch Directory.delete(directory, true)
            var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false,
                                                          cook: {enabled: cooking, directory: directory, racyWindow: 0}})
            renderer.settings.toneMapper = .Clamp
            renderer.settings.shadows.enabled = false
            let scheduler = unwrap renderer.streamingScheduler()
            scheduler.files = Streaming.FileSource.create({backend: backend, threads: 1})
            var scene = texturedSquare({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
            addImageFile(ref scene, path)
            var world: RenderWorld
            world.extract(ref scene)
            var camera: OrbitCamera
            camera.fit(scene.bounds())

            for reload in [false, true]
            {
                if reload
                {
                    expect File.move(path.toString(), replacement.toString(), true)
                }

                expect renderer.upload(ref scene)
                renderer.setImageStreamingActive(0, true)
                Threading.waitUntil("the reloaded texture settles", func|renderer = ref renderer|()->bool
                {
                    discard expect renderer.serviceStreaming()
                    let stats = renderer.imageStreamingStats()
                    return (stats.complete != 0 or stats.failed != 0) and renderer.isStreamingSettled()
                })

                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
                let pixels = expect Prism.readTarget(gpu, target)
                let sampled = pixels.pixelColor(16, 16)
                renderer.finishFrames()
                let stats = renderer.imageStreamingStats()
                Console.printf("replace image: backend=% cooking=% reload=% red=% blue=% failed=%\n",
                               cast(u32, backend), cooking, reload, sampled.r, sampled.b, stats.failed)
                Swag.require(not stats.failed)
                Swag.require(reload ? sampled.b > 240 and sampled.r < 10 : sampled.r > 240 and sampled.b < 10)
            }
        }
    }
}

// A rejected second native texture leaves the previous scene in both views. The
// first staged texture is discarded, and the next valid replacement is drawable.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice({validation: true})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let front = expect gpu.createTarget({width: 32, height: 32})
    let side  = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(front)
    defer gpu.destroyTarget(side)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    var scene = texturedSquare({magFilter: .Nearest})
    var red = Pixel.Image.create(4, 4, .RGBA8)
    red.fill(Pixel.Color.fromRgb(255, 0, 0))
    scene.images.add(#move red)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let settings = RenderSettings{neutralLighting: true, samples: 1, toneMapper: .Clamp}
    let views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: front, settings: settings},
        {view: renderer.createView(), camera: camera, target: side, settings: settings}]
    expect renderer.renderViews(ref world, views)
    let beforeFront = expect Prism.readTarget(gpu, front)
    let beforeSide  = expect Prism.readTarget(gpu, side)
    Swag.require(beforeFront.pixelColor(16, 16).r > 240 and beforeSide.pixelColor(16, 16).r > 240)

    var replacement = texturedSquares(2, {magFilter: .Nearest})
    var blue = Pixel.Image.create(4, 4, .RGBA8)
    blue.fill(Pixel.Color.fromRgb(0, 0, 255))
    replacement.images.add(blue)
    let limit = device.maxTextureDimension()
    replacement.images.add(Pixel.Image.create(cast(s32, limit + 1), 1, .RGBA8))
    let retiring = device.stats().retiringBytes
    requireError(try renderer.upload(ref replacement),
                 message: Format.toString("texture dimensions exceed the % texels the device allows", limit))
    Swag.require(device.stats().retiringBytes <= retiring, "failed replacement still owns upload memory")

    expect renderer.renderViews(ref world, views)
    let unchangedFront = expect Prism.readTarget(gpu, front)
    let unchangedSide  = expect Prism.readTarget(gpu, side)
    Swag.require(unchangedFront.pixels.toSlice() == beforeFront.pixels.toSlice() and
                 unchangedSide.pixels.toSlice() == beforeSide.pixels.toSlice())

    replacement.images[1] = #move blue
    expect renderer.upload(ref replacement)
    world.extract(ref replacement)
    expect renderer.renderViews(ref world, views)
    let afterFront = expect Prism.readTarget(gpu, front)
    let afterSide  = expect Prism.readTarget(gpu, side)
    Swag.require(afterFront.pixelColor(16, 16).b > 240 and afterSide.pixelColor(16, 16).b > 240)
    renderer.finishFrames()
}

// A replacement whose second geometry exceeds the allocation budget keeps
// both views on the prepared scene. Releasing pressure permits the same upload.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const MiB    = 1024 * 1024_u64
    const Budget = 64 * MiB
    let device = openTestDevice({validation: true, memoryBudget: Budget, renderMemoryReserve: 4 * MiB})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let front = expect gpu.createTarget({width: 32, height: 32})
    let side  = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(front)
    defer gpu.destroyTarget(side)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    var scene = texturedSquare({magFilter: .Nearest})
    var red = Pixel.Image.create(4, 4, .RGBA8)
    red.fill(Pixel.Color.fromRgb(255, 0, 0))
    scene.images.add(#move red)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let settings = RenderSettings{neutralLighting: true, samples: 1, toneMapper: .Clamp}
    let views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: front, settings: settings},
        {view: renderer.createView(), camera: camera, target: side, settings: settings}]
    expect renderer.renderViews(ref world, views)
    let beforeFront = expect Prism.readTarget(gpu, front)
    let beforeSide  = expect Prism.readTarget(gpu, side)
    Swag.require(beforeFront.pixelColor(16, 16).r > 240 and beforeSide.pixelColor(16, 16).r > 240)

    var replacement = texturedSquares(2, {magFilter: .Nearest})
    var blue = Pixel.Image.create(4, 4, .RGBA8)
    blue.fill(Pixel.Color.fromRgb(0, 0, 255))
    replacement.images.add(blue)
    replacement.images.add(#move blue)
    replacement.meshes[1].primitives[0].positions.resize(128 * 1024)

    let committed = device.stats().allocatedBytes
    Swag.require(committed + 2 * MiB < Budget)
    scope
    {
        let pressure = expect gpu.createBuffer({size: Budget - committed - 2 * MiB, usage: .Storage}, [])
        defer gpu.destroyBuffer(pressure)
        let before = device.stats()
        requireError(try renderer.upload(ref replacement), GpuMemoryBudgetError)
        let failed = device.stats()
        Swag.require(failed.budgetDenials > before.budgetDenials and failed.retiringBytes <= before.retiringBytes)
    }

    expect renderer.renderViews(ref world, views)
    let unchangedFront = expect Prism.readTarget(gpu, front)
    let unchangedSide  = expect Prism.readTarget(gpu, side)
    Swag.require(unchangedFront.pixels.toSlice() == beforeFront.pixels.toSlice() and
                 unchangedSide.pixels.toSlice() == beforeSide.pixels.toSlice())

    expect renderer.upload(ref replacement)
    world.extract(ref replacement)
    expect renderer.renderViews(ref world, views)
    let afterFront = expect Prism.readTarget(gpu, front)
    let afterSide  = expect Prism.readTarget(gpu, side)
    Swag.require(afterFront.pixelColor(16, 16).b > 240 and afterSide.pixelColor(16, 16).b > 240)
    renderer.finishFrames()
}
