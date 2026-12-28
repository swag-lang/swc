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
