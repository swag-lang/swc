#global #[Swag.StrictSafety]
#global private

using Core

func measureCacheDraw(scene: *const Scene, texture: bool)
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var world: RenderWorld
    world.extract(scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    if not texture
    {
        camera.pitch = Math.Angle.fromDegrees(30)
    }

    let device = expect Prism.openCpuDevice({checkShaders: testShaderChecks()})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 64,
                                                cook: {directory: directory, racyWindow: 0, environments: false}})
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelFade(0)
    renderer.setMeshLevelError(100)
    let cache = unwrap renderer.cookCache
    cache.beforeLocalWrite = func(name: string)
    {
        if Utf8.endsWith(name, Cook.Cache.PackExtension)
        {
            Threading.Thread.sleep(Time.Duration.fromMilliseconds(250))
        }
    }

    var watch: Time.Stopwatch
    watch.start()
    expect renderer.upload(scene)
    for
    {
        // The guard of [[Core.Threading.waitUntil]] against a draw that never comes.
        Swag.require(watch.elapsedMilliseconds() < 600_000, "the cold asset did not draw")
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let visible = texture ? renderer.imageStreamingStats().drawable != 0 : renderer.meshStreamingStats().drawnTriangles != 0
        if visible
        {
            let elapsed   = watch.elapsedMicroseconds()
            var key: Cook.Key
            if texture
            {
                // A machine with a GPU looks up a second key: the processor encodes a texture this small.
                let cooked = ref renderer.imageStreaming!.images[0].cook
                key = cooked.cpuKey.isEmpty() ? cooked.key : cooked.cpuKey
            }
            else
            {
                key = renderer.meshStreaming!.meshes[0].cook.key
            }
            let cooker    = texture ? TextureCook.cooker() : MeshCook.cooker()
            let path      = cache.localPath(cooker, key)
            let committed = File.exists(path)
            let image     = expect Prism.readTarget(gpu, target)
            Swag.require(not key.isEmpty() and cache.stats().misses > 0)
            cache.waitPublications()
            let pack = expect File.readAllBytes(path)
            Console.printf("first cached % draw in % us, frame hash %, committed %, pack hash %\n", texture ? "texture" : "mesh", elapsed, Hash.xxHash64(image.pixels.toSlice()), committed ? 1 : 0, Hash.xxHash64(pack.toSlice()))
            return
        }

        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }
}

#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 48, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    measureCacheDraw(ref scene, false)
}

#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    var image = Pixel.Image.create(256, 256, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 0, 0))
    let encoded = expect image.encode("texture.png")
    let bytes   = encoded.toArray()
    let path    = files.write("texture.png", bytes.toSlice())
    var scene   = texturedSquares(1, {})
    addImageFile(ref scene, path)
    measureCacheDraw(ref scene, true)
}
