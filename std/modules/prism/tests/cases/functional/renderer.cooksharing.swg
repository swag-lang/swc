#global private

using Core, Gpu.Vulkan

// Use the same timestamp for both objects, independently of filesystem clock precision.
func fixCookSourceWriteTime(path: string)
{
    const Seconds = 1_700_000_000_s64
    #static if #os == Swag.TargetOs.Windows
    {
        const Ticks = 116_444_736_000_000_000_u64 + cast(u64, Seconds) * 10_000_000
        let wide = Utf16.toZeroTerminated(path)
        let handle = expect Win32.CreateFileW(wide.buffer, Win32.FILE_WRITE_ATTRIBUTES, Win32.FILE_SHARE_READ | Win32.FILE_SHARE_DELETE,
                                              null, Win32.OPEN_EXISTING, Win32.FILE_ATTRIBUTE_NORMAL, null)
        defer discard Win32.CloseHandle(handle)
        let time = Win32.FILETIME{cast(u32, Ticks & 0xFFFF_FFFF), cast(u32, Ticks >> 32)}
        expect Win32.SetFileTime(handle, null, null, ref time)
    }
    else
    {
        let native = String.from(path)
        let times: [2] Linux.timespec = [{tv_nsec: Linux.UTIME_OMIT}, {tv_sec: Seconds}]
        Swag.require(Linux.utimensat(Linux.AT_FDCWD, native.storage(), times.buffer, 0) == 0)
    }
}

func replaceCookSourceOnWorker(path: string, bytes: [..] const u8)
{
    let staged = String.join(path, ".replacement")
    discard expect File.writeAllBytes(staged.toString(), bytes)
    fixCookSourceWriteTime(staged)

    let stagedPath = staged.toString()
    var edit: Swag.Work
    var worker: Swag.Executor
    worker.start("Prism source replacement")
    defer worker.close()
    edit.submit(func|path, stagedPath|() { expect File.move(path, stagedPath) }, executor: ref worker)
    edit.wait()
}

// Equivalent paged meshes at different offsets share a cold cook and keep independent tickets.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 4)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    Swag.require(scene.meshes[0].primitives[0].deferred.ranges[0].offset != scene.meshes[1].primitives[0].deferred.ranges[0].offset)

    for cancel in [false, true]
    {
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        var gate:  CookWriteGate
        var cache: Cook.Cache
        cache.open({tiers: [{path: directory}]})
        defer gate.release()
        if not Swag.jit()
        {
            cache.beforeLocalWrite = func|ref gate|(name: string) { gate.hold(name) }
        }

        var activity: ViewActivityLog
        let streaming = MeshStreaming.create(ref cache, true)
        defer MeshStreaming.close(streaming)
        streaming.activity = ref activity
        streaming.loader   = Streaming.Loader.create({manual: true})
        for index in 3
        {
            let copy = Memory.new!{PrimitiveFile}()
            deref copy = scene.meshes[index % 2].primitives[0].deferred
            streaming.meshes.add({file: copy, primitive: cast(u32, index), cook: {paged: index < 2}})
        }

        streaming.start(3, active: true)
        for ref mesh in streaming.meshes
        {
            streaming.loader.waitFor(mesh.head)
        }

        for index in 0_u32 until 3_u32
        {
            streaming.readLookup(index)
        }

        let first   = streaming.meshes[0].request
        let other   = streaming.meshes[1].request
        let classic = streaming.meshes[2].request
        let counts  = ref activity.cooks[cast(u32, ViewCook.Meshes)]
        Swag.require(first != other and counts.queued == 2)
        if cancel
        {
            streaming.stop(0)
            Swag.check(streaming.loader.state(first) == .Released)
            Swag.check(counts.queued == 2)
        }

        streaming.loader.waitFor(other)
        streaming.loader.waitFor(classic)
        let output = streaming.loader.data(other)
        let cooked = expect cookedLevelsOf(output)
        Swag.check(cooked.pagedPack and cooked.parts.count == 1 and cooked.levels.count > 1)
        if not cancel
        {
            Swag.check(streaming.loader.data(first).buffer == output.buffer)
        }

        streaming.loader.pump(ref streaming.delivered)
        for request in streaming.delivered
        {
            streaming.deliver(request)
        }

        Swag.check(streaming.ready.count == (cancel ? 2 : 3))
        Swag.check(counts.queued == 0 and counts.cooking == 0 and counts.cooked == 2)
        if not Swag.jit()
        {
            Swag.require(streaming.loader.publication(other).state() == .Pending)
            Swag.require(streaming.loader.publication(classic).state() == .Pending)
            Swag.require(not File.exists(cache.localPath(MeshCook.cooker(), streaming.meshes[1].cook.key).toString()))
        }

        gate.release()
        cache.waitPublications()
        Swag.check(cache.stats().published == 2)
        Swag.check(cache.lookup(MeshCook.cooker(), streaming.meshes[1].cook.key).isHit())
        Swag.check(cache.lookup(MeshCook.cooker(), streaming.meshes[2].cook.key).isHit())
    }
}

// Compressed geometry is verified against the bytes read from disk, before decoding.
#test
{
    var files = documentFiles()
    var json  = expect File.readAllText(testFixturePath("meshopt-cube.gltf"))
    for name in ["meshopt-cube-compressed.bin", "meshopt-cube-fallback.bin"]
    {
        let bytes = expect File.readAllBytes(testFixturePath(name))
        discard files.write(name, bytes.toSlice())
        json.replace(Format.toString("../bin/%", name), name)
    }

    let path    = files.write("cube.gltf", json.toSlice())
    let scene   = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let data    = ref scene.meshes[0].primitives[0].deferred
    var encoded = false
    for range in data.ranges where range.isEncoded()
    {
        encoded = true
    }

    Swag.require(encoded)
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}]})
    let streaming = MeshStreaming.create(ref cache, true)
    defer MeshStreaming.close(streaming)
    let file = Memory.new!{PrimitiveFile}()
    deref file = deref data
    streaming.meshes.add({file: file})
    streaming.start(1, active: true)
    let mesh = ref streaming.meshes[0]
    streaming.loader.waitFor(mesh.head)
    streaming.readLookup(0)
    streaming.loader.waitFor(mesh.request)
    let cooked   = expect cookedLevelsOf(streaming.loader.data(mesh.request))
    let geometry = expect geometryOf(cooked.parts[0])
    Swag.check(geometry.view.indices.count == file.indexCount)
    cache.waitPublications()
    Swag.check(cache.lookup(MeshCook.cooker(), mesh.cook.key).isHit())
}

// Only the changed range gets its replacement. The other copy retries from its own offset.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 4)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let file  = Memory.new!{PrimitiveFile}()
    deref file = scene.meshes[0].primitives[0].deferred
    let range = ref file.ranges[0]
    fixCookSourceWriteTime(range.path)
    let previous = expect Cook.SourceIndex.stampOf(range.path)

    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}], verifySources: true})
    let streaming = MeshStreaming.create(ref cache, true)
    defer MeshStreaming.close(streaming)
    streaming.localFiles = Streaming.FileSource.create({backend: .Threads, threads: 1})
    streaming.localFiles.readsCookPacks()
    streaming.loader = Streaming.Loader.create({manual: true})
    streaming.meshes.add({file: file, cook: {paged: true}})
    let copy = Memory.new!{PrimitiveFile}()
    deref copy = scene.meshes[1].primitives[0].deferred
    streaming.meshes.add({file: copy, cook: {paged: true}})
    streaming.start(2, active: true)
    let mesh  = ref streaming.meshes[0]
    let other = ref streaming.meshes[1]
    streaming.loader.waitFor(mesh.head)
    streaming.loader.waitFor(other.head)
    let missed = expect Cook.StreamedLookup.decode(streaming.loader.data(mesh.head))
    Swag.require(not missed.lookup.key.isEmpty() and not missed.lookup.isHit())

    let primer = streaming.loader.request({source: streaming.source, resource: range.path, offset: range.offset, size: range.size})
    streaming.loader.waitFor(primer)
    Swag.require(streaming.loader.state(primer) == .Ready)
    streaming.loader.release(primer)

    var bytes = expect File.readAllBytes(range.path.toString())
    bytes[range.offset] ^= 1
    replaceCookSourceOnWorker(range.path, bytes.toSlice())
    let current = expect Cook.SourceIndex.stampOf(range.path)
    Swag.require(current.modified == previous.modified and current.size == previous.size and current.identity != previous.identity)
    streaming.readLookup(0)
    streaming.readLookup(1)
    Swag.require(other.cook.key == missed.lookup.key)
    streaming.loader.waitFor(mesh.request)
    let cooked = expect cookedLevelsOf(streaming.loader.data(mesh.request))
    Swag.check(cooked.parts.count > 1 and not cooked.pagedPack)
    Swag.check(not cache.lookup(MeshCook.cooker(), missed.lookup.key).isHit())

    Swag.require(streaming.loader.state(other.request) == .Failed)
    streaming.deliver(other.request)
    Swag.require(other.retriedRead)
    streaming.loader.waitFor(other.request)
    let original = expect cookedLevelsOf(streaming.loader.data(other.request))
    cache.waitPublications()
    Swag.check(original.pagedPack and cache.lookup(MeshCook.cooker(), missed.lookup.key).isHit())

    streaming.stop(0)
    streaming.begin(0)
    streaming.loader.waitFor(mesh.head)
    streaming.readLookup(0)
    streaming.loader.waitFor(mesh.request)
    cache.waitPublications()
    let currentPack = cache.lookup(MeshCook.cooker(), mesh.cook.key)
    Swag.require(mesh.cook.key != missed.lookup.key and currentPack.isHit())

    var clean: Cook.Cache
    let cleanPath = Path.combine(directory, "clean")
    clean.open({tiers: [{path: cleanPath}], verifySources: true})
    let fresh = MeshStreaming.create(ref clean, true)
    defer MeshStreaming.close(fresh)
    fresh.loader = Streaming.Loader.create({manual: true})
    let freshFile = Memory.new!{PrimitiveFile}()
    deref freshFile = deref file
    fresh.meshes.add({file: freshFile, cook: {paged: true}})
    fresh.start(1, active: true)
    let freshMesh = ref fresh.meshes[0]
    fresh.loader.waitFor(freshMesh.head)
    fresh.readLookup(0)
    fresh.loader.waitFor(freshMesh.request)
    clean.waitPublications()
    let freshPack = clean.lookup(MeshCook.cooker(), freshMesh.cook.key)
    Swag.require(freshPack.isHit() and freshMesh.cook.key == mesh.cook.key)
    let cookedBytes = expect File.readAllBytes(currentPack.path)
    let freshBytes  = expect File.readAllBytes(freshPack.path)
    Swag.require(cookedBytes.toSlice() == freshBytes.toSlice())
}

// Identical PNGs in different files share a decode, while a different mip filter keeps its own result.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path      = Path.combine(directory, "shared.png")
    let otherPath = Path.combine(directory, "copy.png")
    var image     = Pixel.Image.create(17, 9, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 0, 0))
    let bytes = expect image.encode("shared.png")
    discard expect File.writeAllBytes(path.toString(), bytes)
    discard expect File.writeAllBytes(otherPath.toString(), bytes)

    var gate:  CookWriteGate
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}]})
    defer gate.release()
    if not Swag.jit()
    {
        cache.beforeLocalWrite = func|ref gate|(name: string) { gate.hold(name) }
    }

    var activity: ViewActivityLog
    let streaming = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(streaming)
    streaming.activity = ref activity
    streaming.loader   = Streaming.Loader.create({manual: true})
    for index in 3
    {
        streaming.images.add({path: index == 1 ? otherPath : path, size: bytes.count(), cook: TextureCook.create(true, .Rgba8, linearLight: index == 2)})
    }

    for ref texture in streaming.images
    {
        streaming.beginCooked(texture)
    }

    for ref texture in streaming.images
    {
        streaming.loader.waitFor(texture.head)
    }

    for ref texture in streaming.images
    {
        streaming.readLookup(texture)
    }

    let first  = streaming.images[0].whole
    let other  = streaming.images[1].whole
    let linear = streaming.images[2].whole
    let counts = ref activity.cooks[cast(u32, ViewCook.Textures)]
    Swag.require(first != other and counts.queued == 2)
    streaming.stop(ref streaming.images[0])
    Swag.check(streaming.loader.state(first) == .Released and counts.queued == 2)
    streaming.loader.waitFor(other)
    streaming.loader.waitFor(linear)
    Swag.check(streaming.loader.state(other) == .Ready and streaming.loader.data(other).count > 0)
    Swag.check(streaming.loader.state(linear) == .Ready and streaming.loader.data(linear).count > 0)
    Swag.check(counts.queued == 0 and counts.cooking == 0 and counts.cooked == 2)
    for index in 1 until 3
    {
        let cook   = streaming.images[index].cook
        let cooked = expect cook.cook(image)
        var delivery: Array!{u8}
        deliverCookedTexture(ref delivery, cooked)
        Swag.require(streaming.loader.data(streaming.images[index].whole) == delivery.toSlice())
        if not Swag.jit()
        {
            Swag.require(not File.exists(cache.localPath(TextureCook.cooker(), cook.key)))
        }
    }

    gate.release()
    cache.waitPublications()
    Swag.check(cache.stats().published == 4)
    for index in 1 until 3
    {
        let cook     = streaming.images[index].cook
        let pack     = expect File.readAllBytes(cache.localPath(TextureCook.cooker(), cook.key))
        let cooked   = expect cook.cook(image)
        let expected = TextureCook.pack(cooked, cook.key)
        Swag.require(pack.toSlice() == expected.toSlice())
    }
}

// The first source can disappear after lookup. A healthy copy must not inherit its read failure.
#test
{
    var files     = documentFiles()
    let pixels    = Pixel.Image.create(4, 4, .RGBA8)
    var encoded   = expect pixels.encode("copy.png")
    let bytes     = unwrap encoded.toSlice()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}]})
    let streaming = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(streaming)
    streaming.loader = Streaming.Loader.create({manual: true})
    for name, index in ["missing.png", "copy.png"]
    {
        let path = files.write(name, bytes)
        streaming.images.add({path: path, size: bytes.count, cook: TextureCook.create(true, .Rgba8, linearLight: false)})
        streaming.active.add(cast(u32, index))
    }

    for ref image in streaming.images
    {
        streaming.beginCooked(image)
        streaming.loader.waitFor(image.head)
    }

    let missing = ref streaming.images[0]
    let copy    = ref streaming.images[1]
    expect File.delete(missing.path.toString())
    streaming.source.reopen(missing.path.toString())
    streaming.readLookup(missing)
    streaming.readLookup(copy)
    streaming.loader.waitFor(copy.whole)
    Swag.require(streaming.loader.requestFailure(copy.whole).kind == .OtherSource)
    streaming.readDeliveries()
    streaming.loader.waitFor(copy.whole)
    streaming.loader.waitFor(missing.whole)
    streaming.readDeliveries()
    Swag.check(missing.stage == .Failed and streaming.loader.state(copy.whole) == .Ready)
    cache.waitPublications()
    Swag.check(cache.stats().published == 2 and cache.lookup(TextureCook.cooker(), copy.cook.key).isHit())
}

// A changed image can still draw but cannot stand in for another file with the old content.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = Path.combine(directory, "changed.bmp")
    let copy   = Path.combine(directory, "original.bmp")
    var image  = Pixel.Image.create(17, 9, .RGBA8)
    let before = expect image.encode("changed.bmp")
    discard expect File.writeAllBytes(path.toString(), before)
    discard expect File.writeAllBytes(copy.toString(), before)

    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}], verifySources: true})
    let streaming = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(streaming)
    streaming.loader = Streaming.Loader.create({manual: true})
    streaming.images.add({path: path, size: before.count(), cook: TextureCook.create(true, .Rgba8, linearLight: true)})
    streaming.images.add({path: copy, size: before.count(), cook: TextureCook.create(true, .Rgba8, linearLight: true)})
    streaming.active.add(1)
    let texture  = ref streaming.images[0]
    let original = ref streaming.images[1]
    streaming.beginCooked(texture)
    streaming.beginCooked(original)
    streaming.loader.waitFor(texture.head)
    streaming.loader.waitFor(original.head)
    let missed = expect Cook.Lookup.decode(streaming.loader.data(texture.head))
    Swag.require(not missed.key.isEmpty() and not missed.isHit())

    image.fill(Pixel.Color.fromRgb(255, 0, 0))
    let after = expect image.encode("changed.bmp")
    Swag.require(before.count() == after.count())
    let bytes = after.toArray()
    expect Cook.writeReplacing(path.toString(), bytes.toSlice())
    streaming.source.reopen(path.toString())
    streaming.readLookup(texture)
    streaming.readLookup(original)
    streaming.loader.waitFor(texture.whole)
    Swag.check(streaming.loader.state(texture.whole) == .Ready and streaming.loader.data(texture.whole).count > 0)
    Swag.check(not cache.lookup(TextureCook.cooker(), missed.key).isHit())

    Swag.require(streaming.loader.state(original.whole) == .Failed)
    Swag.check(streaming.loader.data(original.whole).count == 0)
    let retained = streaming.loader.retainReady(texture.whole)
    Swag.check(streaming.loader.state(retained) == .Ready)
    streaming.loader.release(retained)
    streaming.readDeliveries()
    Swag.require(original.retriedRead)
    streaming.loader.waitFor(original.whole)
    Swag.check(streaming.loader.state(original.whole) == .Ready)
    cache.waitPublications()
    Swag.check(cache.lookup(TextureCook.cooker(), missed.key).isHit())

    streaming.stop(texture)
    streaming.beginCooked(texture)
    streaming.loader.waitFor(texture.head)
    streaming.readLookup(texture)
    streaming.loader.waitFor(texture.whole)
    cache.waitPublications()
    Swag.check(texture.cook.key != missed.key and cache.lookup(TextureCook.cooker(), texture.cook.key).isHit())
}

// A texture queued by the previous scene can still complete after the view resets its HUD.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "old.png")
    var pixels = Pixel.Image.create(17, 9, .RGBA8)
    pixels.fill(Pixel.Color.fromRgb(255, 0, 0))
    let bytes = expect pixels.encode("old.png")
    discard expect File.writeAllBytes(path.toString(), bytes)

    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}]})
    var hud: DebugDraw.Hud
    var activity = ViewActivityLog{hud: ref hud}
    let streaming = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(streaming)
    streaming.activity = ref activity
    streaming.loader   = Streaming.Loader.create({manual: true})
    streaming.images.add({path: path, size: bytes.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
    let texture = ref streaming.images[0]
    streaming.beginCooked(texture)
    streaming.loader.waitFor(texture.head)
    streaming.readLookup(texture)
    let counts = ref activity.cooks[cast(u32, ViewCook.Textures)]
    Swag.require(counts.queued == 1)

    streaming.cookGeneration = resetViewCooks(ref activity)
    streaming.loader.waitFor(texture.whole)
    Swag.require(streaming.loader.state(texture.whole) == .Ready, "the previous cook did not finish")
    Swag.require(counts.queued == 0 and counts.cooking == 0 and counts.cooked == 0 and counts.failed == 0,
                 "the previous scene's texture reached the new scene's cook counters")
    Swag.require(not hud.hasGroup(PrepareGroup) and not activity.pending)

    // The same loader reports its next scene's work.
    streaming.clear()
    let freshPath = Path.combine(directory, "current.png")
    pixels.fill(Pixel.Color.fromRgb(0, 0, 255))
    let freshBytes = expect pixels.encode("current.png")
    discard expect File.writeAllBytes(freshPath.toString(), freshBytes)
    streaming.images.add({path: freshPath, size: freshBytes.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
    let current = ref streaming.images[0]
    streaming.beginCooked(current)
    streaming.loader.waitFor(current.head)
    streaming.readLookup(current)
    Swag.require(counts.queued == 1)
    streaming.loader.waitFor(current.whole)
    Swag.require(streaming.loader.state(current.whole) == .Ready and counts.cooked == 1)
    Swag.require(counts.queued == 0 and counts.cooking == 0 and counts.failed == 0 and activity.pending == .Textures)
}

// A fresh cook can key the new version while an earlier streaming read still holds the
// old native file object. A stable modification time must not make these versions interchangeable.
#test
{
    if Swag.jit()
    {
        return
    }

    for verifySources in [false, true]
    {
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        let path = Path.combine(directory, "current.bmp")
        var pixels = Pixel.Image.create(32, 32, .RGBA8)
        let original = expect pixels.encode("current.bmp")
        discard expect File.writeAllBytes(path.toString(), original)
        fixCookSourceWriteTime(path)
        let previous = expect Cook.SourceIndex.stampOf(path.toString())

        var cache: Cook.Cache
        cache.open({tiers: [{path: directory}], racyWindow: 0, verifySources: verifySources})
        let streaming = ImageStreaming.create({}, ref cache, true)
        defer ImageStreaming.close(streaming)
        streaming.localFiles = Streaming.FileSource.create({backend: .Threads, threads: 1})
        streaming.localFiles.readsCookPacks()
        streaming.loader = Streaming.Loader.create({manual: true})
        streaming.images.add({path: path, size: original.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
        let texture = ref streaming.images[0]
        let recipe = texture.cook.recipe(path, original.count(), 0)
        let oldKey = expect cache.keyOf(recipe)

        let primer = streaming.loader.request(streaming.fileRead(texture))
        streaming.loader.waitFor(primer)
        Swag.require(streaming.loader.data(primer) == unwrap original.toSlice())
        streaming.loader.release(primer)

        pixels.fill(Pixel.Color.fromRgb(255, 0, 0))
        let replacement = expect pixels.encode("current.bmp")
        Swag.require(replacement.count() == original.count())
        replaceCookSourceOnWorker(path, unwrap replacement.toSlice())
        let current = expect Cook.SourceIndex.stampOf(path)
        Swag.require(previous.modified and previous.modified == current.modified and previous.size == current.size)
        Swag.require(previous.identity != current.identity)
        let newKey = expect cache.keyOf(recipe)
        Swag.require(oldKey != newKey)

        // The source itself reuses cached handles for general streaming reads.
        let cached = streaming.loader.request(streaming.fileRead(texture))
        streaming.loader.waitFor(cached)
        Swag.require(streaming.loader.data(cached) == unwrap original.toSlice())
        streaming.loader.release(cached)

        streaming.beginCooked(texture)
        streaming.loader.waitFor(texture.head)
        streaming.readLookup(texture)
        streaming.loader.waitFor(texture.whole)
        Swag.require(streaming.loader.state(texture.whole) == .Ready and texture.cook.key == newKey)
        cache.waitPublications()
        let currentPack = cache.lookup(TextureCook.cooker(), newKey)
        Swag.require(currentPack.isHit(), "the keyed cook read the previous file object")
        Swag.require(not cache.lookup(TextureCook.cooker(), oldKey).isHit())

        var clean: Cook.Cache
        let cleanPath = Path.combine(directory, "clean")
        clean.open({tiers: [{path: cleanPath}], racyWindow: 0, verifySources: verifySources})
        let fresh = ImageStreaming.create({}, ref clean, true)
        defer ImageStreaming.close(fresh)
        fresh.loader = Streaming.Loader.create({manual: true})
        fresh.images.add({path: path, size: replacement.count(), cook: TextureCook.create(true, .Rgba8, linearLight: false)})
        let freshImage = ref fresh.images[0]
        fresh.beginCooked(freshImage)
        fresh.loader.waitFor(freshImage.head)
        fresh.readLookup(freshImage)
        fresh.loader.waitFor(freshImage.whole)
        clean.waitPublications()
        let freshPack = clean.lookup(TextureCook.cooker(), freshImage.cook.key)
        Swag.require(freshPack.isHit() and freshImage.cook.key == newKey)
        let cookedBytes = expect File.readAllBytes(currentPack.path)
        let freshBytes  = expect File.readAllBytes(freshPack.path)
        Swag.require(cookedBytes.toSlice() == freshBytes.toSlice())
    }
}
