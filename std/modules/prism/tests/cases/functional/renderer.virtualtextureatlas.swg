#global private

using Core, Core.Math

struct VirtualTextureTestPush
{
    binding: Shading.VirtualTextureBinding
    output:  u32
    baseMip: f32
}

const SampleVirtualTextureStage = #run testStage("sampleVirtualTexture", """
    struct VirtualTextureTestPush
    {
        binding: VirtualTextureBinding
        output:  u32
        baseMip: f32
    }

    #[Swag.Shader.Compute(8)]
    func sampleVirtualTexture(push: VirtualTextureTestPush)
    {
        let i = Swag.Shader.globalInvocationId().x
        let x = i & 1 ? 0.75_f32 : 0.25
        let mip = push.baseMip + cast(f32, i / 2) * 0.5
        let binding = VirtualTextureBinding.fromTable(push.binding.sources.z)
        writableAt!{F32x4}(push.output)[i] = binding.sample([x, 0.5], mip)
    }
    """, files: [swagFile("virtualtexture.swg", #include("../../../src/renderer/streaming/shaders/virtualtexture.swg"))])

func sampleAtlas(gpu: IDevice, pipeline: PipelineHandle, atlas: *Streaming.VirtualTextureAtlas, baseMip = 0.0_f32)->Array!{f32}
{
    let output = expect gpu.createBuffer({size: 8 * 16, usage: .Storage | .CopySource}, [])
    defer gpu.destroyBuffer(output)
    let id = expect gpu.createBufferDescriptor(output, 0, 0)
    defer gpu.destroyDescriptor(id)
    discard submitAtlasSample(gpu, pipeline, atlas, output, id, baseMip: baseMip)
    return readFloats(gpu, output, 0, 32)
}

func submitAtlasSample(gpu: IDevice, pipeline: PipelineHandle, atlas: *Streaming.VirtualTextureAtlas,
                       output: BufferHandle, id: Descriptor, queue = QueueKind.Graphics,
                       waits: [..] const SubmitTicket = [], baseMip = 0.0_f32)->SubmitTicket
{
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(output, .AnyRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(VirtualTextureTestPush{atlas.binding(), id.index, baseMip})
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .AnyRead))
    let lists: [1] *const CommandList = [ref commands]
    let ticket = expect gpu.submit({queue, lists, waits})
    atlas.noteUse(ticket)
    return ticket
}

func exerciseTextureAtlas(gpu: IDevice, normal: bool = false)
{
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: SampleVirtualTextureStage, name: "test.sampleVirtualTexture"},
                                                     pushConstantBytes: #sizeof(VirtualTextureTestPush)})
    defer gpu.destroyPipeline(pipeline)
    // The left and right sample sites will carry different fine-level signals.
    var image = Pixel.Image.create(256, 8, .RGBA8)
    for y in 8
    {
        for x in 256
        {
            let at = (y * 256 + x) * 4
            let code = cast(u8, ((x / 8) & 1) != 0 ? 240 : 16)
            image.pixels[at] = code
            image.pixels[at + 1] = 128
            image.pixels[at + 2] = cast(u8, 255 - code)
            image.pixels[at + 3] = 255
        }
    }

    // Only the left half carries a distinct finest-level signal at u = 0.25.
    // The sample lies at the boundary between the two middle texels of a mip-one texel pair.
    for y in 8_u32
    {
        for x in [63_u64, 64, 191, 192]
        {
            let code = cast(u8, x < 128 ? 255 : 0)
            image.pixels[(y * 256 + x) * 4] = code
            image.pixels[(y * 256 + x) * 4 + 2] = cast(u8, 255 - code)
        }
    }

    var files = documentFiles()
    let path = files.write("renderable-virtual-texture.swagpack", [])
    let options = normal ? Cook.VirtualTexture.Options{format: .Bc5, usage: .Normal} : Cook.VirtualTexture.Options{}
    expect Cook.VirtualTexture.cook(path.toString(), ref image, options)
    var file = Streaming.FileSource.create({threads: 1})
    var source: Streaming.Pack.Source
    source.open(expect Streaming.Pack.Index.load(path.toString()), path.toString(), ref file)
    var atlas: Streaming.VirtualTextureAtlas
    requireError(try atlas.open(gpu, ref source, 9, budget: 1))
    expect atlas.open(gpu, ref source, 9, budget: 4 * 1024 * 1024)
    Swag.require(atlas.allocatedBytes() <= 4 * 1024 * 1024)

    let before = sampleAtlas(gpu, pipeline, ref atlas)
    Swag.require(Math.abs(before[0] - before[16]) < 0.01 and Math.abs(before[4] - before[20]) < 0.01)
    Swag.require(expect atlas.makeResident({0, 0, 0}))
    let left = sampleAtlas(gpu, pipeline, ref atlas)
    Swag.require(left[0] > before[0] + 0.12 and Math.abs(left[4] - before[4]) < 0.01)
    Swag.require(Math.abs(left[16] - before[16]) < 0.01)
    Swag.require(Math.abs(left[8] - (left[0] + left[16]) * 0.5) < 0.016)
    if normal
    {
        Swag.require(left[2] + 0.12 < before[2])
    }

    Swag.require(expect atlas.makeResident({0, 1, 0}))
    let right = sampleAtlas(gpu, pipeline, ref atlas)
    Swag.require(Math.abs(right[0] - before[0]) < 0.01 and right[4] + 0.12 < before[4])
    if normal
    {
        Swag.require(right[6] > before[6] + 0.12)
    }
}

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseTextureAtlas(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseTextureAtlas(device)
    if device.features().bcTextures
    {
        exerciseTextureAtlas(device, normal: true)
    }
}

func renderVirtualColor(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->[3] u8
{
    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, target)
    let at = (32_u64 * 64 + 32) * 4
    return [image.pixels[at], image.pixels[at + 1], image.pixels[at + 2]]
}

enum VirtualTextureDelivery
{
    Manual
    Serviced
    Automatic
    Corrupted
}

func exerciseVirtualMaterial(gpu: IDevice, delivery = VirtualTextureDelivery.Manual)
{
    var scene = texturedSquare({})
    scene.textures[0].image = NoImage
    for ref uv in scene.meshes[0].primitives[0].texCoordSets[0]
    {
        deref uv = {64.5 / 256, 0.5}
    }

    var source = Pixel.Image.create(256, 8, .RGBA8)
    for y in 8
    {
        for x in 256
        {
            let at = (y * 256 + x) * 4
            source.pixels[at] = x == 64 ? 255 : 0
            source.pixels[at + 1] = x == 64 ? 0 : 255
            source.pixels[at + 2] = 0
            source.pixels[at + 3] = 255
        }
    }

    var files = documentFiles()
    let path = files.write("virtual-base-color.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref source, {usage: .Color})
    if delivery == .Corrupted
    {
        let index = expect Streaming.Pack.Index.load(path.toString())
        let resource = index.find("page/0/0/0")
        let chunk = index.chunk(index.resourceChunks(resource).first)
        var stream = expect File.open(path.toString(), .Open, .ReadWrite, .Zero)
        expect stream.seek(.Begin, cast(s64, chunk.fileOffset))
        var bytes: [1] u8
        Swag.require(expect stream.readExact(bytes))
        bytes[0] ^= 0x40
        expect stream.writeAllAt(chunk.fileOffset, bytes)
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper = .Clamp
    renderer.settings.virtualTextureStreaming = delivery == .Automatic
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let baseline = renderVirtualColor(gpu, ref renderer, ref world, camera, target)
    Swag.require(baseline[0] >= 250 and baseline[1] >= 250 and baseline[2] >= 250,
                 Format.toString("authored RGB %/%/%", baseline[0], baseline[1], baseline[2]))
    expect renderer.bindVirtualBaseColor(0, path.toString(), capacity: 9, budget: 4 * 1024 * 1024,
                                         shareFinePages: delivery == .Automatic)
    let coarse = renderVirtualColor(gpu, ref renderer, ref world, camera, target)
    Swag.require(coarse[0] > 24 and coarse[1] > 24 and coarse[2] <= 2,
                 Format.toString("virtual tail RGB %/%/%", coarse[0], coarse[1], coarse[2]))
    if delivery == .Automatic and gpu.features().fragmentStores
    {
        let mount = (unwrap renderer.virtualTextureMounts.tryFind(0)).value
        let deadline = Time.monotonicMilliseconds() + 3000
        while Time.monotonicMilliseconds() < deadline and not mount.atlas.isResident({0, 0, 0})
        {
            discard renderVirtualColor(gpu, ref renderer, ref world, camera, target)
            if not mount.atlas.isResident({0, 0, 0})
            {
                Threading.Thread.sleep(1_ms)
            }
        }

        Swag.require(mount.atlas.isResident({0, 0, 0}))
    }
    else if delivery != .Manual and gpu.features().fragmentStores
    {
        let reading = expect renderer.streamVirtualBaseColorPages()
        Swag.require(reading.requested == 1 and reading.outstanding == 1 and reading.published == 0)
        let waiting = renderVirtualColor(gpu, ref renderer, ref world, camera, target)
        Swag.require(waiting == coarse)
        let request = renderer.virtualTextureLoads[0].request
        let loader = unwrap renderer.virtualTextureLoader
        loader.waitFor(request)
        var published: VirtualBaseColorStreaming
        let deadline = Time.monotonicMilliseconds() + 2000
        while Time.monotonicMilliseconds() < deadline and not (published.published or published.failed)
        {
            published = expect renderer.streamVirtualBaseColorPages()
            if published.outstanding
            {
                Threading.Thread.sleep(1_ms)
            }
        }

        if delivery == .Corrupted
        {
            Swag.require(published.failed == 1 and published.outstanding == 0 and not published.published)
            let fallback = renderVirtualColor(gpu, ref renderer, ref world, camera, target)
            Swag.require(fallback == coarse)
            let ignored = expect renderer.streamVirtualBaseColorPages()
            Swag.require(not ignored.requested and not ignored.outstanding)
            return
        }

        Swag.require(published.published == 1 and published.outstanding == 0 and not published.failed)
    }
    else
    {
        if gpu.features().fragmentStores
        {
            let demand = expect renderer.takeVirtualBaseColorFeedback()
            Swag.require(demand.requests.count == 1 and demand.cameraOverflow == 0)
            let request = demand.requests[0]
            Swag.require(request.material == 0 and request.page.mip == 0 and request.page.x == 0 and request.page.y == 0)
            Swag.require(request.samples > 0 and not request.offscreen)
        }

        Swag.require(expect renderer.requestVirtualBaseColorPage(0, {0, 0, 0}))
    }

    let fine = renderVirtualColor(gpu, ref renderer, ref world, camera, target)
    Swag.require(fine[0] >= 250 and fine[1] <= 2 and fine[2] <= 2,
                 Format.toString("virtual fine RGB %/%/%", fine[0], fine[1], fine[2]))
    renderer.unbindVirtualBaseColor(0)
    let unbound = renderVirtualColor(gpu, ref renderer, ref world, camera, target)
    Swag.require(unbound[0] >= 250 and unbound[1] >= 250 and unbound[2] >= 250)
}

// Draw an ordinary scene material with an opt-in virtual pack and verify the coarse and fine reads.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseVirtualMaterial(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseVirtualMaterial(device)
}

// Feedback alone can load the fine page on a worker and publish it for a later draw.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseVirtualMaterial(device, .Serviced)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseVirtualMaterial(device, .Serviced)
}

// An opted-in draw services and publishes its own missing pages as frames advance.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseVirtualMaterial(device, .Automatic)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseVirtualMaterial(device, .Automatic)
}

// A damaged page remains absent, and a hot camera does not keep retrying its corrupt bytes.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseVirtualMaterial(device, .Corrupted)
}

func exerciseHeldVirtualTextureLayer(shareFinePages: bool)
{
    var device: RecordingDevice
    device.holdQueues = true
    let gpu: IDevice = ref device
    var image = Pixel.Image.create(256, 8, .RGBA8)
    Memory.clear(image.pixels.storage(), image.byteCount)
    var files = documentFiles()
    let path = files.write("virtual-held-layer.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {usage: .Color})
    var file = Streaming.FileSource.create({threads: 1})
    var source: Streaming.Pack.Source
    source.open(expect Streaming.Pack.Index.load(path.toString()), path.toString(), ref file)
    var caches: Streaming.VirtualTextureCaches
    defer caches.trim(gpu)
    var atlas, other: Streaming.VirtualTextureAtlas
    expect atlas.open(gpu, ref source, 9, budget: 4 * 1024 * 1024, caches: shareFinePages ? ref caches : null)
    let replacement = shareFinePages ? ref other : ref atlas
    if shareFinePages
    {
        expect other.open(gpu, ref source, 9, budget: 4 * 1024 * 1024, caches: ref caches)
        Swag.require(atlas.sharesFinePages(ref other))
    }

    Swag.require(expect atlas.makeResident({0, 0, 0}))
    let revision = atlas.revision()
    let graphics = expect gpu.submit({queue: .Graphics, lists: []})
    let compute = expect gpu.submit({queue: .Compute, lists: []})
    atlas.noteUse(graphics)
    atlas.noteUse(compute)
    Swag.require(not (expect replacement.makeResident({0, 1, 0})))
    Swag.require(atlas.revision() == revision and device.waited == 0)
    expect gpu.wait(graphics)
    Swag.require(not (expect replacement.makeResident({0, 1, 0})))
    Swag.require(atlas.revision() == revision and device.waited == 1)
    expect gpu.wait(compute)
    Swag.require(expect replacement.makeResident({0, 1, 0}))
    Swag.require(not atlas.isResident({0, 0, 0}) and replacement.isResident({0, 1, 0}))
    Swag.require(atlas.revision() == revision + (shareFinePages ? 1 : 2) and device.waited == 2)
}

// Both a dedicated atlas and a pool must retire their readers on all queues.
#test
{
    exerciseHeldVirtualTextureLayer(false)
    exerciseHeldVirtualTextureLayer(true)
}

func exerciseOrderedVirtualTextureLayer(shareFinePages: bool)
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: SampleVirtualTextureStage, name: "test.orderedVirtualTexture"},
                                                     pushConstantBytes: #sizeof(VirtualTextureTestPush)})
    defer gpu.destroyPipeline(pipeline)
    var image = Pixel.Image.create(256, 8, .RGBA8)
    image.fill(Pixel.Color.fromRgb(0, 0, 0))
    for y in 8_u64
    {
        for x in [63_u64, 64, 191, 192]
        {
            let at = (y * 256 + x) * 4
            image.pixels[at + (x < 128 ? 0 : 1)] = 255
        }
    }

    var files = documentFiles()
    let path = files.write("virtual-in-flight-layer.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {usage: .Color})
    var file = Streaming.FileSource.create({threads: 1})
    var source: Streaming.Pack.Source
    source.open(expect Streaming.Pack.Index.load(path.toString()), path.toString(), ref file)
    var caches: Streaming.VirtualTextureCaches
    defer caches.trim(gpu)
    var atlas, other: Streaming.VirtualTextureAtlas
    expect atlas.open(gpu, ref source, 9, budget: 4 * 1024 * 1024, caches: shareFinePages ? ref caches : null)
    let replacement = shareFinePages ? ref other : ref atlas
    if shareFinePages
    {
        expect other.open(gpu, ref source, 9, budget: 4 * 1024 * 1024, caches: ref caches)
        Swag.require(atlas.sharesFinePages(ref other))
    }

    Swag.require(expect atlas.makeResident({0, 0, 0}))
    var right = expect Cook.VirtualTexture.readPage(ref source, {0, 1, 0})

    var outputs: [2] BufferHandle
    var ids: [2] Descriptor
    defer
    {
        for output, i in outputs
        {
            gpu.destroyDescriptor(ids[i])
            gpu.destroyBuffer(output)
        }
    }

    for ref output, i in outputs
    {
        deref output = expect gpu.createBuffer({size: 8 * 16, usage: .Storage | .CopySource}, [])
        ids[i] = expect gpu.createBufferDescriptor(deref output, 0, 0)
    }

    var atlases = struct {prior, replacement: *Streaming.VirtualTextureAtlas}{ref atlas, replacement}
    var replace: struct {published, stayedInFlight: bool, later: SubmitTicket}
    expect Gpu.Diagnostics.withGatedGraphicsQueue(device, func|gpu, pipeline, ref atlases, ref right, ref outputs, ref ids, ref replace|()
    {
        let gate = expect gpu.submit({lists: []})
        let prior = submitAtlasSample(gpu, pipeline, atlases.prior, outputs[0], ids[0], .Compute, [gate])
        replace.published = expect atlases.replacement.publishPage(right.coord, right.bytes.toSlice())
        replace.stayedInFlight = not gpu.isComplete(prior)
        replace.later = submitAtlasSample(gpu, pipeline, atlases.replacement, outputs[1], ids[1], .Compute)
    })
    Swag.require(replace.published and replace.stayedInFlight)
    expect gpu.wait(replace.later)
    let before = readFloats(gpu, outputs[0], 0, 32)
    let after  = readFloats(gpu, outputs[1], 0, 32)
    Swag.require(before[0] > 0.95 and before[5] < 0.75)
    Swag.require(after[0] < 0.75 and after[5] > 0.95)
    Swag.require(device.stats().stateMismatches == 0)
}

// Vulkan can queue a replacement behind an older reader, including one from another atlas.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    exerciseOrderedVirtualTextureLayer(false)
    exerciseOrderedVirtualTextureLayer(true)
}

func exerciseSharedVirtualTexture(gpu: IDevice)
{
    const Bindings = 32_u32
    var scene = texturedSquares(Bindings, {})
    for ref texture in scene.textures
    {
        texture.image = NoImage
    }

    var image = Pixel.Image.create(1024, 512, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 96, 20))
    var files = documentFiles()
    let path = files.write("shared-virtual-atlas.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {usage: .Color})
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    var allocations: HashSet!{u32}
    var single, total: u64
    for material in Bindings
    {
        expect renderer.bindVirtualBaseColor(material, path.toString(), capacity: 12, budget: 4 * 1024 * 1024)
        let mount = (unwrap renderer.virtualTextureMounts.tryFind(material)).value
        single = mount.atlas.allocatedBytes()
        let descriptor = mount.atlas.binding().sources.z
        if not allocations.contains(descriptor)
        {
            discard allocations.add(descriptor)
            total += single
        }
    }

    Console.printf("% virtual texture bindings: % atlas bytes, % with independent storage\n", Bindings, total, single * Bindings)
    Swag.require(allocations.count == 1 and total == single)
    let table = renderer.materialTable[0].virtualBaseColor
    requireError(try renderer.bindVirtualBaseColor(1, path.toString(), capacity: 12, budget: single - 1))
    Swag.require(renderer.materialTable[1].virtualBaseColor == table)
    Swag.require(renderer.materialTable[0].virtualFeedbackBase != renderer.materialTable[1].virtualFeedbackBase)
    let previous = renderer.materialTable[1].imagePublication.x
    Swag.require(expect renderer.requestVirtualBaseColorPage(0, {0, 0, 0}))
    Swag.require(renderer.materialTable[1].imagePublication.x > previous)
    renderer.unbindVirtualBaseColor(0)
    let resident = (unwrap renderer.virtualTextureMounts.tryFind(1)).value
    Swag.require(resident.atlas.isResident({0, 0, 0}) and renderer.materialTable[1].virtualBaseColor == table)
    Swag.require(expect renderer.requestVirtualBaseColorPage(1, {0, 1, 0}))

    image.fill(Pixel.Color.fromRgb(20, 96, 255))
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {usage: .Color})
    expect renderer.bindVirtualBaseColor(1, path.toString(), capacity: 12, budget: 4 * 1024 * 1024)
    Swag.require(renderer.materialTable[1].virtualBaseColor != table and renderer.materialTable[2].virtualBaseColor == table)
    Swag.require(renderer.virtualTextureAssets.count == 2)
    Swag.require(expect renderer.requestVirtualBaseColorPage(1, {0, 0, 0}))
    for range, index in renderer.virtualTextureRanges where index
    {
        Swag.require(renderer.virtualTextureRanges[index - 1].first < range.first)
    }

    // Both bindings of a smaller shared atlas compete for its one fine layer.
    for material in [3_u32, 4]
    {
        expect renderer.bindVirtualBaseColor(material, path.toString(), capacity: 9, budget: 4 * 1024 * 1024)
    }

    let loader = Memory.new!{Streaming.Loader}()
    deref loader = Streaming.Loader.create({manual: true})
    renderer.virtualTextureLoader = loader
    var demands: [2] VirtualBaseColorDemand = [{3, {0, 0, 0}, 100, false}, {4, {0, 1, 0}, 1, false}]
    var delivery: VirtualBaseColorStreaming
    let epoch = renderer.viewState.virtualTextureFeedback.epoch
    expect renderer.requestVirtualTextureLoads(loader, {}, epoch, demands, ref delivery)
    for load in renderer.virtualTextureLoads
    {
        loader.waitFor(load.request)
    }

    expect renderer.publishVirtualTextureLoads(loader, ref delivery)
    let small = (unwrap renderer.virtualTextureMounts.tryFind(3)).value
    Swag.require(delivery.published == 1 and small.atlas.isResident({0, 0, 0}) and not small.atlas.isResident({0, 1, 0}))
}

// Materials with the same cooked map use one allocation and survive each other's unbinds.
#test
{
    var device: RecordingDevice
    exerciseSharedVirtualTexture(ref device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseSharedVirtualTexture(device)
}

// Distinct packs share one fine layer, with independent tails and page tables.
func exerciseSharedFinePages(gpu: IDevice, format = TextureFormat.Rgba8)
{
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: SampleVirtualTextureStage, name: "test.sharedFinePages"},
                                                     pushConstantBytes: #sizeof(VirtualTextureTestPush)})
    defer gpu.destroyPipeline(pipeline)
    var scene = texturedSquares(2, {})
    for ref texture in scene.textures
    {
        texture.image = NoImage
    }

    var image = Pixel.Image.create(1024, 512, .RGBA8)
    var files = documentFiles()
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    for material in 2_u32
    {
        image.fill(Pixel.Color.fromRgb(0, 0, 0))
        for y in 512_u64
        {
            for x in [255_u64, 256]
            {
                image.pixels[(y * 1024 + x) * 4 + material] = 255
            }
        }

        let name = Format.toString("shared-fine-%.swagpack", material)
        let path = files.write(name.toString(), [])
        expect Cook.VirtualTexture.cook(path.toString(), ref image, {usage: .Color, format})
        expect renderer.bindVirtualBaseColor(material, path.toString(), capacity: 9, budget: 512 * 1024, shareFinePages: true)
    }

    let left = (unwrap renderer.virtualTextureMounts.tryFind(0)).value
    let right = (unwrap renderer.virtualTextureMounts.tryFind(1)).value
    Swag.require(left != right and left.atlas.sharesFinePages(ref right.atlas))
    let shared = left.atlas.allocatedBytes() + right.atlas.ownedBytes()
    scope
    {
        var dedicated: Streaming.VirtualTextureAtlas
        expect dedicated.open(gpu, ref left.source, 9, budget: 4 * 1024 * 1024)
        let dedicatedBytes = 2 * dedicated.allocatedBytes()
        Console.printf("Two distinct % virtual packs: % GPU bytes with packed tails and shared fine pages versus % dedicated bytes\n",
                       format, shared, dedicatedBytes)
        Swag.require(shared * 2 < dedicatedBytes)
        // Compare all tail levels and their fractional blends to the independent-layer atlas.
        for mip in [3.0_f32, 5, 7, 9]
        {
            let expected = sampleAtlas(gpu, pipeline, ref dedicated, baseMip: mip)
            let packed = sampleAtlas(gpu, pipeline, ref left.atlas, baseMip: mip)
            for value, index in expected
            {
                Swag.require(Math.abs(packed[index] - value) < 0.002)
            }
        }
    }

    let loader = Memory.new!{Streaming.Loader}()
    deref loader = Streaming.Loader.create({manual: true})
    renderer.virtualTextureLoader = loader
    const Page = Cook.VirtualTexture.Coord{0, 2, 2}
    var demands: [2] VirtualBaseColorDemand = [{0, Page, 100, false}, {1, Page, 1, true}]
    let epoch = renderer.viewState.virtualTextureFeedback.epoch
    var delivery: VirtualBaseColorStreaming
    expect renderer.requestVirtualTextureLoads(loader, {}, epoch, demands, ref delivery)
    Swag.require(delivery.requested == 2)
    for load in renderer.virtualTextureLoads
    {
        loader.waitFor(load.request)
    }

    expect renderer.publishVirtualTextureLoads(loader, ref delivery)
    Swag.require(delivery.published == 1 and left.atlas.isResident(Page) and not right.atlas.isResident(Page))
    // The sample at u = .25 uses x = 2 and the sample at v = .5 uses y = 2.
    let fine = sampleAtlas(gpu, pipeline, ref left.atlas)
    Swag.require(fine[0] > 0.4 and fine[1] < 0.01)
    let publication = renderer.materialTable[0].imagePublication.x
    renderer.noteVirtualTextureUsers(ref right.atlas)
    delivery = {}
    expect renderer.publishVirtualTextureLoads(loader, ref delivery)
    Swag.require(delivery.published == 1 and not left.atlas.isResident(Page) and right.atlas.isResident(Page))
    Swag.require(renderer.materialTable[0].imagePublication.x > publication)
    let fallback = sampleAtlas(gpu, pipeline, ref left.atlas)
    let replacement = sampleAtlas(gpu, pipeline, ref right.atlas)
    Swag.require(fallback[0] < fine[0] - 0.2 and fallback[1] < 0.01)
    Swag.require(replacement[0] < 0.01 and replacement[1] > 0.4)
    renderer.unbindVirtualBaseColor(0)
    Swag.require(right.atlas.isResident(Page))
}

// Repairing an unreadable tail page keeps the other rows in the packed layer.
func exercisePackedTailRepair(gpu: IDevice)
{
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: SampleVirtualTextureStage, name: "test.repairPackedTail"},
                                                     pushConstantBytes: #sizeof(VirtualTextureTestPush)})
    defer gpu.destroyPipeline(pipeline)
    var image = Pixel.Image.create(256, 256, .RGBA8)
    image.fill(Pixel.Color.fromRgb(0, 0, 0))
    for y in 256_u64
    {
        for x in [63_u64, 64]
        {
            image.pixels[(y * 256 + x) * 4] = 255
        }
    }

    var files = documentFiles()
    let path = files.write("damaged-virtual-tail.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {usage: .Color})
    let index = expect Streaming.Pack.Index.load(path.toString())
    let resource = index.find("page/1/0/0")
    let chunk = index.chunk(index.resourceChunks(resource).first)
    var good: Cook.VirtualTexture.Page

    // Windows refuses the write below while a source holds the file, so this one ends first.
    scope
    {
        var intact = Streaming.FileSource.create({threads: 1})
        var reader: Streaming.Pack.Source
        reader.open(index, path.toString(), ref intact)
        good = expect Cook.VirtualTexture.readPage(ref reader, {1, 0, 0})
        Swag.require(good.coord.mip == 1)
    }

    scope
    {
        var stream = expect File.open(path.toString(), .Open, .ReadWrite, .Zero)
        expect stream.seek(.Begin, cast(s64, chunk.fileOffset))
        var bytes: [1] u8
        Swag.require(expect stream.readExact(bytes))
        bytes[0] ^= 0x40
        expect stream.writeAllAt(chunk.fileOffset, bytes)
    }

    var file = Streaming.FileSource.create({threads: 1})
    var source: Streaming.Pack.Source
    source.open(index, path.toString(), ref file)
    var caches: Streaming.VirtualTextureCaches
    defer caches.trim(gpu)
    var atlas: Streaming.VirtualTextureAtlas
    expect atlas.open(gpu, ref source, 9, budget: 512 * 1024, caches: ref caches)
    Swag.require(not atlas.isResident({1, 0, 0}) and atlas.isResident({2, 0, 0}))
    let coarse = sampleAtlas(gpu, pipeline, ref atlas, baseMip: 1)
    Swag.require(expect atlas.publishPage(good.coord, good.bytes.toSlice()))
    Swag.require(atlas.isResident({1, 0, 0}))
    let repaired = sampleAtlas(gpu, pipeline, ref atlas, baseMip: 1)
    Swag.require(repaired[0] > coarse[0] + 0.1)
    for index in 16 until 32
    {
        Swag.require(Math.abs(repaired[index] - coarse[index]) < 0.002)
    }
}

#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    exerciseSharedFinePages(device)
    exercisePackedTailRepair(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    exerciseSharedFinePages(device)
    exercisePackedTailRepair(device)
    if device.features().bcTextures
    {
        exerciseSharedFinePages(device, .Bc7)
    }
}
