#global private

using Core, Core.Math

// An HLOD child can use a restored PNG without being reactivated. A missing required
// image gets one retry, and invalid image data is terminal without another read.
#test
{
    var pixels = Pixel.Image.create(4, 4, .RGBA8)
    pixels.fill(Pixel.Color.fromRgb(200, 80, 60))
    var encoded = expect pixels.encode("child.png")
    let png     = unwrap encoded.toSlice()

    for scenario in 3
    {
        let recovers = scenario == 0
        let corrupt  = scenario == 2
        var files    = documentFiles()
        let path     = files.write("child.png", png)
        var scene    = texturedSquares(2, {})
        scene.roots.clear()
        addImageFile(ref scene, path)
        scene.materials[1].setTexture(.BaseColor, {})

        var snapshot: ProfileSnapshot
        snapshot.durationMs = 60_000
        snapshot.collecting.store(snapshotNow())
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
        expect renderer.upload(ref scene)
        let stream = unwrap renderer.imageStreaming
        stream.loader.profileCapture = ref snapshot
        if corrupt
        {
            var damaged: Array!{u8}
            damaged.resize(png.count)
            discard expect File.writeAllBytes(path.toString(), damaged.toSlice())
        }
        else
        {
            expect File.delete(path.toString())
        }

        var world: RenderWorld
        world.extract(ref scene)
        var cells    = expect WorldStreaming.create(ref renderer, ref world)
        let identity = Matrix4x4.createIdentity()
        expect cells.prefetch(10, [{mesh: 1, transform: identity}])
        expect cells.prefetch(11, [{mesh: 0, transform: identity}])
        Swag.require(cells.trySetDetail(10, [11], false))
        let proxy = InstanceHandle{0, world.generations[0]}

        let image = ref stream.images[0]
        let first  = image.whole
        Swag.require(first.isValid())
        stream.loader.waitFor(first)
        Swag.require(stream.loader.state(first) == .Failed)
        Swag.require(not stream.loader.readyProfile(first, "Publish streamed texture").work.capture)
        if recovers
        {
            discard expect File.writeAllBytes(path.toString(), png)
        }

        expect renderer.pumpImages()
        let next = image.whole
        if next.isValid()
        {
            stream.loader.waitFor(next)
            expect renderer.pumpImages()
        }

        if recovers
        {
            Swag.check(cells.isReady(11) and cells.trySetDetail(10, [11], true))
            Swag.check(world.instanceCount() == 1 and not world.contains(proxy))
            Swag.check(stream.loader.stats().failed == 1)
        }
        else
        {
            Swag.check(not cells.trySetDetail(10, [11], true) and world.contains(proxy))
            let failed = corrupt ? 1_u64 : 2_u64
            for _ in 3
            {
                expect renderer.pumpImages()
            }

            Swag.check(not image.whole.isValid() and stream.loader.stats().failed == failed)
        }

        Sync.scopedLock(ref snapshot.streamMutex)
        var publications = 0_u64
        for ref span in snapshot.streaming where span.name == "Publish streamed texture"
        {
            publications += 1
            Swag.require(span.loadId and span.assetType == .Texture)
            var found = false
            for ref earlier in snapshot.streaming where earlier.loadId == span.loadId and earlier.name != span.name
            {
                found = found or earlier.end <= span.start
            }

            Swag.require(found)
        }

        Swag.require(publications == (recovers ? 1 : 0))
    }
}
