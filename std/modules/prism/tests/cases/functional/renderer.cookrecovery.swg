#global private

using Core

// How the pack a lookup found becomes unusable.
enum PackLoss
{
    BeforeHeader
    AfterHeader
}

// Writes the pack of the image at `path`, as a first run does.
func cookImage(cache: *Cook.Cache, path: string, size: u64)
{
    let streaming = ImageStreaming.create({}, cache, true)
    defer ImageStreaming.close(streaming)
    streaming.loader = Streaming.Loader.create({manual: true})
    streaming.images.add({path: path, size: size, cook: TextureCook.create(true, .Rgba8, linearLight: false)})
    let image = ref streaming.images[0]
    streaming.beginCooked(image)
    streaming.loader.waitFor(image.head)
    streaming.readLookup(image)
    streaming.loader.waitFor(image.whole)
    Swag.require(streaming.loader.state(image.whole) == .Ready)
    cache.waitPublications()
}

// A pack that is lost after its lookup sends the image back to its file. The file is cooked again only
// when cooking on demand is on: else it is used as it is, no encoder runs and no pack replaces the lost one.
#test
{
    for loss in PackLoss
    {
        for onDemand in [true, false]
        {
            let directory = cookDirectory()
            defer catch Directory.delete(directory, true)
            let path  = Path.combine(directory, "source.png")
            var image = Pixel.Image.create(16, 8, .RGBA8)
            image.fill(Pixel.Color.fromRgb(40, 90, 200))
            let bytes = expect image.encode("source.png")
            discard expect File.writeAllBytes(path.toString(), bytes)

            var cache: Cook.Cache
            cache.open({tiers: [{path: directory}]})
            cookImage(ref cache, path.toString(), bytes.count())

            var activity: ViewActivityLog
            let streaming = ImageStreaming.create({}, ref cache, onDemand)
            defer ImageStreaming.close(streaming)
            streaming.activity = ref activity
            streaming.loader   = Streaming.Loader.create({manual: true})
            streaming.images.add({path: path, size: bytes.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
            streaming.active.add(0)
            let streamed = ref streaming.images[0]
            streaming.beginCooked(streamed)
            streaming.loader.waitFor(streamed.head)
            streaming.readLookup(streamed)
            Swag.require(streamed.whole == Streaming.Request{} and not streamed.cookPath.isEmpty(), "the lookup missed the pack")

            let pack      = cache.localPath(TextureCook.cooker(), streamed.cook.key)
            let published = cache.stats().published
            if loss == .BeforeHeader
            {
                expect File.delete(pack.toString())
                streaming.loader.waitFor(streamed.head)
                streaming.headerFailed(streamed)
            }
            else
            {
                streaming.loader.waitFor(streamed.head)
                streaming.readCookedHeader(streamed)
                Swag.require(streamed.pack != null)
                streaming.levelsFailed(streamed, streamed.tailFirst)
            }

            streaming.loader.waitFor(streamed.whole)
            Swag.require(streaming.loader.state(streamed.whole) == .Ready and streaming.loader.data(streamed.whole).count > 0)
            cache.waitPublications()
            let cooks = ref activity.cooks[cast(u32, ViewCook.Textures)]
            Swag.check(cooks.cooked == (onDemand ? 1 : 0) and cooks.queued == 0 and cooks.failed == 0)
            Swag.check(cache.stats().published == published + (onDemand ? 2_u64 : 0))
            if not Swag.jit()
            {
                Swag.check(File.exists(pack) == onDemand)
            }
        }
    }
}

// The same holds for the geometry of a primitive whose pack disappears before its header is read.
#test
{
    var files     = documentFiles()
    let path      = writeSpheresDocument(ref files, 1, 1)
    let scene     = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let primitive = ref scene.meshes[0].primitives[0].deferred
    for onDemand in [true, false]
    {
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        var cache: Cook.Cache
        cache.open({tiers: [{path: directory}]})
        for pass in 2
        {
            var activity: ViewActivityLog
            let recovers  = pass == 1
            let streaming = MeshStreaming.create(ref cache, onDemand or not recovers)
            defer MeshStreaming.close(streaming)
            streaming.activity = ref activity
            streaming.loader   = Streaming.Loader.create({manual: true})
            let file = Memory.new!{PrimitiveFile}()
            deref file = deref primitive
            streaming.meshes.add({file: file, profileName: "Sphere"})
            streaming.start(1)
            let mesh = ref streaming.meshes[0]
            streaming.loader.waitFor(mesh.head)
            Swag.require(streaming.loader.state(mesh.head) == .Ready)
            streaming.readLookup(0)
            Swag.require(mesh.head.isValid() == recovers, "only the second run finds the pack")
            let published = cache.stats().published
            if recovers
            {
                expect File.delete(cache.localPath(MeshCook.cooker(), mesh.cook.key).toString())
                streaming.loader.waitFor(mesh.head)
                Swag.require(streaming.loader.state(mesh.head) == .Failed)
                streaming.rejectPack(0)
            }

            streaming.loader.waitFor(mesh.request)
            Swag.require(streaming.loader.state(mesh.request) == .Ready)
            cache.waitPublications()
            let cooks  = onDemand or not recovers
            let counts = ref activity.cooks[cast(u32, ViewCook.Meshes)]
            Swag.check(counts.cooked == (cooks ? 1 : 0) and counts.queued == 0 and counts.failed == 0)
            Swag.check(cache.stats().published == published + (cooks ? 1_u64 : 0) and mesh.cook.enabled == cooks)
            let data = streaming.loader.data(mesh.request)
            if cooks
            {
                let levels = expect cookedLevelsOf(data)
                Swag.check(levels.levels.count > 0)
            }
            else
            {
                let geometry = expect geometryOf(data)
                Swag.check(geometry.view.indices.count == primitive.indexCount)
            }
        }
    }
}

// Every format of a cook stops at the next level once its last ticket is gone, and cooks on while
// another ticket needs it.
#test
{
    var image = Pixel.Image.create(32, 32, .RGBA8)
    image.fill(Pixel.Color.fromRgb(120, 60, 30))
    for candidate in [TextureFormat.Rgba8, .Bc1, .Bc5, .Bc7]
    {
        for shared in [false, true]
        {
            var cook = TextureCook.create(true, candidate == .Rgba8 ? .Rgba8 : .Bc7, linearLight: false)
            cook.candidate = candidate == .Bc7 ? .Rgba8 : candidate
            var loader = Streaming.Loader.create({manual: true})
            var first:  Streaming.Request
            var before: u64
            var after:  u64
            let source = ref image
            let job    = ref cook
            first = loader.request({key: 7, decode: func|source, job, ref loader, ref first, ref before, ref after|(context: *Streaming.DecodeContext) fail
            {
                before = (try job.cook(deref source, null, context)).levels.count
                loader.release(first)
                after = (try job.cook(deref source, null, context)).levels.count
                context.output.add("done")
            }})
            let second = shared ? loader.request({key: 7}) : Streaming.Request{}
            var delivered: Array!{Streaming.Request}
            loader.pump(ref delivered)
            Swag.check(before == 6 and after == (shared ? 6_u64 : 0))
            Swag.check(loader.stats().cancelled == (shared ? 0_u32 : 1))
            loader.release(second)
        }
    }
}

// A mip read submitted after eviction must fail even when the file was read earlier.
// Such a failure leaves the drawable mip chain intact for the rest of the activation.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "source.png")
    let image = Pixel.Image.create(1536, 1536, .RGBA8)
    let bytes = expect image.encode("source.png")
    discard expect File.writeAllBytes(path, bytes)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}]})
    cookImage(ref cache, path, bytes.count())

    let streaming = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(streaming)
    streaming.localFiles.options.threads = 1
    streaming.loader = Streaming.Loader.create({manual: true})
    streaming.images.add({path: path, size: bytes.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
    let texture = ref streaming.images[0]
    streaming.beginCooked(texture)
    streaming.loader.waitFor(texture.head)
    streaming.readLookup(texture)
    streaming.loader.waitFor(texture.head)
    streaming.readCookedHeader(texture)
    streaming.loader.waitFor(texture.mip0Request)
    streaming.advanceMip0(texture)
    let tail = texture.pack
    Swag.require(tail != null and texture.mip0Pack != null)
    let detail = cache.localPath(TextureCook.mip0Cooker(), texture.cook.key)
    let prefix = expect Streaming.Pack.Index.readPrefix(detail)
    Swag.require(prefix.count > Streaming.Pack.Alignment)
    let first = streaming.requestCookedRange(texture, 0, 1)
    streaming.loader.waitFor(first)
    Swag.require(streaming.loader.state(first) == .Ready)
    streaming.loader.release(first)

    expect File.delete(detail)
    texture.resident = texture.tailFirst
    texture.requests[0] = streaming.requestCookedRange(texture, 0, 1)
    streaming.loader.waitFor(texture.requests[0])
    Swag.require(streaming.loader.state(texture.requests[0]) == .Failed)
    streaming.levelsFailed(texture, 0)
    Swag.require(texture.stage == .Levels and texture.pack == tail and texture.resident == texture.tailFirst)
    Swag.require(not texture.mip0Pack and texture.mip0Retried and not texture.hasMip0Work())
}

// The cold fallback appears under a budget below both full cooks, then a
// new load can build and publish the full mesh under the same source key.
#test
{
    var files = documentFiles()
    let path = writeWavesDocument(ref files, 192, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let primitive = ref scene.meshes[0].primitives[0].deferred
    let preview = meshPreviewBytes(primitive)
    let budget = preview + 1024 * 1024
    Swag.require(preview != 0 and
                 MeshCook.workingBytes(primitive, false) > budget and
                 MeshCook.workingBytes(primitive, true) > budget)

    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var key: Cook.Key
    for limit in [budget, Cook.DefaultMemoryBudget]
    {
        var cache: Cook.Cache
        cache.open({tiers: [{path: directory}], cookMemoryBudget: limit, racyWindow: 0})
        let streaming = MeshStreaming.create(ref cache, true)
        defer MeshStreaming.close(streaming)
        streaming.loader = Streaming.Loader.create({manual: true})
        let file = Memory.new!{PrimitiveFile}()
        deref file = deref primitive
        streaming.meshes.add({file: file, profileName: "Dense wave"})
        streaming.start(1)
        let mesh = ref streaming.meshes[0]
        streaming.loader.waitFor(mesh.head)
        streaming.readLookup(0)
        streaming.loader.waitFor(mesh.request)
        Swag.require(streaming.loader.state(mesh.request) == .Ready)

        if limit == budget
        {
            let levels = expect cookedLevelsOf(streaming.loader.data(mesh.request))
            Swag.require(levels.parts.count == 1 and not levels.pagedPack)
            let geometry = expect geometryOf(levels.parts[0])
            Swag.require(geometry.view.indices.count != 0 and geometry.view.indices.count < primitive.indexCount)
            Swag.check(mesh.limitedCook and cache.stats().meshCookLimited == 1)
            key = mesh.cook.key
            cache.waitPublications()
            Swag.check(cache.stats().published == 0 and not cache.lookup(MeshCook.cooker(), key).isHit())
        }
        else
        {
            let levels = expect cookedLevelsOf(streaming.loader.data(mesh.request))
            Swag.check(not mesh.limitedCook and levels.levels.count > 1 and mesh.cook.key == key)
            cache.waitPublications()
            Swag.check(cache.stats().published == 1)
        }
    }
}

// Deferred geometry still needs a reservation with the cook cache disabled.
// Contending loads wait without reading, and a smaller budget gives a temporary preview.
#test
{
    var files = documentFiles()
    let path = writeWavesDocument(ref files, 192, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let primitive = ref scene.meshes[0].primitives[0].deferred
    let full = MeshCook.decodeBytes(primitive)
    let preview = meshPreviewBytes(primitive) + 1024 * 1024
    Swag.require(preview < full)

    for budget in [full, preview]
    {
        let streaming = MeshStreaming.create(null, false, decodeBudget: budget)
        defer MeshStreaming.close(streaming)
        streaming.loader = Streaming.Loader.create({manual: true})
        let file = Memory.new!{PrimitiveFile}()
        deref file = deref primitive
        streaming.meshes.add({file: file, profileName: "Uncooked wave"})
        let mesh = ref streaming.meshes[0]
        scope
        {
            let competing = Cook.reserveProcessCookMemory(budget, budget)
            Swag.require(competing.hasValue())
            streaming.start(1)
            Swag.require(mesh.waitingCook and not mesh.request.isValid())
            Swag.check(streaming.loader.stats().bytesRead == 0)
        }

        streaming.followDemandOf(0)
        Swag.require(not mesh.waitingCook and mesh.request.isValid())
        streaming.loader.waitFor(mesh.request)
        let geometry = expect geometryOf(streaming.loader.data(mesh.request))
        Swag.check(not mesh.wholeCooking and geometry.view.indices.count != 0)
        if budget == full
        {
            Swag.check(not mesh.limitedCook and geometry.view.indices.count == primitive.indexCount)
        }
        else
        {
            Swag.check(mesh.limitedCook and geometry.view.indices.count < primitive.indexCount)
            Swag.check(streaming.loader.stats().bytesRead == 0)
        }
    }
}

// Another consumer can repair a pack before the failed read of the old one arrives: the repaired file stays.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = Path.combine(directory, "source.png")
    var image = Pixel.Image.create(16, 8, .RGBA8)
    image.fill(Pixel.Color.fromRgb(40, 90, 200))
    let bytes = expect image.encode("source.png")
    discard expect File.writeAllBytes(path.toString(), bytes)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}]})
    cookImage(ref cache, path.toString(), bytes.count())
    for isRepaired in [true, false]
    {
        let streaming = ImageStreaming.create({}, ref cache, false)
        defer ImageStreaming.close(streaming)
        streaming.loader = Streaming.Loader.create({manual: true})
        streaming.images.add({path: path, size: bytes.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
        streaming.active.add(0)
        let streamed = ref streaming.images[0]
        streaming.beginCooked(streamed)
        streaming.loader.waitFor(streamed.head)
        streaming.readLookup(streamed)
        streaming.loader.waitFor(streamed.head)
        streaming.readCookedHeader(streamed)
        Swag.require(streamed.pack != null)

        let pack = cache.localPath(TextureCook.cooker(), streamed.cook.key)
        let file = String.from(streamed.cookPath.toString())
        Swag.require(File.exists(file))
        if isRepaired
        {
            // The recipe gives the same bytes: only the file differs.
            let content = expect File.readAllBytes(file)
            cache.publish(TextureCook.cooker(), streamed.cook.key, content.toSlice())
        }

        streaming.levelsFailed(streamed, streamed.tailFirst)
        Swag.require(File.exists(pack) == isRepaired, "the failure of an old pack only removes that pack")
    }
}

// An image that starts again looks for the pack of each encoder again, and keeps their keys apart.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "source.png")
    let source = testNoiseBytes(512 * 1024, 137)
    discard expect File.writeAllBytes(path.toString(), source.toSlice())
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}], racyWindow: 60_000})
    let streaming = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(streaming)
    streaming.loader = Streaming.Loader.create({manual: true})
    if not streaming.cookDevice
    {
        streaming.cookDevice = Memory.new!{TextureCookDevice}()
    }

    streaming.images.add({path: path, size: source.count, cook: TextureCook.create(true, .Bc7, linearLight: false)})
    let streamed = ref streaming.images[0]
    var keys: [2] Cook.Key
    for attempt in 2
    {
        let initial = cache.stats().sources
        streaming.beginCooked(streamed)
        Swag.require(streamed.cook.cpuKey.isEmpty())
        streaming.loader.waitFor(streamed.head)
        streaming.readLookup(streamed)
        Swag.require(streamed.looking and not streamed.whole.isValid(), "the pack of the other encoder is not looked for")
        streaming.loader.waitFor(streamed.head)
        streaming.readLookup(streamed)
        Swag.require(streamed.whole.isValid() and streamed.cook.key != streamed.cook.cpuKey)
        let found: [2] Cook.Key = [streamed.cook.key, streamed.cook.cpuKey]
        Swag.require(attempt == 0 or found == keys)
        keys = found
        let stats = cache.stats().sources
        Swag.require(stats.hashed == initial.hashed + 1 and stats.bytesHashed == initial.bytesHashed + source.count,
                     Format.toString("one texture activation hashed % source bytes across the CPU and Vulkan lookups", stats.bytesHashed - initial.bytesHashed))
        streaming.stop(streamed)
    }

    let beforeNormal = cache.stats()
    streamed.cook.candidate = .Bc5
    streaming.beginCooked(streamed)
    streaming.loader.waitFor(streamed.head)
    streaming.readLookup(streamed)
    Swag.require(not streamed.looking and streamed.whole.isValid() and streamed.cook.cpuKey.isEmpty(),
                 "a BC5 normal map tried a Vulkan BC7 lookup")
    Swag.require(cache.stats().sources.bytesHashed == beforeNormal.sources.bytesHashed + source.count)
    streaming.stop(streamed)

    // With both packs present, the CPU hit ends the lookup on its own.
    streamed.cook.candidate = .Rgba8
    let pixels = Pixel.Image.create(4, 4, .RGBA8)
    let cooked = expect streamed.cook.cook(pixels)
    for key in keys
    {
        let pack = TextureCook.pack(cooked, key)
        cache.publish(TextureCook.cooker(), key, pack.toSlice())
    }

    let beforeHit = cache.stats()
    streaming.beginCooked(streamed)
    streaming.loader.waitFor(streamed.head)
    streaming.readLookup(streamed)
    Swag.require(not streamed.looking and streamed.cook.key == keys[1] and streamed.cook.cpuKey.isEmpty())
    let hits = cache.stats()
    Swag.require(hits.localHits == beforeHit.localHits + 1 and hits.sources.bytesHashed == beforeHit.sources.bytesHashed + source.count)
    streaming.stop(streamed)
}

// Without cooking on demand, a texture and a mesh that found no pack read their sources. Released and activated again, they find
// the packs that another renderer published in between.
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 27, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var map   = Pixel.Image.create(16, 16, .RGBA8)
    map.fill(Pixel.Color.fromRgb(40, 90, 200))
    let bytes = expect map.encode("source.png")
    let image = Path.combine(directory, "source.png")
    discard expect File.writeAllBytes(image.toString(), bytes)
    addImageFile(ref scene, image)
    scene.samplers.add({mipmapFilter: .Linear})
    scene.textures.add({image: 0, sampler: 0})
    if scene.materials.isEmpty()
    {
        scene.materials.add({})
        scene.meshes[0].primitives[0].material = 0
    }

    scene.materials[0].setTexture(.BaseColor, {texture: 0})
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    let loaded = func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1 and renderer.imageStreamingStats().drawable == 1
    var reader = expect Renderer.create(ref device, {quality: .Reference, cook: {directory: directory, racyWindow: 0, onDemand: false}})
    reader.settings.shadows.enabled = false
    expect reader.upload(ref scene)
    drawMeshesUntil(ref reader, ref world, camera, target, loaded)
    let mesh    = ref (unwrap reader.meshStreaming).meshes[0]
    let texture = ref (unwrap reader.imageStreaming).images[0]
    Swag.require(mesh.whole and not mesh.pack and not texture.pack)
    reader.setMeshStreamingActive(0, false)
    reader.setImageStreamingActive(0, false)

    scope
    {
        var writer = expect Renderer.create(ref device, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        writer.settings.shadows.enabled = false
        expect writer.upload(ref scene)
        drawMeshesUntil(ref writer, ref world, camera, target, loaded)
        let cache = unwrap writer.cookCache
        cache.waitPublications()
        Swag.require(cache.stats().published >= 2)
    }

    let published = (unwrap reader.cookCache).stats().published
    reader.setMeshStreamingActive(0, true)
    reader.setImageStreamingActive(0, true)
    drawMeshesUntil(ref reader, ref world, camera, target, loaded)
    Swag.require(mesh.pack != null and not mesh.whole, "the mesh ignores the pack published since its first load")
    Swag.require(not texture.cookPath.isEmpty(), "the texture ignores the pack published since its first load")
    Swag.require((unwrap reader.cookCache).stats().published == published, "the reader cooked")
}

// The cold lookup can supply the actual texture bytes. A warm source index supplies
// only the digest, and a warm cooked pack does not start a whole-image request.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = Path.combine(directory, "source.bmp")
    let pixels = Pixel.Image.create(512, 512, .RGBA8)
    let bytes  = expect pixels.encode("source.bmp")
    discard expect File.writeAllBytes(path.toString(), bytes)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}], racyWindow: 0})
    let streaming = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(streaming)
    streaming.loader = Streaming.Loader.create({manual: true})
    streaming.images.add({path: path, size: bytes.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
    let texture = ref streaming.images[0]
    streaming.beginCooked(texture)
    streaming.loader.waitFor(texture.head)
    let cold = texture.lookupRead
    Swag.require(streaming.loader.state(cold) == .Ready)
    Swag.require(streaming.loader.data(cold).count == Cook.VerifiedFileRead.byteCount(path.count, bytes.count()))
    streaming.readLookup(texture)
    streaming.loader.waitFor(texture.whole)
    Swag.require(streaming.loader.state(texture.whole) == .Ready, streaming.loader.error(texture.whole))
    Swag.require(streaming.loader.stats().bytesRead == 0 and cache.stats().sources.bytesHashed == bytes.count())
    Swag.require(streaming.loader.state(cold) == .Released and streaming.lookupBytes == 0)
    cache.waitPublications()
    Swag.require(cache.lookup(TextureCook.cooker(), texture.cook.key).isHit())
    streaming.stop(texture)

    streaming.beginCooked(texture)
    streaming.loader.waitFor(texture.head)
    let warm = texture.lookupRead
    Swag.require(streaming.loader.data(warm).count == #sizeof(Hash.Md5.Digest))
    streaming.readLookup(texture)
    Swag.require(texture.head.isValid() and not texture.whole.isValid())
    Swag.require(streaming.loader.state(warm) == .Released and streaming.lookupBytes == 0)
    Swag.require(cache.stats().sources.bytesHashed == bytes.count())
}

// An atomic replacement after lookup changes the stamp even at the same size. A queued
// cook discards the old snapshot, recovers from the current file, and skips the old key.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "changing.bmp")
    var pixels = Pixel.Image.create(32, 32, .RGBA8)
    let original = expect pixels.encode("changing.bmp")
    discard expect File.writeAllBytes(path.toString(), original)
    pixels.fill(Pixel.Color.fromRgb(255, 0, 0))
    let changed = expect pixels.encode("changing.bmp")
    let replacement = changed.toArray()
    Swag.require(original.count() == changed.count())

    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}], racyWindow: 0})
    let streaming = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(streaming)
    streaming.loader = Streaming.Loader.create({manual: true})
    streaming.images.add({path: path, size: original.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
    streaming.active.add(0)
    let texture = ref streaming.images[0]
    streaming.beginCooked(texture)
    streaming.loader.waitFor(texture.head)
    let held = texture.lookupRead
    let missed = expect Cook.Lookup.decode(streaming.loader.data(texture.head))
    Swag.require(streaming.loader.data(held).count > original.count() and not missed.isHit())
    streaming.readLookup(texture)
    let queued = texture.whole
    expect Cook.writeReplacing(path.toString(), replacement.toSlice())
    streaming.loader.waitFor(queued)
    Swag.require(streaming.loader.requestFailure(queued).kind == .Read)
    Swag.require(streaming.loader.state(held) == .Released and streaming.loader.stats().bytesRead == 0)
    streaming.readDeliveries()
    Swag.require(texture.whole != queued and texture.retriedRead)
    streaming.loader.waitFor(texture.whole)
    Swag.require(streaming.loader.state(texture.whole) == .Ready and streaming.loader.stats().bytesRead == changed.count())
    cache.waitPublications()
    Swag.require(not cache.lookup(TextureCook.cooker(), missed.key).isHit())
    streaming.stop(texture)

    streaming.beginCooked(texture)
    let pending = texture.head
    let unread  = texture.lookupRead
    Swag.require(pending.isValid() and unread.isValid())
    streaming.stop(texture)
    Swag.require(streaming.loader.state(pending) == .Released and streaming.loader.state(unread) == .Released)
    Swag.require(streaming.lookupBytes == 0)

    streaming.beginCooked(texture)
    streaming.loader.waitFor(texture.head)
    let cancelled = texture.lookupRead
    Swag.require(streaming.loader.data(cancelled).count > changed.count())
    streaming.stop(texture)
    Swag.require(streaming.loader.state(cancelled) == .Released and streaming.lookupBytes == 0)

    // The cancelled cook left the new source digest available under its own stamp.
    streaming.beginCooked(texture)
    streaming.loader.waitFor(texture.head)
    streaming.readLookup(texture)
    streaming.loader.waitFor(texture.whole)
    Swag.require(streaming.loader.state(texture.whole) == .Ready)
    cache.waitPublications()
    Swag.require(texture.cook.key != missed.key and cache.lookup(TextureCook.cooker(), texture.cook.key).isHit())
}

// A digest can remain cheap even when the loader has too little space to keep its source.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = Path.combine(directory, "source.bmp")
    let image = Pixel.Image.create(32, 32, .RGBA8)
    let bytes = expect image.encode("source.bmp")
    discard expect File.writeAllBytes(path.toString(), bytes)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}]})

    const Budget = 64 * 1024_u64
    var memory: Streaming.MemorySource
    let occupied = testNoiseBytes(Budget - 1024, 17)
    memory.add("other data", occupied.toSlice())
    let streaming = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(streaming)
    streaming.loader = Streaming.Loader.create({manual: true, stagingBudget: Budget})
    let other = streaming.loader.request({source: ref memory, resource: "other data", size: occupied.count})
    streaming.loader.waitFor(other)
    streaming.images.add({path: path, size: bytes.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
    let texture = ref streaming.images[0]
    streaming.beginCooked(texture)
    streaming.loader.waitFor(texture.head)
    Swag.require(texture.lookupRead.isValid() and streaming.loader.data(texture.lookupRead).count == #sizeof(Hash.Md5.Digest))
    Swag.require(streaming.loader.stats().peakStagingBytes <= Budget)
    streaming.loader.release(other)
    let before = streaming.loader.stats().bytesRead
    streaming.readLookup(texture)
    streaming.loader.waitFor(texture.whole)
    Swag.require(streaming.loader.state(texture.whole) == .Ready)
    Swag.require(streaming.loader.stats().bytesRead == before + bytes.count() and cache.stats().sources.bytesHashed == bytes.count())
}

// Static sources can generate tangents while decoding, even when backed by the HLOD format.
#test
{
    var source = PrimitiveFile{vertexCount: 4096, indexCount: 6144, hlod: true}
    let decode = MeshCook.decodeBytes(ref source)
    let cook   = MeshCook.workingBytes(ref source, true)
    source.recipe.tangentSet = 0
    Swag.require(MeshCook.decodeBytes(ref source) > decode)
    Swag.require(MeshCook.workingBytes(ref source, true) > cook)

    source.hlodFlags = 2
    Swag.require(MeshCook.decodeBytes(ref source) == decode)
    Swag.require(MeshCook.workingBytes(ref source, true) == cook)
}
